# My Look live preview · 0.8.18

## Build 37 · Spoken exposure and combined edits

[Standard iPhone IPA for local signing](LunaPods-0.8.18-build37-unsigned.ipa?raw=true) · [Codemagic build and test logs](<redacted-ci-url>)

Both voice entry points send clear exposure commands to the camera. “Raise EV” raises exposure compensation by 0.3 EV. “Set EV to -0.7” sets the requested value. “Brighten the whole frame” uses the existing +0.7 EV step. The app reports the EV read back from the camera. For a supported combined command such as “raise EV by 0.3 and darken the background and add contrast,” the exposure write is confirmed before local preview edits are applied together.

On a paired workstation, open-ended live look requests from the main microphone use local Qwen. The user sees a distinct status when the phone sends the frame and when the request times out or the view becomes unavailable. After updating the Windows inference prompt, both an English and a Mandarin request to darken the background and increase contrast returned both edits with one real-photo inference request. The Windows measurements were 4.48 s cold and 0.50 s warm. These timings exclude iPhone speech recognition, cellular transport and preview rendering.

## Build 36 · Save the workstation pairing

[Standard iPhone IPA for local signing](LunaPods-0.8.18-build36-unsigned.ipa?raw=true) · [Codemagic build and test logs](<redacted-ci-url>)

This build fixes a local validation error after the workstation had already authenticated successfully. The Keychain storage gate now accepts a validated LP1 pairing code for the Local Qwen workstation. Existing codes continue to work. On a physical iPhone, pair, quit and reopen LunaPods, then select **Test connection** to verify persistence. The regression test verifies that structurally valid workstation codes reach the Keychain storage path and that malformed codes are rejected.

## Build 35 · Public Internet pairing for local Qwen

[Standard iPhone IPA for local signing](LunaPods-0.8.18-build35-unsigned.ipa?raw=true) · [Codemagic build and test logs](<redacted-ci-url>)

On Windows, keep Ollama and the loopback vision bridge running. Run `bridge/setup-public-vision.ps1 -PublicIPv4 <router-WAN-IPv4> -LocalIPv4 <reserved-Windows-IPv4>` to provision the TLS identity and an active phone pairing. Start the Windows gateway with `node bridge/public-vision.mjs serve <reserved-Windows-IPv4>`. After testing authentication, allow inbound TCP 8443 for this gateway on the workstation and forward the router's external TCP 443 to it.

On the phone, open **Camera controls → Photo options → Travel assistant → Local Qwen workstation → Public Internet**, paste the pairing code from `%LOCALAPPDATA%\LunaPods\public-vision\pairing-code.txt`, then tap **Pair workstation**. The code is a credential. Transfer it privately to the phone. The app verifies the workstation certificate before sending credentials and stores the pairing in the iPhone Keychain. Provisioning a replacement invalidates the previous code. Run `node bridge/public-vision.mjs revoke` on Windows to revoke the active pairing.

This route sends the on-device transcript and one JPEG per turn over TLS. The gateway only forwards authenticated health and live-look requests to the loopback bridge. A change to the public IP requires a new certificate and pairing, so check the current WAN address if the phone stops connecting.

Before opening port forwarding, the Windows gateway returned 401 for missing and wrong credentials, rejected an unknown TLS certificate and rejected the raw model API route. The paired Windows test returned two edits from a real portrait in 4.47 seconds, including model warm-up. The Mac build exercised the Apple TLS transport against the HTTPS service with valid and wrong pins and credentials. Cellular reachability and iPhone display latency still need a physical device test.

## Build 34 · Local Qwen on Windows

[Standard iPhone IPA for local signing](LunaPods-0.8.18-build34-unsigned.ipa?raw=true) · [Codemagic build and test logs](<redacted-ci-url>)

Run Ollama with `qwen3.8:27b` and start the bridge with `node bridge/local-vision.mjs` on Windows. The bridge listens on `127.0.0.1:43155`. After Windows and the iPhone join the same Tailscale network, check for an existing Serve mapping with `tailscale serve status`. If port 443 is free, use `tailscale serve --bg --https=443 http://127.0.0.1:43155` to obtain the private HTTPS address. Keep the workstation awake while using it remotely.

In **Camera controls → Photo options → Travel assistant → Local Qwen workstation**, enter that HTTPS address and the key from `%LOCALAPPDATA%\LunaPods\local-vision-token.txt`, then tap **Pair workstation**. Once the connection passes, open live view and tap **Live AI**. Each turn uses on-device Apple speech recognition and sends the words and one preview JPEG to Windows. Qwen proposes bounded My Look edits, which the iPhone validates and applies to the preview. Spoken replies use the iPhone voice. The paired workflow makes no paid Qwen API requests.

With Qwen loaded on the RTX 5090, the bridge answered three local requests in 461–792 ms. It chose to lift the subject and darken the background for both test images and returned composition advice for a question. This measures the Windows request only. Mobile data, AirPods, display and total turn latency require an iPhone test.

## Build 33 · Live AI preview

[Standard iPhone IPA](LunaPods-0.8.18-build33-unsigned.ipa?raw=true) · [Codemagic build and test logs](<redacted-ci-url>)

Set the Alibaba Cloud region, workspace and API key under **Camera controls → Photo options → Travel assistant → Assistant voice**. The key needs model access for Qwen3.8-Omni-Flash-Realtime. Connect Luna to live view, tap **Live AI**, say “Make this person stand out a little,” and tap **Done speaking**. Double-tap to lock the intended subject when several people share the frame.

The phone connects directly to Model Studio over WebSocket. A user-started turn sends the microphone audio and roughly one JPEG per second. The app checks the model's proposal and applies validated subject brightness, background brightness, contrast or blur adjustments to the live My Look preview. The edits also appear in the edited copy saved from My Look. Closing the turn stops capture.

The iPhone build and protocol tests passed. Replaying a validated subject-lift and darker-background plan on two real portraits increased measured face luma from 0.692 to 0.800 and from 0.544 to 0.626, while the respective backgrounds darkened from 0.536 to 0.479 and from 0.363 to 0.324. This verifies the tool-to-pixel path. Cloud action selection, AirPods routing and end-to-end latency still require an enabled Omni workspace and a physical device.

## Build 32 · Qwen assistant voice

[Standard iPhone IPA](LunaPods-0.8.18-build32-unsigned.ipa?raw=true) · [Codemagic build and test logs](<redacted-ci-url>)

Open **Camera controls → Photo options → Travel assistant → Assistant voice**. Select the Alibaba Cloud Model Studio region, enter its workspace ID and API key, then use **Preview English voice** or **Preview Mandarin voice**. The key stays in the phone's Keychain. Cloud synthesis sends the reply text. The app uses Qwen-Audio 3.1 TTS Flash with the Luna English voice and the Long An Huan Mandarin voice. It falls back to the iPhone voice when a cloud reply cannot start in time. [Voice list](https://help.aliyun.com/zh/model-studio/qwen-audio-tts-voice-list)

Ordinary confirmations can play while the AirPods microphone is listening. The recording cue still receives priority. The finished iPhone build passed the language presets, service address validation, PCM and task-event tests. A live Alibaba Cloud workspace and physical AirPods are still needed to assess audio quality and playback latency.

## Build 31 · head direction and spoken preview edits

[Download the standard iPhone IPA for local signing](LunaPods-0.8.18-build31-unsigned.ipa?raw=true) · [Codemagic build and test logs](<redacted-ci-url>)

Camera controls shows **0.8.18 (31)**. AirPods head turns now use the camera's pan coordinates for angle, angular velocity and acceleration together. Camera packet tests cover turns to both sides before flipping, after one confirmed flip and after a second flip, including a simultaneous upward tilt. The horizontal override in Tracking feel still works. Physical travel and Bluetooth behaviour need a device check.

In live view, say **“brighter subject”**, **“more contrast”**, or **“brighter subject and more contrast”**. **“Less depth of field”** adds software background blur. **“More depth of field”** reduces it down to the lens's native image. At that limit the assistant explains the constraint. The three named commands run locally. Other phrasing can use the configured assistant's validated live-look tool.

On two real portraits, mean face luma (0–1) rose from 0.692 to 0.800 and from 0.544 to 0.626 with “brighter subject”. Absolute changes in mean background luma were below 0.001. Both portraits also passed the contrast and shallow-to-deep background texture checks. All 40 prerecorded video frames rendered. The sampled decoded-text-to-render step took 37 ms on a Mac mini M2. Microphone, network and display latency on the iPhone require a device measurement.

To match a reference, open **Camera controls → Photo options → Open a photo** and choose a photo to edit. Under **Look → Custom look**, use **Reference from iPhone Photos** or **Reference from Luna SD card**. The iPhone analyses the reference locally. Adjust **Strength**, compare with the original and use **Save this look** to keep the recipe.

## Build 30 · subject tracking fix

[Standard iPhone IPA for local signing](LunaPods-0.8.18-build30-unsigned.ipa?raw=true) · [Test images, video and tracking results](my-look-results-build30.zip?raw=true)

The device binary was built from `f7f0fe1`. Camera controls shows **LunaPods version 0.8.18 (30)**. For a fresh configuration, double-tap uses the camera's own Deep Track in centred framing. An explicitly saved choice of tracking engine still applies. Free framing uses the iPhone tracker.

The old appearance check classified the same visible walker as different in seven of ten samples and as partially visible in two. In build 30, the iPhone tracking code kept the box on the walker across all 40 frames of the same four-second clip. None of the ten identity checks reported a different or partially visible subject. Nine re-entry probes using another person, a vehicle and grass produced zero false matches. These measurements cover a prerecorded clip on an M2 Mac. Testing sustained tracking on a moving physical gimbal requires an iPhone and Luna Ultra.

My Look keeps the original appearance for an untrained scene and framing. With no requested adjustment, all three test photographs matched the original pixels. On the M2, the median video render took 74 ms and the 95th percentile took 174 ms. A slider change took 94 ms to render. A parsed voice adjustment took 62 ms. The wireless connection, speech recognition and display add time on the phone.

## Earlier build 28

[Build 28 IPA](LunaPods-0.8.18-unsigned.ipa?raw=true) · [Build 28 measurements](my-look-results.zip?raw=true)

Device build 28 was compiled from `4445d35`. The Mac mini M2 run rendered all 40 frames of a 768 × 576 clip. Person protection was available on 40/40 frames, and all six automatic classification samples returned People & Place / Wide. The first video frame took 220 ms. Median render time was 73 ms and the 95th percentile was 194 ms. The slider step took 57 ms. A parsed voice command took 107 ms from text to the rendered frame. These timings exclude speech recognition, the wireless hop and phone display. Both portrait backgrounds lost 77–79% of their measured RGB channel spread while face luma moved less than 0.003 on a 0–1 scale. Original frames appear on the left of all comparisons.

The landscape fixture is the [SpaceX DSCOVR launch photograph](https://www.flickr.com/photos/spacexphotos/16511594820/), distributed with scikit-image as `data.rocket`. The output ZIP contains side-by-side JPEGs, a synchronized original/edited video and timing measurements.

The benchmark uses the app's Core Image and Vision renderer on real frames. Run `bash testing/0.8.18/check.sh` on Apple Silicon with Xcode and macOS 14 or later. Result metrics describe the host, not iPhone display or microphone latency. The in-app readout measures the latest slider event or estimated ASR end of speech through submission of the updated preview layer.

Portrait fixtures are the two public photographs credited in [the 0.8.17 tests](../0.8.17/README.md). The short H.264 clip is a four-second extract from the [OpenCV 4.10.0 pedestrian video](https://github.com/opencv/opencv/blob/4.10.0/samples/data/vtest.avi), starting at 5 seconds. The clip contains real pedestrian motion at the original 10 fps.

Open My Look in live view. Scene and framing can be selected independently or estimated from face or person size. With neither detected the automatic suggestion is a wide landscape. Pick a different scale for a landscape detail. The default portrait and People & Place mask protects detected people as a group. Landscape uses visible saliency to protect a foreground. Remember Look persists the current scene and scale. Local changes do not modify an existing saved profile until remembered. The capture-frame action saves the original preview frame and an edited copy together to Photos. SD stills and in-camera video retain the camera's own look.
