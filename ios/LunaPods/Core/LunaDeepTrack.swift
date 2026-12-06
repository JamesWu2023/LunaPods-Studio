import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Rectangles in the UI use Vision's bottom-left origin. The camera wire uses top-left.
enum LunaDeepTrack {
    enum Event: Equatable {
        case locked(CGRect), lost, idle, failed(String)
        case previewUnavailable // Phone presentation event; never decoded from a camera notification.
    }
    // Both timestamps come from the camera media clock (milliseconds).
    static func framesAligned(_ first: UInt64, _ second: UInt64) -> Bool {
        max(first, second) - min(first, second) <= 160
    }

    static func rectangle(_ box: CGRect, at time: UInt64 = UInt64(Date().timeIntervalSince1970 * 1000)) -> Data? {
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        guard box.width > 0, box.height > 0, unit.contains(box) else { return nil }
        var data = Data([8])
        data.append(LunaUcd2Protocol.encodeVarint(time))
        for (idx, value) in [box.minX, 1 - box.maxY, box.width, box.height].enumerated() where Float(value) != 0 {
            data.append(UInt8((idx + 2) * 8 + 5))
            let bits = Float(value).bitPattern
            for shift in 0..<4 { data.append(UInt8(truncatingIfNeeded: bits >> (8 * shift))) }
        }
        return data
    }

    static func observation(_ data: Data) -> (time: UInt64, event: Event)? {
        guard let fields = CameraFields(data), let time = fields.numbers[1] else { return nil }
        switch fields.numbers[2] {
        case 3: return (time, .lost)
        case 5: return (time, .idle)
        case 2:
            guard let nested = fields.messages[4], let r = CameraFields(nested),
                  let width = r.floats[3], let height = r.floats[4] else { return nil }
            let x = r.floats[1] ?? 0, y = r.floats[2] ?? 0
            guard [x, y, width, height].allSatisfy({ $0.isFinite }), width > 0, height > 0,
                  x >= 0, y >= 0, x + width <= 1.001, y + height <= 1.001 else { return nil }
            let box = CGRect(x: CGFloat(x), y: CGFloat(1 - y - height), width: CGFloat(width), height: CGFloat(height))
            return (time, .locked(box.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))))
        default: return nil
        }
    }
}
