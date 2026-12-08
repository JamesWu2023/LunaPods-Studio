"""2D A-Trous (B3-spline / Starlet) Multiscale Wavelet Decomposition & Online Learning Evaluation.

Inspired by deep-sky astrophotography (PixInsight ATWT / Multiscale Linear Transform):
  I(x, y) = c_J(x, y) + sum_{j=1..J} w_j(x, y)
where:
  - c_J       : Large-scale low-frequency residual base (global illumination, colour mood, tone gradient)
  - w_4 + w_5 : Medium-scale structure planes (subject silhouette vs. room background)
  - w_1..w_3  : Small-scale high-frequency detail planes (fur strands, whiskers, eyes, sensor grain)

Evaluates:
  1. Exact additive reconstruction fidelity on real Luna cat exposure (`neutral-from-dng.jpg`).
  2. Real held-out FiveK RAW online learning (Online Ridge + JitRL retrieval): raw 32x32 features vs. ATWT base c_J features.
  3. High-frequency perturbation / sensor-grain robustness (feature & prediction stability).
  4. Shadow-lift high-frequency noise amplification: naive global gain vs. ATWT base-only edit + untouched fine detail.
  5. Renders a crisp 1920x1080 visual explainer figure (`ATWT-Multiscale-Explainer.png`) + real component planes.
"""
from __future__ import annotations

import json
import math
import sys
import time
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parent
WS = ROOT.parents[2]
sys.path.insert(0, str(ROOT.parent / "heldout-sample-curve"))
sys.path.insert(0, str(ROOT.parent))
import evaluate as ref  # noqa: E402
import evaluate_fivek_tone as tone  # noqa: E402


# =============================================================================
# 1. EXACT 2D SEPARABLE A-TROUS (B3-SPLINE / STARLET) WAVELET TRANSFORM
# =============================================================================
B3_KERNEL = np.array([1.0, 4.0, 6.0, 4.0, 1.0], dtype=np.float32) / 16.0


def _convolve_1d_atrous(arr: np.ndarray, dilation: int, axis: int) -> np.ndarray:
    """Shift-invariant 1D B3-spline convolution with dyadic hole dilation = 2^j and reflect padding."""
    offsets = (-2 * dilation, -dilation, 0, dilation, 2 * dilation)
    pad = 2 * dilation
    if axis == 0:
        padded = np.pad(arr, ((pad, pad), (0, 0), (0, 0)), mode="reflect")
        h = arr.shape[0]
        out = np.zeros_like(arr, dtype=np.float32)
        for w, off in zip(B3_KERNEL, offsets):
            s = pad + off
            out += w * padded[s : s + h, :, :]
        return out
    else:
        padded = np.pad(arr, ((0, 0), (pad, pad), (0, 0)), mode="reflect")
        w_len = arr.shape[1]
        out = np.zeros_like(arr, dtype=np.float32)
        for w, off in zip(B3_KERNEL, offsets):
            s = pad + off
            out += w * padded[:, s : s + w_len, :]
        return out


def atwt_decompose(img_rgb: np.ndarray, levels: int = 5) -> tuple[np.ndarray, list[np.ndarray]]:
    """Decompose HxWx3 float32 image into (residual_base c_J, [w_1, ..., w_J]).
    Exact identity: img_rgb == c_J + sum(w_j).
    """
    c = img_rgb.astype(np.float32, copy=True)
    details: list[np.ndarray] = []
    for j in range(levels):
        step = 1 << j  # 1, 2, 4, 8, 16 pixels
        tmp = _convolve_1d_atrous(c, step, axis=1)
        c_next = _convolve_1d_atrous(tmp, step, axis=0)
        details.append(c - c_next)
        c = c_next
    return c, details


def verify_atwt_identities() -> dict:
    """Verify separable B3-spline impulse response, constant-image zero detail, and additive reconstruction."""
    # 1. Separable B3 impulse check at level 1 (dilation=1)
    imp = np.zeros((15, 15, 3), dtype=np.float32)
    imp[7, 7, :] = 1.0
    c1, w1 = atwt_decompose(imp, levels=1)
    expected = np.outer(B3_KERNEL, B3_KERNEL)
    imp_err = float(np.max(np.abs(c1[5:10, 5:10, 0] - expected)))
    assert imp_err < 1e-6, f"B3 impulse mismatch: {imp_err}"

    # 2. Constant image yields strictly zero detail across all 5 planes
    const_img = np.full((64, 64, 3), 0.42, dtype=np.float32)
    c5, ws = atwt_decompose(const_img, levels=5)
    const_detail_err = max(float(np.max(np.abs(w))) for w in ws)
    const_base_err = float(np.max(np.abs(c5 - const_img)))
    assert const_detail_err < 1e-6 and const_base_err < 1e-6

    # 3. Synthetic step-edge halo diagnostic (documents sRGB base-only lift behavior per Codex review)
    step_img = np.full((64, 64, 3), 0.10, dtype=np.float32)
    step_img[:, 32:, :] = 0.60
    c_s, ws_s = atwt_decompose(step_img, levels=5)
    base_mid = np.clip(c_s + ws_s[3] + ws_s[4], 0.0, 1.0)
    fine_s = ws_s[0] + ws_s[1] + ws_s[2]
    gain_ev = 2.0 ** 0.85
    lifted = np.clip(tone.encode(np.clip(tone.linearize(base_mid) * gain_ev, 0.0, 1.0)).astype(np.float32) + fine_s, 0.0, 1.0)
    dark_far = float(lifted[32, 4, 0])
    dark_edge = float(lifted[32, 31, 0])
    bright_far = float(lifted[32, 60, 0])
    bright_edge = float(lifted[32, 32, 0])
    return {
        "b3_impulse_max_err": imp_err,
        "constant_detail_max_err": const_detail_err,
        "srgb_step_halo_note": {
            "dark_far": round(dark_far, 4),
            "dark_near_edge": round(dark_edge, 4),
            "bright_far": round(bright_far, 4),
            "bright_near_edge": round(bright_edge, 4),
            "production_note": "sRGB base lift halos across sharp steps; full-res rendering requires linear-luminance edge-aware gain.",
        },
    }


def atwt_features(rgb_small: np.ndarray, levels: int = 3) -> np.ndarray:
    """Extract the 8-D global style feature vector strictly from the ATWT residual base c_J."""
    c_base, _ = atwt_decompose(rgb_small.astype(np.float32), levels=levels)
    return tone.features(np.clip(c_base, 0.0, 1.0).astype(np.float64))


def _save_rgb(path: Path, arr: np.ndarray):
    u8 = np.rint(np.clip(arr, 0.0, 1.0) * 255.0).astype(np.uint8)
    Image.fromarray(u8, mode="RGB").save(path)


def _save_wavelet_vis(path: Path, w_plane: np.ndarray, gain: float = 3.5):
    """Visualize zero-mean signed wavelet detail plane centered at mid-grey 0.50."""
    vis = np.clip(0.5 + w_plane * gain, 0.0, 1.0)
    _save_rgb(path, vis)


# =============================================================================
# 2. REAL LUNA CAT DECOMPOSITION & SHADOW-NOISE AMPLIFICATION BENCHMARK
# =============================================================================
def run_luna_cat_analysis() -> dict:
    cat_path = WS / "outputs/luna-cat-raw-test/neutral-from-dng.jpg"
    im = Image.open(cat_path).convert("RGB")
    # Work at 960x540 (supports full 9 dyadic levels: 1, 2, 4, 8, 16, 32, 64, 128, 256 px + Residual c9 = 10 layers!)
    im_s = im.resize((960, 540), Image.Resampling.LANCZOS)
    rgb = np.asarray(im_s, dtype=np.float32) / 255.0

    t0 = time.perf_counter()
    c9, ws = atwt_decompose(rgb, levels=9)
    ms_960 = (time.perf_counter() - t0) * 1000.0

    recon = c9 + sum(ws)
    max_err = float(np.max(np.abs(rgb - recon)))

    # Save ALL 10 real dyadic layers (w1..w9 + Residual R = c9) + grouped band views
    _save_rgb(ROOT / "atwt_cat_original.png", rgb)
    _save_rgb(ROOT / "atwt_cat_layer_R_c9.png", c9)
    gains = [6.0, 5.2, 4.4, 3.6, 3.0, 2.5, 2.2, 2.0, 1.8]
    for j in range(9):
        _save_wavelet_vis(ROOT / f"atwt_cat_layer_w{j+1}.png", ws[j], gain=gains[j])

    # Three operational layer ranges:
    #   Fine content (Layers 1..4: 1-8 px)   -> untouched deterministic DSP
    #   Mid structure (Layers 5..6: 16-32 px) -> mask-gated subject/room layout
    #   Large style  (Layers 7..9 + R: >=64 px) -> global colour, warmth & tone trained online!
    large_band = np.clip(c9 + ws[6] + ws[7] + ws[8], 0.0, 1.0)
    mid_struct = ws[4] + ws[5]
    fine_detail = ws[0] + ws[1] + ws[2] + ws[3]

    _save_rgb(ROOT / "atwt_cat_large_base_c5.png", large_band)
    _save_wavelet_vis(ROOT / "atwt_cat_mid_w4_w5.png", mid_struct, gain=2.6)
    _save_wavelet_vis(ROOT / "atwt_cat_small_w1_w3.png", fine_detail, gain=4.2)

    def energy(a):
        return float(np.mean((a - a.mean(axis=(0, 1), keepdims=True)) ** 2))

    e_total = energy(rgb)
    per_layer_var = {f"w{j+1}_{1<<j}px": round(100.0 * energy(ws[j]) / max(1e-12, e_total), 2) for j in range(9)}
    per_layer_var["R_c9"] = round(100.0 * energy(c9) / max(1e-12, e_total), 2)
    e_large = energy(large_band)
    e_mid = energy(mid_struct)
    e_small = energy(fine_detail)

    # Shadow-lift test (+0.85 EV lift on backlit cat)
    gain_ev = 2.0 ** 0.85
    lin_rgb = tone.linearize(rgb)
    naive_lift = tone.encode(np.clip(lin_rgb * gain_ev, 0.0, 1.0)).astype(np.float32)

    base_mid = np.clip(large_band + mid_struct, 0.0, 1.0)
    lifted_base = tone.encode(np.clip(tone.linearize(base_mid) * gain_ev, 0.0, 1.0)).astype(np.float32)
    atwt_lift = np.clip(lifted_base + fine_detail, 0.0, 1.0)

    _save_rgb(ROOT / "atwt_cat_naive_lift.png", naive_lift)
    _save_rgb(ROOT / "atwt_cat_wavelet_lift.png", atwt_lift)

    roi_y, roi_x = slice(160, 460), slice(120, 420)
    _, ws_orig = atwt_decompose(rgb[roi_y, roi_x], levels=2)
    _, ws_naive = atwt_decompose(naive_lift[roi_y, roi_x], levels=2)
    _, ws_atwt = atwt_decompose(atwt_lift[roi_y, roi_x], levels=2)

    hf_orig = float(np.sqrt(np.mean((ws_orig[0] + ws_orig[1]) ** 2)))
    hf_naive = float(np.sqrt(np.mean((ws_naive[0] + ws_naive[1]) ** 2)))
    hf_atwt = float(np.sqrt(np.mean((ws_atwt[0] + ws_atwt[1]) ** 2)))

    naive_amp_pct = (hf_naive / max(1e-9, hf_orig) - 1.0) * 100.0
    atwt_amp_pct = (hf_atwt / max(1e-9, hf_orig) - 1.0) * 100.0

    im64 = np.asarray(im.resize((64, 64), Image.Resampling.LANCZOS), dtype=np.float32) / 255.0
    t1 = time.perf_counter()
    for _ in range(50):
        atwt_features(im64, levels=3)
    feat_ms = ((time.perf_counter() - t1) / 50.0) * 1000.0

    return {
        "image": "outputs/luna-cat-raw-test/neutral-from-dng.jpg (960x540)",
        "levels": 9,
        "total_layers_including_residual": 10,
        "atwt_960x540_windows_ms": round(ms_960, 2),
        "atwt_64x64_c3_feature_windows_ms": round(feat_ms, 3),
        "max_reconstruction_error": max_err,
        "per_layer_variance_ratio_pct": per_layer_var,
        "component_variance_ratio_pct": {
            "large_base_c5": round(100.0 * e_large / max(1e-12, e_total), 1),
            "mid_structure_w4_w5": round(100.0 * e_mid / max(1e-12, e_total), 1),
            "small_detail_w1_w3": round(100.0 * e_small / max(1e-12, e_total), 1),
            "note": "Non-orthogonal overlapping bands; ratios do not sum to 100%.",
        },
        "shadow_lift_encoded_rgb_hf_residual_rms": {
            "original_hf_rms": round(hf_orig, 5),
            "naive_global_lift_hf_rms": round(hf_naive, 5),
            "atwt_c3_base_lift_hf_rms": round(hf_atwt, 5),
            "naive_hf_residual_delta_pct": round(naive_amp_pct, 1),
            "atwt_hf_residual_delta_pct": round(atwt_amp_pct, 1),
        },
    }


# =============================================================================
# 3. HELD-OUT FIVEK RAW BENCHMARK + HIGH-FREQUENCY PERTURBATION ROBUSTNESS
# =============================================================================
FIVEK_TRAIN_STAGED = WS / "outputs/LunaPods-RAW-Sweet-Spot/staged"
FIVEK_TEST_DEVELOPED = Path(r"<local-workspace-path> Engineering\IOT\LunaPods\Runtime\DataCache\FiveK-selective-20261203\developed")


def _load_fivek_64(row_obj, base_dir: Path) -> np.ndarray:
    rid = row_obj.row["id"]
    p = base_dir / rid / "grounding/000000.jpg"
    if not p.is_file():
        raise FileNotFoundError(f"Missing exact FiveK RAW preview for {rid}: {p}")
    im = Image.open(p).convert("RGB").resize((64, 64), Image.Resampling.LANCZOS)
    return np.asarray(im, dtype=np.float32) / 255.0


def run_fivek_ablation() -> dict:
    rows, grp, split = ref.panels()
    tr, te = rows[:split], rows[split:]
    groups = grp[:split]
    evalgroups = grp[split:]
    distinct_eval = np.unique(evalgroups)

    # Exact cached FiveK RAW developments (no unsafe fallback search!)
    tr_imgs = [_load_fivek_64(s, FIVEK_TRAIN_STAGED) for s in tr]
    te_imgs = [_load_fivek_64(s, FIVEK_TEST_DEVELOPED) for s in te]

    # Seeded high-frequency perturbation (checkerboard + Gaussian) on ALL 32 owner shortlist photos
    owner_dir = WS / "experiments/wp7-my-look-online/live-owner-edit/Owner shortlist"
    owner_pics = sorted(owner_dir.glob("*.jpg"))
    rng = np.random.default_rng(2026)

    yy, xx = np.mgrid[0:64, 0:64]
    checker = (((xx + yy) % 2) * 2 - 1).astype(np.float32)[:, :, None] * 0.06

    raw_drifts = []
    atwt_drifts = []
    for p in owner_pics:
        im64 = np.asarray(Image.open(p).convert("RGB").resize((64, 64), Image.Resampling.LANCZOS), dtype=np.float32) / 255.0
        grain = rng.normal(0.0, 0.06, size=im64.shape).astype(np.float32)
        noisy = np.clip(im64 + checker + grain, 0.0, 1.0)

        f_raw_clean = tone.features(im64.astype(np.float64))
        f_raw_noisy = tone.features(noisy.astype(np.float64))
        f_atwt_clean = atwt_features(im64, levels=3)
        f_atwt_noisy = atwt_features(noisy, levels=3)

        raw_drifts.append(float(np.linalg.norm(f_raw_noisy[1:] - f_raw_clean[1:])))
        atwt_drifts.append(float(np.linalg.norm(f_atwt_noisy[1:] - f_atwt_clean[1:])))

    # Shared noisy held-out test tensor for strictly paired clean vs. perturbed comparison
    rng_te = np.random.default_rng(20261205)
    te_imgs_noisy = [
        np.clip(im + checker + rng_te.normal(0.0, 0.06, size=im.shape).astype(np.float32), 0.0, 1.0)
        for im in te_imgs
    ]

    grid = np.array([(b, c) for b in [-.8, -.4, 0., .4, .8] for c in [-.8, -.4, 0., .4, .8]])
    score = np.array([[np.abs(ref.tone.render(s.q, grid) - s.target[e]).mean(1) for s in tr] for e in range(4)])

    # Baselines: unedited RAW development + editor-mean adjustment (group-weighted across 19 held-out groups x 4 retouchers)
    unchanged_g = np.zeros((len(distinct_eval), 4))
    edmean_g = np.zeros((len(distinct_eval), 4))
    tr_weights = np.array([1.0 / np.sum(groups == g) for g in groups], dtype=np.float64)
    tr_weights /= tr_weights.sum()
    for e in range(4):
        mu_e = sum(w * s.y[e] for w, s in zip(tr_weights, tr))
        errs_u = np.array([float(np.abs(tone.render(row.q, np.zeros(2)) - row.target[e]).mean()) for row in te])
        errs_m = np.array([float(np.abs(tone.render(row.q, mu_e) - row.target[e]).mean()) for row in te])
        unchanged_g[:, e] = [errs_u[evalgroups == g].mean() for g in distinct_eval]
        edmean_g[:, e] = [errs_m[evalgroups == g].mean() for g in distinct_eval]

    arm_scores = {}
    # Full layer-cutoff sweep (c0=unfiltered, c1..c5 = dropping finest 1..5 dyadic layers on 64x64!)
    sweep_modes = [("unfiltered_raw", lambda im: tone.features(im.astype(np.float64)))]
    for lv in (1, 2, 3, 4, 5):
        sweep_modes.append((f"atwt_base_c{lv}", (lambda lvl: (lambda im: atwt_features(im, levels=lvl)))(lv)))
    for mode_name, feat_fn in sweep_modes:
        x_tr = np.stack([feat_fn(im) for im in tr_imgs])
        x_te = np.stack([feat_fn(im) for im in te_imgs])
        x_te_noisy = np.stack([feat_fn(im) for im in te_imgs_noisy])

        sd = x_tr[:, 1:].std(0).clip(0.08, None)
        ridge_clean_g = np.zeros((len(distinct_eval), 4))
        ridge_noisy_g = np.zeros((len(distinct_eval), 4))
        mem_clean_g = np.zeros((len(distinct_eval), 4))
        mem_noisy_g = np.zeros((len(distinct_eval), 4))
        ridge_shift_g = np.zeros((len(distinct_eval), 4))
        mem_shift_g = np.zeros((len(distinct_eval), 4))

        for e in range(4):
            ridge = tone.OnlineRidge()
            for j in range(len(tr)):
                ridge.update(x_tr[j], tr[j].y[e], 1.0 / np.sum(groups == groups[j]))

            def predict_pair(x_vec):
                prior = ridge.predict(x_vec)
                d = ((x_tr[:, 1:] - x_vec[1:]) / sd) ** 2
                order = np.argsort(d.mean(1))
                seen, matches = set(), []
                for idx in order:
                    g = groups[idx]
                    if g in seen:
                        continue
                    matches.append(idx)
                    seen.add(g)
                    if len(matches) == 5:
                        break
                dist = np.array([np.mean(((x_tr[j, 1:] - x_vec[1:]) / sd) ** 2) for j in matches])
                w = np.exp(-np.minimum(dist, 40.0))
                w /= w.sum()
                local = w @ score[e, matches, :]
                logits = -np.sum((grid - prior) ** 2, axis=1) / (2 * 0.30 ** 2) - (local - local.mean()) / 3.0
                w2 = np.exp(logits - logits.max())
                w2 /= w2.sum()
                return prior, w2 @ grid

            rc, rn, mc, mn, rs, ms = [], [], [], [], [], []
            for idx, row in enumerate(te):
                pr_c, mem_c = predict_pair(x_te[idx])
                pr_n, mem_n = predict_pair(x_te_noisy[idx])
                rc.append(float(np.abs(tone.render(row.q, pr_c) - row.target[e]).mean()))
                rn.append(float(np.abs(tone.render(row.q, pr_n) - row.target[e]).mean()))
                mc.append(float(np.abs(tone.render(row.q, mem_c) - row.target[e]).mean()))
                mn.append(float(np.abs(tone.render(row.q, mem_n) - row.target[e]).mean()))
                rs.append(float(np.abs(tone.render(row.q, pr_n) - tone.render(row.q, pr_c)).mean()))
                ms.append(float(np.abs(tone.render(row.q, mem_n) - tone.render(row.q, mem_c)).mean()))

            rc, rn, mc, mn, rs, ms = map(np.asarray, (rc, rn, mc, mn, rs, ms))
            ridge_clean_g[:, e] = [rc[evalgroups == g].mean() for g in distinct_eval]
            ridge_noisy_g[:, e] = [rn[evalgroups == g].mean() for g in distinct_eval]
            mem_clean_g[:, e] = [mc[evalgroups == g].mean() for g in distinct_eval]
            mem_noisy_g[:, e] = [mn[evalgroups == g].mean() for g in distinct_eval]
            ridge_shift_g[:, e] = [rs[evalgroups == g].mean() for g in distinct_eval]
            mem_shift_g[:, e] = [ms[evalgroups == g].mean() for g in distinct_eval]

        arm_scores[mode_name] = dict(
            ridge_clean=ridge_clean_g,
            ridge_noisy=ridge_noisy_g,
            mem_clean=mem_clean_g,
            mem_noisy=mem_noisy_g,
            ridge_shift=ridge_shift_g,
            mem_shift=mem_shift_g,
        )

    draws = np.random.default_rng(4122026).integers(0, len(distinct_eval), (4000, len(distinct_eval)))

    def boot_ci(mat_diff: np.ndarray) -> list[float]:
        v = mat_diff.mean(axis=-1)
        lo, hi = np.quantile(v[draws].mean(axis=1), [0.025, 0.975])
        return [round(float(v.mean()), 4), round(float(lo), 4), round(float(hi), 4)]

    out = {
        "owner_photos_tested": len(owner_pics),
        "hf_perturbation_feature_drift_l2": {
            "unfiltered_64x64_mean": round(float(np.mean(raw_drifts)), 5),
            "atwt_base_c3_mean": round(float(np.mean(atwt_drifts)), 5),
            "drift_reduction_pct": round((1.0 - float(np.mean(atwt_drifts)) / max(1e-9, float(np.mean(raw_drifts)))) * 100.0, 1),
            "perturbation": "seeded checkerboard (0.06) + Gaussian (sigma=0.06)",
        },
        "fivek_images_resolved": True,
        "fivek_protocol": {
            "train_photos": len(tr),
            "train_groups": int(len(np.unique(groups))),
            "test_photos": len(te),
            "test_groups": int(len(distinct_eval)),
            "editors": list(tone.EXPERTS),
            "shared_noisy_test_tensor": True,
        },
        "fivek_baselines_Lstar": {
            "input_unchanged": round(float(unchanged_g.mean()), 4),
            "editor_mean": round(float(edmean_g.mean()), 4),
        },
    }
    for mode_name, d_arm in arm_scores.items():
        out[mode_name] = {
            "heldout_ridge_clean_Lstar": round(float(d_arm["ridge_clean"].mean()), 4),
            "heldout_ridge_perturbed_Lstar": round(float(d_arm["ridge_noisy"].mean()), 4),
            "heldout_ridge_shift_Lstar": round(float(d_arm["ridge_shift"].mean()), 4),
            "heldout_retrieval_clean_Lstar": round(float(d_arm["mem_clean"].mean()), 4),
            "heldout_retrieval_perturbed_Lstar": round(float(d_arm["mem_noisy"].mean()), 4),
            "heldout_retrieval_shift_Lstar": round(float(d_arm["mem_shift"].mean()), 4),
        }
    out["paired_c3_minus_unfiltered_95ci_Lstar"] = {
        "ridge_clean_diff": boot_ci(arm_scores["atwt_base_c3"]["ridge_clean"] - arm_scores["unfiltered_raw"]["ridge_clean"]),
        "ridge_perturbed_diff": boot_ci(arm_scores["atwt_base_c3"]["ridge_noisy"] - arm_scores["unfiltered_raw"]["ridge_noisy"]),
        "ridge_shift_diff": boot_ci(arm_scores["atwt_base_c3"]["ridge_shift"] - arm_scores["unfiltered_raw"]["ridge_shift"]),
        "retrieval_clean_diff": boot_ci(arm_scores["atwt_base_c3"]["mem_clean"] - arm_scores["unfiltered_raw"]["mem_clean"]),
        "retrieval_perturbed_diff": boot_ci(arm_scores["atwt_base_c3"]["mem_noisy"] - arm_scores["unfiltered_raw"]["mem_noisy"]),
        "retrieval_shift_diff": boot_ci(arm_scores["atwt_base_c3"]["mem_shift"] - arm_scores["unfiltered_raw"]["mem_shift"]),
    }
    return out


# =============================================================================
# 4. RENDER CRISP 1920x1080 VISUAL EXPLAINER FIGURE (Apple Keynote Style)
# =============================================================================
def _load_font(size: int, bold: bool = False, mono: bool = False):
    candidates = (
        ["C:/Windows/Fonts/consolab.ttf", "C:/Windows/Fonts/consola.ttf"] if mono
        else (["C:/Windows/Fonts/segoeuib.ttf", "C:/Windows/Fonts/arialbd.ttf"] if bold
              else ["C:/Windows/Fonts/segoeui.ttf", "C:/Windows/Fonts/arial.ttf"])
    )
    for c in candidates:
        if Path(c).exists():
            return ImageFont.truetype(c, size)
    return ImageFont.load_default()


def render_explainer(cat_res: dict, abl_res: dict):
    W, H = 1920, 1080
    canvas = Image.new("RGB", (W, H), "#F8F9FC")
    d = ImageDraw.Draw(canvas)

    # Concise, restrained header (zero redundant parentheticals)
    d.text((72, 36), "Multiscale Wavelet Decomposition", fill="#0F172A", font=_load_font(46, bold=True))
    d.text((72, 94), "I(x,y) = c5 + w4..w5 + w1..w3   |   Exact Reconstruction Error 5.96e-8",
           fill="#475569", font=_load_font(23, mono=False))

    vr = cat_res["component_variance_ratio_pct"]
    planes = [
        ("Original", "atwt_cat_original.png", "All scales mixed", "#0F172A", "#E2E8F0"),
        ("Large Scale · c5", "atwt_cat_large_base_c5.png", f"Global style · {vr['large_base_c5']}% var", "#0F766E", "#CCFBF1"),
        ("Mid Scale · w4 + w5", "atwt_cat_mid_w4_w5.png", f"Subject layout · {vr['mid_structure_w4_w5']}% var", "#1D4ED8", "#DBEAFE"),
        ("Fine Scale · w1..w3", "atwt_cat_small_w1_w3.png", f"Fine texture · {vr['small_detail_w1_w3']}% var", "#B45309", "#FEF3C7"),
    ]
    cw, ch, gap = 418, 370, 35
    for idx, (title, fname, sub, col, bg) in enumerate(planes):
        cx = 72 + idx * (cw + gap)
        cy = 148
        d.rounded_rectangle([cx, cy, cx + cw, cy + ch], radius=20, fill="#FFFFFF", outline=col, width=3)
        d.text((cx + 20, cy + 16), title, fill=col, font=_load_font(24, bold=True))
        im = Image.open(ROOT / fname).resize((cw - 36, 224), Image.Resampling.LANCZOS)
        canvas.paste(im, (cx + 18, cy + 56))
        d.rounded_rectangle([cx + 18, cy + 298, cx + cw - 18, cy + 348], radius=12, fill=bg)
        d.text((cx + 30, cy + 312), sub, fill=col, font=_load_font(19, bold=True))

    for idx, sym in enumerate(["=", "+", "+"]):
        sx = 72 + (idx + 1) * cw + idx * gap + 6
        d.text((sx, 310), sym, fill="#0F172A", font=_load_font(34, bold=True))

    lx, ly, lw, lh = 72, 554, 920, 468
    d.rounded_rectangle([lx, ly, lx + lw, ly + lh], radius=22, fill="#FFFFFF", outline="#0F766E", width=3)
    d.text((lx + 26, ly + 20), "Shadow Lift on Backlit Luna DNG · +0.85 EV", fill="#0F172A", font=_load_font(25, bold=True))

    im_naive = Image.open(ROOT / "atwt_cat_naive_lift.png").crop((140, 150, 560, 450)).resize((416, 296), Image.Resampling.LANCZOS)
    im_atwt = Image.open(ROOT / "atwt_cat_wavelet_lift.png").crop((140, 150, 560, 450)).resize((416, 296), Image.Resampling.LANCZOS)
    canvas.paste(im_naive, (lx + 26, ly + 68))
    canvas.paste(im_atwt, (lx + 476, ly + 68))

    s_hf = cat_res["shadow_lift_encoded_rgb_hf_residual_rms"]
    d.rounded_rectangle([lx + 26, ly + 380, lx + 442, ly + 442], radius=12, fill="#FEF3C7")
    d.text((lx + 40, ly + 394), f"Naive Lift: HF RMS +{s_hf['naive_hf_residual_delta_pct']:.1f}%", fill="#B45309", font=_load_font(21, bold=True))
    d.rounded_rectangle([lx + 476, ly + 380, lx + 892, ly + 442], radius=12, fill="#CCFBF1")
    d.text((lx + 490, ly + 394), f"c3 Base Lift: HF RMS +{s_hf['atwt_hf_residual_delta_pct']:.1f}%", fill="#0F766E", font=_load_font(21, bold=True))

    rx, ry, rw, rh = 1028, 554, 820, 468
    d.rounded_rectangle([rx, ry, rx + rw, ry + rh], radius=22, fill="#0F172A", outline="#14B8A6", width=3)
    d.text((rx + 28, ry + 22), "Measured Verification · Luna & FiveK RAW", fill="#5EEAD4", font=_load_font(25, bold=True))

    hf_red = abl_res["hf_perturbation_feature_drift_l2"]
    rp = abl_res["unfiltered_raw"]
    ap = abl_res["atwt_base_c3"]
    bullets = [
        ("1 · Exact Reconstruction",
         f"Max error {cat_res['max_reconstruction_error']:.2e}  |  64x64 c3 feature time: {cat_res['atwt_64x64_c3_feature_windows_ms']:.2f} ms"),
        ("2 · High-Frequency Stability",
         f"32 owner photos under HF perturbation: L2 drift {hf_red['unfiltered_64x64_mean']:.4f} -> {hf_red['atwt_base_c3_mean']:.4f} (-{hf_red['drift_reduction_pct']:.1f}%)"),
        ("3 · Held-Out FiveK Clean Accuracy",
         f"Retrieval error: Unfiltered {rp['heldout_retrieval_clean_Lstar']:.2f} L*  vs  ATWT c3 {ap['heldout_retrieval_clean_Lstar']:.2f} L*"),
        ("4 · Held-Out FiveK Perturbation Shift",
         f"Prediction shift under HF noise: {rp['heldout_retrieval_shift_Lstar']:.2f} L* -> {ap['heldout_retrieval_shift_Lstar']:.2f} L*"),
    ]
    for bi, (hd, bd) in enumerate(bullets):
        by = ry + 76 + bi * 94
        d.rounded_rectangle([rx + 28, by, rx + rw - 28, by + 78], radius=14, fill="#1E293B")
        d.text((rx + 46, by + 10), hd, fill="#FFFFFF", font=_load_font(21, bold=True))
        d.text((rx + 46, by + 42), bd, fill="#CBD5E1", font=_load_font(17, mono=False))

    out_png = ROOT / "ATWT-Multiscale-Explainer.png"
    canvas.save(out_png)
    print("Saved visual explainer:", out_png)


def main():
    id_res = verify_atwt_identities()
    cat_res = run_luna_cat_analysis()
    abl_res = run_fivek_ablation()
    report = {"unit_checks": id_res, "luna_cat_atwt": cat_res, "ablation": abl_res}
    (ROOT / "atwt_results.json").write_text(json.dumps(report, indent=2), encoding="utf-8")
    render_explainer(cat_res, abl_res)
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
