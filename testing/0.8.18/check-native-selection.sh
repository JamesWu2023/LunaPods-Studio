#!/usr/bin/env bash
set -euo pipefail
root="$(pwd)"
src="$root/ios/LunaPods"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
swiftc -O "$src/Core/AdaptiveThirds.swift" testing/0.8.18/AdaptiveThirdsTests.swift -o "$tmp/motion"
"$tmp/motion"
mkdir -p "$tmp/Sources/Probe" "$tmp/models"
for name in LunaSpokenSubject mobile_sam_encoder mobile_sam_decoder clip_text_encoder yoloworld_detector; do
    xcrun coremlcompiler compile "$src/$name.mlpackage" "$tmp/models" >/dev/null
done
cp "$src/clip_vocab.json" "$src/mobile_sam_prompt_encoder_weights.json" "$tmp/models/"
cp "$src/Core/SpokenSubjectQuery.swift" "$src/Services/SpokenSubjectSegmenter.swift" "$src/Services/NativeSubjectLocator.swift" "$tmp/Sources/Probe/"
cat > "$tmp/Package.swift" <<'SWIFT'
// swift-tools-version: 5.9
import PackageDescription
let package = Package(name:"Probe", platforms:[.macOS(.v14)],
    dependencies:[.package(url:"https://github.com/john-rocky/SamKit.git", revision:"a4f7866c0b009628ece6c0c3e72a86ece0405463")],
    targets:[.executableTarget(name:"Probe", dependencies:[.product(name:"SAMKit",package:"SamKit"),.product(name:"SAMKitGrounding",package:"SamKit")])])
SWIFT
cat > "$tmp/Sources/Probe/Photo.swift" <<'SWIFT'
import Foundation
@main struct Photo {
    static func main() async throws {
        let locator = NativeSubjectLocator(resources: URL(fileURLWithPath:CommandLine.arguments[1]))
        let jpeg = try Data(contentsOf: URL(fileURLWithPath:CommandLine.arguments[2]))
        let bus = try await locator.locate(jpeg, words: "公交车")
        precondition(bus.width > 0.58 && bus.midY > 0.46)
        let open = try await locator.locate(jpeg, words: "passenger bus")
        precondition(open.width > 0.55 && open.intersects(bus))
        do { _ = try await locator.locate(jpeg, words: "person"); fatalError("Ambiguous person accepted") }
        catch SpokenSubjectQuery.Issue.ambiguous {}
        print("Real bus photo: MobileSAM known and open-vocabulary bounds", bus, open)
    }
}
SWIFT
swift run -c release --package-path "$tmp" Probe "$tmp/models" "$root/testing/0.8.18/segmentation-bus.jpg"

