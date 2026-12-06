import Foundation

/// A short, zoom-only recovery uses the last trusted patch and verifies it
/// against competing regions in the new frame before the motor may resume.
enum ZoomIdentity {
    struct Gray: Sendable {
        let width: Int
        let height: Int
        let pixels: [UInt8]

        init?(width: Int, height: Int, pixels: [UInt8]) {
            guard (48...480).contains(width), (32...480).contains(height), pixels.count == width * height else { return nil }
            self.width = width; self.height = height; self.pixels = pixels
        }
    }

    struct Reference: Sendable {
        fileprivate let box: CGRect
        fileprivate let pattern: [Float]

        init?(frame: Gray, box: CGRect) {
            let x = Int((box.minX * CGFloat(frame.width)).rounded()), y = Int((box.minY * CGFloat(frame.height)).rounded())
            let w = Int((box.width * CGFloat(frame.width)).rounded()), h = Int((box.height * CGFloat(frame.height)).rounded())
            guard x >= 0, y >= 0, w >= 7, h >= 9, x + w <= frame.width, y + h <= frame.height else { return nil }
            let sample = ZoomIdentity.sample(frame, x: x, y: y, w: w, h: h)
            let mean = sample.reduce(0,+) / Float(sample.count)
            let centered = sample.map { $0 - mean }
            let norm = sqrt(centered.reduce(Float(0)) { $0 + $1 * $1 })
            guard norm >= 10 * sqrt(Float(sample.count)) else { return nil }
            self.box = box
            pattern = centered.map { $0 / norm }
        }
    }

    struct Match: Sendable {
        let box: CGRect
        let score: Float
        let margin: Float
    }

    private static let columns = 10, rows = 14

    private static func offsets(frame: Gray, w: Int, h: Int) -> [Int] {
        (0..<rows).flatMap { row in
            (0..<columns).map { col in
                ((2*row + 1)*h/(2*rows)) * frame.width + (2*col + 1)*w/(2*columns)
            }
        }
    }

    private static func sample(_ frame: Gray, x: Int, y: Int, w: Int, h: Int) -> [Float] {
        let start = y * frame.width + x
        return offsets(frame: frame, w: w, h: h).map { Float(frame.pixels[start + $0]) }
    }

    static func intersection(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let overlap = a.intersection(b)
        guard !overlap.isNull else { return 0 }
        let area = overlap.width * overlap.height
        return area / max(.ulpOfOne, a.width*a.height + b.width*b.height - area)
    }

    static func locate(_ reference: Reference, in frame: Gray, zoomRatio: Double? = nil) -> Match? {
        let scales = zoomRatio.map { ratio in [0.82,0.92,1,1.08,1.18].map { $0 * ratio } }
            ?? [0.62,0.76,0.88,1,1.14,1.32,1.55,1.82,2.08]
        let width = CGFloat(frame.width), height = CGFloat(frame.height)
        var peaks: [(Float,CGRect)] = []
        let sampleCount = Float(rows * columns)
        for scale in scales where scale.isFinite && (0.45...2.5).contains(scale) {
            let w = Int((reference.box.width * width * scale).rounded())
            let h = Int((reference.box.height * height * scale).rounded())
            guard w >= 7, h >= 9, w < frame.width, h < frame.height else { continue }
            let stride = max(1,min(3,min(w,h)/9))
            let gridWidth = (frame.width-w)/stride+1
            let gridHeight = (frame.height-h)/stride+1
            let taps = offsets(frame: frame,w:w,h:h)
            var values = [Float](repeating: -1, count: gridWidth*gridHeight)
            for row in 0..<gridHeight {
                for col in 0..<gridWidth {
                    let start = (row*frame.width+col)*stride
                    var sum: Float = 0, squared: Float = 0, dot: Float = 0
                    for index in taps.indices {
                        let v = Float(frame.pixels[start + taps[index]])
                        sum += v; squared += v*v; dot += v*reference.pattern[index]
                    }
                    let variance = squared - sum*sum/sampleCount
                    if variance > 25 * sampleCount { values[row*gridWidth+col] = dot/sqrt(variance) }
                }
            }
            for _ in 0..<4 {
                guard let index = values.indices.max(by:{ values[$0] < values[$1] }), values[index] > 0 else { break }
                let x = index % gridWidth, y = index / gridWidth
                peaks.append((values[index],CGRect(x: CGFloat(x*stride)/width,y: CGFloat(y*stride)/height,
                                                   width: CGFloat(w)/width,height: CGFloat(h)/height)))
                for row in max(0,y-h/(2*stride))...min(gridHeight-1,y+h/(2*stride)) {
                    for col in max(0,x-w/(2*stride))...min(gridWidth-1,x+w/(2*stride)) { values[row*gridWidth+col] = -1 }
                }
            }
        }
        guard let (score,box) = peaks.max(by:{ $0.0 < $1.0 }), score >= 0.78,
              hypot(box.midX-reference.box.midX,box.midY-reference.box.midY) <= 0.23 else { return nil }
        let runner = peaks.lazy.filter { intersection($0.1,box) < 0.30 }.map(\.0).max() ?? 0
        let margin = score-runner
        guard margin >= 0.075 else { return nil }
        return Match(box:box,score:score,margin:margin)
    }
}
