import CoreImage

enum RawPhotoRegistration {
    /// Preview and still may show different crops of the same lens. Register their edges and
    /// decline a transfer when there is no distinct match, e.g. the camera moved at the shutter.
    static func crop(of preview: CIImage, in original: CIImage, using context: CIContext) -> CGRect? {
        guard let live = Grid(preview, context), let raw = Grid(original, context) else { return nil }
        let samples = stride(from: 12, to: Grid.width - 10, by: 5).flatMap { x in
            stride(from: 9, to: Grid.height - 7, by: 4).map { y in
                (x: Double(x), y: Double(y), edge: live.edge(x: Double(x), y: Double(y), radius: 2))
            }
        }
        let energy = samples.reduce(0.0) { $0 + $1.edge.0 * $1.edge.0 + $1.edge.1 * $1.edge.1 }
        guard energy > Double(samples.count) * 30 else { return nil }
        func score(_ candidate: CGRect) -> Double {
            let w = Double(candidate.width), h = Double(candidate.height)
            let x = Double(candidate.minX) * Double(Grid.width), y = Double(candidate.minY) * Double(Grid.height)
            var correlation = 0.0, candidateEnergy = 0.0
            for sample in samples {
                let edge = raw.edge(x: x + sample.x * w, y: y + sample.y * h, radius: 2 * min(w, h))
                correlation += sample.edge.0 * edge.0 + sample.edge.1 * edge.1
                candidateEnergy += edge.0 * edge.0 + edge.1 * edge.1
            }
            return correlation / sqrt(max(1, energy * candidateEnergy))
        }
        let ratio = Double((preview.extent.width / preview.extent.height) /
                           (original.extent.width / original.extent.height))
        func candidate(_ scale: Double, _ dx: Double, _ dy: Double) -> CGRect? {
            let w = scale * min(1, ratio), h = scale * min(1, 1 / ratio)
            let x = (1 - w) / 2 + dx, y = (1 - h) / 2 + dy
            guard x >= 0, y >= 0, x + w <= 1, y + h <= 1 else { return nil }
            return CGRect(x: x, y: y, width: w, height: h)
        }
        var scores: [(CGRect, Double)] = []
        for step in 10...40 {
            for dx in [-0.06, -0.03, 0.0, 0.03, 0.06] {
                for dy in [-0.06, -0.03, 0.0, 0.03, 0.06] {
                    guard let box = candidate(Double(step) / 40, dx, dy) else { continue }
                    scores.append((box, score(box)))
                }
            }
        }
        guard var best = scores.max(by: { $0.1 < $1.1 }) else { return nil }
        let center = best.0, scale = Double(max(center.width, center.height))
        for sw in -3...3 {
            for sx in -2...2 {
                for sy in -2...2 {
                    guard let box = candidate(scale + Double(sw) * 0.006,
                                              Double(center.midX - 0.5) + Double(sx) * 0.009,
                                              Double(center.midY - 0.5) + Double(sy) * 0.009) else { continue }
                    let result = score(box)
                    if result > best.1 { best = (box, result) }
                }
            }
        }
        let alternate = scores.filter {
            abs($0.0.midX - best.0.midX) > 0.045 || abs($0.0.midY - best.0.midY) > 0.045 ||
            abs($0.0.width - best.0.width) > 0.07
        }.map(\.1).max() ?? 0
        guard best.1 >= 0.57, best.1 - alternate >= 0.09 else { return nil }
        return best.0
    }

    private struct Grid {
        static let width = 144
        static let height = 80
        let luminance: [Double]

        init?(_ image: CIImage, _ context: CIContext) {
            let area = image.extent
            guard !area.isEmpty, !area.isInfinite else { return nil }
            let transform = CGAffineTransform(translationX: -area.minX, y: -area.minY)
                .concatenating(CGAffineTransform(scaleX: CGFloat(Self.width) / area.width,
                                                y: CGFloat(Self.height) / area.height))
            var pixels = [UInt8](repeating: 0, count: Self.width * Self.height * 4)
            pixels.withUnsafeMutableBytes {
                context.render(image.transformed(by: transform), toBitmap: $0.baseAddress!,
                               rowBytes: Self.width * 4, bounds: CGRect(x: 0, y: 0, width: Self.width, height: Self.height),
                               format: .RGBA8, colorSpace: MyLookRenderer.space)
            }
            luminance = stride(from: 0, to: pixels.count, by: 4).map {
                0.213 * Double(pixels[$0]) + 0.715 * Double(pixels[$0 + 1]) + 0.072 * Double(pixels[$0 + 2])
            }
        }

        func edge(x: Double, y: Double, radius: Double) -> (Double, Double) {
            (value(x + radius, y) - value(x - radius, y), value(x, y + radius) - value(x, y - radius))
        }

        private func value(_ x: Double, _ y: Double) -> Double {
            let col = Int(x), row = Int(y)
            let u = x - Double(col), v = y - Double(row), start = row * Self.width + col
            let a = luminance[start] * (1 - u) + luminance[start + 1] * u
            let b = luminance[start + Self.width] * (1 - u) + luminance[start + Self.width + 1] * u
            return a * (1 - v) + b * v
        }
    }
}
