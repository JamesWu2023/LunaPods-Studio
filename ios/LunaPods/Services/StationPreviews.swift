import AVFoundation
import ImageIO
import UIKit

@MainActor
final class StationPreviews {
    private let thumbs = NSCache<NSURL, NSData>()
    private var loading: Set<URL> = []
    private var lastFrameAt = -Double.infinity
    private var lastFrame: Data?
    private var stream: UUID?
    private var acquiring = false

    init() { thumbs.totalCostLimit = 8 * 1024 * 1024 }

    func frame(_ preview: LunaPreviewRenderer) async -> Data? {
        let id = preview.id
        guard id != nil, preview.live else { lastFrame = nil; return nil }
        if stream != id { lastFrame = nil; lastFrameAt = -.infinity; stream = id }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastFrameAt < 0.95 { return lastFrame }
        guard !acquiring else { return nil }
        acquiring = true; lastFrameAt = now
        defer { acquiring = false }
        let bytes = try? await preview.capture(maxDimension: 720)
        guard id == preview.id, preview.live else { return nil }
        lastFrame = bytes
        return bytes
    }

    func thumbnail(url: URL, isVideo: Bool) async -> Data? {
        if let data = thumbs.object(forKey: url as NSURL) { return data as Data }
        guard loading.count < 2, loading.insert(url).inserted else { return nil }
        defer { loading.remove(url) }
        let data: Data? = await Task.detached(priority: .utility) {
            let image: CGImage?
            if isVideo {
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 320, height: 320)
                image = try? generator.copyCGImage(at: .zero, actualTime: nil)
            } else if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
                let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 320]
                image = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary)
            } else { image = nil }
            return image.flatMap { UIImage(cgImage: $0).jpegData(compressionQuality: 0.68) }
        }.value
        if let data { thumbs.setObject(data as NSData, forKey: url as NSURL, cost: data.count) }
        return data
    }
}

