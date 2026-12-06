# Architecture, Ports, Protocols & API Reference

This document describes the runtime architecture, network ports, HTTP/TCP APIs, and core function call chains across the iOS app (`ios/LunaPods/`) and optional workstation gateway (`bridge/`).

---

## 1. System Architecture & Dataflow

```mermaid
flowchart LR
    subgraph Edge["Offline-Safe Edge Plane (No PC Required)"]
        AP["AirPods Pro<br/>50 Hz IMU + Mic (BLE)"] -->|"CMHeadphoneMotionManager"| HP["HeadPoseProcessor<br/>+ OneEuroFilter"]
        HP --> GMC["GimbalMotionController<br/>25 Hz cap · 50 Hz safety tick"]
        GMC -->|"UCD2 cmd 226 (TCP :6666)"| LUNA["Luna Ultra<br/>2-Axis Gimbal + Deep Track"]
        LUNA -->|"30 fps HEVC + Deep Track boxes"| PREV["LunaPreviewRenderer<br/>AVSampleBufferDisplayLayer"]
        PREV -->|"96x54 luma patches"| AT["AdaptiveThirds<br/>Moving Thirds Policy"]
        PREV -->|"JPEG frame"| NSL["NativeSubjectLocator<br/>Core ML: CLIP/YOLO/SAM"]
        NSL -->|"Validated box"| LSF["LunaSubjectFollower<br/>Native Deep Track Handoff"]
        LSF -->|"Composition ACK (TCP :6666)"| LUNA
        PREV -->|"64x64 c3 wavelet"| OLL["OnlineLookLearner<br/>8x6 Per-Topic Ridge"]
    end

    subgraph Workstation["Optional Local Workstation (LAN / Tailscale)"]
        PV["public-vision.mjs<br/>Pinned-TLS HTTPS :8443"] -->|"Loopback :43155"| LV["local-vision.mjs<br/>camera-planner.mjs"]
        LV -->|"HTTP :11434"| OLLAMA["Ollama Local VLM<br/>(e.g. qwen3.8:27b)"]
        PV -->|"Chunked Archive"| ARC["capture-archive.mjs<br/>validation-traces.mjs"]
    end

    TS["TravelStudio.swift<br/>Voice & Bilingual Router"] <-->|"TLS 1.2+ Pin + Bearer Token"| PV
```

### Architectural Invariants

1. **Dual-Clock Decoupling:** Gimbal control (`50 Hz` safety tick / `25 Hz` UCD2 send cap) and video rendering (`30 fps` HEVC `AVSampleBufferDisplayLayer`) never block each other. A video stall never freezes motor stop commands.
2. **Phone as Sole Actuator Authority:** The workstation can only return bounded JSON plans. `ViewfinderView.swift` re-checks live foreground state (`UIApplication.shared.applicationState == .active`), frame freshness, and mechanical limits before sending any UCD2 command.
3. **Offline First:** All head-tracking, on-device Core ML voice grounding, native Deep Track, Moving Thirds, local EV, and `My Look` learning work with zero network dependency.

---

## 2. Network Ports & Protocols

| Port | Transport | Host / Direction | Module | Purpose |
| :--- | :--- | :--- | :--- | :--- |
| **`6666`** | TCP (UCD2 binary + protobuf) | iPhone ↔ Luna Ultra (`192.168.42.1`) | `LunaDirectService.swift`, `LunaUcd2Protocol.swift`, `bridge/src/ucd2.mjs` | Gimbal velocity (`cmd 226`), composition/tracking handoff, EV settings, and 30 fps HEVC live preview stream. |
| **`80`** | HTTP | iPhone ↔ Luna Ultra (`192.168.42.1`) | `RawPhotoCardHandoff.swift`, `CameraCardBrowser.swift` | Reading SD card media manifests and downloading paired DNG + JPEG originals. |
| **`8443`** | HTTPS (TLS 1.2+, SHA-256 cert pin) | iPhone ↔ Workstation (LAN or Tailscale) | `PublicVisionTransport.swift`, `bridge/public-vision.mjs` | Authenticated VLM camera planning, optional speech relay, validation trace upload, and chunked take archival. |
| **`43155`** | HTTP (loopback `127.0.0.1` only) | `public-vision.mjs` → `local-vision.mjs` | `bridge/local-vision.mjs`, `bridge/camera-planner.mjs` | Internal schema-validated VLM/text planning service; never exposed directly to LAN. |
| **`11434`** | HTTP (loopback `127.0.0.1` only) | `local-vision.mjs` → Ollama | `bridge/local-vision.mjs` | Local Ollama model inference (`/api/chat`, `/api/generate`). |
| **`43153`** | HTTP + WebSocket (localhost) | Browser ↔ `bridge/src/relay.mjs` | `bridge/src/relay.mjs`, `dashboard.html` | Local pose simulator and real-time browser telemetry dashboard (`npm start`). |
| **`4242`** | UDP (optional) | External tracker → `bridge/src/opentrack-input.mjs` | `bridge/src/opentrack-input.mjs` | Optional OpenTrack 6-DoF double-precision UDP pose ingestion for PC testing. |

---

## 3. Workstation HTTPS Gateway API (`bridge/public-vision.mjs`, Port `8443`)

Every request MUST present `Authorization: Bearer lp-<64-hex>` matching the SHA-256 pairing grant (constant-time `timingSafeEqual`; invalid/missing token returns **`HTTP 401`**). Overlapping edit/planning requests are rejected with **`HTTP 429 model_busy`** to prevent stale frame queuing.

| Method & Path | Access Scope | Max Body | Purpose |
| :--- | :--- | :--- | :--- |
| `GET /healthz` | Paired device | — | Liveness check (`200 OK`). |
| `POST /v1/camera-plan` | Paired device | 240 KB | Scene-aware VLM planning: takes spoken transcript + fresh preview JPEG, returns schema-validated JSON (`advice`, `clarify`, or bounded `actions`). |
| `POST /v1/live-look` | Paired device | 240 KB | Visual look suggestion / preview adjustment plan from current viewfinder frame. |
| `POST /v1/reference-intent` | Paired device | 4 KB | Text-only intent classification for reference-style transfer requests. |
| `POST /v1/speech/transcribe` | Paired device | 780 KB | Optional workstation ASR endpoint. |
| `POST /v1/speech/speak` | Paired device | 2 KB | Optional workstation TTS endpoint. |
| `GET /v1/speech/status` | Paired device | — | Readiness check for optional speech worker. |
| `POST /v1/validation-trace` | Paired device | `traceBodyLimit` | Uploads bounded `timing.json` telemetry trace for archival. |
| `GET /v1/capture/status` | LAN / Tailscale only (`403` otherwise) | — | Confirms archive server is ready (`{"ready":true}`). |
| `POST /v1/capture/*` | LAN / Tailscale only (`403` otherwise) | `captureChunkLimit` | Chunked take archival (`screen.mp4`, `luna-001.mov`, `timing.json`) with manifest verification. |
| `GET /v1/workstation/model-status` | Loopback `127.0.0.1` only (`403` otherwise) | — | Reports local workstation model warm/ready state. |

---

## 4. Core Function Call Chains

### A. Real-Time Head-Follow Control Loop (50 Hz IMU → 25 Hz UCD2)
1. `HeadPoseProcessor.swift` receives `CMDeviceMotion` yaw/pitch at `50 Hz`, subtracts recenter offset, and calls `OneEuroFilter.update(_:dt:)`.
2. `TrackingViewModel.swift` feeds filtered pose + timestamp into `GimbalMotionController.swift`, which enforces deadband, rate/acceleration intent, mechanical limits (`panLimitDeg`, `tiltDownLimitDeg`, `tiltUpLimitDeg`), and `staleAfterSeconds` (`0.45 s`) auto-stop.
3. `LunaDirectService.swift` encodes the bounded `(horizontal, vertical)` command via `LunaUcd2Protocol.swift` (`cmd 226`) and transmits it over TCP `:6666`, logging ACK RTT into `ValidationTrace.swift`.

### B. On-Device Voice Target Grounding & Native Deep Track Handoff
1. `TravelStudio.swift` transcribes speech and routes `.follow(target)` to `ViewfinderView.execute(_:)`, which checks `appActive` (`UIApplication.shared.applicationState == .active`) and camera readiness.
2. `LunaSubjectFollower.swift` grabs a fresh frame from `LunaPreviewRenderer.trackingFrame(after:)` and invokes `NativeSubjectLocator.shared.locate(_:words:)`.
3. `NativeSubjectLocator.swift` runs either `SpokenSubjectSegmenter.shared.locate(...)` (18 built-in classes) or `CLIP + YOLO-World` (open-vocabulary with ambiguity gate), refines via optional `MobileSAM` (`IoU > 0.30`, with known-class seed fallback), and returns a normalized `CGRect`.
4. `LunaSubjectFollower.swift` verifies frame freshness (`< 0.65 s`) and calls `startNative(box:time:stream:target:model:)` to hand off tracking to Luna Ultra's native Deep Track firmware.

### C. Moving Thirds Adaptive Framing
1. On each confirmed Deep Track box, `AdaptiveThirds.thumbnail(_:)` downsamples the `CVPixelBuffer` to a `96×54` luma array.
2. `AdaptiveThirds.observe(box:time:image:)` runs `backgroundDisplacement(_:_:excluding:)` across 12 non-subject patches (texture `>= 95`, `2/3` consensus) to separate subject travel from camera pan.
3. When sustained velocity exceeds threshold past dwell hysteresis (`0.16–0.60 s`), `rail` flips (`.left` / `.right`) and sends a composition update over UCD2.

### D. Scale-Selective `My Look` Online Learning
1. `SceneContext(rgba:c3:true)` in `OnlineLookLearner.swift` applies a separable 5-tap $B_3$-spline à trous wavelet (`[1,4,6,4,1]/16`, `step = 1, 2, 4`) on a `64×64` preview to extract coarse lighting base $c_3$ and an 8-D scene vector.
2. `OnlineContextualLookLearner.predict(_:)` outputs a leverage-attenuated 6-D bounded edit recipe; `updateConfirmed(_:recipe:)` applies a rank-1 Sherman–Morrison RLS update when the user saves an adjustment.
3. `RawPhotoEdit.swift` applies the recipe non-destructively to the full-resolution Luna DNG in Core Image and exports a separate derivative without modifying the original file.
