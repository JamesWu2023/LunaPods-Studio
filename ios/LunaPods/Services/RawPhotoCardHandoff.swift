import Foundation

enum RawPhotoCardHandoff {
    struct Pair: Equatable {
        let raw: CameraCardItem
        let companion: CameraCardItem
    }

    struct Source {
        let stream: UUID
        let host: String

        @MainActor func matches(_ model: TrackingViewModel) -> Bool {
            model.controlTarget == .lunaDirect && model.lunaState == .connected &&
                model.preview.id == stream && model.lunaHost == host
        }

        @MainActor func check(_ model: TrackingViewModel) throws {
            try Task.checkCancellation()
            guard matches(model) else { throw URLError(.networkConnectionLost) }
        }
    }

    @MainActor static func list(_ model: TrackingViewModel) async throws -> [CameraCardItem] {
        let body = try await model.cardRequest(38, CameraCardWire.listRequestBody(), timeout: 1.2)
        return try CameraCardWire.parseList(body, includingRAW: true)
    }

    static func newPair(before: [CameraCardItem], after: [CameraCardItem]) throws -> Pair? {
        let known = Set(before.map(\.uri))
        let photos = after.filter { !$0.isVideo && !known.contains($0.uri) }
        let byStem = Dictionary(grouping: photos) { ($0.uri as NSString).deletingPathExtension }
        guard byStem.count <= 1 else { throw RawPhotoIssue.unmatched }
        guard let group = byStem.values.first else { return nil }
        let raw = group.filter { $0.uri.lowercased().hasSuffix(".dng") }
        let jpeg = group.filter { ["jpg", "jpeg"].contains(($0.uri as NSString).pathExtension.lowercased()) }
        guard raw.count <= 1, jpeg.count <= 1 else { throw RawPhotoIssue.unmatched }
        guard let dng = raw.first, let jpg = jpeg.first, let rawBytes = dng.size, let jpgBytes = jpg.size,
              rawBytes > 0, jpgBytes > 0 else { return nil }
        guard rawBytes <= 128 * 1024 * 1024, jpgBytes <= 24 * 1024 * 1024 else {
            throw CameraCardError.tooLarge
        }
        return Pair(raw: dng, companion: jpg)
    }

    @MainActor static func resolve(_ model: TrackingViewModel, before: [CameraCardItem], source: Source) async throws -> Pair {
        var previous: Pair?
        for _ in 0..<5 {
            try source.check(model)
            let listing = try? await list(model)
            try source.check(model)
            let pair: Pair?
            if let listing {
                pair = try newPair(before: before, after: listing)
            } else {
                pair = nil
            }
            if let candidate = pair, let confirmed = previous, candidate == confirmed { return candidate }
            previous = pair
            try await Task.sleep(nanoseconds: 350_000_000)
        }
        throw RawPhotoIssue.unmatched
    }

    @MainActor static func download(_ pair: Pair, model: TrackingViewModel, source: Source) async throws -> (raw: URL, jpeg: URL) {
        var files: [URL] = []
        var restoreNeeded = false
        do {
            try source.check(model)
            restoreNeeded = true
            _ = try await model.cardRequest(118, Data([0x08, 0x01]))
            for file in [pair.raw, pair.companion] {
                try source.check(model)
                let url = try await CameraCardDownloader.download(item: file, host: source.host, resourceTimeout: 20)
                files.append(url)
            }
            try source.check(model)
            _ = try await model.cardRequest(118, Data([0x08, 0x05]))
            restoreNeeded = false
            try source.check(model)
            return (files[0], files[1])
        } catch {
            if restoreNeeded && source.matches(model) {
                _ = try? await model.cardRequest(118, Data([0x08, 0x05]))
            }
            for file in files { try? FileManager.default.removeItem(at: file) }
            throw error
        }
    }
}
