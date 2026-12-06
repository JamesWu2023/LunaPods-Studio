import CryptoKit
import Foundation

actor ClipMotionCache {
    static let shared = ClipMotionCache(directory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
        .appendingPathComponent("ReferenceMotion/v1", isDirectory: true))

    typealias Analysis = @Sendable (URL, Double, Double?) async throws -> ClipMotionResult

    private let directory: URL?
    private let measure: Analysis
    private let maxEntries = 128

    init(directory: URL?, measure: @escaping Analysis = { url, start, length in
        try await ClipMotionAnalyzer.analyze(url: url, start: start, length: length)
    }) {
        self.directory = directory
        self.measure = measure
    }

    func analyze(url: URL, start: Double, length: Double?) async throws -> (result: ClipMotionResult, reused: Bool) {
        let entry = try entryURL(for: url, start: start, length: length)
        if let entry, let result = read(entry) {
            try Task.checkCancellation()
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: entry.path)
            return (result, true)
        }

        let result = try await measure(url, start, length)
        try Task.checkCancellation()
        if let entry, let directory {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try JSONEncoder().encode(result).write(to: entry, options: .atomic)
                prune(directory)
            } catch {
                // The measured result remains usable if iOS purges the cache or runs out of space.
            }
        }
        return (result, false)
    }

    private func entryURL(for url: URL, start: Double, length: Double?) throws -> URL? {
        guard let directory, start.isFinite, start >= 0, length.map({ $0.isFinite && (2...12).contains($0) }) ?? true else { return nil }
        do {
            let source = try FileHandle(forReadingFrom: url)
            defer { try? source.close() }
            var digest = SHA256()
            while let chunk = try source.read(upToCount: 1024 * 1024), !chunk.isEmpty {
                try Task.checkCancellation()
                digest.update(data: chunk)
            }
            let hash = digest.finalize().map { String(format: "%02x", $0) }.joined()
            let offset = (start == 0 ? 0.0 : start).bitPattern
            let span = length.map { String($0.bitPattern, radix: 16) } ?? "full"
            // Bump the directory version when the analyzer or result semantics change.
            return directory.appendingPathComponent("\(hash)-\(String(offset, radix: 16))-\(span).json")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    private func read(_ url: URL) -> ClipMotionResult? {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, size <= 16 * 1024,
              let bytes = try? Data(contentsOf: url),
              let result = try? JSONDecoder().decode(ClipMotionResult.self, from: bytes),
              (0...1).contains(result.confidence), (5...24).contains(result.sampleCount),
              result.keyframes.count == result.sampleCount, FilmMoveDirector.valid(result.keyframes) else { return nil }
        return result
    }

    private func prune(_ directory: URL) {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return }
        let entries = files.compactMap { url -> (url: URL, used: Date)? in
            guard url.pathExtension == "json", let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else { return nil }
            return (url, values.contentModificationDate ?? .distantPast)
        }
        guard entries.count > maxEntries else { return }
        for old in entries.sorted(by: { $0.used > $1.used }).dropFirst(maxEntries) {
            try? FileManager.default.removeItem(at: old.url)
        }
    }
}
