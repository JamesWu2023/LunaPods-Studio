#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
xcrun swiftc -target "$(uname -m)-apple-macosx14.0" ios/LunaPods/Services/{PhoneServiceKey,WorkstationPairingCode}.swift testing/0.8.18/WorkstationPairingCodeTests.swift -o "$tmp/workstation-pairing"
"$tmp/workstation-pairing"
xcrun swiftc -target "$(uname -m)-apple-macosx14.0" ios/LunaPods/Services/PublicVisionTransport.swift testing/0.8.18/PublicVisionTests.swift -o "$tmp/public-vision"
LUNA_PUBLIC_SWIFT_TEST="$tmp/public-vision" node --test bridge/test/public-vision.test.mjs
xcrun swiftc ios/LunaPods/Core/ConversationLanguage.swift ios/LunaPods/Services/QwenSpeechProtocol.swift testing/0.8.18/QwenSpeechTests.swift -o "$tmp/qwen"
"$tmp/qwen"
xcrun swiftc ios/LunaPods/Core/{ConversationLanguage,MyLook}.swift ios/LunaPods/Services/{QwenSpeechProtocol,LiveVisualProtocol}.swift testing/0.8.18/LiveVisualTests.swift -o "$tmp/live-visual"
"$tmp/live-visual"
node --test bridge/test/camera-planner.test.mjs bridge/test/camera-fast.test.mjs bridge/test/local-vision.test.mjs bridge/test/validation-traces.test.mjs
xcrun swiftc ios/LunaPods/Core/{OnlineLookLearner,GimbalGainEstimator}.swift testing/0.8.18/OnlineAlgorithmTests.swift -o "$tmp/online-algorithms"
"$tmp/online-algorithms"
xcrun swiftc ios/LunaPods/Core/{MyLook,PersonalLook}.swift testing/0.8.18/PersonalLookTests.swift -o "$tmp/personal-look"
"$tmp/personal-look"
xcrun swiftc -O -target "$(uname -m)-apple-macosx14.0" ios/LunaPods/Core/{MyLook,PersonalLook,MyLookRenderer,PortraitFrame}.swift testing/0.8.18/LiveLookTests.swift -o "$tmp/look"
"$tmp/look" build/my-look-results
bash testing/0.8.18/check-tracking.sh
(cd build && zip -q -r my-look-results.zip my-look-results)
