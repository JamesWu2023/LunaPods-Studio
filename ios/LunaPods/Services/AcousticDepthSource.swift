import ARKit
import AVFoundation
import QuartzCore
import UIKit
import simd

/// The owner's public methods and callbacks run on main. A new worker owns each AR session.
final class AcousticDepthSource {
    static var supported: Bool {
        ARWorldTrackingConfiguration.isSupported && ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth)
    }

    var onFrame: ((AcousticInputFrame) -> Void)?
    var onIssue: ((String) -> Void)?
    private var worker: AcousticARWorker?
    private var generation = 0
    private var orientationRevision = 0
    private var orientation = UIInterfaceOrientation.unknown

    func start(orientation: UIInterfaceOrientation) {
        stop()
        self.orientation = orientation
        let token = generation
        guard Self.supported else { onIssue?(LP.text("这部 iPhone 没有可用的激光雷达深度图。", "LiDAR depth is unavailable on this iPhone.")); return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: begin(token)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self, self.generation == token else { return }
                    if granted { self.begin(token) } else { self.onIssue?(LP.text("请在系统设置中允许使用相机，再开始扫描。", "Allow camera access in Settings, then start the scan again.")) }
                }
            }
        default: onIssue?(LP.text("相机权限不可用。请在系统设置中检查相机权限。", "Camera access is unavailable. Check camera permissions in Settings."))
        }
    }

    func setOrientation(_ orientation: UIInterfaceOrientation) {
        guard orientation != self.orientation else { return }
        self.orientation = orientation
        orientationRevision += 1
        guard let worker else { return }
        worker.rotate(orientation, revision: orientationRevision)
        onIssue?(LP.text("屏幕方向改变，请稍等，再听取当前位置。", "Screen orientation changed. Wait a moment, then listen for the current position."))
    }

    func stop() {
        generation += 1
        worker?.stop()
        worker = nil
    }

    private func begin(_ token: Int) {
        let source = AcousticARWorker { [weak self] revision, event in
            guard let self, self.generation == token, self.orientationRevision == revision else { return }
            switch event {
            case .frame(let frame):
                let age = ProcessInfo.processInfo.systemUptime - frame.timestamp
                if (0...AcousticDepthMath.maximumAge).contains(age) { self.onFrame?(frame) }
                else { self.onIssue?(LP.text("深度图已过期，请保持手机平稳。", "Depth data is stale. Hold the phone steady.")) }
            case .issue(let message): self.onIssue?(message)
            }
        }
        worker = source
        source.start(orientation, revision: orientationRevision)
    }

    deinit { worker?.stop() }
}

enum AcousticDepthMath {
    static let maximumAge = 0.45

    /// Registered streams share normalized coordinates in native, unrotated camera space.
    static func pixel(at value: CGFloat, count: Int) -> Int {
        min(count - 1, max(0, Int(value * CGFloat(count))))
    }

    /// AR camera space looks along negative Z with Y up. AR depth is axial, in meters.
    static func cameraPoint(uv: CGPoint, axialDepth: Float, size: CGSize,
                            intrinsics k: simd_float3x3) -> SIMD3<Float> {
        let u = Float(uv.x * size.width), v = Float(uv.y * size.height)
        return SIMD3((u - k.columns.2.x) * axialDepth / k.columns.0.x,
                     (k.columns.2.y - v) * axialDepth / k.columns.1.y, -axialDepth)
    }

    static func displayPoint(camera p: SIMD3<Float>, size: CGSize, intrinsics k: simd_float3x3,
                             display: CGAffineTransform) -> CGPoint? {
        guard p.z < -0.05 else { return nil }
        let x = (k.columns.0.x * p.x / -p.z + k.columns.2.x) / Float(size.width)
        let y = (k.columns.2.y - k.columns.1.y * p.y / -p.z) / Float(size.height)
        let point = CGPoint(x: CGFloat(x), y: CGFloat(y)).applying(display)
        return point.x.isFinite && point.y.isFinite ? point : nil
    }

    static func inside(_ point: SIMD2<Float>, polygon: [SIMD2<Float>]) -> Bool {
        guard var previous = polygon.last, polygon.count >= 3 else { return false }
        var inside = false
        for current in polygon {
            if (current.y > point.y) != (previous.y > point.y) {
                let intersection = (previous.x - current.x) * (point.y - current.y) / (previous.y - current.y) + current.x
                if point.x < intersection { inside.toggle() }
            }
            previous = current
        }
        return inside
    }

    static func rapidChange(from previous: simd_float4x4, to current: simd_float4x4, dt: Double) -> Bool {
        guard dt > 0 && dt < 0.55 else { return true }
        let relative: simd_float4x4 = simd_mul(previous.inverse, current)
        let trace = relative.columns.0.x + relative.columns.1.y + relative.columns.2.z
        let radians = acos(min(1, max(-1, (trace - 1) / 2)))
        let t = relative.columns.3
        let meters = simd_length(SIMD3(t.x, t.y, t.z))
        return !radians.isFinite || !meters.isFinite || radians > Float(dt) * 1.35 || meters > Float(dt) * 0.8
    }
}

/// An orthonormal basis from ARKit's native image to the current screen. AR camera X points
/// right, Y points up and forward is -Z; displayTransform operates on image Y pointing down.
struct AcousticDisplayBasis {
    private let cameraRight: SIMD2<Float>
    private let cameraUp: SIMD2<Float>

    init?(_ display: CGAffineTransform) {
        let determinant = display.a * display.d - display.b * display.c
        let right = SIMD2<Float>(Float(display.a), -Float(display.b))
        let length = simd_length(right)
        guard determinant.isFinite, determinant > 0, length.isFinite, length > 0.000001 else { return nil }
        // ARKit's rear-camera interface orientations are quarter turns. Normalize the image
        // axis and construct its perpendicular to discard cropping, offsets and axis scale.
        let unit = right / length
        cameraRight = unit
        cameraUp = SIMD2(-unit.y, unit.x)
    }

    func position(_ camera: SIMD3<Float>) -> SIMD3<Float> {
        let inScreen = cameraRight * camera.x + cameraUp * camera.y
        return SIMD3(inScreen.x, inScreen.y, -camera.z)
    }
}

enum AcousticYCbCrMatrix { case bt601, bt709 }

enum AcousticColorMath {
    static func category(y: UInt8, cb: UInt8, cr: UInt8, matrix: AcousticYCbCrMatrix,
                         ambientIntensity: CGFloat) -> AcousticColor? {
        guard ambientIntensity.isFinite, ambientIntensity >= 150, (15...248).contains(y) else { return nil }
        let luma = Double(y) / 255, u = (Double(cb) - 128) / 255, v = (Double(cr) - 128) / 255
        let kr = matrix == .bt601 ? 0.299 : 0.2126, kb = matrix == .bt601 ? 0.114 : 0.0722
        let red = luma + 2 * (1 - kr) * v, blue = luma + 2 * (1 - kb) * u
        let green = (luma - kr * red - kb * blue) / (1 - kr - kb)
        let hi = max(red, max(blue, green)), lo = min(red, min(blue, green)), chroma = hi - lo
        if chroma < 0.048 {
            if luma < 0.20 { return .dark }
            if luma > 0.78 { return .light }
            return .neutral
        }
        guard chroma > 0.13, hi > 0.24, chroma / hi > 0.30 else { return nil }
        let sector: Double
        if hi == red { sector = (green - blue) / chroma }
        else if hi == green { sector = (blue - red) / chroma + 2 }
        else { sector = (red - green) / chroma + 4 }
        let angle = (sector * 60 + 360).truncatingRemainder(dividingBy: 360)
        switch angle {
        case 0...15, 345...360: return .red
        case 46...70: return .yellow
        case 92...151: return .green
        case 211...255: return .blue
        default: return nil
        }
    }
}

private final class AcousticCameraColors {
    let image: CVPixelBuffer
    let matrix: AcousticYCbCrMatrix
    let ambient: CGFloat
    let luma: UnsafeMutableRawPointer
    let chroma: UnsafeMutableRawPointer
    let width: Int, height: Int, uvWidth: Int, uvHeight: Int, yStride: Int, uvStride: Int

    init?(frame: ARFrame) {
        let buffer = frame.capturedImage
        guard let light = frame.lightEstimate, light.ambientIntensity >= 150,
              CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
              CVPixelBufferGetPlaneCount(buffer) == 2,
              let tag = CVBufferCopyAttachment(buffer, kCVImageBufferYCbCrMatrixKey, nil) else { return nil }
        if CFEqual(tag, kCVImageBufferYCbCrMatrix_ITU_R_601_4) { matrix = .bt601 }
        else if CFEqual(tag, kCVImageBufferYCbCrMatrix_ITU_R_709_2) { matrix = .bt709 }
        else { return nil }
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        guard let y = CVPixelBufferGetBaseAddressOfPlane(buffer, 0), let uv = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else {
            CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
            return nil
        }
        width = CVPixelBufferGetWidthOfPlane(buffer, 0); height = CVPixelBufferGetHeightOfPlane(buffer, 0)
        uvWidth = CVPixelBufferGetWidthOfPlane(buffer, 1); uvHeight = CVPixelBufferGetHeightOfPlane(buffer, 1)
        guard width > 0, height > 0, uvWidth > 0, uvHeight > 0 else { CVPixelBufferUnlockBaseAddress(buffer, .readOnly); return nil }
        yStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0); uvStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        image = buffer; luma = y; chroma = uv; ambient = light.ambientIntensity
    }

    func color(sensor: CGPoint) -> AcousticColor? {
        let x = AcousticDepthMath.pixel(at: sensor.x, count: width), y = AcousticDepthMath.pixel(at: sensor.y, count: height)
        let uvX = AcousticDepthMath.pixel(at: sensor.x, count: uvWidth), uvY = AcousticDepthMath.pixel(at: sensor.y, count: uvHeight)
        let luminance = luma.load(fromByteOffset: y * yStride + x, as: UInt8.self)
        let i = uvY * uvStride + uvX * 2
        return AcousticColorMath.category(y: luminance, cb: chroma.load(fromByteOffset: i, as: UInt8.self),
                                          cr: chroma.load(fromByteOffset: i + 1, as: UInt8.self), matrix: matrix, ambientIntensity: ambient)
    }

    deinit { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
}

private struct AcousticPlane {
    let label: String
    let cameraToPlane: simd_float4x4
    let boundary: [SIMD2<Float>]
    let outline: AcousticOutline?

    /// Exclude anchors too far away or entirely behind the camera before capping per-frame work.
    static func nearbyRank(_ anchor: ARPlaneAnchor, worldToCamera: simd_float4x4) -> Float? {
        if case .none = anchor.classification { return nil }
        let worldCenter: SIMD4<Float> = simd_mul(anchor.transform, SIMD4<Float>(anchor.center, 1))
        let center: SIMD4<Float> = simd_mul(worldToCamera, worldCenter)
        let radius = simd_length(anchor.extent) / 2
        guard center.z - radius < -0.05 else { return nil }
        let nearest = max(0, simd_length(SIMD3(center.x, center.y, center.z)) - radius)
        return nearest <= 5 ? nearest : nil
    }

    init?(anchor: ARPlaneAnchor, camera: ARCamera, display: CGAffineTransform, basis: AcousticDisplayBasis) {
        switch anchor.classification {
        case .wall: label = LP.text("墙面", "Wall")
        case .floor: label = LP.text("地面", "Floor")
        case .ceiling: label = LP.text("天花板", "Ceiling")
        case .table: label = LP.text("桌面", "Table")
        case .seat: label = LP.text("座面", "Seat")
        case .door: label = LP.text("门面", "Door")
        case .window: label = LP.text("窗面", "Window")
        default: return nil
        }
        let vertices = anchor.geometry.boundaryVertices
        guard (3...192).contains(vertices.count) else { return nil }
        boundary = vertices.map { SIMD2($0.x, $0.z) }
        cameraToPlane = simd_mul(anchor.transform.inverse, camera.transform)
        let toCamera = cameraToPlane.inverse
        let cameraVertices: [SIMD3<Float>] = vertices.map { vertex in
            let p: SIMD4<Float> = simd_mul(toCamera, SIMD4<Float>(vertex, 1))
            return SIMD3(p.x, p.y, p.z)
        }
        guard cameraVertices.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { return nil }
        let projected = cameraVertices.compactMap {
            AcousticDepthMath.displayPoint(camera: $0, size: camera.imageResolution, intrinsics: camera.intrinsics, display: display)
        }
        // An outline straddling the near plane has no finite closed 2D projection. Its actual
        // 3D boundary remains useful in a side view without inventing any clipped vertices.
        outline = AcousticOutline(label: label, vertices: projected.count == vertices.count ? projected : [],
                                  positions: cameraVertices.map(basis.position))
    }

    func residual(_ camera: SIMD4<Float>) -> Float? {
        let local: SIMD4<Float> = simd_mul(cameraToPlane, camera)
        let offset = abs(local.y)
        guard offset < 0.065, AcousticDepthMath.inside(SIMD2(local.x, local.z), polygon: boundary) else { return nil }
        return offset
    }
}

private final class AcousticARWorker: NSObject, ARSessionDelegate {
    enum Event { case frame(AcousticInputFrame), issue(String) }
    private let deliver: (Int, Event) -> Void
    private let queue = DispatchQueue(label: "lunapods.acoustic.depth", qos: .userInitiated)
    private let ar = ARSession()
    private var active = false
    private var interrupted = false
    private var orientation = UIInterfaceOrientation.unknown
    private var revision = 0
    private var lastSample = -Double.infinity
    private var previousPose: (time: TimeInterval, pose: simd_float4x4)?
    private var previousIssue: String?
    private var frameAwaitingDelivery = false

    init(deliver: @escaping (Int, Event) -> Void) { self.deliver = deliver }

    func start(_ orientation: UIInterfaceOrientation, revision: Int) {
        queue.async {
            self.orientation = orientation
            self.revision = revision
            self.ar.delegateQueue = self.queue
            self.ar.delegate = self
            self.active = true
            let config = ARWorldTrackingConfiguration()
            config.frameSemantics.insert(.sceneDepth)
            config.planeDetection = [.horizontal, .vertical]
            self.ar.run(config, options: [.resetTracking, .removeExistingAnchors])
        }
    }

    func rotate(_ orientation: UIInterfaceOrientation, revision: Int) {
        queue.async { self.orientation = orientation; self.revision = revision; self.previousPose = nil; self.previousIssue = nil }
    }

    func stop() { queue.async { self.active = false; self.ar.pause(); self.ar.delegate = nil } }

    private func issue(_ message: String) {
        guard active, previousIssue != message else { return }
        previousIssue = message
        let number = revision
        DispatchQueue.main.async { self.deliver(number, .issue(message)) }
    }

    func sessionWasInterrupted(_ session: ARSession) {
        interrupted = true
        previousPose = nil
        issue(LP.text("相机被系统中断。恢复后请重新扫描。", "The system interrupted the camera. Restart the scan when it is available."))
    }
    func sessionInterruptionEnded(_ session: ARSession) {
        // A fresh user-initiated scan creates a new session and coordinate frame.
        issue(LP.text("相机中断已结束。请停止并重新开始扫描。", "The camera interruption ended. Stop and restart the scan."))
    }
    func session(_ session: ARSession, didFailWithError error: Error) {
        interrupted = true
        issue(LP.text("相机跟踪失败。请停止并重新开始扫描。", "Camera tracking failed. Stop and restart the scan."))
    }
    func session(_ session: ARSession, cameraDidChangeTrackingState camera: ARCamera) {
        if case .normal = camera.trackingState { return }
        previousPose = nil
        issue(LP.text("手机定位暂时不可靠，请保持平稳并对准有纹理的表面。", "Phone tracking is temporarily unreliable. Hold steady and aim at a textured surface."))
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard active, !interrupted, !frameAwaitingDelivery else { return }
        guard frame.timestamp - lastSample >= 0.14 else { return }
        lastSample = frame.timestamp
        guard case .normal = frame.camera.trackingState else {
            previousPose = nil
            issue(LP.text("手机定位暂时不可靠，请保持平稳并对准有纹理的表面。", "Phone tracking is temporarily unreliable. Hold steady and aim at a textured surface."))
            return
        }
        guard orientation != .unknown else { issue(LP.text("正在读取屏幕方向。", "Reading screen orientation.")); return }
        let age = CACurrentMediaTime() - frame.timestamp
        guard (0...AcousticDepthMath.maximumAge).contains(age) else { previousPose = nil; issue(LP.text("深度图已过期，请保持手机平稳。", "Depth data is stale. Hold the phone steady.")); return }
        let captured = ProcessInfo.processInfo.systemUptime - age
        let previous = previousPose
        previousPose = (frame.timestamp, frame.camera.transform)
        if let previous, AcousticDepthMath.rapidChange(from: previous.pose, to: frame.camera.transform, dt: frame.timestamp - previous.time) {
            issue(LP.text("手机移动较快，请对准物体稍停。", "The phone is moving quickly. Aim at an object and pause."))
            return
        }
        guard let depth = frame.sceneDepth, let confidence = depth.confidenceMap,
              let mapped = read(frame, depth: depth.depthMap, confidence: confidence, captured: captured) else {
            issue(LP.text("暂时没有可靠的深度图，请调整手机朝向。", "Reliable depth data is unavailable. Adjust the phone's direction."))
            return
        }
        previousIssue = nil
        frameAwaitingDelivery = true
        let number = revision
        DispatchQueue.main.async {
            self.deliver(number, .frame(mapped))
            self.queue.async { self.frameAwaitingDelivery = false }
        }
    }

    private func read(_ frame: ARFrame, depth: CVPixelBuffer, confidence: CVPixelBuffer, captured: TimeInterval) -> AcousticInputFrame? {
        let w = CVPixelBufferGetWidth(depth), h = CVPixelBufferGetHeight(depth)
        guard w > 0, h > 0, w == CVPixelBufferGetWidth(confidence), h == CVPixelBufferGetHeight(confidence),
              CVPixelBufferGetPixelFormatType(depth) == kCVPixelFormatType_DepthFloat32,
              CVPixelBufferGetPixelFormatType(confidence) == kCVPixelFormatType_OneComponent8,
              CVPixelBufferLockBaseAddress(depth, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(depth, .readOnly) }
        guard CVPixelBufferLockBaseAddress(confidence, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(confidence, .readOnly) }
        guard let depthBase = CVPixelBufferGetBaseAddress(depth), let confBase = CVPixelBufferGetBaseAddress(confidence) else { return nil }
        let depthStride = CVPixelBufferGetBytesPerRow(depth), confidenceStride = CVPixelBufferGetBytesPerRow(confidence)
        let camera = frame.camera, image = camera.imageResolution, k = camera.intrinsics
        guard image.width > 0, image.height > 0, k.columns.0.x > 0, k.columns.1.y > 0 else { return nil }
        let viewport = orientation.isPortrait ? CGSize(width: image.height, height: image.width) : image
        let display = frame.displayTransform(for: orientation, viewportSize: viewport)
        guard let basis = AcousticDisplayBasis(display) else { return nil }
        var planes: [AcousticPlane] = []
        if ARPlaneAnchor.isClassificationSupported {
            let worldToCamera = camera.transform.inverse
            let candidates = frame.anchors.compactMap { anchor -> (anchor: ARPlaneAnchor, rank: Float)? in
                guard let plane = anchor as? ARPlaneAnchor, let rank = AcousticPlane.nearbyRank(plane, worldToCamera: worldToCamera) else { return nil }
                return (plane, rank)
            }
            planes = candidates.sorted { $0.rank < $1.rank }.prefix(16).compactMap {
                AcousticPlane(anchor: $0.anchor, camera: camera, display: display, basis: basis)
            }
        }
        var support = [Int](repeating: 0, count: planes.count)
        let columns = min(48, w), rows = min(36, h)
        let colors = AcousticCameraColors(frame: frame)
        var samples: [AcousticSample] = []
        samples.reserveCapacity(columns * rows)
        for row in 0..<rows {
            let y = (2 * row + 1) * h / (2 * rows)
            let depths = depthBase.advanced(by: y * depthStride).assumingMemoryBound(to: Float32.self)
            let scores = confBase.advanced(by: y * confidenceStride).assumingMemoryBound(to: UInt8.self)
            for col in 0..<columns {
                let x = (2 * col + 1) * w / (2 * columns)
                let axial = depths[x], quality = Int(scores[x])
                guard quality == 1 || quality == 2, axial.isFinite, (0.1...5).contains(axial) else { continue }
                let sensor = CGPoint(x: (CGFloat(x) + 0.5) / CGFloat(w), y: (CGFloat(y) + 0.5) / CGFloat(h))
                let uv = sensor.applying(display)
                guard (0...1).contains(uv.x), (0...1).contains(uv.y) else { continue }
                let p = AcousticDepthMath.cameraPoint(uv: sensor, axialDepth: axial, size: image, intrinsics: k)
                let meters = simd_length(p)
                guard meters.isFinite else { continue }
                var label: String?
                if quality == 2 {
                    let position = SIMD4(p, 1)
                    var best: (index: Int, error: Float)?
                    var secondError: Float = .infinity
                    for i in planes.indices {
                        guard let offset = planes[i].residual(position) else { continue }
                        if offset < (best?.error ?? .infinity) { secondError = best?.error ?? .infinity; best = (i, offset) }
                        else { secondError = min(secondError, offset) }
                    }
                    if let best, secondError - best.error > 0.02 { label = planes[best.index].label; support[best.index] += 1 }
                }
                var sample = AcousticSample(x: Double(uv.x), y: Double(uv.y), meters: Double(meters), confidence: quality,
                                            label: label, position: basis.position(p))
                if quality == 2 { sample.color = colors?.color(sensor: sensor) }
                samples.append(sample)
            }
        }
        let outlines = planes.indices.compactMap { support[$0] >= 6 ? planes[$0].outline : nil }
        return AcousticInputFrame(timestamp: captured, samples: samples, outlines: outlines)
    }
}
