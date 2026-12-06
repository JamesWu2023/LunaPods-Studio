import Foundation

struct CaptureManifest: Codable, Sendable {
    struct File: Codable, Sendable {
        let name: String
        let bytes: Int
        let startMs: Double?

        init(_ url: URL, startMs: Double? = nil) throws {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size > 0 else { throw URLError(.cannotOpenFile) }
            name = url.lastPathComponent
            bytes = size
            self.startMs = startMs
        }
    }

    let version: Int
    let id: UUID
    let files: [File]

    static let manifestName = "capture.json"
    static let sentName = "windows-receipt.json"

    static func root() throws -> URL {
        try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Validation Captures", isDirectory: true)
    }

    static func persist(id: UUID, files: [File], folder: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(CaptureManifest(version: 1, id: id, files: files))
        try bytes.write(to: folder.appendingPathComponent(manifestName), options: .atomic)
    }

    static func send(folder: URL, to target: LocalVisionClient.Target) async throws {
        let bytes = try Data(contentsOf: folder.appendingPathComponent(manifestName))
        let manifest = try JSONDecoder().decode(CaptureManifest.self, from: bytes)
        let id = manifest.id.uuidString.lowercased()
        for item in manifest.files {
            let file = try FileHandle(forReadingFrom: folder.appendingPathComponent(item.name))
            defer { try? file.close() }
            var at = 0
            var corrections = 0
            while at < item.bytes {
                try Task.checkCancellation()
                try file.seek(toOffset: UInt64(at))
                guard let chunk = try file.read(upToCount: min(1_048_576, item.bytes - at)), !chunk.isEmpty else {
                    throw URLError(.cannotOpenFile)
                }
                let next = try await target.uploadCaptureChunk(id: id, name: item.name, total: item.bytes, at: at, data: chunk)
                guard (0...item.bytes).contains(next), next != at else { throw URLError(.cannotDecodeContentData) }
                if next != at + chunk.count {
                    corrections += 1
                    guard corrections <= 4 else { throw URLError(.cannotDecodeContentData) }
                }
                at = next
            }
        }
        let receipt = try await target.completeCapture(id: id, manifest: bytes, fileCount: manifest.files.count)
        try receipt.write(to: folder.appendingPathComponent(sentName), options: .atomic)
    }

    static func pending() -> [URL] {
        guard let directory = try? root(), let folders = try? FileManager.default.contentsOfDirectory(at: directory,
                  includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else { return [] }
        return folders.filter {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent(manifestName).path) &&
            !FileManager.default.fileExists(atPath: $0.appendingPathComponent(sentName).path)
        }
    }
}
