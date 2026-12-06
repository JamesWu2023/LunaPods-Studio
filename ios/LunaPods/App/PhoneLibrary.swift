import AVFoundation
import Combine
import CryptoKit
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers
import Vision

enum StationMediaKind: String, Codable, CaseIterable, Identifiable {
    case photo, video
    var id: String { rawValue }
}

struct StationRawCapture: Codable, Equatable {
    let digest: String
    var context: LookContext?
    var brightnessDraft: SavedBrightnessDraft? = nil
    var edition: UUID?
    var savedGrade: MyLookValues?
    var sample: LookTrainingSample?
}

struct StationPhoto: Codable, Identifiable, Equatable {
    let id: UUID
    let date: Date
    var favorite: Bool
    var kind: StationMediaKind
    var fileExtension: String
    var tags: [String]
    var suggestedTags: [String]
    var sourceID: String?
    var classificationState: String
    var rawCapture: StationRawCapture? = nil

    init(id: UUID = UUID(), date: Date = Date(), favorite: Bool = false,
         kind: StationMediaKind = .photo, fileExtension: String = "jpg", tags: [String] = [],
         suggestedTags: [String] = [], sourceID: String? = nil,
         classificationState: String = "notRequested") {
        self.id = id
        self.date = date
        self.favorite = favorite
        self.kind = kind
        self.fileExtension = fileExtension
        self.tags = tags
        self.suggestedTags = suggestedTags
        self.sourceID = sourceID
        self.classificationState = classificationState
    }

    private enum CodingKeys: String, CodingKey {
        case id, date, favorite, keep, kind, fileExtension, tags, suggestedTags, sourceID, classificationState, rawCapture
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        date = try values.decodeIfPresent(Date.self, forKey: .date) ?? .distantPast
        favorite = try values.decodeIfPresent(Bool.self, forKey: .favorite)
            ?? values.decodeIfPresent(Bool.self, forKey: .keep) ?? false
        kind = (try? values.decode(StationMediaKind.self, forKey: .kind)) ?? .photo
        fileExtension = try values.decodeIfPresent(String.self, forKey: .fileExtension) ?? "jpg"
        tags = Self.cleanedTags(try values.decodeIfPresent([String].self, forKey: .tags) ?? [])
        suggestedTags = Self.cleanedTags(try values.decodeIfPresent([String].self, forKey: .suggestedTags) ?? [])
        sourceID = try values.decodeIfPresent(String.self, forKey: .sourceID)
        classificationState = try values.decodeIfPresent(String.self, forKey: .classificationState) ?? "notRequested"
        rawCapture = try values.decodeIfPresent(StationRawCapture.self, forKey: .rawCapture)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(date, forKey: .date)
        try values.encode(favorite, forKey: .favorite)
        try values.encode(kind, forKey: .kind)
        try values.encode(fileExtension, forKey: .fileExtension)
        try values.encode(Self.cleanedTags(tags), forKey: .tags)
        try values.encode(Self.cleanedTags(suggestedTags), forKey: .suggestedTags)
        try values.encodeIfPresent(sourceID, forKey: .sourceID)
        try values.encode(classificationState, forKey: .classificationState)
        try values.encodeIfPresent(rawCapture, forKey: .rawCapture)
    }

    static func cleanedTags(_ tags: [String]) -> [String] {
        Array(Set(tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty && $0.count <= 40 })).sorted()
    }
}

struct StationAlbum: Codable, Identifiable, Equatable {
    let id: UUID
    var name: String
    var kinds: Set<String>
    var favoritesOnly: Bool
    var untaggedOnly: Bool
    var requiredTags: [String]

    init(id: UUID = UUID(), name: String, kinds: Set<String> = ["photo", "video"],
         favoritesOnly: Bool = false, untaggedOnly: Bool = false, requiredTags: [String] = []) {
        self.id = id
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.kinds = kinds.intersection(["photo", "video"])
        self.favoritesOnly = favoritesOnly
        self.untaggedOnly = untaggedOnly
        self.requiredTags = StationPhoto.cleanedTags(requiredTags)
    }

    func matches(item: StationPhoto) -> Bool {
        guard kinds.contains(item.kind.rawValue), !favoritesOnly || item.favorite,
              !untaggedOnly || item.tags.isEmpty else { return false }
        let tags = Set(StationPhoto.cleanedTags(item.tags))
        return StationPhoto.cleanedTags(requiredTags).allSatisfy(tags.contains)
    }
}

private struct PhoneLibraryArchive: Codable {
    var version = 2
    var items: [StationPhoto]
    var albums: [StationAlbum]

    init(items: [StationPhoto], albums: [StationAlbum]) {
        self.items = items
        self.albums = albums
    }

    init(from decoder: Decoder) throws {
        if var oldList = try? decoder.unkeyedContainer() {
            var oldItems: [StationPhoto] = []
            while !oldList.isAtEnd { oldItems.append(try oldList.decode(StationPhoto.self)) }
            items = oldItems
            albums = []
            return
        }
        let values = try decoder.container(keyedBy: CodingKeys.self)
        items = try values.decodeIfPresent([StationPhoto].self, forKey: .items) ?? []
        albums = try values.decodeIfPresent([StationAlbum].self, forKey: .albums) ?? []
        version = try values.decodeIfPresent(Int.self, forKey: .version) ?? 1
    }
}

@MainActor
final class PhoneLibrary: ObservableObject {
    @Published private(set) var items: [StationPhoto] = []
    @Published private(set) var albums: [StationAlbum] = []
    /// Changes only after a successful manifest commit so the workstation can avoid
    /// repeatedly serializing the entire media list while nothing has changed.
    @Published private(set) var revision = UUID()
    @Published var message = ""
    @Published var automaticTagSuggestions = false

    private let directory: URL
    private var readable = true
    private var manifest: URL { directory.appendingPathComponent("library.json") }
    private var oldManifest: URL { directory.appendingPathComponent("photos.json") }
    private var preferences: URL { directory.appendingPathComponent("preferences.json") }

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PocketStudio", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
            let storedManifest = FileManager.default.fileExists(atPath: manifest.path) ? manifest : oldManifest
            if FileManager.default.fileExists(atPath: storedManifest.path) {
                let archive = try JSONDecoder().decode(PhoneLibraryArchive.self, from: Data(contentsOf: storedManifest))
                items = archive.items
                albums = archive.albums
            }
            if let data = try? Data(contentsOf: preferences),
               let values = try? JSONDecoder().decode([String: Bool].self, from: data) {
                automaticTagSuggestions = values["automaticTagSuggestions"] ?? false
            }
        } catch {
            readable = false
            message = LP.text("无法打开本机媒体清单。为保护现有文件，已停用写入。", "Could not read the media library. Writing is disabled to protect existing files.")
        }
    }

    func url(_ id: UUID) -> URL {
        let ext = items.first(where: { $0.id == id })?.fileExtension ?? "jpg"
        return directory.appendingPathComponent(id.uuidString).appendingPathExtension(ext)
    }

    func displayURL(_ item: StationPhoto) -> URL {
        guard let edition = item.rawCapture?.edition else { return url(item.id) }
        return editionURL(item.id, edition)
    }

    var lookSamples: [LookTrainingSample] { items.compactMap { $0.rawCapture?.sample } }

    func rawFiles(_ id: UUID) -> (raw: URL, jpeg: URL)? {
        guard items.contains(where: { $0.id == id && $0.rawCapture != nil }) else { return nil }
        return (rawURL(id), url(id))
    }

    func sampleItem(_ sourceID: String) -> StationPhoto? {
        items.first { $0.rawCapture?.digest == sourceID }
    }

    private func rawURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).dng")
    }

    private func editionURL(_ id: UUID, _ edition: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString)-\(edition.uuidString).jpg")
    }

    func brightnessDraft(context: LookContext?, captureDate: Date) -> SavedBrightnessDraft? {
        guard let context else { return nil }
        let votes: [(date: Date, ev: Double)] = items.compactMap { item in
            guard let raw = item.rawCapture, raw.context == context,
                  raw.edition != nil, let ev = raw.brightnessDraft?.correctedEV else { return nil }
            return (item.date, ev)
        }
        return SavedBrightnessDraft(firstEV: SavedBrightnessDraft.estimate(votes, before: captureDate))
    }

    func registerCapture(raw: URL, companion: URL, captureDate: Date) async throws -> StationPhoto {
        guard readable else { throw PhoneLibraryError.unavailable }
        let digest = try await Task.detached(priority: .utility) { try Self.rawDigest(raw) }.value
        try Task.checkCancellation()
        if let existing = sampleItem(digest) { return existing }
        guard importingSourceIDs.insert(digest).inserted else { throw PhoneLibraryError.duplicateImport }
        defer { importingSourceIDs.remove(digest) }
        var item = StationPhoto(date: captureDate, sourceID: "luna-raw:\(digest)", classificationState: "noSuggestions")
        item.rawCapture = StationRawCapture(digest: digest, context: nil)
        let rawTarget = rawURL(item.id)
        let jpegTarget = url(item.id)
        let copy = Task.detached(priority: .utility) {
            try Self.copyOriginal(from: raw, to: rawTarget)
            try Self.copyOriginal(from: companion, to: jpegTarget)
        }
        do {
            try await withTaskCancellationHandler(operation: { try await copy.value }, onCancel: { copy.cancel() })
            try Task.checkCancellation()
            try commit(items: [item] + items, albums: albums)
        } catch {
            try? FileManager.default.removeItem(at: rawTarget)
            try? FileManager.default.removeItem(at: jpegTarget)
            throw error
        }
        return item
    }

    func classifyCapture(_ id: UUID, context: LookContext?, allowDraft: Bool) throws -> StationPhoto {
        guard let index = items.firstIndex(where: { $0.id == id }), var raw = items[index].rawCapture else {
            throw PhoneLibraryError.missingFile
        }
        // A reopened or already-edited photo keeps its original context and first draft.
        guard let context, raw.context == nil, raw.edition == nil else { return items[index] }
        raw.context = context
        raw.brightnessDraft = allowDraft ? brightnessDraft(context: context, captureDate: items[index].date) : nil
        var next = items
        next[index].rawCapture = raw
        next[index].tags = StationPhoto.cleanedTags(next[index].tags + [context.libraryTag])
        next[index].classificationState = "accepted"
        try commit(items: next, albums: albums)
        return next[index]
    }

    func confirmCapture(_ id: UUID, jpeg: Data, grade: MyLookValues, reusable: MyLookValues?, brightnessDraft: SavedBrightnessDraft? = nil) throws -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }),
              var raw = items[index].rawCapture, FileManager.default.fileExists(atPath: rawURL(id).path) else {
            throw PhoneLibraryError.missingFile
        }
        let former = raw.edition
        let edition = UUID()
        let destination = editionURL(id, edition)
        raw.edition = edition
        raw.savedGrade = grade
        raw.brightnessDraft = brightnessDraft
        raw.sample = nil
        if let context = raw.context, let reusable {
            let sample = LookTrainingSample(sourceID: raw.digest, scope: context.scope, light: context.light,
                                            grade: reusable, family: context.family)
            if sample.valid { raw.sample = sample }
        }
        var next = items
        next[index].rawCapture = raw
        do {
            try jpeg.write(to: destination, options: .atomic)
            try commit(items: next, albums: albums)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        if let former { try? FileManager.default.removeItem(at: editionURL(id, former)) }
        return raw.sample != nil
    }

    private nonisolated static func rawDigest(_ file: URL) throws -> String {
        let source = try FileHandle(forReadingFrom: file)
        defer { try? source.close() }
        var hash = SHA256()
        while let bytes = try source.read(upToCount: 1024 * 1024), !bytes.isEmpty {
            try Task.checkCancellation()
            hash.update(data: bytes)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private var importingSourceIDs = Set<String>()

    @discardableResult
    func importOriginal(_ sourceURL: URL, sourceID: String) async throws -> StationPhoto {
        guard readable else { throw PhoneLibraryError.unavailable }
        let safeSourceID = sourceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !safeSourceID.isEmpty, safeSourceID.count <= 512 else { throw PhoneLibraryError.invalidSource }
        if let existing = items.first(where: { $0.sourceID == safeSourceID }) { return existing }
        guard importingSourceIDs.insert(safeSourceID).inserted else { throw PhoneLibraryError.duplicateImport }
        defer { importingSourceIDs.remove(safeSourceID) }

        let ext = sourceURL.pathExtension.lowercased()
        let kind: StationMediaKind
        if ["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff"].contains(ext) { kind = .photo }
        else if ["mov", "mp4", "m4v", "mpg", "mpeg", "avi"].contains(ext) { kind = .video }
        else { throw PhoneLibraryError.unsupportedType }
        guard FileManager.default.fileExists(atPath: sourceURL.path),
              (try? sourceURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw PhoneLibraryError.missingFile
        }

        let item = StationPhoto(kind: kind, fileExtension: ext == "jpeg" ? "jpg" : ext,
                                sourceID: safeSourceID,
                                classificationState: automaticTagSuggestions ? "pending" : "notRequested")
        let destination = url(for: item)
        let staged = directory.appendingPathComponent(".\(item.id.uuidString).partial")
        do {
            let copy = Task.detached(priority: .utility) {
                try Self.copyOriginal(from: sourceURL, to: staged)
            }
            try await withTaskCancellationHandler(operation: { try await copy.value }, onCancel: { copy.cancel() })
            try Task.checkCancellation()
            try FileManager.default.moveItem(at: staged, to: destination)
            try commit(items: [item] + items, albums: albums)
        } catch {
            try? FileManager.default.removeItem(at: staged)
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        if automaticTagSuggestions { requestSuggestions(for: item) }
        return item
    }

    private nonisolated static func copyOriginal(from source: URL, to staging: URL) throws {
        guard FileManager.default.createFile(atPath: staging.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: staging)
        defer { try? output.close() }
        while true {
            try Task.checkCancellation()
            guard let data = try input.read(upToCount: 1024 * 1024), !data.isEmpty else { break }
            try output.write(contentsOf: data)
        }
    }

    func keep(_ jpeg: Data) throws {
        guard readable, jpeg.starts(with: [255, 216]), UIImage(data: jpeg) != nil else { throw TravelError.photo }
        let item = StationPhoto(fileExtension: "jpg")
        try write(jpeg, as: item)
    }

    func toggleFavorite(_ id: UUID) {
        var copy = items
        guard let index = copy.firstIndex(where: { $0.id == id }) else { return }
        copy[index].favorite.toggle()
        commitOrReport(items: copy, albums: albums)
    }

    func setTags(_ tags: [String], for id: UUID) {
        var copy = items
        guard let index = copy.firstIndex(where: { $0.id == id }) else { return }
        copy[index].tags = StationPhoto.cleanedTags(tags)
        commitOrReport(items: copy, albums: albums)
    }

    func acceptSuggestions(for id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        setTags(item.tags + item.suggestedTags, for: id)
        updateClassification(for: id, state: "accepted")
    }

    func requestSuggestions(for id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        requestSuggestions(for: item)
    }

    func saveAlbum(_ album: StationAlbum) throws {
        guard readable else { throw PhoneLibraryError.unavailable }
        let name = album.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 48 else { throw PhoneLibraryError.invalidAlbumName }
        var copy = albums
        let value = StationAlbum(id: album.id, name: name, kinds: album.kinds,
                                 favoritesOnly: album.favoritesOnly, untaggedOnly: album.untaggedOnly,
                                 requiredTags: album.requiredTags)
        if let index = copy.firstIndex(where: { $0.id == album.id }) { copy[index] = value }
        else if let index = copy.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) { copy[index] = value }
        else { copy.insert(value, at: 0) }
        try commit(items: items, albums: copy)
    }

    func deleteAlbum(_ id: UUID) {
        commitOrReport(items: items, albums: albums.filter { $0.id != id })
    }

    func setAutomaticTagSuggestions(_ enabled: Bool) {
        automaticTagSuggestions = enabled
        do {
            try JSONEncoder().encode(["automaticTagSuggestions": enabled]).write(to: preferences, options: .atomic)
        } catch {
            message = LP.text("无法保存分类设置。", "Could not save the classification setting.")
        }
    }

    private func write(_ data: Data, as item: StationPhoto) throws {
        guard readable else { throw PhoneLibraryError.unavailable }
        let destination = url(for: item)
        try data.write(to: destination, options: .atomic)
        do { try commit(items: [item] + items, albums: albums) }
        catch { try? FileManager.default.removeItem(at: destination); throw error }
    }

    private func url(for item: StationPhoto) -> URL {
        directory.appendingPathComponent(item.id.uuidString).appendingPathExtension(item.fileExtension)
    }

    private func commitOrReport(items: [StationPhoto], albums: [StationAlbum]) {
        do { try commit(items: items, albums: albums) }
        catch { message = error.localizedDescription }
    }

    private func commit(items nextItems: [StationPhoto], albums nextAlbums: [StationAlbum]) throws {
        guard readable else { throw PhoneLibraryError.unavailable }
        let archive = PhoneLibraryArchive(items: nextItems, albums: nextAlbums)
        let data = try JSONEncoder().encode(archive)
        try data.write(to: manifest, options: .atomic)
        items = nextItems
        albums = nextAlbums
        revision = UUID()
        if FileManager.default.fileExists(atPath: oldManifest.path) {
            try? FileManager.default.removeItem(at: oldManifest)
        }
    }

    private func requestSuggestions(for item: StationPhoto) {
        updateClassification(for: item.id, state: "processing")
        let assetURL = url(item.id)
        Task.detached(priority: .utility) { [weak self] in
            let result = Result { try Self.suggestions(from: assetURL, kind: item.kind) }
            await MainActor.run { self?.finishSuggestions(result, for: item.id) }
        }
    }

    private func finishSuggestions(_ result: Result<[String], Error>, for id: UUID) {
        guard var item = items.first(where: { $0.id == id }) else { return }
        switch result {
        case .success(let tags) where !tags.isEmpty:
            item.suggestedTags = tags
            item.classificationState = "suggested"
        case .success:
            item.suggestedTags = []
            item.classificationState = "noSuggestions"
        case .failure:
            item.suggestedTags = []
            item.classificationState = "failed"
            message = LP.text("无法分析这项素材。仍可手动添加标签。", "Could not analyse this item. You can still add tags manually.")
        }
        var copy = items
        if let index = copy.firstIndex(where: { $0.id == id }) { copy[index] = item }
        commitOrReport(items: copy, albums: albums)
    }

    private func updateClassification(for id: UUID, state: String) {
        var copy = items
        guard let index = copy.firstIndex(where: { $0.id == id }) else { return }
        copy[index].classificationState = state
        commitOrReport(items: copy, albums: albums)
    }

    private nonisolated static func suggestions(from url: URL, kind: StationMediaKind) throws -> [String] {
        let image: CGImage
        if kind == .video {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 640, height: 640)
            image = try generator.copyCGImage(at: CMTime(seconds: 0, preferredTimescale: 600), actualTime: nil)
        } else {
            let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                           kCGImageSourceCreateThumbnailWithTransform: true,
                           kCGImageSourceThumbnailMaxPixelSize: 1024] as CFDictionary
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else {
                throw PhoneLibraryError.cannotAnalyse
            }
            image = thumbnail
        }
        let request = VNClassifyImageRequest()
        try VNImageRequestHandler(cgImage: image).perform([request])
        let labels = request.results?.prefix(6).filter { $0.confidence >= 0.12 }.map { $0.identifier.lowercased() } ?? []
        return StationPhoto.cleanedTags(labels.compactMap { label in
            if ["person", "people", "portrait", "face", "crowd", "human"].contains(where: label.contains) { return "people" }
            if ["dog", "cat", "bird", "animal", "pet", "horse"].contains(where: label.contains) { return "pets" }
            if ["car", "vehicle", "bus", "train", "bicycle", "motorcycle", "aircraft", "boat"].contains(where: label.contains) { return "transport" }
            if ["food", "dish", "meal", "fruit", "vegetable", "dessert", "drink"].contains(where: label.contains) { return "food" }
            if ["building", "architecture", "house", "bridge", "tower", "monument", "castle", "church"].contains(where: label.contains) { return "architecture" }
            if ["mountain", "beach", "forest", "tree", "flower", "landscape", "river", "lake", "waterfall", "ocean"].contains(where: label.contains) { return "nature" }
            if ["document", "text", "book", "paper", "letter", "menu"].contains(where: label.contains) { return "documents" }
            if ["room", "interior", "kitchen", "bedroom", "office", "indoors"].contains(where: label.contains) { return "indoors" }
            return nil
        })
    }
}

enum PhoneLibraryError: LocalizedError {
    case unavailable, invalidSource, unsupportedType, missingFile, invalidAlbumName, cannotAnalyse, duplicateImport
    var errorDescription: String? {
        switch self {
        case .unavailable: LP.text("本机媒体库不可用。", "The on-device media library is unavailable.")
        case .invalidSource: LP.text("素材来源标识无效。", "The media source identifier is invalid.")
        case .unsupportedType: LP.text("只支持导入照片和常见视频文件。", "Import a photo or a supported video file.")
        case .missingFile: LP.text("找不到要导入的素材文件。", "The media file to import could not be found.")
        case .invalidAlbumName: LP.text("相册名称需为 1 到 48 个字符。", "Album names must be 1 to 48 characters.")
        case .cannotAnalyse: LP.text("无法读取素材以生成标签建议。", "This item could not be read to suggest tags.")
        case .duplicateImport: LP.text("此素材正在导入，请稍后重试。", "This item is already being imported. Try again shortly.")
        }
    }
}
