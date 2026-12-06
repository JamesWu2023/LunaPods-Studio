import AVFoundation
import CoreTransferable
import CoreImage
import UniformTypeIdentifiers
import UIKit
import Vision

enum ReferenceMedia: Sendable {
    case photo(Data)
    case video(ReferenceMovie)

    var kind: String { if case .video = self { return "video" }; return "photo" }

    func still() async throws -> Data {
        switch self {
        case .photo(let data): return data
        case .video(let movie): return try await movie.referenceFrame()
        }
    }
}

// The selected clip may be used for several operations. Copies are owned by the
// selection and removed once the last consumer (including the move preview) lets go.
final class ReferenceMovie: Transferable, Sendable {
    let url: URL
    let name: String

    init(url: URL, name: String) {
        self.url = url
        self.name = name
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let values = try received.file.resourceValues(forKeys: [.fileSizeKey])
            guard let size = values.fileSize, size > 0, size <= 250 * 1024 * 1024 else {
                throw ClipMotionError.unreadable
            }
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let destination = FileManager.default.temporaryDirectory.appendingPathComponent("reference-\(UUID().uuidString).\(ext)")
            do {
                try FileManager.default.copyItem(at: received.file, to: destination)
                return ReferenceMovie(url: destination, name: "Reference video")
            } catch {
                try? FileManager.default.removeItem(at: destination)
                throw error
            }
        }
    }

    func referenceFrame() async throws -> Data {
        let asset = AVURLAsset(url: url)
        let duration = (try await asset.load(.duration)).seconds
        guard duration.isFinite, duration > 0 else { throw ClipMotionError.unreadable }
        try Task.checkCancellation()
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1280, height: 1280)
        let at = CMTime(seconds: duration * 0.5, preferredTimescale: 600)
        let frame = try generator.copyCGImage(at: at, actualTime: nil)
        guard let jpeg = UIImage(cgImage: frame).jpegData(compressionQuality: 0.85) else {
            throw ClipMotionError.unreadable
        }
        return jpeg
    }
}

struct ReferenceFraming {
    let box: CGRect

    static func measure(_ still: Data) throws -> Self? {
        let image = try PortraitFrame.image(still)
        let scale = min(1, 512 / max(image.extent.width, image.extent.height))
        let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = PortraitFrame.context.createCGImage(small, from: small.extent) else { throw TravelError.photo }
        let request = VNGenerateObjectnessBasedSaliencyImageRequest()
        try VNImageRequestHandler(cgImage: cg, options: [:]).perform([request])
        let detected = request.results?.first?.salientObjects ?? []
        var boxes: [CGRect] = []
        func area(_ box: CGRect) -> CGFloat { box.width * box.height }
        for observation in detected {
            let box = observation.boundingBox
            if box.width > 0.06 && box.height > 0.06 && area(box) < 0.72 { boxes.append(box) }
        }
        boxes.sort { area($0) > area($1) }
        guard let main = boxes.first else { return nil }
        if boxes.count > 1 {
            let other = boxes[1]
            if area(other) >= area(main) * 0.55 && !main.intersects(other) { return nil }
        }
        return Self(box: main)
    }
}
