import Foundation
import CoreGraphics
import ImageIO
import SAMKit
import SAMKitGrounding

/// One still is grounded and segmented on the phone. The live tracking and motor
/// controller belong to the camera after the seed has been aligned to its stream.
actor NativeSubjectLocator {
    static let shared = NativeSubjectLocator()
    private var sam: SamSession?
    private var detector: TextDetector?
    private let resources: URL?

    init(resources: URL? = nil) { self.resources = resources }

    private func file(_ name: String, _ ext: String) throws -> URL {
        let url = resources?.appendingPathComponent(name + "." + ext) ?? Bundle.main.url(forResource: name, withExtension: ext)
        guard let url, FileManager.default.fileExists(atPath: url.path) else { throw SpokenSubjectQuery.Issue.model }
        return url
    }

    /// Lazy-load on-device Core ML models. For known 18-class targets, MobileSAM is best-effort
    /// so `SpokenSubjectSegmenter` can still ground targets if SAM is unavailable.
    func prepare(_ words: String) throws {
        let knownClass = SpokenSubjectQuery(words) != nil
        if sam == nil {
            do {
                let model = try SamModelRef(encoderURL: file("mobile_sam_encoder", "mlmodelc"),
                    decoderURL: file("mobile_sam_decoder", "mlmodelc"), modelType: .mobileSam,
                    promptEncoderWeightsURL: file("mobile_sam_prompt_encoder_weights", "json"))
                sam = try SamSession(model: model)
            } catch {
                if !knownClass { throw error } // Open-vocabulary targets require SAM refinement.
            }
        }
        if !knownClass, detector == nil {
            // Load open-vocabulary CLIP text encoder + YOLO-World detector only for non-18-class phrases.
            let model = try GroundingModelRef(textEncoderURL: file("clip_text_encoder", "mlmodelc"),
                detectorURL: file("yoloworld_detector", "mlmodelc"), vocabularyURL: file("clip_vocab", "json"))
            detector = try TextDetector(model: model)
        }
    }

    static func prompt(_ words: String) throws -> (String, Int) {
        var value = words.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let left = value.range(of: #"\b(?:leftmost|left)\b|最左边|左边|左侧|最左"#, options: .regularExpression)
        let right = value.range(of: #"\b(?:rightmost|right)\b|最右边|右边|右侧|最右"#, options: .regularExpression)
        if left != nil && right != nil { throw SpokenSubjectQuery.Issue.ambiguous }
        if let location = left ?? right { value.removeSubrange(location) }
        for (zh, en) in [("无线充电盒","wireless charging case"), ("耳机充电盒","earbud charging case"),
            ("充电盒","charging case"), ("耳机盒","earbud case"), ("游戏手柄","game controller"), ("手柄","controller"),
            ("白色","white"), ("黑色","black"), ("蓝色","blue"), ("红色","red"), ("绿色","green"), ("黄色","yellow"),
            ("鼠标","computer mouse"), ("小猫","cat"), ("那只",""), ("这只",""), ("那个",""), ("这个",""), ("的","")] {
            value = value.replacingOccurrences(of: zh, with: " " + en + " ")
        }
        value = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !value.isEmpty, value.count <= 100 else { throw SpokenSubjectQuery.Issue.missing }
        return (value, left != nil ? -1 : (right != nil ? 1 : 0))
    }

    func locate(_ jpeg: Data, words: String) async throws -> CGRect {
        try Task.checkCancellation()
        try prepare(words)
        guard let src = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw SpokenSubjectQuery.Issue.model }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let seed: CGRect
        let knownClass: Bool
        if let query = SpokenSubjectQuery(words) {
            let compiled = try file("LunaSpokenSubject", "mlmodelc")
            seed = try await SpokenSubjectSegmenter.shared.locate(jpeg, query: query, compiledModel: compiled)
            knownClass = true
        } else {
            let (phrase, side) = try Self.prompt(words)
            guard let detector else { throw SpokenSubjectQuery.Issue.model }
            let matches = try detector.detect(image: image, queries: [phrase],
                options: .init(confidenceThreshold: 0.12, maxDetections: 12)).map { detection -> CGRect in
                    let b = detection.box
                    return CGRect(x: CGFloat(b.x0)/w, y: 1-CGFloat(b.y1)/h,
                        width: CGFloat(b.x1-b.x0)/w, height: CGFloat(b.y1-b.y0)/h)
                }.sorted { side < 0 ? $0.midX < $1.midX : $0.midX > $1.midX }
            guard let first = matches.first else { throw SpokenSubjectQuery.Issue.missing }
            // Ambiguity safety gate: refuse to guess when >= 2 candidates exist without a clear left/right cue (> 5.5% horizontal separation).
            guard matches.count == 1 || (side != 0 && abs(first.midX-matches[1].midX) > 0.055) else {
                throw SpokenSubjectQuery.Issue.ambiguous
            }
            seed = first
            knownClass = false
        }
        try Task.checkCancellation()
        guard let sam else {
            if knownClass { return seed } // Known-class fallback: return validated segmenter box directly.
            throw SpokenSubjectQuery.Issue.model
        }
        do {
            try sam.setImage(image)
            defer { sam.clear() }
            let box = SamBox(x0: Float(seed.minX*w), y0: Float((1-seed.maxY)*h),
                             x1: Float(seed.maxX*w), y1: Float((1-seed.minY)*h))
            let result = try sam.predict(box: box, options: .init(multimaskOutput: false, maxMasks: 1))
            guard let mask = result.masks.first, mask.width > 0, mask.height > 0,
                  mask.width*mask.height == mask.alpha.count else {
                if knownClass { return seed }
                throw SpokenSubjectQuery.Issue.missing
            }
            var x0 = mask.width, x1 = -1, y0 = mask.height, y1 = -1
            mask.alpha.withUnsafeBytes { raw in
                let bytes = raw.bindMemory(to: UInt8.self)
                for y in 0..<mask.height {
                    for x in 0..<mask.width where bytes[y*mask.width+x] > 127 {
                        x0 = min(x0,x); x1 = max(x1,x); y0 = min(y0,y); y1 = max(y1,y)
                    }
                }
            }
            guard x1 > x0, y1 > y0 else {
                if knownClass { return seed }
                throw SpokenSubjectQuery.Issue.missing
            }
            let mw = CGFloat(mask.width), mh = CGFloat(mask.height)
            let bounds = CGRect(x: CGFloat(x0)/mw, y: 1-CGFloat(y1+1)/mh, width: CGFloat(x1-x0+1)/mw, height: CGFloat(y1-y0+1)/mh)
            // Verify MobileSAM mask overlaps seed box by IoU > 0.30; otherwise fall back to seed for known classes or reject.
            let overlap = bounds.intersection(seed)
            let intersection = overlap.isNull ? 0 : overlap.width*overlap.height
            guard intersection > 0.30*(bounds.width*bounds.height + seed.width*seed.height - intersection) else {
                if knownClass { return seed }
                throw SpokenSubjectQuery.Issue.missing
            }
            try Task.checkCancellation()
            return bounds
        } catch {
            if error is CancellationError { throw error }
            if knownClass { return seed }
            throw error
        }
    }
}
