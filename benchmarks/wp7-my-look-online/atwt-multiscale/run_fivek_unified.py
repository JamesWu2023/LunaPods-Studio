"""Three-arm frozen FiveK My Look evaluation. Exports scores and summary only."""

from __future__ import annotations

import csv
import json
import sys
from collections import defaultdict
from dataclasses import dataclass
from itertools import product
from pathlib import Path

import numpy as np
from PIL import Image

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "live-owner-edit"))

import atwt_multiscale as wave
import trial

ref = wave.ref
tone = wave.tone
EDITORS = tuple(tone.EXPERTS)
ARMS = ("A", "B", "C")
TOPIC = "FiveK"
COLOUR_PRIOR_GROUPS = 4
COLOUR_GRID = tuple(product(range(-4, 5), repeat=2))
BOOTSTRAP_SEED = 4122027
BOOTSTRAP_DRAWS = 10_000
LOSS_COLUMNS = (
    "A_tone", "B_tone", "C_tone",
    "A_colour", "B_colour", "C_colour",
)
CONTRASTS = {
    "B-A tone": ("B_tone", "A_tone"),
    "C-B colour": ("C_colour", "B_colour"),
    "C-A tone": ("C_tone", "A_tone"),
    "C-A colour": ("C_colour", "A_colour"),
}


@dataclass(frozen=True)
class Original:
    rgb: np.ndarray
    features: tuple[np.ndarray, np.ndarray]
    colour: np.ndarray


@dataclass(frozen=True)
class EditorFit:
    histories: tuple[list[dict], list[dict]]
    colour_delta: np.ndarray


@dataclass(frozen=True)
class Measurement:
    lightness: np.ndarray
    colour: np.ndarray


def colour_descriptor(image: Image.Image) -> np.ndarray:
    ab = np.asarray(trial.chroma_map(image), dtype=np.float64).reshape(-1, 2)
    mean_a, mean_b = ab.mean(axis=0)
    return np.array([mean_a, mean_b, np.hypot(ab[:, 0], ab[:, 1]).mean()])


def load_original(photo: str, base: Path) -> Original:
    path = base / photo / "grounding" / "000000.jpg"
    image, _ = tone.rgb_image(path)
    small = np.asarray(
        image.resize((64, 64), Image.Resampling.BOX), dtype=np.float32
    ) / 255.0
    features = (
        tone.features(small.astype(np.float64)),
        wave.atwt_features(small, levels=3),
    )
    image.thumbnail((150, 150), Image.Resampling.LANCZOS)
    rgb = np.asarray(image, dtype=np.float32) / 255.0
    return Original(rgb, features, colour_descriptor(image))


def load_expert(cache: Path, metadata: dict, editor: str) -> Image.Image:
    image, _ = tone.rgb_image(tone.filename(cache, metadata, editor))
    image.thumbnail((150, 150), Image.Resampling.LANCZOS)
    return image


def measure(image: Image.Image) -> Measurement:
    return Measurement(trial.light_curve(image), colour_descriptor(image))


def fit_editor(train, train_groups, originals, editor: str, index: int) -> EditorFit:
    histories = ([], [])
    deltas = defaultdict(list)
    for sample, group, original in zip(train, train_groups, originals, strict=True):
        group = int(group)
        record = {
            "id": sample.row["id"],
            "phase": "Learn",
            "scene": TOPIC,
            "group": group,
            "controls": sample.y[index].tolist(),
            "q": sample.q.tolist(),
            "target": sample.target[index].tolist(),
        }
        for history, features in zip(histories, original.features, strict=True):
            history.append({**record, "x": features})

        expert = load_expert(ref.selective.LEGACY, sample.row, editor)
        deltas[group].append(colour_descriptor(expert) - original.colour)

    assert len(deltas) == 41
    group_means = np.stack([np.mean(deltas[g], axis=0) for g in sorted(deltas)])
    colour_delta = group_means.sum(axis=0) / (len(deltas) + COLOUR_PRIOR_GROUPS)
    assert np.isfinite(colour_delta).all()
    return EditorFit(histories, colour_delta)


def select_colour(rgb, tone_controls, desired, identity, identity_colour):
    """Project the predicted descriptor onto the existing renderer's colour grid."""
    best_image = identity
    best_colour = identity_colour
    best_key = (float(np.linalg.norm(identity_colour - desired)), 0, 0, 0)
    for sat_step, warmth_step in COLOUR_GRID:
        if sat_step == 0 and warmth_step == 0:
            continue
        controls = [*tone_controls, sat_step / 5, warmth_step / 5]
        candidate = trial.raster(rgb, controls)
        descriptor = colour_descriptor(candidate)
        key = (
            float(np.linalg.norm(descriptor - desired)),
            sat_step**2 + warmth_step**2,
            sat_step,
            warmth_step,
        )
        if key < best_key:
            best_key = key
            best_image = candidate
            best_colour = descriptor
    return Measurement(trial.light_curve(best_image), best_colour)


def predict_arms(original: Original, group: int, fit: EditorFit):
    query = {
        "group": group,
        "scene": TOPIC,
        "scene_policy": "topic-v1",
        "auto_first": False,
        "colour_enabled": False,
    }
    tone_a, tone_b = [
        trial.estimate(history, {**query, "x": features})["memory"]
        for history, features in zip(fit.histories, original.features, strict=True)
    ]

    arm_a = measure(trial.raster(original.rgb, [*tone_a, 0., 0.]))
    image_b = trial.raster(original.rgb, [*tone_b, 0., 0.])
    arm_b = measure(image_b)
    arm_c = select_colour(
        original.rgb,
        tone_b,
        original.colour + fit.colour_delta,
        image_b,
        arm_b.colour,
    )
    return arm_a, arm_b, arm_c


def score_held_out(test_metadata, predictions):
    expected = {
        (group, metadata["id"], editor)
        for group, metadata in test_metadata
        for editor in EDITORS
    }
    # The entire prediction bank, including grid choices, must already exist.
    assert set(predictions) == expected and len(expected) == 80

    rows = []
    for group, metadata in test_metadata:
        photo = metadata["id"]
        for editor in EDITORS:
            truth = measure(load_expert(ref.selective.CACHE, metadata, editor))
            row = {"group": group, "photo": photo, "editor": editor}
            for arm, prediction in zip(
                ARMS, predictions[group, photo, editor], strict=True
            ):
                row[f"{arm}_tone"] = float(
                    np.abs(prediction.lightness - truth.lightness).mean()
                )
                row[f"{arm}_colour"] = float(
                    np.linalg.norm(prediction.colour - truth.colour)
                )
            rows.append(row)
    return rows


def sanity_check(train, train_groups, test_metadata, fits, rows) -> np.ndarray:
    train_ids = {sample.row["id"] for sample in train}
    test_ids = {metadata["id"] for _, metadata in test_metadata}
    assert len(train_ids) == 43 and len(test_ids) == 20
    assert train_ids.isdisjoint(test_ids)
    assert {sample.row["raw"] for sample in train}.isdisjoint(
        metadata["raw"] for _, metadata in test_metadata
    )
    assert set(train_groups).isdisjoint(group for group, _ in test_metadata)
    assert set(fits) == set("abde")
    for fit in fits.values():
        for history in fit.histories:
            assert len(history) == 43
            assert {row["id"] for row in history} == train_ids

    seen = defaultdict(set)
    by_group = defaultdict(list)
    for row in rows:
        key = (row["group"], row["photo"])
        assert row["editor"] not in seen[key], key
        seen[key].add(row["editor"])
        by_group[row["group"]].append([row[column] for column in LOSS_COLUMNS])

    assert len(rows) == 80
    assert len(seen) == 20 and len(by_group) == 19
    assert all(editors == set("abde") for editors in seen.values())
    assert np.isfinite([values for group in by_group.values() for values in group]).all()
    return np.stack([np.mean(by_group[g], axis=0) for g in sorted(by_group)])


def summarise(group_losses: np.ndarray) -> dict:
    n_groups = len(group_losses)
    rng = np.random.default_rng(BOOTSTRAP_SEED)
    draws = rng.integers(0, n_groups, size=(BOOTSTRAP_DRAWS, n_groups))
    columns = dict(zip(LOSS_COLUMNS, group_losses.T, strict=True))
    paired = {}
    for label, (new, old) in CONTRASTS.items():
        delta = columns[new] - columns[old]
        lo, hi = np.quantile(delta[draws].mean(axis=1), [0.025, 0.975])
        paired[label] = {
            "mean_difference": float(delta.mean()),
            "ci95": [float(lo), float(hi)],
        }
    return {
        "selection_informed_secondary_analysis": True,
        "training_photos": 43,
        "training_source_groups": 41,
        "heldout_photos": 20,
        "heldout_source_groups": n_groups,
        "editors": list(EDITORS),
        "arms": {
            "A": "c0_basic tone + identity colour",
            "B": "c3_basic tone + identity colour",
            "C": "B tone controls + shrunk editor_mean_delta colour",
        },
        "tone_policy": "trial.estimate memory, topic-v1, one bucket per editor",
        "colour_prior_groups": COLOUR_PRIOR_GROUPS,
        "metrics": {
            "tone": "Mean absolute L* quantile error",
            "colour": "Euclidean error in mean a*, mean b*, and mean C*ab",
        },
        "arm_means": {
            arm: {
                "tone": float(columns[f"{arm}_tone"].mean()),
                "colour": float(columns[f"{arm}_colour"].mean()),
            }
            for arm in ARMS
        },
        "primary_contrasts": ["B-A tone", "C-B colour"],
        "paired_group_bootstrap_95": paired,
        "bootstrap": {
            "draws": BOOTSTRAP_DRAWS,
            "seed": BOOTSTRAP_SEED,
            "unit": "Held-out source group with all photographs and editors together",
            "interpretation": "Negative differences favour the new arm. Intervals "
                              "are conditional on the training panel and four editors.",
        },
    }


def main() -> None:
    assert EDITORS == tuple("abde")
    samples, groups, split = ref.panels()
    train, train_groups = samples[:split], groups[:split]
    assert split == 43 and len(set(train_groups)) == 41

    # panels() also materializes test labels. Copy only source metadata across
    # the prediction boundary. No held-out Sample object goes into the fit.
    test_metadata = [
        (int(group), dict(sample.row))
        for sample, group in zip(samples[split:], groups[split:], strict=True)
    ]
    del samples
    train_ids = {sample.row["id"] for sample in train}
    assert train_ids.isdisjoint(metadata["id"] for _, metadata in test_metadata)
    assert set(train_groups).isdisjoint(group for group, _ in test_metadata)
    assert len(test_metadata) == 20
    assert len({group for group, _ in test_metadata}) == 19

    train_originals = [
        load_original(sample.row["id"], wave.FIVEK_TRAIN_STAGED) for sample in train
    ]
    fits = {
        editor: fit_editor(train, train_groups, train_originals, editor, index)
        for index, editor in enumerate(EDITORS)
    }

    predictions = {}
    for group, metadata in test_metadata:
        photo = metadata["id"]
        original = load_original(photo, wave.FIVEK_TEST_DEVELOPED)
        for editor in EDITORS:
            predictions[group, photo, editor] = predict_arms(original, group, fits[editor])

    rows = score_held_out(test_metadata, predictions)
    group_losses = sanity_check(train, train_groups, test_metadata, fits, rows)
    summary = summarise(group_losses)
    summary_text = json.dumps(summary, indent=2, allow_nan=False) + "\n"

    with (HERE / "fivek-unified-losses.csv").open("w", encoding="utf-8", newline="") as out:
        writer = csv.DictWriter(out, fieldnames=("group", "photo", "editor", *LOSS_COLUMNS))
        writer.writeheader()
        writer.writerows(rows)
    (HERE / "fivek-unified-summary.json").write_text(summary_text, encoding="utf-8")
    print(summary_text, end="")


if __name__ == "__main__":
    main()
