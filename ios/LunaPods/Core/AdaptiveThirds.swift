import Foundation
#if canImport(CoreVideo)
import CoreVideo
#endif

/// Native Deep Track supplies identity. Background displacement is used only to
/// distinguish subject motion from panning while choosing a composition preset.
struct AdaptiveThirds {
    enum Rail { case initial, left, right }
    private(set) var rail = Rail.initial
    private var prior: (x: Double, time: Double, image: [UInt8])?
    private var pending: Rail?
    private var since = 0.0
    static let width = 96, height = 54

    mutating func interrupt() { prior = nil; pending = nil }

    /// Observe one tracked subject box + 96x54 luma thumbnail; returns `true` only when `rail` flips.
    mutating func observe(box: CGRect, time: Double, image: [UInt8]) -> Bool {
        guard image.count == Self.width * Self.height else { interrupt(); return false }
        let x = Double(box.midX)
        defer { prior = (x, time, image) }
        // Require a valid inter-frame window [0.10 s, 0.45 s] to avoid noisy or stale velocity estimates.
        guard let prior, (0.10...0.45).contains(time - prior.time) else { pending = nil; return false }
        let desired: Rail
        // Fast-path edge-proximity trigger: if subject nears either frame border, open lead room immediately.
        let atLeft = box.minX < 0.08 && x < 0.36
        let atRight = box.maxX > 0.92 && x > 0.64
        if atLeft { desired = .left }
        else if atRight { desired = .right }
        else if let background = Self.backgroundDisplacement(prior.image, image, excluding: box) {
            // Subtract global camera-pan shift (`background`) from subject shift to isolate real subject travel.
            let velocity = (x - prior.x - background) / (time - prior.time)
            if velocity < -0.07 { desired = .left }
            else if velocity > 0.07 { desired = .right }
            else { pending = nil; return false }
        } else { pending = nil; return false }
        guard desired != rail else { pending = nil; return false }
        // Dwell-time hysteresis: require sustained motion (0.16 s at edge, 0.36 s first shift, 0.60 s reversal).
        if pending != desired { pending = desired; since = time; return false }
        guard time - since >= (atLeft || atRight ? 0.16 : (rail == .initial ? 0.36 : 0.6)) else { return false }
        rail = desired; pending = nil
        return true
    }

    // Register 12 textured background patches (3x4 grid) independently via SAD block matching.
    // Reject flat/ambiguous patches (texture < 95) and require >= 2/3 spatial consensus so a blank wall never triggers a shift.
    static func backgroundDisplacement(_ a: [UInt8], _ b: [UInt8], excluding box: CGRect) -> Double? {
        let w = width, h = height
        // Inflate subject bounding box by 11% X / 15% Y so foreground motion cannot contaminate background patches.
        let excluded = CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
            .insetBy(dx: -0.11, dy: -0.15)
        var shifts: [Int] = []
        for y in [11, 26, 42] {
            for x in [13, 36, 59, 82] {
                guard !excluded.contains(CGPoint(x: Double(x)/Double(w), y: Double(y)/Double(h))) else { continue }
                var best = Int.max, second = Int.max, dxBest = 0
                var texture = 0
                for j in stride(from: -4, through: 4, by: 2) {
                    for i in stride(from: -4, through: 4, by: 2) {
                        let k = (y+j)*w+x+i
                        texture += abs(Int(a[k+1])-Int(a[k]))
                    }
                }
                guard texture >= 95 else { continue } // Skip low-texture patches (e.g., blank walls).
                for dx in -7...7 {
                    var cost = Int.max
                    for dy in -3...3 {
                        var error = 0
                        for j in stride(from: -4, through: 4, by: 2) {
                            for i in stride(from: -4, through: 4, by: 2) {
                                let k = (y+j)*w+x+i
                                error += abs(Int(a[k])-Int(b[k+dy*w+dx]))
                            }
                        }
                        cost = min(cost, error)
                    }
                    if cost < best { second = best; best = cost; dxBest = dx }
                    else { second = min(cost, second) }
                }
                // Accept patch only when match is interior, low-error, and distinct from runner-up (margin > 48).
                if abs(dxBest) < 7, best < 550, second - best > 48 { shifts.append(dxBest) }
            }
        }
        guard shifts.count >= 3 else { return nil }
        shifts.sort()
        let mid = shifts[shifts.count/2]
        let agree = shifts.filter { abs($0-mid) <= 1 }
        guard agree.count * 3 >= shifts.count * 2 else { return nil } // 2/3 consensus gate.
        return Double(mid)/Double(w)
    }
}

#if canImport(CoreVideo)
extension AdaptiveThirds {
    static func thumbnail(_ image: CoreVideo.CVPixelBuffer) -> [UInt8]? {
        let fmt = CVPixelBufferGetPixelFormatType(image)
        let planar = fmt == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange || fmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        guard planar || fmt == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        let ptr = planar ? CVPixelBufferGetBaseAddressOfPlane(image, 0) : CVPixelBufferGetBaseAddress(image)
        guard let base = ptr?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let pitch = planar ? CVPixelBufferGetBytesPerRowOfPlane(image, 0) : CVPixelBufferGetBytesPerRow(image)
        let w = CVPixelBufferGetWidth(image), h = CVPixelBufferGetHeight(image)
        var values = [UInt8](repeating: 0, count: width*height)
        for y in 0..<height {
            let row = base.advanced(by: ((2*y+1)*h/(2*height))*pitch)
            for x in 0..<width {
                let col = (2*x+1)*w/(2*width)
                values[y*width+x] = planar ? row[col] : row[col*4+1]
            }
        }
        return values
    }
}
#endif
