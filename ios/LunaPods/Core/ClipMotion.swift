import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import Vision

struct ClipKeyframe: Codable, Equatable, Sendable {
    let time: Double
    let yaw: Double
    let pitch: Double
    var zoom: Double? = nil
    /// On the first keyframe, eases the full zoom ramp until its end value is first reached.
    /// On any other keyframe, it eases the segment ending at that keyframe.
    var zoomEasing: ZoomEasing? = nil

    init(time: Double, yaw: Double, pitch: Double, zoom: Double? = nil, zoomEasing: ZoomEasing? = nil) {
        self.time = time; self.yaw = yaw; self.pitch = pitch
        self.zoom = zoom; self.zoomEasing = zoomEasing
    }
}

enum ZoomEasing: String, Codable, CaseIterable, Identifiable, Sendable {
    case linear, easeIn, easeOut, easeInOut
    var id: String { rawValue }
    var label: String {
        switch self {
        case .linear: LP.text("线性", "Linear")
        case .easeIn: LP.text("先慢后快", "Ease in")
        case .easeOut: LP.text("先快后慢", "Ease out")
        case .easeInOut: LP.text("慢起慢停", "Ease in/out")
        }
    }

    func value(at t: Double) -> Double {
        let x = min(1, max(0, t))
        switch self {
        case .linear: return x
        case .easeIn: return x * x
        case .easeOut: return 1 - (1 - x) * (1 - x)
        case .easeInOut: return x * x * (3 - 2 * x)
        }
    }
}

struct ClipMotionResult: Codable, Equatable, Sendable {
    let keyframes: [ClipKeyframe]
    /// Confidence in coherent background motion, not calibrated gimbal accuracy.
    let confidence: Double
    let limitations: [ClipMotionLimitation]
    let sampleCount: Int
}

struct ClipMotionObservation: Equatable, Sendable {
    let keyframe: ClipKeyframe
    let backgroundSupport: Double
    let spread: Double
    let foregroundDiffers: Bool
}

enum ClipMotionLimitation: String, Codable, Equatable, Sendable {
    case approximateAngles, noDepth, foregroundExcluded, parallax, imageZoom

    var text: String {
        switch self {
        case .approximateAngles: LP.text("角度按画面位移估算，未经过相机标定。", "Angles are estimated from image motion and are not camera-calibrated.")
        case .noDepth: LP.text("单目短片无法恢复真实场景深度或平移。", "A monocular clip cannot recover true scene depth or translation.")
        case .foregroundExcluded: LP.text("前景运动与背景不一致；轨迹只使用一致的画面边缘区域。", "Foreground motion differed from the background; the estimate uses coherent edge regions.")
        case .parallax: LP.text("视差或变焦会影响轨迹估算。", "Parallax or zoom may affect the estimate.")
        case .imageZoom: LP.text("检测到画面缩放或非刚性运动。", "Image zoom or non-rigid motion was detected.")
        }
    }
}

enum ClipMotionError: LocalizedError {
    case unreadable, tooLong, tooShort, tooManyFrames, noBackground, transition
    case still, abrupt, zoom, exceedsTravel, invalidPlan, noSpeechPermission, speechUnavailable

    var errorDescription: String? {
        switch self {
        case .unreadable: LP.text("无法读取这段短片。请选择本机可播放的视频。", "Could not read this clip. Choose a video playable on this iPhone.")
        case .tooLong: LP.text("短片需不超过 12 秒，避免把无关运镜混在一起。", "Choose a clip no longer than 12 seconds so unrelated motion stays out.")
        case .tooShort: LP.text("短片太短，无法可靠估算运镜节奏。", "The clip is too short to estimate its movement reliably.")
        case .tooManyFrames: LP.text("取样帧数超过上限。", "The clip exceeds the frame sampling limit.")
        case .noBackground: LP.text("没有足够一致的静态背景区域，无法把相机运动与物体运动区分开。", "There is not enough coherent static background to separate camera movement from moving objects.")
        case .transition: LP.text("检测到剪辑、遮挡或画面突变；请选择单一连续镜头。", "A cut, occlusion, or abrupt visual change was detected. Choose one continuous shot.")
        case .still: LP.text("没有检测到足够的相机运动。", "Not enough camera movement was detected.")
        case .abrupt: LP.text("运镜过快或变化太突然，无法安全复现。", "The movement is too abrupt to replay safely.")
        case .zoom: LP.text("检测到明显缩放；此功能只支持摇摄和俯仰，请选择不含变焦的短片。", "Significant zoom was detected. This feature supports pan and tilt only; choose a clip without zoom.")
        case .exceedsTravel: LP.text("估计轨迹超出云台可控范围。", "The estimated path exceeds the supported gimbal range.")
        case .invalidPlan: LP.text("文字提案包含无效或过多关键帧。", "The text proposal contains invalid or too many keyframes.")
        case .noSpeechPermission: LP.text("请在系统设置中允许语音识别和麦克风访问。", "Allow Speech Recognition and microphone access in Settings.")
        case .speechUnavailable: LP.text("此设备当前无法使用语音识别。", "Speech recognition is unavailable on this device right now.")
        }
    }
}

enum ClipDirectionHint {
    static func parse(_ words: String) -> (yaw: Int, pitch: Int)? {
        let value = words.lowercased()
        let yaw: Int
        if ["向右", "往右", "右摇", "右移", "向右摇", "pan right", "move right", "to the right", "rightward"].contains(where: { value.contains($0) }) { yaw = 1 }
        else if ["向左", "往左", "左摇", "左移", "向左摇", "pan left", "move left", "to the left", "leftward"].contains(where: { value.contains($0) }) { yaw = -1 }
        else { yaw = 0 }
        let pitch: Int
        if ["向上", "往上", "上仰", "抬高", "tilt up", "look up", "move up", "upward"].contains(where: { value.contains($0) }) { pitch = 1 }
        else if ["向下", "往下", "下俯", "压低", "tilt down", "look down", "move down", "downward"].contains(where: { value.contains($0) }) { pitch = -1 }
        else { pitch = 0 }
        return yaw == 0 && pitch == 0 ? nil : (yaw, pitch)
    }
}

enum ClipMotionAnalyzer {
    private enum FlowAvailability: Error { case unavailable }
    private struct Vector {
        var x: Double
        var y: Double
        var magnitude: Double { hypot(x, y) }
        static func +(lhs: Vector, rhs: Vector) -> Vector { Vector(x: lhs.x + rhs.x, y: lhs.y + rhs.y) }
        static func /(lhs: Vector, rhs: Double) -> Vector { Vector(x: lhs.x / rhs, y: lhs.y / rhs) }
    }
    private struct PairResult {
        let vector: Vector
        let support: Double
        let spread: Double
        let foregroundDiffers: Bool
        let zoomDominant: Bool
    }

    static func analyze(url: URL, start: Double = 0, length: Double? = nil) async throws -> ClipMotionResult {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration), duration.seconds.isFinite else { throw ClipMotionError.unreadable }
        guard duration.seconds >= 2 else { throw ClipMotionError.tooShort }
        let seconds = length ?? duration.seconds
        guard start.isFinite, seconds.isFinite, start >= 0, seconds >= 2, start + seconds <= duration.seconds + 0.001 else { throw ClipMotionError.unreadable }
        guard seconds <= 12 else { throw ClipMotionError.tooLong }
        let sampleCount = min(24, max(5, Int(seconds / 0.6) + 1))
        guard sampleCount <= 24 else { throw ClipMotionError.tooManyFrames }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 320, height: 240)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.12, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.12, preferredTimescale: 600)
        var frames = [CVPixelBuffer]()
        var frameTimes = [Double]()
        frames.reserveCapacity(sampleCount)
        var size: (width: Int, height: Int)?
        for index in 0..<sampleCount {
            try Task.checkCancellation()
            let time = start + (seconds - 0.06) * Double(index) / Double(sampleCount - 1)
            var actualTime = CMTime.invalid
            guard let image = try? generator.copyCGImage(at: CMTime(seconds: time, preferredTimescale: 600), actualTime: &actualTime) else {
                throw ClipMotionError.unreadable
            }
            if size == nil { size = scaledSize(width: image.width, height: image.height) }
            guard let size, let buffer = pixelBuffer(from: image, width: size.width, height: size.height) else {
                throw ClipMotionError.unreadable
            }
            frames.append(buffer)
            frameTimes.append(actualTime.isValid ? actualTime.seconds : time)
        }
        guard let frameSize = size, frames.count == sampleCount else { throw ClipMotionError.unreadable }
        var points = [ClipKeyframe(time: 0, yaw: 0, pitch: 0)]
        var totalPath = 0.0
        var supportSum = 0.0
        var spreadSum = 0.0
        var foregroundSeen = false
        for index in 1..<frames.count {
            try Task.checkCancellation()
            let sample = try measure(from: frames[index - 1], to: frames[index], elapsed: frameTimes[index] - frameTimes[index - 1])
            let yawDelta = sample.keyframe.yaw
            let pitchDelta = sample.keyframe.pitch
            let step = hypot(yawDelta, pitchDelta)
            totalPath += step
            let previous = points[points.count - 1]
            let next = ClipKeyframe(time: frameTimes[index] - frameTimes[0], yaw: previous.yaw + yawDelta, pitch: previous.pitch + pitchDelta)
            guard abs(next.yaw) <= 60, abs(next.pitch) <= 35 else { throw ClipMotionError.exceedsTravel }
            points.append(next)
            supportSum += sample.backgroundSupport
            spreadSum += min(1, sample.spread / 9.5)
            foregroundSeen = foregroundSeen || sample.foregroundDiffers
        }
        guard totalPath >= 1.4 else { throw ClipMotionError.still }
        let count = Double(sampleCount - 1)
        let consistency = supportSum / count
        let coherence = 1 - spreadSum / count
        let confidence = min(0.99, max(0.05, 0.72 * consistency + 0.28 * coherence))
        var limitations: [ClipMotionLimitation] = [.approximateAngles, .noDepth]
        if foregroundSeen { limitations.append(.foregroundExcluded) }
        if coherence < 0.82 { limitations.append(.parallax) }
        guard FilmMoveDirector.valid(points) else { throw ClipMotionError.invalidPlan }
        return ClipMotionResult(keyframes: points, confidence: confidence, limitations: limitations, sampleCount: sampleCount)
    }

    static func measure(from source: CVPixelBuffer, to target: CVPixelBuffer, elapsed: Double) throws -> ClipMotionObservation {
        let width = CVPixelBufferGetWidth(source), height = CVPixelBufferGetHeight(source)
        guard width > 0, height > 0, width == CVPixelBufferGetWidth(target), height == CVPixelBufferGetHeight(target),
              elapsed.isFinite, elapsed > 0 else { throw ClipMotionError.unreadable }
        guard histogramDistance(source, target) <= 0.74 else { throw ClipMotionError.transition }
        let pair: PairResult
        do { pair = try flow(from: source, to: target, width: width, height: height) }
        catch FlowAvailability.unavailable { pair = try cpuFlow(from: source, to: target, width: width, height: height) }
        return try observation(pair, elapsed: elapsed, width: width, height: height)
    }

    static func measureCPU(from source: CVPixelBuffer, to target: CVPixelBuffer, elapsed: Double) throws -> ClipMotionObservation {
        let width = CVPixelBufferGetWidth(source), height = CVPixelBufferGetHeight(source)
        guard width > 0, height > 0, width == CVPixelBufferGetWidth(target), height == CVPixelBufferGetHeight(target),
              elapsed.isFinite, elapsed > 0 else { throw ClipMotionError.unreadable }
        guard histogramDistance(source, target) <= 0.74 else { throw ClipMotionError.transition }
        return try observation(cpuFlow(from: source, to: target, width: width, height: height), elapsed: elapsed, width: width, height: height)
    }

    private static func observation(_ pair: PairResult, elapsed: Double, width: Int, height: Int) throws -> ClipMotionObservation {
        guard !pair.zoomDominant else { throw ClipMotionError.zoom }
        guard pair.support >= 0.75 else { throw ClipMotionError.noBackground }
        guard pair.vector.magnitude <= Double(max(width, height)) * 0.16, pair.spread <= 9.5 else { throw ClipMotionError.transition }
        let yaw = -pair.vector.x / Double(width) * 70
        let pitch = pair.vector.y / Double(height) * 45
        guard hypot(yaw, pitch) <= min(10, elapsed * 45) else { throw ClipMotionError.abrupt }
        return ClipMotionObservation(keyframe: ClipKeyframe(time: elapsed, yaw: yaw, pitch: pitch),
                                     backgroundSupport: pair.support, spread: pair.spread,
                                     foregroundDiffers: pair.foregroundDiffers)
    }

    private static func scaledSize(width: Int, height: Int) -> (width: Int, height: Int) {
        let scale = min(1, min(320 / Double(width), 240 / Double(height)))
        let w = max(32, Int((Double(width) * scale).rounded()) & ~1)
        let h = max(32, Int((Double(height) * scale).rounded()) & ~1)
        return (w, h)
    }

    private static func pixelBuffer(from image: CGImage, width: Int, height: Int) -> CVPixelBuffer? {
        let attributes = [kCVPixelBufferCGImageCompatibilityKey: true,
                          kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary
        var output: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attributes, &output) == kCVReturnSuccess,
              let buffer = output else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer),
              let context = CGContext(data: base, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return buffer
    }

    private static func flow(from source: CVPixelBuffer, to target: CVPixelBuffer, width: Int, height: Int) throws -> PairResult {
        let request = VNGenerateOpticalFlowRequest(targetedCVPixelBuffer: target)
        request.computationAccuracy = .medium
        request.outputPixelFormat = kCVPixelFormatType_TwoComponent32Float
        request.preferBackgroundProcessing = true
        let handler = VNImageRequestHandler(cvPixelBuffer: source)
        do { try handler.perform([request]) } catch { throw FlowAvailability.unavailable }
        guard let observation = request.results?.first as? VNPixelBufferObservation else { throw FlowAvailability.unavailable }
        let field = observation.pixelBuffer
        CVPixelBufferLockBaseAddress(field, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(field, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(field) else { throw ClipMotionError.noBackground }
        let fieldWidth = CVPixelBufferGetWidth(field), fieldHeight = CVPixelBufferGetHeight(field)
        let rowVectors = CVPixelBufferGetBytesPerRow(field) / MemoryLayout<SIMD2<Float>>.stride
        let vectors = base.assumingMemoryBound(to: SIMD2<Float>.self)
        var blocks = [Vector]()
        let zones = [(0.05, 0.28, 0.05, 0.30), (0.72, 0.95, 0.05, 0.30),
                     (0.05, 0.28, 0.70, 0.95), (0.72, 0.95, 0.70, 0.95)]
        for (x0, x1, y0, y1) in zones {
            var xs = [Double](), ys = [Double]()
            let left = Int(Double(fieldWidth) * x0), right = max(left + 1, Int(Double(fieldWidth) * x1))
            let top = Int(Double(fieldHeight) * y0), bottom = max(top + 1, Int(Double(fieldHeight) * y1))
            for y in stride(from: top, to: min(bottom, fieldHeight), by: 3) {
                for x in stride(from: left, to: min(right, fieldWidth), by: 3) {
                    let value = vectors[y * rowVectors + x]
                    guard value.x.isFinite, value.y.isFinite else { continue }
                    let fx = Double(value.x) * Double(width) / Double(fieldWidth)
                    let fy = Double(value.y) * Double(height) / Double(fieldHeight)
                    xs.append(fx); ys.append(fy)
                }
            }
            guard !xs.isEmpty, !ys.isEmpty else { throw ClipMotionError.noBackground }
            blocks.append(Vector(x: median(xs), y: median(ys)))
        }
        var centerX = [Double](), centerY = [Double]()
        let left = Int(Double(fieldWidth) * 0.36), right = Int(Double(fieldWidth) * 0.64)
        let top = Int(Double(fieldHeight) * 0.36), bottom = Int(Double(fieldHeight) * 0.64)
        for y in stride(from: top, to: min(bottom, fieldHeight), by: 4) {
            for x in stride(from: left, to: min(right, fieldWidth), by: 4) {
                let value = vectors[y * rowVectors + x]
                guard value.x.isFinite, value.y.isFinite else { continue }
                centerX.append(Double(value.x) * Double(width) / Double(fieldWidth))
                centerY.append(Double(value.y) * Double(height) / Double(fieldHeight))
            }
        }
        return summarize(blocks, foreground: Vector(x: median(centerX), y: median(centerY)))
    }

    /// Strict normalized-SAD fallback for platforms where Vision optical flow is unavailable.
    /// A patch is accepted only when it is textured, has a low error, and has a distinct best match.
    private static func cpuFlow(from source: CVPixelBuffer, to target: CVPixelBuffer, width: Int, height: Int) throws -> PairResult {
        struct LumaFrame {
            let values: [UInt8]; let width: Int; let height: Int
            subscript(_ x: Int, _ y: Int) -> Double { Double(values[y * width + x]) }
        }
        func read(_ buffer: CVPixelBuffer) throws -> LumaFrame {
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw ClipMotionError.noBackground }
            let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
            let row = CVPixelBufferGetBytesPerRow(buffer), p = base.assumingMemoryBound(to: UInt8.self)
            var values = [UInt8](repeating: 0, count: w * h)
            for y in 0..<h {
                for x in 0..<w {
                    let i = y * row + x * 4
                    let blue = 29 * Int(p[i])
                    let green = 150 * Int(p[i + 1])
                    let red = 77 * Int(p[i + 2])
                    let luma = (red + green + blue) >> 8
                    values[y * w + x] = UInt8(luma)
                }
            }
            return LumaFrame(values: values, width: w, height: h)
        }
        let a = try read(source), b = try read(target)
        guard a.width == b.width, a.height == b.height, a.width >= 80, a.height >= 64 else { throw ClipMotionError.noBackground }
        let patchOffsets = stride(from: -8, through: 8, by: 2).flatMap { dy in stride(from: -8, through: 8, by: 2).map { ($0, dy) } }
        let zones = [(0.18, 0.18), (0.82, 0.18), (0.18, 0.82), (0.82, 0.82), (0.5, 0.5)]
        var vectors = [Vector]()
        for (fx, fy) in zones {
            let cx = Int(Double(width) * fx), cy = Int(Double(height) * fy)
            guard cx >= 8, cy >= 8, cx + 8 < a.width, cy + 8 < a.height else { throw ClipMotionError.noBackground }
            let patch = patchOffsets.map { a[cx + $0.0, cy + $0.1] }
            let mean = patch.reduce(0, +) / Double(patch.count)
            let contrast = sqrt(patch.reduce(0.0) { $0 + pow($1 - mean, 2) } / Double(patch.count))
            guard contrast >= 10 else {
                if fx == 0.5 { vectors.append(Vector(x: 0, y: 0)); continue }
                throw ClipMotionError.noBackground
            }
            var candidates = [(score: Double, dx: Int, dy: Int)]()
            for dy in -14...14 { for dx in -14...14 {
                let tx = cx + dx, ty = cy + dy
                guard tx >= 9, ty >= 9, tx < b.width - 9, ty < b.height - 9 else { continue }
                let targetPatch = patchOffsets.map { b[tx + $0.0, ty + $0.1] }
                let targetMean = targetPatch.reduce(0, +) / Double(targetPatch.count)
                let score = zip(patch, targetPatch).reduce(0.0) { $0 + abs(($1.0 - mean) - ($1.1 - targetMean)) } / Double(patch.count) / contrast
                candidates.append((score, dx, dy))
            }}
            candidates.sort { $0.score < $1.score }
            guard let best = candidates.first, best.score < 0.34,
                  let second = candidates.first(where: { abs($0.dx - best.dx) > 1 || abs($0.dy - best.dy) > 1 }),
                  second.score - best.score >= 0.065 else { throw ClipMotionError.noBackground }
            vectors.append(Vector(x: Double(best.dx), y: Double(best.dy)))
        }
        let foreground = vectors.removeLast()
        return summarize(vectors, foreground: foreground)
    }

    private static func summarize(_ blocks: [Vector], foreground: Vector) -> PairResult {
        let background = Vector(x: median(blocks.map(\.x)), y: median(blocks.map(\.y)))
        let distances = blocks.map { hypot($0.x - background.x, $0.y - background.y) }
        let tolerance = max(2.2, background.magnitude * 0.32)
        let inliers = distances.filter { $0 <= tolerance }.count
        let spread = median(distances)
        let radialPositions = [(-1.0, -1.0), (1.0, -1.0), (-1.0, 1.0), (1.0, 1.0)]
        let radialProjection = zip(blocks, radialPositions).reduce(0.0) { sum, item in
            sum + item.0.x * item.1.0 + item.0.y * item.1.1
        } / Double(blocks.count)
        let averageMagnitude = blocks.map(\.magnitude).reduce(0, +) / Double(blocks.count)
        let zoomDominant = averageMagnitude >= 1.2 && abs(radialProjection) / (averageMagnitude * sqrt(2)) >= 0.70
        let foregroundDiffers = hypot(foreground.x - background.x, foreground.y - background.y) > max(3, background.magnitude * 0.28)
        return PairResult(vector: background, support: Double(inliers) / Double(blocks.count), spread: spread,
                          foregroundDiffers: foregroundDiffers, zoomDominant: zoomDominant)
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }

    private static func histogramDistance(_ lhs: CVPixelBuffer, _ rhs: CVPixelBuffer) -> Double {
        guard CVPixelBufferGetWidth(lhs) == CVPixelBufferGetWidth(rhs),
              CVPixelBufferGetHeight(lhs) == CVPixelBufferGetHeight(rhs) else { return 1 }
        let width = CVPixelBufferGetWidth(lhs), height = CVPixelBufferGetHeight(lhs)
        var first = [Int](repeating: 0, count: 16), second = [Int](repeating: 0, count: 16)
        func fill(_ buffer: CVPixelBuffer, _ bins: inout [Int]) {
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
            let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
            let pixels = base.assumingMemoryBound(to: UInt8.self)
            for y in stride(from: 2, to: height - 2, by: 4) {
                for x in stride(from: 2, to: width - 2, by: 4) {
                    let offset = y * bytesPerRow + x * 4
                    let b = Double(pixels[offset]), g = Double(pixels[offset + 1]), r = Double(pixels[offset + 2])
                    let luma = min(255, max(0, Int(0.2126 * r + 0.7152 * g + 0.0722 * b)))
                    bins[luma / 16] += 1
                }
            }
        }
        fill(lhs, &first); fill(rhs, &second)
        let firstCount = max(1, first.reduce(0, +)), secondCount = max(1, second.reduce(0, +))
        let distance = zip(first, second).reduce(0.0) { sum, pair in
            sum + abs(Double(pair.0) / Double(firstCount) - Double(pair.1) / Double(secondCount))
        }
        return distance * 0.5
    }
}
