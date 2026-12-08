# LunaPods Studio — Open-Source Benchmarks, Training & Evaluation Results

This directory archives the offline evaluation scripts, replay pipelines, learning curves, and sanitised JSON/CSV result summaries supporting the **LunaPods Studio** technical report (Imperial College London, DESE71003 – Sensing and Internet of Things).

> **Dataset & Privacy Policy**
> - **Public open-source datasets** (**MIT-Adobe FiveK**, **DAVIS 2017**, and **Google FLEURS**) are **not mirrored** as raw media files here due to size and third-party licensing. Instead, this folder provides the exact evaluation scripts, split logic, and reproducible numerical results; download links for each upstream dataset are listed below.
> - **Private camera footage, personal RAW photographs, voice recordings, live pairing tokens, and signed IPA builds** are strictly excluded from this public repository.

---

## Open-Source Datasets Used

| Dataset | Benchmark Suite | Role in Evaluation | Official Source |
| :--- | :--- | :--- | :--- |
| **MIT-Adobe FiveK** | `wp7-my-look-online/` | Held-out tone & colour generalisation of on-device `My Look` ($B_3$-spline $c_3$ wavelet metering + $8{\times}6$ online ridge regression): main FiveK split (`n = 80` held-out pairs across 19 unseen shoot groups $\times$ 4 retouchers) and zero-overlap external split (`n = 172` unseen evaluations across 41 groups $\times$ 4 retouchers). | [MIT CSAIL Project Page](https://people.csail.mit.edu/vladb/photoadjust/) |
| **Google FLEURS** | `speech-endpoint-replay/` | Two-stage causal speech endpointing evaluation on 24 bilingual recordings (reducing mid-pause premature cutoffs from `72` to `2`, `-97%`). | [Hugging Face / Paper (`arXiv:2205.12446`)](https://arxiv.org/abs/2205.12446) |
| **DAVIS 2017** | `testing/0.8.18/AdaptiveThirdsTests.swift` | 66 video sequences validating 12-patch `96×54` Moving Thirds background motion consensus (`2/3` agreement, dwell hysteresis). | [DAVIS Challenge (`arXiv:1704.00675`)](https://arxiv.org/abs/1704.00675) |

---

## Directory Guide & Key Verified Results

### 1. `wp7-my-look-online/` — `My Look` Online Learning & Wavelet Metering
- **Primary FiveK held-out scripts & summaries (`atwt-multiscale/`)**:
  - `atwt_multiscale.py` — 5-tap separable $B_3$-spline à trous wavelet decomposition (`w1–w3` omitted, coarse lighting base `c3`).
  - `run_fivek_unified.py` & `fivek-unified-summary.json` / `fivek-unified-losses.csv` — Main FiveK session-grouped cutoff sweep (`c3` cuts HF perturbation shift by **74.5%**, `0.588 → 0.150 L*`, lowest clean error **8.23 L***) and online ridge replay (`n = 80`: **12.29 → 9.30 L*** after 6 shoots, **8.67 L*** after 41).
  - `paired_style_statistics.py` & `paired-style-statistics.json` — 10,000-draw paired group bootstrap 95% CIs across the 3-arm ablation (`c0 neutral`, `c3 neutral`, `c3 colour`).
- **External FiveK transfer & topic isolation**:
  - `evaluate_fivek_external.py` & `fivek-external-summary.json` — Zero-overlap external FiveK evaluation (`n = 172`: `7.39 → 6.87 L*`, 95% CI `[0.19, 0.83]`).
  - `live-owner-edit/topic-interference.json` — Counterfactual 4-topic isolation stress test (`4.61 → 0.00 L*` cross-topic leakage).
- **Simulated preference pilot**:
  - `run_wp7_online_learning.py`, `wp7-learning-curve.csv`, `wp7-results.json`, `wp7-learning-curve.png` — Early contextual ridge pilot comparing neutral baseline, static survey prior, discrete bucket mean, and online $O(d^2)$ ridge updates.

### 2. `wp8-voice-toolcalling/` — Bilingual Voice Planning & Preloading
- `real-planner-replay.mjs`, `real-planner-advice-ab.mjs`, `run_wp8_pareto.py` — 24-prompt English/Mandarin routing & schema-validation benchmark (**24/24** format checks, **23/24** task accuracy, hybrid median **394 ms**; live preloaded gateway **14/14** in **835 ms** median, cutting cold-start wait **6.72 → 1.24 s**, `-82%`).
- Summaries & plot: `wp8-pareto-results.json`, `real-planner-results.json`, `real-planner-startup-results.json`, `real-planner-advice-results.json`, `wp8-pareto-frontier.png`.

### 3. `speech-endpoint-replay/` — Two-Stage Causal Endpointing (FLEURS)
- `evaluate.py`, `stream_endpoint.py`, `test_endpoint.py`, `endpoint-summary.json` — Evaluates causal confirmation-window endpointing on 24 Google FLEURS recordings (**72 → 2** mid-pause cutoffs, `-97%`).

### 4. `wp9-optical-flow-calibration/` — Passive Optical-Flow RLS Gain Calibration
- `run_wp9_rls_calibration.py`, `wp9-rls-results.json`, `wp9-rls-convergence.png` — Lucas–Kanade + RANSAC camera motion compensation with bounded RLS gain identification (`λ = 0.985`).

### 5. `sensing-evidence/` — Dual-Clock Telemetry & Sync Verification
- `analyze.py`, `verify_sync.py`, `results.json` — Dual-clock control vs. video frame pacing analysis (`7.0 ms` median / `15.3 ms` P95 UCD2 ACK RTT, `30.0 fps` HEVC with `0` drops, `34 ms` P95 camera pacing vs. `52–61 ms` host jitter).

---

## Reproducing Core Unit & Protocol Checks

No raw external media is required to run the full zero-dependency Node.js verification suite from the repository root:

```bash
npm test
```

To re-run offline Python benchmarks against your own local copies of MIT-Adobe FiveK or Google FLEURS, download the datasets from the official links above and pass the local dataset directory to the corresponding script in `benchmarks/`.
