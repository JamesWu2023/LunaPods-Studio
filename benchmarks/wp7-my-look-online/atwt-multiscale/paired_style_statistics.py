"""Global tone and colour study with paired FiveK edits. Windows only.

Run python -B paired_style_statistics.py. Uses the frozen source-group split
from heldout-sample-curve. No photograph or editor rendering is exported.
"""
from pathlib import Path
import json

import cv2
import numpy as np
from PIL import Image

import atwt_multiscale as wave

HERE = Path(__file__).resolve().parent
LEVELS = np.array([0.05, 0.25, 0.50, 0.75, 0.95])
METHODS = ("unchanged", "editor_mean_delta", "c3_basic", "raw_distributions", "c3_distributions")


def rgb_thumbnail(path):
    image, _ = wave.tone.rgb_image(path)
    return np.asarray(image.resize((64, 64), Image.Resampling.BOX), dtype=np.float32) / 255


def lab(rgb):
    return cv2.cvtColor(np.ascontiguousarray(rgb, dtype=np.float32), cv2.COLOR_RGB2Lab)


def distribution(lab_image):
    return np.quantile(lab_image.reshape(-1, 3), LEVELS, axis=0).T


def display_edit(source_lab, source_knots, shift):
    edited = np.empty_like(source_lab)
    for channel in range(3):
        old = source_knots[channel]
        new = np.maximum.accumulate(old + shift[channel])
        anchors, inverse = np.unique(old, return_inverse=True)
        correction = np.bincount(inverse, weights=new - old) / np.bincount(inverse)
        plane = source_lab[:, :, channel]
        edited[:, :, channel] = plane + np.interp(plane, anchors, correction)
    # Measure the actual in-gamut, 8-bit sRGB rendering, including clipping.
    rgb = cv2.cvtColor(edited, cv2.COLOR_Lab2RGB)
    return lab(np.rint(np.clip(rgb, 0, 1) * 255) / 255)


def ridge_delta(features, edits, weights, split):
    # Equal total weight per source group. Fixed penalty, no held-out tuning.
    avg = np.average(features[:split], axis=0, weights=weights)
    sd = np.sqrt(np.average((features[:split] - avg) ** 2, axis=0, weights=weights))
    x = (features - avg) / np.maximum(sd, 1e-5)
    y = edits[:split].reshape(split, -1)
    y0 = np.average(y, axis=0, weights=weights)
    xw = x[:split].T * weights
    coef = np.linalg.solve(xw @ x[:split] + np.eye(x.shape[1]), xw @ (y - y0))
    return (y0 + x[split:] @ coef).reshape((-1,) + edits.shape[1:])


def main():
    rows, groups, split = wave.ref.panels()
    sources, targets, basic, coarse = [], [], [], []
    for i, row in enumerate(rows):
        train = i < split
        base = wave.FIVEK_TRAIN_STAGED if train else wave.FIVEK_TEST_DEVELOPED
        cache = wave.ref.selective.LEGACY if train else wave.ref.selective.CACHE
        rgb = rgb_thumbnail(base / row.row["id"] / "grounding/000000.jpg")
        coarse_rgb, _ = wave.atwt_decompose(rgb, levels=3)
        basic.append(wave.tone.features(coarse_rgb)[1:])
        coarse.append(distribution(lab(coarse_rgb)).ravel())
        sources.append(lab(rgb))
        targets.append([distribution(lab(rgb_thumbnail(wave.tone.filename(cache, row.row, e))))
                        for e in wave.tone.EXPERTS])
    orig = np.stack([distribution(im) for im in sources])
    truth = np.stack(targets)
    delta = truth - orig[:, None]
    train_groups, test_groups = groups[:split], groups[split:]
    unique_test = np.unique(test_groups)
    weights = np.array([1 / np.count_nonzero(train_groups == g) for g in train_groups])
    weights /= weights.sum()
    average = np.average(delta[:split], axis=0, weights=weights)
    count = len(test_groups)
    forecasts = {"editor_mean_delta": np.broadcast_to(average, (count,) + average.shape)}
    for name, values in [("c3_basic", basic), ("raw_distributions", orig.reshape(len(rows), -1)),
                         ("c3_distributions", coarse)]:
        forecasts[name] = ridge_delta(np.asarray(values), delta, weights, split)
    scores = {}
    for method in METHODS:
        errors = []
        for j in range(count):
            i = split + j
            outputs = [orig[i] if method == "unchanged" else
                       distribution(display_edit(sources[i], orig[i], forecasts[method][j, e]))
                       for e in range(len(wave.tone.EXPERTS))]
            mae = np.abs(outputs - truth[i]).mean(axis=(0, 2))
            errors.append([mae[0], (mae[1] + mae[2]) / 2])
        errors = np.array(errors)
        scores[method] = np.array([errors[test_groups == g].mean(axis=0) for g in unique_test])
    assert all(np.isfinite(s).all() for s in scores.values())
    # All four editor outcomes travel together with each held-out capture group.
    rng = np.random.default_rng(20261205)
    draws = rng.integers(0, len(unique_test), size=(5000, len(unique_test)))
    comparisons = {}
    for name, base in [("c3_distributions", "editor_mean_delta"), ("c3_distributions", "c3_basic"),
                       ("c3_distributions", "raw_distributions")]:
        difference = scores[name] - scores[base]
        bounds = np.quantile(difference[draws].mean(axis=1), [.025, .975], axis=0)
        comparisons[name + "_minus_" + base] = {"mean": difference.mean(axis=0).tolist(),
                                                 "paired_group_bootstrap_95": bounds.T.tolist()}
    report = {"training_photos": split, "training_source_groups": len(np.unique(train_groups)),
              "test_photos": count, "test_source_groups": len(unique_test), "editors": list(wave.tone.EXPERTS),
              "quantiles": LEVELS.tolist(), "resolution": [64, 64], "ridge_penalty": 1,
              "metrics": ["mean absolute L* quantile error", "mean absolute a* and b* marginal quantile error"],
              "scores": {m: v.mean(axis=0).tolist() for m, v in scores.items()}, "comparisons": comparisons,
              "limits": "Exploratory reuse of an existing evaluation panel. Four editor references per source. "
                        "Metrics on thumbnail distributions after global monotone per-channel remapping to "
                        "display RGB. Spatial lighting, hue correspondence and owner preferences are untested."}
    (HERE / "paired-style-statistics.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(report))


if __name__ == "__main__":
    main()
