# LunaPods Studio

![Architecture](https://img.shields.io/badge/Architecture-Edge--First%20IoT-1F4E79?style=flat-square)
![iOS](https://img.shields.io/badge/iOS-17.4%2B%20%7C%20Swift-2A7B76?style=flat-square)
![Workstation](https://img.shields.io/badge/Bridge-Node.js%20%E2%89%A5%2020-475569?style=flat-square)
![Tests](https://img.shields.io/badge/Bridge%20Tests-73%2F73%20Passing-2A7B76?style=flat-square)

An edge-first iOS + Node.js camera control system that connects **AirPods Pro** (50 Hz head-orientation IMU + mic), an **iPhone** (real-time controller, Core ML grounding, RAW pipeline), a **Luna Ultra** 2-axis gimbal camera (UCD2/TCP + 30 fps HEVC), and an **optional local workstation** (pinned-TLS HTTPS VLM gateway).

<p align="center">
  <img src="docs/system-architecture.png" alt="LunaPods Studio System Architecture" width="100%" />
</p>

> **Core design:** The edge loop (`AirPods Pro → iPhone → Luna Ultra`) runs 100% offline with the iPhone as sole actuator authority. The optional workstation only proposes schema-validated JSON plans over pinned TLS; the iPhone verifies ownership, frame freshness, and mechanical limits before executing any action.
>
> **Deep dive:** See [docs/ARCHITECTURE_AND_API.md](docs/ARCHITECTURE_AND_API.md) for the full Mermaid dataflow graph, every TCP/HTTP/HTTPS port, the complete `/v1/*` API specification, and end-to-end Swift/Node.js function call chains.

---

## Codebase Map (What Each Module Does)

### iOS App (`ios/LunaPods/`)

| Directory / File | Responsibility |
| :--- | :--- |
| **`App/ViewfinderView.swift`** | Main camera UI, live HEVC viewfinder, tap/drag framing gestures, voice command routing, and foreground safety gates. |
| **`App/TrackingViewModel.swift`** | Coordinates AirPods IMU ingestion, head-follow state, gimbal command dispatch, and connection lifecycle. |
| **`App/TravelStudio.swift`** | Voice session state, bilingual UI switching (English/Mandarin), local vs. workstation command routing, and spoken feedback. |
| **`App/LunaSubjectFollower.swift`** | Bridges on-device target grounding boxes into Luna Ultra's native Deep Track and monitors tracking state / occlusion recovery. |
| **`App/LookEditor.swift` & `MyLookControls.swift`** | Non-destructive RAW / preview tone adjustment UI and `My Look` preference management. |
| **`Core/OneEuroFilter.swift` & `HeadPoseProcessor.swift`** | Dynamic low-pass filtering of 50 Hz AirPods yaw/pitch IMU samples with recenter offset and drift handling. |
| **`Core/GimbalMotionController.swift`** | Bounded 2-axis pan/tilt velocity controller (`25 Hz` command cap, `50 Hz` safety tick, mechanical limit suppression, stale-pose auto-stop). |
| **`Core/GimbalGainEstimator.swift`** | Passive optical-flow (Lucas–Kanade + RANSAC) + bounded recursive least squares (RLS) pan-gain estimator (prototype; validated via offline optical-flow & simulated plant). |
| **`Core/AdaptiveThirds.swift`** | 12-patch `96×54` background luma motion estimator that shifts Rule-of-Thirds framing for lead room while holding steady at rest. |
| **`Core/OnlineLookLearner.swift` & `MyLookRenderer.swift`** | Separable $B_3$-spline à trous wavelet ($c_3$) feature extraction and per-topic $8{\times}6$ ridge regression for `My Look`. |
| **`Services/LunaDirectService.swift` & `LunaUcd2Protocol.swift`** | Direct TCP (`192.168.42.1:6666`) UCD2 protobuf framing, command ACK/timeout tracking, and stream control. |
| **`Services/LunaPreviewRenderer.swift`** | Asynchronous 30 fps HEVC `AVSampleBufferDisplayLayer` decoder decoupled from the control clock. |
| **`Services/NativeSubjectLocator.swift` & `SpokenSubjectSegmenter.swift`** | On-device Core ML grounding (`CLIP + YOLO-World → MobileSAM` + 18-class spoken-subject segmenter with known-class seed fallback). |
| **`Services/RawPhotoEdit.swift` & `RawPhotoRegistration.swift`** | Pairs Luna DNG + JPEG in Core Image and exports full-resolution edited derivatives without modifying source DNGs. |
| **`Services/PublicVisionTransport.swift` & `WorkstationPairingCode.swift`** | TLS 1.2+ SHA-256 certificate pinning and one-time pairing code auth for the optional workstation gateway. |

### Workstation Bridge & Local VLM Gateway (`bridge/`)

| File | Responsibility |
| :--- | :--- |
| **`bridge/src/ucd2.mjs` & `luna-adapter.mjs`** | UCD2 protocol encoder/decoder and read-only handshake / gimbal command adapter. |
| **`bridge/src/relay.mjs`, `controller.mjs`, `filters.mjs`** | Localhost pose relay, One Euro filter, OpenTrack UDP input (`opentrack-input.mjs`), and browser telemetry UI (`dashboard.html`). |
| **`bridge/local-vision.mjs` & `camera-planner.mjs`** | Loopback Ollama VLM planner (`:43155`) with strict JSON schema & numeric bounds validation and advice-only safety enforcement. |
| **`bridge/public-vision.mjs`** | Certificate-pinned HTTPS gateway (`:8443`) with one-time pairing code generation and `X-Luna-Code` token enforcement (`HTTP 401` if unpaired). |
| **`bridge/capture-archive.mjs` & `validation-traces.mjs`** | Chunked take upload, manifest verification, and bounded timing-trace ingestion. |
| **`bridge/test/`** | 73 zero-dependency Node.js unit & integration tests (`npm test`). |

### Build, Verification & Open-Source Benchmarks (`ios/`, `testing/`, `benchmarks/`, `docs/`)

- `ios/project.yml` & `ios/build-unsigned-ipa.sh` — XcodeGen specification and unsigned `.ipa` build script.
- `codemagic.yaml` & `.github/workflows/build-ios-unsigned.yml` — Automated unsigned iOS IPA build pipelines.
- `testing/0.8.18/` — Swift unit/grounding/tracking verification scripts (including `OnlineAlgorithmTests.swift` and `AdaptiveThirdsTests.swift` validated on DAVIS 2017).
- `benchmarks/` — Sanitised offline training/replay scripts, learning curves, and JSON/CSV summaries evaluated on public open-source datasets (**MIT-Adobe FiveK**, **Google FLEURS**, **DAVIS 2017**) plus dual-clock telemetry analysis. Raw third-party media and personal camera footage are intentionally excluded; see [benchmarks/README.md](benchmarks/README.md) for dataset links and reproduction steps.
- `docs/` — Protocol research, USB/UCD2 notes, and Windows sideloading walkthrough.

---

## How to Use

1. **Hands-Free Head Aiming:** Wear AirPods Pro, join Luna Ultra Wi-Fi, tap **Head track**, and steer pan/tilt with natural head turns; tap **Recenter** to re-zero.
2. **Voice Target Grounding & Tracking:** Tap the mic button (or double-tap a subject) and say e.g. *"Track the computer mouse"* or *"Follow the yellow block on my hand"* (English or Mandarin). On-device Core ML locks the subject and hands off to native Deep Track; ambiguous requests hold safely until clarified.
3. **Adaptive Framing & Drag-to-Reframe:** Toggle **Moving thirds** for automatic lead-room framing, or drag the green tracking box directly to any part of the screen.
4. **Scene-Aware Voice Editing (with Workstation):** Ask *"What do you see?"* or *"Brighten the subject and soften the background"*. Local exposure commands run on-device; scene-aware edits run through the paired local VLM.
5. **Non-Destructive RAW & `My Look`:** Originals stay untouched while full-res derivatives export separately; saved edits update your per-topic $c_3$ look prior.

---

## Installing the iOS App (IPA) on iPhone

Requires **iOS 17.4+**.

### Option A — Build Directly in Xcode (macOS)

```bash
brew install xcodegen
cd ios && xcodegen generate && open LunaPods.xcodeproj
```

Select your iPhone, assign your Apple Developer Team under **Signing & Capabilities**, and press **Run (`⌘R`)**.

### Option B — Build Unsigned `.ipa` & Sideload (macOS / CI → Windows or macOS)

```bash
bash ios/build-unsigned-ipa.sh
# Output: build/ios/LunaPods-unsigned.ipa
```

Install `LunaPods-unsigned.ipa` onto your iPhone with **Sideloadly**, **AltStore**, or **SideStore** using your own Apple ID, then trust the developer profile under **Settings → General → VPN & Device Management**. (Full Windows steps: [docs/FREE_WINDOWS_IPHONE.md](docs/FREE_WINDOWS_IPHONE.md).)

---

## Connection Modes (iPhone, Luna Ultra & PC/Workstation)

| Mode | Connection Path | Capabilities | PC Needed? |
| :--- | :--- | :--- | :--- |
| **1. Standalone Edge (Default)** | AirPods Pro (`BLE 50 Hz`) → iPhone ↔ Luna Ultra Wi-Fi AP (`192.168.42.1:6666`) | Head-follow aiming, 30 fps HEVC preview, on-device Core ML voice grounding, Deep Track, Moving Thirds, local EV, RAW & `My Look` | **No** |
| **2. Paired Local LAN** | iPhone ↔ Workstation over Pinned TLS (`https://<lan-ip>:8443`) | Adds local Ollama VLM scene QA / visual editing and take archival | Optional |
| **3. Paired Remote (Tailscale)** | iPhone ↔ Workstation over Tailscale (`https://<tailscale-ip>:8443`) | Same pinned-TLS VLM editing & archival while iPhone stays on Luna Wi-Fi / cellular | Optional |
| **4. PC Simulator / Bridge Dev** | Localhost Node.js bridge (`127.0.0.1:43153`) + OpenTrack UDP | Pose simulator, browser telemetry dashboard, UCD2 probe | Dev / Test |

### Starting the Paired Workstation Gateway (Modes 2 & 3)

Requires Node.js ≥ 20 and local [Ollama](https://ollama.com/) (`qwen3.8:27b` or compatible vision model):

```bash
ollama serve
npm run prepare:camera
node bridge/local-vision.mjs
node bridge/public-vision.mjs serve 0.0.0.0
```

In the iPhone app, open **Workstation Pairing** and enter the gateway URL, one-time pairing code, and SHA-256 certificate fingerprint printed in your terminal.

### Ports & Key APIs Summary

| Port | Protocol | Role | Key Endpoints / Commands |
| :--- | :--- | :--- | :--- |
| **`6666`** | TCP (UCD2 + HEVC) | iPhone ↔ Luna Ultra (`192.168.42.1`) | `cmd 226` gimbal velocity, Deep Track handoff, EV, 30 fps HEVC stream |
| **`80`** | HTTP | iPhone ↔ Luna Ultra (`192.168.42.1`) | SD card DNG + JPEG file listing & download |
| **`8443`** | HTTPS (Pinned TLS 1.2+) | iPhone ↔ Workstation (`public-vision.mjs`) | `GET /healthz`, `POST /v1/camera-plan`, `POST /v1/live-look`, `POST /v1/validation-trace`, `POST /v1/capture/*` (`Bearer lp-...` required) |
| **`43155`** | HTTP (Loopback only) | `public-vision.mjs` → `local-vision.mjs` | Schema-validated VLM/text planning proxy to local Ollama (`:11434`) |
| **`43153` / `4242`** | HTTP+WS / UDP | Localhost dev tools (`relay.mjs`) | Pose simulator, telemetry dashboard, optional OpenTrack UDP input |

Full API contracts, payload caps, and call chains: [docs/ARCHITECTURE_AND_API.md](docs/ARCHITECTURE_AND_API.md).

---

## Quick Verification & Dev Tools

```bash
# Run all 73 Node.js bridge, protocol, schema & gateway tests (no npm install required)
npm test

# Start local pose simulator & browser dashboard (http://127.0.0.1:43153)
npm start
npm run demo

# Read-only UCD2 handshake probe (when connected to Luna Ultra Wi-Fi 192.168.42.1)
npm run probe:ucd2

# Summarise a recorded validation timing.json trace
node bridge/tools/validation-summary.mjs <path-to-timing.json>
```

---

## Privacy & Security Notes

- Excludes signing credentials, Apple Team IDs, live pairing codes, API tokens, legacy IPAs, personal workstation addresses, and personal media (`bridge/test/fixtures/codex-studio-test-*.pem` are synthetic `CN=localhost` unit-test fixtures).
- Workstation pairing enforces TLS 1.2+ SHA-256 certificate pinning and token authentication (`HTTP 401` on unpaired requests).
