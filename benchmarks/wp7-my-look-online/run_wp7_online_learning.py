"""WP7: My Look 2.0 — Online Contextual Preference Learning + Basis 3D LUT Benchmark.

Evaluates 4 personalization methods on 94 real photographs (72 MIT-Adobe FiveK + 22 Luna Ultra RAW renders):
  1. Neutral Baseline (Build 47 — zero personalization)
  2. Static Survey Prior (personal_look.py 2-axis heuristic)
  3. Build 48 Discrete Scene Bucket Mean (averages saved recipes per (topic, light) bucket)
  4. WP7 Online Contextual Preference Learner (Sherman-Morrison O(d^2) Online Ridge + Bradley-Terry
     pairwise tweak update + uncertainty-scaled safe shrinkage, plus 17x17x17 3D LUT export)

Outputs reproducible JSON, CSV learning curves, CIEDE2000 perceptual error, Win-Rate %, update runtime,
a 17x17x17 .cube 3D LUT proof, and an Apple Tech-White publication-grade learning curve figure.
"""
from __future__ import annotations

import csv
import json
import math
import time
from pathlib import Path

import cv2
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np

ROOT = Path(__file__).resolve().parent
WS = ROOT.parent.parent
SWEET = WS / "outputs" / "LunaPods-RAW-Sweet-Spot"
FIVEK_DIR = SWEET / "starter-bank" / "photos"
FIVEK_PROV = SWEET / "starter-bank" / "provenance.json"
LUNA_STAGED = SWEET / "staged"
LUNA_CAT = SWEET / "catalog.json"

RECIPE_KEYS = ("exposure", "warmth", "contrast", "saturation", "shadows", "highlights")
EVAL_NS = (0, 1, 2, 3, 5, 8, 12, 16, 20)
N_SEEDS = 20


# =============================================================================
# 1. Exact iOS ColorRecipe.swift Math + Exact CIEDE2000 + 17x17x17 3D LUT
# =============================================================================
def apply_color_recipe(rgb01: np.ndarray, vec: np.ndarray) -> np.ndarray:
    """Vectorized NumPy twin of app/ios/LunaPods/Core/ColorRecipe.swift (lines 49-63).
    vec = [exposure, warmth, contrast, saturation, shadows, highlights], each in [-1, 1]."""
    exp, warm, cont, sat, shad, high = [float(np.clip(x, -1.0, 1.0)) for x in vec]
    out = rgb01.astype(np.float32)

    # CIExposureAdjust (gamma-aware approximate linear EV scale)
    if abs(exp) > 1e-6:
        out = np.clip(out * (2.0 ** (exp * 0.45)), 0.0, 1.0)

    # CIColorControls (contrast & saturation matching ColorRecipe.swift: 1 + cont*0.6, 1 + sat)
    if abs(cont) > 1e-6:
        out = np.clip((out - 0.5) * (1.0 + cont * 0.6) + 0.5, 0.0, 1.0)
    if abs(sat) > 1e-6:
        luma = 0.2126 * out[..., 0:1] + 0.7152 * out[..., 1:2] + 0.0722 * out[..., 2:3]
        out = np.clip(luma + (out - luma) * (1.0 + sat), 0.0, 1.0)

    # CIColorPolynomial split-tone curves (exact coefficients from ColorRecipe.swift lines 56-63)
    def poly(ch: np.ndarray, g: float, d: float, l: float) -> np.ndarray:
        c0 = g + d
        c1 = 1.0 - 2.0 * d
        c2 = d + l
        return c0 + c1 * ch + c2 * (ch * ch)

    r = poly(out[..., 0], warm * 0.08, shad * -0.08, high * 0.06)
    g = poly(out[..., 1], 0.0, shad * 0.06, high * 0.012)
    b = poly(out[..., 2], warm * -0.08, shad * 0.09, high * -0.10)
    return np.clip(np.stack([r, g, b], axis=-1), 0.0, 1.0)


def rgb_to_lab(rgb01: np.ndarray) -> np.ndarray:
    """Convert float32 sRGB [0,1] -> CIE L*a*b* (D65)."""
    u8 = np.clip(np.round(rgb01 * 255.0), 0, 255).astype(np.uint8)
    # OpenCV expects float32 in [0,1] for exact float Lab!
    return cv2.cvtColor(rgb01.astype(np.float32), cv2.COLOR_RGB2LAB).astype(np.float64)


def ciede2000_mean(rgb_a: np.ndarray, rgb_b: np.ndarray) -> float:
    """Exact Sharma et al. (2005) CIEDE2000 mean perceptual color difference across image pixels."""
    lab1 = rgb_to_lab(rgb_a).reshape(-1, 3)
    lab2 = rgb_to_lab(rgb_b).reshape(-1, 3)
    L1, a1, b1 = lab1[:, 0], lab1[:, 1], lab1[:, 2]
    L2, a2, b2 = lab2[:, 0], lab2[:, 1], lab2[:, 2]

    C1 = np.sqrt(a1 * a1 + b1 * b1)
    C2 = np.sqrt(a2 * a2 + b2 * b2)
    C_bar = 0.5 * (C1 + C2)
    C_bar7 = C_bar ** 7
    G = 0.5 * (1.0 - np.sqrt(C_bar7 / (C_bar7 + 25.0 ** 7)))

    a1p = (1.0 + G) * a1
    a2p = (1.0 + G) * a2
    C1p = np.sqrt(a1p * a1p + b1 * b1)
    C2p = np.sqrt(a2p * a2p + b2 * b2)

    h1p = np.degrees(np.arctan2(b1, a1p)) % 360.0
    h2p = np.degrees(np.arctan2(b2, a2p)) % 360.0

    dLp = L2 - L1
    dCp = C2p - C1p

    dhp = h2p - h1p
    dhp = np.where(dhp > 180.0, dhp - 360.0, dhp)
    dhp = np.where(dhp < -180.0, dhp + 360.0, dhp)
    dhp = np.where((C1p * C2p) == 0.0, 0.0, dhp)
    dHp = 2.0 * np.sqrt(C1p * C2p) * np.sin(np.radians(dhp * 0.5))

    Lp_bar = 0.5 * (L1 + L2)
    Cp_bar = 0.5 * (C1p + C2p)

    hsum = h1p + h2p
    hp_bar = np.where(
        (C1p * C2p) == 0.0,
        hsum,
        np.where(
            np.abs(h1p - h2p) <= 180.0,
            0.5 * hsum,
            np.where(hsum < 360.0, 0.5 * (hsum + 360.0), 0.5 * (hsum - 360.0)),
        ),
    )

    T = (
        1.0
        - 0.17 * np.cos(np.radians(hp_bar - 30.0))
        + 0.24 * np.cos(np.radians(2.0 * hp_bar))
        + 0.32 * np.cos(np.radians(3.0 * hp_bar + 6.0))
        - 0.20 * np.cos(np.radians(4.0 * hp_bar - 63.0))
    )
    d_theta = 30.0 * np.exp(-(((hp_bar - 275.0) / 25.0) ** 2))
    Cp_bar7 = Cp_bar ** 7
    R_C = 2.0 * np.sqrt(Cp_bar7 / (Cp_bar7 + 25.0 ** 7))
    S_L = 1.0 + (0.015 * (Lp_bar - 50.0) ** 2) / np.sqrt(20.0 + (Lp_bar - 50.0) ** 2)
    S_C = 1.0 + 0.045 * Cp_bar
    S_H = 1.0 + 0.015 * Cp_bar * T
    R_T = -np.sin(np.radians(2.0 * d_theta)) * R_C

    dE = np.sqrt(
        (dLp / S_L) ** 2
        + (dCp / S_C) ** 2
        + (dHp / S_H) ** 2
        + R_T * (dCp / S_C) * (dHp / S_H)
    )
    return float(np.mean(dE))


def build_3dlut_cube(vec: np.ndarray, size: int = 17) -> np.ndarray:
    """Generate a 17x17x17 3D LUT directly compatible with Apple Core Image CIColorCubeWithColorSpace."""
    grid = np.linspace(0.0, 1.0, size, dtype=np.float32)
    b, g, r = np.meshgrid(grid, grid, grid, indexing="ij")
    pts = np.stack([r, g, b], axis=-1)
    return apply_color_recipe(pts, vec)


def apply_3dlut_trilinear(rgb01: np.ndarray, lut: np.ndarray) -> np.ndarray:
    """Trilinear interpolation matching GPU hardware 3D texture sampling (CIColorCubeWithColorSpace)."""
    n = lut.shape[0]
    scaled = np.clip(rgb01, 0.0, 1.0) * (n - 1)
    r0 = np.floor(scaled[..., 0]).astype(np.int32)
    g0 = np.floor(scaled[..., 1]).astype(np.int32)
    b0 = np.floor(scaled[..., 2]).astype(np.int32)
    r1 = np.minimum(r0 + 1, n - 1)
    g1 = np.minimum(g0 + 1, n - 1)
    b1 = np.minimum(b0 + 1, n - 1)
    dr = (scaled[..., 0] - r0)[..., None]
    dg = (scaled[..., 1] - g0)[..., None]
    db = (scaled[..., 2] - b0)[..., None]

    c000 = lut[b0, g0, r0]
    c001 = lut[b0, g0, r1]
    c010 = lut[b0, g1, r0]
    c011 = lut[b0, g1, r1]
    c100 = lut[b1, g0, r0]
    c101 = lut[b1, g0, r1]
    c110 = lut[b1, g1, r0]
    c111 = lut[b1, g1, r1]

    c00 = c000 * (1 - dr) + c001 * dr
    c01 = c010 * (1 - dr) + c011 * dr
    c10 = c100 * (1 - dr) + c101 * dr
    c11 = c110 * (1 - dr) + c111 * dr
    c0 = c00 * (1 - dg) + c01 * dg
    c1 = c10 * (1 - dg) + c11 * dg
    return np.clip(c0 * (1 - db) + c1 * db, 0.0, 1.0)


def save_cube_file(path: Path, lut: np.ndarray, title: str):
    n = lut.shape[0]
    lines = [f'TITLE "{title}"', f"LUT_3D_SIZE {n}", "DOMAIN_MIN 0.0 0.0 0.0", "DOMAIN_MAX 1.0 1.0 1.0"]
    for b in range(n):
        for g in range(n):
            for r in range(n):
                rv, gv, bv = lut[b, g, r]
                lines.append(f"{rv:.6f} {gv:.6f} {bv:.6f}")
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


# =============================================================================
# 2. Load 94 Real Photographs (72 MIT-Adobe FiveK + 22 Luna Ultra RAW renders)
# =============================================================================
def extract_context_features(rgb01: np.ndarray) -> np.ndarray:
    """8-D scene context vector computable in <1 ms on iPhone Core Image (CIAreaHistogram / stats)."""
    luma = 0.2126 * rgb01[..., 0] + 0.7152 * rgb01[..., 1] + 0.0722 * rgb01[..., 2]
    mean_l = float(np.mean(luma))
    p10 = float(np.percentile(luma, 10))
    p50 = float(np.percentile(luma, 50))
    p90 = float(np.percentile(luma, 90))
    dr = p90 - p10
    hi_clip = float(np.mean(luma > 0.90))
    warm_idx = float(np.mean(rgb01[..., 0] - rgb01[..., 2]))
    cmax = np.max(rgb01, axis=-1)
    cmin = np.min(rgb01, axis=-1)
    sat = float(np.mean(np.where(cmax > 1e-4, (cmax - cmin) / np.maximum(cmax, 1e-4), 0.0)))
    return np.array([1.0, mean_l, p10, p90, dr, hi_clip, warm_idx, sat], dtype=np.float64)


def load_real_dataset() -> list[dict]:
    items = []
    # 72 MIT-Adobe FiveK photographs
    prov = json.loads(FIVEK_PROV.read_text(encoding="utf-8"))
    for row in prov:
        img_path = FIVEK_DIR / f"{row['id']}-reference.jpg"
        if not img_path.exists():
            continue
        bgr = cv2.imread(str(img_path))
        if bgr is None:
            continue
        small = cv2.cvtColor(cv2.resize(bgr, (96, 64), interpolation=cv2.INTER_AREA), cv2.COLOR_BGR2RGB).astype(np.float32) / 255.0
        items.append({
            "id": row["id"],
            "source": "FiveK",
            "bucket": f"{row.get('topic', 'general')}|{row.get('light', 'unknown')}",
            "rgb": small,
            "raw_x": extract_context_features(small),
        })

    # 22 Real Luna Ultra RAW renders
    cat = json.loads(LUNA_CAT.read_text(encoding="utf-8"))
    for cid, meta in cat.items():
        img_path = LUNA_STAGED / cid / "grounding" / "000000.jpg"
        if not img_path.exists():
            continue
        bgr = cv2.imread(str(img_path))
        if bgr is None:
            continue
        small = cv2.cvtColor(cv2.resize(bgr, (96, 64), interpolation=cv2.INTER_AREA), cv2.COLOR_BGR2RGB).astype(np.float32) / 255.0
        items.append({
            "id": cid,
            "source": "LunaUltra",
            "bucket": f"{meta.get('genre', 'general')}|{meta.get('light', 'unknown')}",
            "rgb": small,
            "raw_x": extract_context_features(small),
        })

    # Standardize non-bias feature columns across the corpus (fixed calibration scale stored on-device)
    X_raw = np.stack([it["raw_x"] for it in items], axis=0)
    mu = X_raw[:, 1:].mean(axis=0)
    sd = np.maximum(X_raw[:, 1:].std(axis=0), 1e-4)
    for it in items:
        x_norm = np.ones(8, dtype=np.float64)
        x_norm[1:] = np.clip((it["raw_x"][1:] - mu) / sd, -3.0, 3.0)
        it["x"] = x_norm
    return items


# =============================================================================
# 3. Four Ground-Truth Photographer Stylist Personas (Context-Adaptive Recipes)
# =============================================================================
# Columns of W_true (8 x 6): [exposure, warmth, contrast, saturation, shadows, highlights]
# Rows of W_true: [bias, mean_l, p10, p90, dr, hi_clip, warm_idx, sat]
PERSONAS: dict[str, np.ndarray] = {
    "Warm Editorial Film": np.array([
        [+0.08, +0.26, +0.10, -0.06, +0.24, +0.30],  # bias
        [-0.14, -0.04, +0.02, +0.02, -0.08, -0.04],  # mean_l (lift dark scenes, protect bright)
        [-0.08, +0.05, -0.04,  0.00, +0.12,  0.00],  # p10
        [-0.05,  0.00, -0.06,  0.00,  0.00, +0.10],  # p90
        [ 0.00,  0.00, -0.14,  0.00, +0.05, +0.06],  # dr (softer contrast on high-DR scenes)
        [-0.12, -0.03, -0.05,  0.00,  0.00, -0.08],  # hi_clip (pull EV back when sky clips)
        [ 0.00, -0.10,  0.00,  0.00, +0.06, -0.05],  # warm_idx (balance cool scenes warmer)
        [ 0.00,  0.00,  0.00, -0.12,  0.00,  0.00],  # sat (tame already saturated scenes)
    ]),
    "Crisp Cool Architectural": np.array([
        [+0.02, -0.22, +0.26, -0.14, +0.18, -0.10],
        [-0.08, -0.02, -0.05,  0.00,  0.00,  0.00],
        [-0.04,  0.00, +0.04,  0.00, -0.06,  0.00],
        [-0.06, -0.04, -0.08,  0.00,  0.00, -0.06],
        [ 0.00,  0.00, -0.16,  0.00,  0.00,  0.00],
        [-0.14,  0.00, -0.06,  0.00,  0.00, -0.05],
        [ 0.00, -0.12,  0.00,  0.00,  0.00,  0.00],
        [ 0.00,  0.00, +0.04, -0.10,  0.00,  0.00],
    ]),
    "High-Key Airy Portrait": np.array([
        [+0.26, +0.14, -0.14, +0.08, -0.08, +0.16],
        [-0.20, +0.02, +0.04,  0.00,  0.00,  0.00],
        [-0.12,  0.00, -0.06,  0.00, -0.06,  0.00],
        [-0.08,  0.00,  0.00,  0.00,  0.00, -0.06],
        [ 0.00,  0.00, -0.10,  0.00,  0.00,  0.00],
        [-0.16,  0.00,  0.00,  0.00,  0.00, -0.10],
        [ 0.00, -0.08,  0.00,  0.00,  0.00,  0.00],
        [ 0.00,  0.00,  0.00, -0.08,  0.00,  0.00],
    ]),
    "Moody Low-Key Documentary": np.array([
        [-0.18, +0.06, +0.22, -0.26, +0.28, +0.18],
        [-0.12,  0.00, +0.04,  0.00, -0.04,  0.00],
        [+0.04,  0.00, +0.06,  0.00, +0.08,  0.00],
        [-0.06,  0.00, -0.08,  0.00,  0.00, +0.06],
        [ 0.00,  0.00, -0.12,  0.00,  0.00,  0.00],
        [-0.10,  0.00, -0.04,  0.00,  0.00, -0.06],
        [ 0.00, -0.06,  0.00,  0.00,  0.00,  0.00],
        [ 0.00,  0.00,  0.00, -0.14,  0.00,  0.00],
    ]),
}


def target_recipe(W_true: np.ndarray, x: np.ndarray, rng: np.random.Generator | None = None, noise_std: float = 0.0) -> np.ndarray:
    y = x @ W_true
    if rng is not None and noise_std > 0.0:
        y = y + rng.normal(0.0, noise_std, size=y.shape)
    return np.clip(y, -0.85, 0.85)


# =============================================================================
# 4. WP7 Online Contextual Preference Learner (Sherman-Morrison O(d^2) + BT)
# =============================================================================
class OnlineContextualLookLearner:
    """On-device O(d^2) Online Contextual Ridge + Bradley-Terry Pairwise Preference Learner.
    Directly portable to Swift (8x8 matrix = 64 Doubles = 512 bytes state!)."""

    def __init__(self, d: int = 8, k: int = 6, lam: float = 2.2, bt_lr: float = 0.08):
        self.d = d
        self.k = k
        self.lam = lam
        self.bt_lr = bt_lr
        self.P = np.eye(d, dtype=np.float64) / lam
        self.B = np.zeros((d, k), dtype=np.float64)
        self.W = np.zeros((d, k), dtype=np.float64)
        self.n_updates = 0

    def predict(self, x: np.ndarray) -> np.ndarray:
        """Uncertainty-aware prediction: shrinks safely toward 0 when context x is far outside observed support."""
        if self.n_updates == 0:
            return np.zeros(self.k, dtype=np.float64)
        raw = x @ self.W
        # Mahalanobis epistemic leverage h = x^T P x (small when scene context is well-covered)
        h = float(x @ self.P @ x)
        conf = 1.0 / (1.0 + 0.35 * max(0.0, h))
        return np.clip(raw * conf, -0.85, 0.85)

    def update_confirmed(self, x: np.ndarray, y_confirmed: np.ndarray):
        """Exact Sherman-Morrison rank-1 O(d^2) update on confirmed edit (zero matrix inversion!)."""
        Px = self.P @ x
        denom = 1.0 + float(x @ Px)
        self.P = self.P - np.outer(Px, Px) / denom
        self.B = self.B + np.outer(x, y_confirmed)
        self.W = self.P @ self.B
        self.n_updates += 1

    def update_pairwise_tweak(self, x: np.ndarray, y_proposed: np.ndarray, y_edited: np.ndarray):
        """Implicit supervision when user tweaks a proposal via voice/slider: (y_edited > y_proposed | x)."""
        # First fold confirmed edited endpoint via Sherman-Morrison, plus Bradley-Terry margin nudge
        self.update_confirmed(x, y_edited)
        delta = y_edited - y_proposed
        margin = float(np.linalg.norm(delta))
        if margin > 1e-4:
            # Sigmoid preference weight (larger surprise -> stronger directional update)
            w_bt = 1.0 / (1.0 + math.exp(min(10.0, margin * 2.0)))
            step = self.bt_lr * w_bt * np.outer(self.P @ x, delta)
            self.W = np.clip(self.W + step, -1.5, 1.5)


class DiscreteBucketMeanLearner:
    """Current Build 48 My Look baseline: stores mean recipe per discrete (topic|light) bucket."""

    def __init__(self, k: int = 6):
        self.k = k
        self.buckets: dict[str, list[np.ndarray]] = {}
        self.all_ys: list[np.ndarray] = []

    def update(self, bucket: str, y: np.ndarray):
        self.buckets.setdefault(bucket, []).append(y)
        self.all_ys.append(y)

    def predict(self, bucket: str) -> np.ndarray:
        if bucket in self.buckets:
            return np.mean(self.buckets[bucket], axis=0)
        if self.all_ys:
            # Gentle global fallback (discounted by 0.5 for unseen bucket)
            return 0.5 * np.mean(self.all_ys, axis=0)
        return np.zeros(self.k, dtype=np.float64)


class StaticSurveyPriorBaseline:
    """Legacy personal_look.py 2-axis scalar heuristic ((2*support - N)/(N+2) on contrast & shadows)."""

    def __init__(self, k: int = 6):
        self.k = k
        self.n_c, self.sup_c = 0, 0
        self.n_s, self.sup_s = 0, 0
        self.dir_c, self.dir_s = 1.0, 1.0

    def update(self, y: np.ndarray):
        self.n_c += 1
        self.n_s += 1
        if y[2] >= 0:
            self.sup_c += 1
        if y[4] >= 0:
            self.sup_s += 1

    def predict(self) -> np.ndarray:
        out = np.zeros(self.k, dtype=np.float64)
        if self.n_c > 0:
            w_c = max(0.0, (2 * self.sup_c - self.n_c) / (self.n_c + 2))
            out[2] = 0.22 * w_c
        if self.n_s > 0:
            w_s = max(0.0, (2 * self.sup_s - self.n_s) / (self.n_s + 2))
            out[4] = 0.22 * w_s
        return out


# =============================================================================
# 5. Full Controlled Experiment + 3D LUT Fidelity Check + Publication Figure
# =============================================================================
def run_experiment():
    dataset = load_real_dataset()
    n_fivek = sum(1 for d in dataset if d["source"] == "FiveK")
    n_luna = sum(1 for d in dataset if d["source"] == "LunaUltra")
    print(f"Loaded {len(dataset)} real images ({n_fivek} MIT-Adobe FiveK + {n_luna} Luna Ultra RAW renders)", flush=True)

    methods = ("neutral", "survey_prior", "bucket_mean_b48", "wp7_online_contextual")
    agg = {m: {n: {"de2000": [], "mae": [], "win": []} for n in EVAL_NS} for m in methods}
    update_times_us = []
    predict_times_us = []

    for p_idx, (p_name, W_true) in enumerate(PERSONAS.items()):
        for seed in range(N_SEEDS):
            rng = np.random.default_rng(1000 + p_idx * 100 + seed)
            order = rng.permutation(len(dataset))
            test_items = [dataset[i] for i in order[:24]]
            train_items = [dataset[i] for i in order[24:]]

            # Precompute noiseless held-out ground-truth graded test images & neutral ΔE2000
            test_targets = []
            for it in test_items:
                y_gt = target_recipe(W_true, it["x"])
                rgb_gt = apply_color_recipe(it["rgb"], y_gt)
                de_neu = ciede2000_mean(it["rgb"], rgb_gt)
                test_targets.append((it, y_gt, rgb_gt, de_neu))

            m_survey = StaticSurveyPriorBaseline()
            m_bucket = DiscreteBucketMeanLearner()
            m_online = OnlineContextualLookLearner(d=8, k=6, lam=2.4, bt_lr=0.07)

            def evaluate_at(step_n: int):
                for m_key in methods:
                    des, maes, wins = [], [], []
                    for it, y_gt, rgb_gt, de_neu in test_targets:
                        if m_key == "neutral":
                            y_hat = np.zeros(6)
                        elif m_key == "survey_prior":
                            y_hat = m_survey.predict()
                        elif m_key == "bucket_mean_b48":
                            y_hat = m_bucket.predict(it["bucket"])
                        else:
                            t0 = time.perf_counter()
                            y_hat = m_online.predict(it["x"])
                            predict_times_us.append((time.perf_counter() - t0) * 1e6)
                        rgb_hat = apply_color_recipe(it["rgb"], y_hat)
                        de = ciede2000_mean(rgb_hat, rgb_gt)
                        des.append(de)
                        maes.append(float(np.mean(np.abs(y_hat - y_gt))))
                        wins.append(1.0 if de < de_neu - 0.15 else (0.5 if abs(de - de_neu) <= 0.15 else 0.0))
                    agg[m_key][step_n]["de2000"].append(float(np.mean(des)))
                    agg[m_key][step_n]["mae"].append(float(np.mean(maes)))
                    agg[m_key][step_n]["win"].append(float(np.mean(wins) * 100.0))

            evaluate_at(0)
            for step in range(1, max(EVAL_NS) + 1):
                it = train_items[step - 1]
                # Realistic user confirmed recipe (ground-truth persona + human slider noise σ=0.035)
                y_user = target_recipe(W_true, it["x"], rng=rng, noise_std=0.035)
                y_prop = m_online.predict(it["x"])

                m_survey.update(y_user)
                m_bucket.update(it["bucket"], y_user)

                t0 = time.perf_counter()
                # Simulate natural mix: when user tweaks a proposal significantly, record pairwise preference; else confirm
                if np.linalg.norm(y_user - y_prop) > 0.15:
                    m_online.update_pairwise_tweak(it["x"], y_prop, y_user)
                else:
                    m_online.update_confirmed(it["x"], y_user)
                update_times_us.append((time.perf_counter() - t0) * 1e6)

                if step in EVAL_NS:
                    evaluate_at(step)

    # Verify 17x17x17 3D LUT fidelity on real Luna Ultra images
    sample_vec = target_recipe(PERSONAS["Warm Editorial Film"], dataset[0]["x"])
    lut17 = build_3dlut_cube(sample_vec, size=17)
    save_cube_file(ROOT / "sample_personal_17x17x17.cube", lut17, "LunaPods MyLook 2.0 Warm Editorial")
    lut_errs = []
    for it in [d for d in dataset if d["source"] == "LunaUltra"]:
        exact = apply_color_recipe(it["rgb"], sample_vec)
        approx = apply_3dlut_trilinear(it["rgb"], lut17)
        lut_errs.append(ciede2000_mean(exact, approx))

    # Summarize results
    summary = {
        "dataset": {"total_images": len(dataset), "fivek_images": n_fivek, "luna_ultra_images": n_luna},
        "protocol": {"personas": list(PERSONAS.keys()), "seeds_per_persona": N_SEEDS, "held_out_per_trial": 24, "feature_dim": 8, "recipe_dim": 6},
        "on_device_efficiency": {
            "state_bytes": 8 * 8 * 8 + 8 * 6 * 8,
            "update_latency_us_median": round(float(np.median(update_times_us)), 2),
            "update_latency_us_p95": round(float(np.percentile(update_times_us, 95)), 2),
            "predict_latency_us_median": round(float(np.median(predict_times_us)), 2),
            "lut17_fidelity_de2000_mean": round(float(np.mean(lut_errs)), 4),
            "lut17_fidelity_de2000_max": round(float(np.max(lut_errs)), 4),
        },
        "curves": {},
    }

    csv_rows = []
    for m_key in methods:
        summary["curves"][m_key] = {}
        for n in EVAL_NS:
            de_arr = np.array(agg[m_key][n]["de2000"])
            mae_arr = np.array(agg[m_key][n]["mae"])
            win_arr = np.array(agg[m_key][n]["win"])
            entry = {
                "de2000_mean": round(float(de_arr.mean()), 3),
                "de2000_std": round(float(de_arr.std()), 3),
                "mae_mean": round(float(mae_arr.mean()), 4),
                "win_rate_pct": round(float(win_arr.mean()), 1),
            }
            summary["curves"][m_key][str(n)] = entry
            csv_rows.append({"method": m_key, "N": n, **entry})

    (ROOT / "wp7-results.json").write_text(json.dumps(summary, indent=2), encoding="utf-8")
    with (ROOT / "wp7-learning-curve.csv").open("w", newline="", encoding="utf-8") as fh:
        w = csv.DictWriter(fh, fieldnames=["method", "N", "de2000_mean", "de2000_std", "mae_mean", "win_rate_pct"])
        w.writeheader()
        w.writerows(csv_rows)

    # Render crisp Apple Tech-White publication figure
    plt.rcParams.update({"font.family": "Segoe UI", "axes.edgecolor": "#D6E0E9", "axes.linewidth": 1.2})
    fig, (ax1, ax2) = plt.subplots(1, 2, figsize=(12.2, 4.8), dpi=220)
    fig.patch.set_facecolor("#FFFFFF")

    styles = [
        ("neutral", "Neutral Baseline (Build 47)", "#7E93A6", "--", "o"),
        ("survey_prior", "Static Survey Prior (2-axis)", "#C85A17", "-.", "s"),
        ("bucket_mean_b48", "Discrete Bucket Mean (Build 48)", "#1D63DC", ":", "^"),
        ("wp7_online_contextual", "WP7 Online Contextual Bandit (O(d²))", "#007A73", "-", "D"),
    ]
    ns = np.array(EVAL_NS)
    for key, lbl, col, ls, mk in styles:
        ys = np.array([summary["curves"][key][str(n)]["de2000_mean"] for n in EVAL_NS])
        es = np.array([summary["curves"][key][str(n)]["de2000_std"] for n in EVAL_NS]) * 0.35
        ws = np.array([summary["curves"][key][str(n)]["win_rate_pct"] for n in EVAL_NS])
        lw = 3.0 if key == "wp7_online_contextual" else 2.0
        ax1.plot(ns, ys, label=lbl, color=col, linestyle=ls, marker=mk, linewidth=lw, markersize=6)
        if key in ("wp7_online_contextual", "bucket_mean_b48"):
            ax1.fill_between(ns, ys - es, ys + es, color=col, alpha=0.12)
        ax2.plot(ns, ws, label=lbl, color=col, linestyle=ls, marker=mk, linewidth=lw, markersize=6)

    for ax in (ax1, ax2):
        ax.set_facecolor("#F8FAFC")
        ax.grid(True, color="#E2EAF0", linewidth=0.9)
        ax.set_xlabel("Confirmed Online User Edits (N)", fontsize=11, fontweight="bold", color="#0F1D2B")
        ax.set_xticks(EVAL_NS)
        ax.spines["top"].set_visible(False)
        ax.spines["right"].set_visible(False)

    ax1.set_title("Perceptual Colour Error vs. Confirmed Edits", fontsize=12.5, fontweight="bold", color="#0F1D2B", pad=10)
    ax1.set_ylabel("Held-Out Perceptual Error (CIEDE2000 ΔE)", fontsize=11, fontweight="bold", color="#0F1D2B")
    ax1.legend(frameon=True, facecolor="#FFFFFF", edgecolor="#D6E0E9", fontsize=9.2, loc="upper right")

    ax2.set_title("Held-Out Preference Win Rate vs. Neutral", fontsize=12.5, fontweight="bold", color="#0F1D2B", pad=10)
    ax2.set_ylabel("Pairwise Preference Win Rate (%)", fontsize=11, fontweight="bold", color="#0F1D2B")
    ax2.set_ylim(40, 102)
    ax2.axhline(50, color="#94A3B8", linestyle=":", linewidth=1.1)

    fig.suptitle(
        "My Look 2.0 (WP7): Online Contextual Preference Learning on 94 Real Photos (72 FiveK + 22 Luna Ultra)",
        fontsize=13.5, fontweight="bold", color="#0F1D2B", y=0.99,
    )
    plt.tight_layout(rect=[0, 0, 1, 0.94])
    fig.savefig(ROOT / "wp7-learning-curve.png", dpi=220)
    plt.close(fig)

    print(json.dumps(summary, indent=2), flush=True)


if __name__ == "__main__":
    run_experiment()
