#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
src=ios/LunaPods
xcrun coremlcompiler compile "$src/LunaSpokenSubject.mlpackage" "$tmp"
xcrun swiftc -O -target "$(uname -m)-apple-macosx14.0" "$src/Core/SpokenSubjectQuery.swift" \
  "$src/Services/SpokenSubjectSegmenter.swift" testing/0.8.18/SegmentedSubjectTests.swift -o "$tmp/segmentation"
"$tmp/segmentation" "$tmp/LunaSpokenSubject.mlmodelc" testing/0.8.18/segmentation-bus.jpg
