import CoreGraphics
import Foundation
import ImageIO

// Three tonal bands retain separate colour casts. Sampling is local and size-bounded.
struct ReferenceGrade: Codable, Equatable {
    let dark: [Double]
    let mid: [Double]
    let light: [Double]

    var chromaScale: Double? = nil
    var band: Band? = nil

    enum Band: String, Codable, Sendable { case all, shadows, highlights }

    var valid: Bool { (0...1.6).contains(chromaScale ?? 1) && [dark, mid, light].allSatisfy { $0.count == 3 && $0.allSatisfy { $0.isFinite && abs($0) <= 0.22 } } }

    static func match(photo: Data, reference: Data, band: Band = .all) throws -> Self {
        let from = try profile(photo)
        let to = try profile(reference)
        func delta(_ band: Int) -> [Double] {
            let source = from.bands[band]
            let luminance = source[0] * 0.2126 + source[1] * 0.7152 + source[2] * 0.0722
            return (0..<3).map { channel in
                let baseline = to.chroma < 0.01 ? luminance : source[channel]
                return min(0.22, max(-0.22, (to.bands[band][channel] - baseline) * 0.75))
            }
        }
        let zero = [0.0, 0.0, 0.0]
        switch band {
        case .shadows: return .init(dark: delta(0), mid: zero, light: zero, band: .shadows)
        case .highlights: return .init(dark: zero, mid: zero, light: delta(2), band: .highlights)
        case .all:
            let scale = to.chroma < 0.01 ? 0 : from.chroma > 0.035 ? min(1.6, max(0, to.chroma / from.chroma)) : 1
            return .init(dark: delta(0), mid: delta(1), light: delta(2), chromaScale: scale)
        }
    }

    private static func profile(_ data: Data) throws -> (bands: [[Double]], chroma: Double) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw TravelError.photo }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 128]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw TravelError.photo }
        let width = cg.width, height = cg.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        try pixels.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { throw TravelError.photo }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        // Ignore uniform near-black framing bars on film stills; retain actual dark scene detail.
        func mattePixel(_ x: Int, _ y: Int) -> Bool {
            let i = (y * width + x) * 4
            return max(pixels[i], max(pixels[i+1], pixels[i+2])) <= 7
        }
        func matteRow(_ y: Int) -> Bool {
            (0..<width).filter { mattePixel($0, y) }.count * 100 >= width * 98
        }
        func matteColumn(_ x: Int) -> Bool {
            (0..<height).filter { mattePixel(x, $0) }.count * 100 >= height * 98
        }
        var borderY = 0, borderX = 0
        while borderY < height / 4 && matteRow(borderY) && matteRow(height-1-borderY) { borderY += 1 }
        while borderX < width / 4 && matteColumn(borderX) && matteColumn(width-1-borderX) { borderX += 1 }
        var chroma = 0.0
        var samples: [(Double, [Double])] = []
        for i in stride(from: 0, to: pixels.count, by: 4) where pixels[i + 3] >= 240 {
            let x = (i/4) % width, y = (i/4) / width
            guard x >= borderX, x < width-borderX, y >= borderY, y < height-borderY else { continue }
            let rgb = (0..<3).map { Double(pixels[i + $0]) / 255 }
            let luma = rgb[0] * 0.2126 + rgb[1] * 0.7152 + rgb[2] * 0.0722
            chroma += (rgb.max() ?? 0) - (rgb.min() ?? 0)
            samples.append((luma, rgb))
        }
        guard !samples.isEmpty else { throw TravelError.photo }
        samples.sort { $0.0 < $1.0 }
        let bands = [(0.08, 0.30), (0.35, 0.65), (0.70, 0.92)].map { low, high in
            let first = Int(Double(samples.count - 1) * low)
            let last = Int(Double(samples.count - 1) * high)
            var rgb = [0.0, 0.0, 0.0]
            for i in first...last { for channel in 0..<3 { rgb[channel] += samples[i].1[channel] } }
            return rgb.map { $0 / Double(last - first + 1) }
        }
        return (bands, chroma / Double(samples.count))
    }
}

