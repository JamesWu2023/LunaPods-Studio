#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
src=ios/LunaPods
{
  echo 'import CoreImage'
  echo 'import Vision'
  echo 'enum FollowFailure: Error { case lost, stale }'
  echo 'enum TravelError: Error { case photo }'
  echo 'enum CameraTargetTracker {'
  echo 'static func jpeg(from frame: CGImage) -> Data? { nil }'
  sed -n '/^    final class TrackingSequence {/,/^    }$/p' "$src/Services/CameraTargetTracker.swift"
  echo '}'
  sed -n '/^actor FollowSequence {/,/^}$/p' "$src/App/LunaSubjectFollower.swift"
} > "$tmp/Pipeline.swift"
xcrun coremlcompiler compile "$src/LunaPersonIdentity.mlmodel" "$tmp"
xcrun swiftc -O -target "$(uname -m)-apple-macosx14.0" "$tmp/Pipeline.swift" "$src/App/SubjectAppearance.swift" "$src/Core/PersonIdentity.swift" "$src/Core/SubjectPatches.swift" "$src/Core/SubjectSignature.swift" "$src/Core/SubjectTracklet.swift" "$src/Core/ZoomIdentity.swift" testing/0.8.18/TrackedVideo.swift -o "$tmp/replay"
LUNA_TEST_PERSON_MODEL="$tmp/LunaPersonIdentity.mlmodelc" "$tmp/replay" build/my-look-results/tracking.json
