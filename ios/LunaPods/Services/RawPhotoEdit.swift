import CoreImage
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

enum RawPhotoIssue: LocalizedError {
    case unmatched, unreadable

    var errorDescription: String? {
        switch self {
        case .unmatched:
            LP.text("无法确认这次拍摄的 DNG。原片仍在 Luna SD 卡上。",
                    "Could not identify the DNG for this shot. Check the originals on the Luna SD card.")
        case .unreadable:
            LP.text("无法处理这张 DNG。原片仍在 Luna SD 卡上。",
                    "Could not develop this DNG. The original remains on the Luna SD card.")
        }
    }
}

/// Owns the private, read-only working copy while any render of this photo is in flight.
final class RawPhotoEdit {
    let file: URL
    let image: CIImage
    let scope: LookScope
    let originalPreview: CGImage
    let classification: LookContext?
    private let ownsFile: Bool

    private init(file: URL, image: CIImage, scope: LookScope, originalPreview: CGImage,
                 classification: LookContext?, ownsFile: Bool) {
        self.file = file
        self.image = image
        self.scope = scope
        self.originalPreview = originalPreview
        self.classification = classification
        self.ownsFile = ownsFile
    }

    deinit { if ownsFile { try? FileManager.default.removeItem(at: file) } }

    static func open(file: URL, companion: URL, preview: Data?, subject: CGRect?, scope: LookScope,
                     ownsFile: Bool = true, savedContext: LookContext? = nil, prepareMask: Bool = true)
        throws -> (photo: RawPhotoEdit, mask: CIImage?) {
        guard let dng = CGImageSourceCreateWithURL(file as CFURL, nil),
              let jpg = CGImageSourceCreateWithURL(companion as CFURL, nil),
              let type = CGImageSourceGetType(dng), type as String == "com.adobe.raw-image",
              sameExposure(dng, jpg),
              let filter = CIRAWFilter(imageURL: file),
              let developed = filter.outputImage,
              !developed.extent.isEmpty, !developed.extent.isInfinite else {
            throw RawPhotoIssue.unmatched
        }
        let image = developed.transformed(by: CGAffineTransform(translationX: -developed.extent.minX,
                                                                y: -developed.extent.minY))
        let renderer = MyLookRenderer()
        let source = try renderer.render(image, scope: scope, values: .baseline(scope), maxEdge: 1400,
                                         detectScope: savedContext == nil)
        let classification = savedContext ?? source.detected.flatMap { detected in
            renderer.sceneLight(CIImage(cgImage: source.image)).map { light in
                classifyContext(original: source.image, scope: detected, light: light)
            }
        }
        let photo = RawPhotoEdit(file: file, image: image, scope: classification?.scope ?? scope,
                                 originalPreview: source.image, classification: classification, ownsFile: ownsFile)

        // A locked live target is only transferred when its preview coordinates can be registered.
        let selection = subject.flatMap { box -> CGRect? in
            guard !box.isNull, let preview, let frame = CIImage(data: preview),
                  let crop = RawPhotoRegistration.crop(of: frame, in: image, using: renderer.context) else { return nil }
            return CGRect(x: crop.minX + box.minX * crop.width, y: crop.minY + box.minY * crop.height,
                          width: box.width * crop.width, height: box.height * crop.height)
        }
        let mask = prepareMask && (subject == nil || selection != nil) ? photo.subjectMask(box: selection) : nil
        return (photo, mask)
    }

    private static func classifyContext(original: CGImage, scope: LookScope, light: LookLight) -> LookContext {
        guard scope.scene == .landscape else { return LookContext(scope: scope, light: light) }
        let handler = VNImageRequestHandler(cgImage: original, options: [:])
        let request = VNClassifyImageRequest()
        guard (try? handler.perform([request])) != nil else {
            return LookContext(scope: scope, light: light, family: .other)
        }
        let patterns: [(LookSubjectFamily, [String])] = [
            (.animal, ["cat", "dog", "bird", "animal", "pet", "fish", "insect"]),
            (.food, ["food", "dish", "meal", "dessert", "fruit", "vegetable"]),
            (.interior, ["interior", "room", "kitchen", "office", "indoors"]),
            (.architecture, ["building", "architecture", "bridge", "tower", "monument"]),
            (.nature, ["landscape", "mountain", "beach", "forest", "waterfall", "ocean", "nature", "sky"]),
            (.object, ["object", "still_life", "device", "bottle", "tool", "toy", "vehicle", "instrument", "furniture"])
        ]
        let family = (request.results ?? []).prefix(8).filter { $0.confidence >= 0.12 }.lazy
            .compactMap { observation in
                let label = observation.identifier.lowercased()
                return patterns.first { $0.1.contains(where: label.contains) }?.0
            }.first ?? .other
        var framing = scope
        if [.animal, .object, .food].contains(family) {
            let saliency = VNGenerateAttentionBasedSaliencyImageRequest()
            if (try? handler.perform([saliency])) != nil,
               let box = saliency.results?.first?.salientObjects?.first?.boundingBox {
                let area = box.width * box.height
                framing.scale = area > 0.35 ? .close : area > 0.12 ? .medium : .wide
            }
        }
        return LookContext(scope: framing, light: light, family: family)
    }

    private static func sameExposure(_ dng: CGImageSource, _ jpg: CGImageSource) -> Bool {
        struct Identity {
            let time: String
            let subsecond: String?
            let model: String
            let iso: Int?
            let shutter: Double?
        }
        func identity(_ file: CGImageSource) -> Identity? {
            guard let properties = CGImageSourceCopyPropertiesAtIndex(file, 0, nil) as? [String: Any],
                  let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any],
                  let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any],
                  let time = exif[kCGImagePropertyExifDateTimeOriginal as String] as? String, !time.isEmpty,
                  let model = tiff[kCGImagePropertyTIFFModel as String] as? String, !model.isEmpty else { return nil }
            return Identity(time: time, subsecond: exif[kCGImagePropertyExifSubsecTimeOriginal as String] as? String,
                            model: model,
                            iso: (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first?.intValue,
                            shutter: (exif[kCGImagePropertyExifExposureTime as String] as? NSNumber)?.doubleValue)
        }
        guard let first = identity(dng), let second = identity(jpg),
              first.time == second.time, first.model == second.model else { return false }
        if let a = first.subsecond, let b = second.subsecond, a != b { return false }
        if let a = first.iso, let b = second.iso, a != b { return false }
        if let a = first.shutter, let b = second.shutter, abs(a - b) > 0.0001 { return false }
        return true
    }

    func subjectMask(box: CGRect? = nil, point: CGPoint? = nil) -> CIImage? {
        guard #available(iOS 17.0, *) else { return nil }
        let detection = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: originalPreview, options: [:])
        guard (try? handler.perform([detection])) != nil, let result = detection.results?.first else { return nil }
        let instance: Int?
        if let point {
            instance = Self.instance(in: result.instanceMask, near: point)
        } else if let box {
            instance = Self.instance(in: result.instanceMask, inside: box)
        } else {
            instance = result.allInstances.count == 1 ? result.allInstances.first : nil
        }
        guard let instance, result.allInstances.contains(instance),
              let pixels = try? result.generateScaledMaskForImage(forInstances: IndexSet(integer: instance), from: handler) else {
            return nil
        }
        let mask = CIImage(cvPixelBuffer: pixels, options: [.colorSpace: NSNull()])
        let area = mask.extent
        return mask.transformed(by: CGAffineTransform(translationX: -area.minX, y: -area.minY))
            .transformed(by: CGAffineTransform(scaleX: 1 / area.width, y: 1 / area.height))
    }

    @available(iOS 17.0, *)
    private static func instance(in mask: CVPixelBuffer, near point: CGPoint? = nil, inside rect: CGRect? = nil) -> Int? {
        guard CVPixelBufferGetPixelFormatType(mask) == kCVPixelFormatType_OneComponent8,
              CVPixelBufferLockBaseAddress(mask, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
        guard let data = CVPixelBufferGetBaseAddress(mask)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let width = CVPixelBufferGetWidth(mask), height = CVPixelBufferGetHeight(mask)
        let row = CVPixelBufferGetBytesPerRow(mask)
        func label(_ x: Int, _ y: Int) -> Int { Int(data[y * row + x]) }
        if let point {
            let x = min(width - 1, max(0, Int(point.x * CGFloat(width))))
            let y = min(height - 1, max(0, Int((1 - point.y) * CGFloat(height))))
            let index = label(x, y)
            return index == 0 ? nil : index
        }
        guard let rect else { return nil }
        var inside = [Int: Int](), total = [Int: Int]()
        for y in 0..<height {
            for x in 0..<width {
                let index = label(x, y)
                guard index != 0 else { continue }
                total[index, default: 0] += 1
                let coordinate = CGPoint(x: (CGFloat(x) + 0.5) / CGFloat(width),
                                         y: 1 - (CGFloat(y) + 0.5) / CGFloat(height))
                if rect.contains(coordinate) { inside[index, default: 0] += 1 }
            }
        }
        let boxArea = Double(rect.width * rect.height) * Double(width * height)
        let ranked = inside.map { id, count in
            (id, Double(count) / max(1, boxArea + Double(total[id, default: 0] - count)))
        }.sorted { $0.1 > $1.1 }
        guard let best = ranked.first, best.1 >= 0.23,
              best.1 - (ranked.dropFirst().first?.1 ?? 0) >= 0.10 else { return nil }
        return best.0
    }

    func render(_ values: MyLookValues, mask: CIImage?, fullResolution: Bool = false) throws -> CGImage {
        try MyLookRenderer().render(image, scope: scope, values: values,
                                    maxEdge: fullResolution ? max(image.extent.width, image.extent.height) : 1400,
                                    subject: .null, preparedMask: mask).image
    }

    func export(_ values: MyLookValues, mask: CIImage?) throws -> Data {
        let image = try render(values, mask: mask, fullResolution: true)
        let bytes = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw RawPhotoIssue.unreadable
        }
        CGImageDestinationAddImage(output, image, [kCGImageDestinationLossyCompressionQuality: 0.96] as CFDictionary)
        guard CGImageDestinationFinalize(output) else { throw RawPhotoIssue.unreadable }
        return bytes as Data
    }

    func reusableGrade(_ values: MyLookValues) -> MyLookValues? {
        var grade = MyLookValues(warmth: values.warmth, colour: values.colour,
                                 muteBackground: 0, strength: values.strength)
        grade.brightness = values.brightness
        grade.contrast = values.contrast
        grade.fade = values.fade
        let preview = try? MyLookRenderer().render(image, scope: scope, values: grade, maxEdge: 720,
                                                   verifyAgainst: .baseline(scope))
        return (preview?.meanRGBChange ?? 0) >= 1.5 ? grade : nil
    }
}

/// Relative photo edits stay in the same recipe and are independent of camera transport.
enum RawPhotoDirection {
    static func change(_ text: String, values: MyLookValues) -> (MyLookValues, Bool, String, String)? {
        let words = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let englishMute = words.contains("background") &&
            ["less saturated", "less colourful", "less colorful", "tone down", "softer colours", "muted", "mute", "softer"].contains(where: words.contains)
        let chineseMute = words.contains("背景") && ["淡", "降饱和", "退一点颜色"].contains(where: words.contains)
        if chineseMute || englishMute {
            var next = started(values)
            next.muteBackground = min(1, next.muteBackground + 0.15)
            return (next, true, "背景色彩淡了一点。", "Reduced the background colour a little.")
        }
        if let edits = LiveLookAdjustment.interpret(text) {
            let next = LiveLookAdjustment.applying(edits, to: started(values))
            let summaries: [(String, String)] = edits.map {
                switch $0 {
                case .brighterSubject: return ("提亮主体", "brightened the subject")
                case .darkerSubject: return ("压暗主体", "darkened the subject")
                case .moreContrast: return ("提高反差", "increased contrast")
                case .lessContrast: return ("降低反差", "reduced contrast")
                case .deeperFocus: return ("减弱背景虚化", "reduced background blur")
                case .shallowerFocus: return ("加深背景虚化", "increased background blur")
                case .darkerBackground: return ("压暗背景", "darkened the background")
                case .lighterBackground: return ("提亮背景", "brightened the background")
                }
            }
            let english = summaries.map { $0.1 }.joined(separator: ", ")
            return (next, edits.contains(where: \.needsSubject),
                    summaries.map { $0.0 }.joined(separator: "，") + "。",
                    english.prefix(1).uppercased() + String(english.dropFirst()) + ".")
        }
        let global = !words.contains("background") && !words.contains("subject") &&
            !words.contains("背景") && !words.contains("主体") && !words.contains("人物")
        if global {
            if words.contains("brighten") || words.contains("brighter") || words.contains("调亮") || words.contains("提亮") {
                return brightness(0.25, values: values)
            }
            if words.contains("darken") || words.contains("darker") || words.contains("调暗") || words.contains("压暗") {
                return brightness(-0.25, values: values)
            }
        }
        return nil
    }

    static func brightness(_ delta: Double, values: MyLookValues, absolute: Bool = false)
        -> (MyLookValues, Bool, String, String) {
        var next = started(values)
        let before = next.brightness
        next.brightness = min(1, max(-1, (absolute ? 0 : before) + delta))
        let adjustment = String(format: "%+.2f EV", next.brightness - before)
        return (next, false, "整张照片亮度 \(adjustment)。", "Photo brightness \(adjustment).")
    }

    private static func started(_ values: MyLookValues) -> MyLookValues {
        guard values.strength == 0 else { return values }
        return MyLookValues(warmth: 0, colour: 0, muteBackground: 0, strength: 1)
    }
}
