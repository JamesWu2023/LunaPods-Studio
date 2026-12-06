#!/bin/bash
# Build a device IPA suitable for local signing, using the same target as the iOS app.
set -euo pipefail
cd "$(dirname "$0")"
output_dir="${1:-$PWD/build}"
mkdir -p "$output_dir"
output_dir="$(cd "$output_dir" && pwd)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

xcodegen generate
xcodebuild -project LunaPods.xcodeproj -scheme LunaPods -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath "$scratch/Derived" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO DEVELOPMENT_TEAM='' build
app="$scratch/Derived/Build/Products/Release-iphoneos/LunaPods.app"
test -x "$app/LunaPods"
test -s "$app/StationWeb/index.html"
test -d "$app/LunaSpokenSubject.mlmodelc"
test -f "$app/LunaSpokenSubject-LICENSE.txt"
test ! -e "$app/LunaPersonIdentity.mlmodelc"
for name in mobile_sam_encoder mobile_sam_decoder clip_text_encoder yoloworld_detector; do
    test -d "$app/$name.mlmodelc"
done
test -s "$app/mobile_sam_prompt_encoder_weights.json"
test -s "$app/clip_vocab.json"
test -s "$app/PhotoGradeContract.json"
test -s "$app/CameraAssistantContract.json"
test -s "$app/CompositionContract.json"
test -s "$app/CameraMoveContract.json"
test -s "$app/AssistantReceipt.wav"
test ! -e "$app/LunaPersonalDefaults.plist"
test "$(plutil -extract LunaPersonalDefaultsVersion raw "$app/Info.plist")" = 1
version="$(plutil -extract CFBundleShortVersionString raw "$app/Info.plist")"
mkdir "$scratch/Payload"
ditto "$app" "$scratch/Payload/LunaPods.app"
(cd "$scratch" && /usr/bin/zip -qry unsigned.ipa Payload)
/usr/bin/unzip -tq "$scratch/unsigned.ipa"
mv "$scratch/unsigned.ipa" "$output_dir/LunaPods-$version-unsigned.ipa"
echo "Created $output_dir/LunaPods-$version-unsigned.ipa"
