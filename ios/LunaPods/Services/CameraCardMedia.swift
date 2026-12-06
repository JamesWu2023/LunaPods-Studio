import CoreGraphics
import Combine
import Foundation
import UIKit

struct CameraCardItem: Identifiable, Hashable, Sendable {
    let uri: String
    let size: UInt64?
    let stamp: UInt64?
    let duration: UInt64?

    var id: String { "\(uri)|\(size.map { String($0) } ?? "unknown")|\(stamp.map { String($0) } ?? "unknown")" }
    var filename: String { (uri as NSString).lastPathComponent }
    var isVideo: Bool { uri.lowercased().hasSuffix(".mp4") }
}

struct CameraCardThumbnailPixels: Sendable {
    let width: Int
    let height: Int
    let rgba: Data
}

enum CameraCardError: LocalizedError {
    case malformedList, noFiles, unsupportedFile, invalidPath, missingSize, invalidResponse
    case wrongStatus(Int), sizeMismatch(expected: UInt64, actual: UInt64), tooLarge
    case unsafeRedirect, cancelled

    var errorDescription: String? {
        switch self {
        case .malformedList: LP.text("相机返回的 SD 卡目录无法解析。", "The camera returned an unreadable SD card list.")
        case .noFiles: LP.text("SD 卡上没有可导入的照片或视频。", "No photos or videos were found on the SD card.")
        case .unsupportedFile: LP.text("只支持 JPG 照片和 MP4 视频原片。", "Only JPG photos and MP4 original videos are supported.")
        case .invalidPath: LP.text("相机返回了不安全的文件路径。", "The camera returned an unsafe file path.")
        case .missingSize: LP.text("相机没有提供文件大小，无法验证下载完整性。", "The camera did not provide a file size, so this download cannot be verified.")
        case .invalidResponse: LP.text("相机返回了无效的缩略图或下载响应。", "The camera returned an invalid thumbnail or download response.")
        case .wrongStatus(let code): LP.text("相机下载失败（HTTP \(code)）。", "Camera download failed (HTTP \(code)).")
        case .sizeMismatch(let expected, let actual): LP.text("文件大小校验失败（应为 \(expected)，收到 \(actual) 字节）。", "File size check failed (expected \(expected), received \(actual) bytes).")
        case .tooLarge: LP.text("文件超出安全下载上限。", "The file exceeds the safe download limit.")
        case .unsafeRedirect: LP.text("相机下载尝试跳转到其他服务器，已拒绝。", "The camera download tried to redirect to another server and was blocked.")
        case .cancelled: LP.text("下载已取消。", "Download cancelled.")
        }
    }
}

/// Small, strict protobuf reader for the observed cmd 38 `FileInfo_List` shape.
enum CameraCardWire {
    static let thumbnailHeaderSize = 40
    static let maximumListBytes = 8 * 1024 * 1024
    static let maximumOriginalBytes: UInt64 = 20 * 1024 * 1024 * 1024

    static func listRequestBody() -> Data { Data([0x08, 0x03]) } // field 1: SD card

    static func extraRequestBody(path: String) throws -> Data {
        _ = try validatedPath(path)
        var body = Data([0x0a])
        appendVarint(UInt64(path.utf8.count), to: &body)
        body.append(contentsOf: path.utf8)
        body.append(contentsOf: [0x10, 0x02]) // field 2: thumbnail
        guard body.count <= 64 * 1024 else { throw CameraCardError.invalidPath }
        return body
    }

    static func parseList(_ data: Data, includingRAW: Bool = false) throws -> [CameraCardItem] {
        guard data.count <= maximumListBytes else { throw CameraCardError.malformedList }
        do {
            let envelope = try fields(data)
            guard envelope.allSatisfy({ $0.number != 1 || $0.wire == 2 }) else { throw CameraCardError.malformedList }
            let entries = envelope.filter { $0.number == 1 }
            var results: [CameraCardItem] = []
            var seen = Set<String>()
            for entry in entries {
                guard let nested = entry.bytes else { throw CameraCardError.malformedList }
                let parsedFields = try fields(nested)
                guard let rawPath = try parsedFields.first(where: { $0.number == 1 && $0.wire == 2 })?.bytes,
                      let path = String(data: rawPath, encoding: .utf8) else { continue }
                _ = try validatedPath(path)
                let ext = (path as NSString).pathExtension.lowercased()
                guard (["jpg", "jpeg", "mp4"].contains(ext) || (includingRAW && ext == "dng")),
                      seen.insert(path).inserted else { continue }
                var size: UInt64?, stamp: UInt64?, duration: UInt64?
                if let meta = try parsedFields.first(where: { $0.number == 2 && $0.wire == 2 })?.bytes {
                    for value in try Self.fields(meta) where value.wire == 0 {
                        switch value.number {
                        case 9: size = value.integer
                        case 7: stamp = value.integer
                        case 10: duration = value.integer
                        default: break
                        }
                    }
                }
                results.append(CameraCardItem(uri: path, size: size, stamp: stamp, duration: duration))
            }
            return results.sorted { ($0.stamp ?? 0) > ($1.stamp ?? 0) }
        } catch let error as CameraCardError { throw error }
        catch { throw CameraCardError.malformedList }
    }

    static func validatedPath(_ path: String) throws -> String {
        guard path.utf8.count <= 4096, path.hasPrefix("/storage_internal/DCIM/Camera01/"),
              !path.contains("\\"), !path.contains("%"), !path.contains("?"), !path.contains("#"),
              !path.split(separator: "/").contains(".."), !path.contains("//"),
              URL(string: path)?.path == path else { throw CameraCardError.invalidPath }
        let name = (path as NSString).lastPathComponent
        guard !name.isEmpty, name != ".", name != ".." else { throw CameraCardError.invalidPath }
        return path
    }

    static func originalURL(uri: String, host: String) throws -> URL {
        let path = try validatedPath(uri)
        let normalizedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedHost.isEmpty, !normalizedHost.contains("/"), !normalizedHost.contains("@") else {
            throw CameraCardError.invalidPath
        }
        var parts = URLComponents()
        parts.scheme = "http"
        parts.host = normalizedHost
        parts.path = path
        guard let url = parts.url, url.scheme == "http", url.host == normalizedHost,
              url.port == nil, url.query == nil, url.user == nil, url.password == nil else {
            throw CameraCardError.invalidPath
        }
        return url
    }

    static func validateThumbnail(_ data: Data) throws -> (width: Int, height: Int, pixels: Data) {
        guard data.count >= thumbnailHeaderSize, readUInt32(data, 0) == 1,
              UInt64(readUInt32(data, 4)) == UInt64(data.count) else { throw CameraCardError.invalidResponse }
        let width = Int(readUInt32(data, 16)), height = Int(readUInt32(data, 20))
        guard width > 0, height > 0, width % 2 == 0, height % 2 == 0,
              width <= 2048, height <= 2048,
              width.multipliedReportingOverflow(by: height).overflow == false,
              data.count - thumbnailHeaderSize == width * height * 3 / 2 else { throw CameraCardError.invalidResponse }
        return (width, height, data.subdata(in: thumbnailHeaderSize..<data.count))
    }

    static func thumbnailPixels(_ data: Data, maximumDimension: Int = 280) throws -> CameraCardThumbnailPixels {
        let (width, height, nv12) = try validateThumbnail(data)
        let scale = min(1, Double(maximumDimension) / Double(max(width, height)))
        let outputWidth = max(1, Int((Double(width) * scale).rounded()))
        let outputHeight = max(1, Int((Double(height) * scale).rounded()))
        var rgba = [UInt8](repeating: 0, count: outputWidth * outputHeight * 4)
        nv12.withUnsafeBytes { raw in
            guard let bytes = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            let uvOffset = width * height
            for y in 0..<outputHeight {
                let sourceY = min(height - 1, y * height / outputHeight)
                for x in 0..<outputWidth {
                    let sourceX = min(width - 1, x * width / outputWidth)
                    let yi = sourceY * width + sourceX
                    let uvi = uvOffset + (sourceY / 2) * width + (sourceX & ~1)
                    let yy = max(0, Int(bytes[yi]) - 16)
                    let u = Int(bytes[uvi]) - 128
                    let v = Int(bytes[uvi + 1]) - 128
                    let base = (y * outputWidth + x) * 4
                    let luminance = 298 * yy + 128
                    let red = (luminance + 459 * v) >> 8
                    let green = (luminance - 55 * u - 136 * v) >> 8
                    let blue = (luminance + 541 * u) >> 8
                    rgba[base] = channel(red)
                    rgba[base + 1] = channel(green)
                    rgba[base + 2] = channel(blue)
                    rgba[base + 3] = 255
                }
            }
        }
        return CameraCardThumbnailPixels(width: outputWidth, height: outputHeight, rgba: Data(rgba))
    }

    @MainActor
    static func thumbnailImage(_ pixels: CameraCardThumbnailPixels) throws -> UIImage {
        guard let provider = CGDataProvider(data: pixels.rgba as CFData),
              let cg = CGImage(width: pixels.width, height: pixels.height, bitsPerComponent: 8, bitsPerPixel: 32,
                               bytesPerRow: pixels.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: true,
                               intent: .defaultIntent) else { throw CameraCardError.invalidResponse }
        return UIImage(cgImage: cg)
    }

    private static func channel(_ value: Int) -> UInt8 {
        UInt8(min(255, max(0, value)))
    }

    private struct Field { let number: Int; let wire: Int; let integer: UInt64?; let bytes: Data? }
    private static func fields(_ data: Data) throws -> [Field] {
        var offset = 0, result: [Field] = []
        while offset < data.count {
            let key = try readVarint(data, &offset)
            let number = Int(key >> 3), wire = Int(key & 7)
            guard number > 0 else { throw CameraCardError.malformedList }
            switch wire {
            case 0: result.append(Field(number: number, wire: wire, integer: try readVarint(data, &offset), bytes: nil))
            case 1:
                guard offset + 8 <= data.count else { throw CameraCardError.malformedList }
                offset += 8
            case 2:
                let n = try readVarint(data, &offset)
                guard n <= UInt64(data.count - offset) else { throw CameraCardError.malformedList }
                let end = offset + Int(n)
                result.append(Field(number: number, wire: wire, integer: nil, bytes: data.subdata(in: offset..<end)))
                offset = end
            case 5:
                guard offset + 4 <= data.count else { throw CameraCardError.malformedList }
                offset += 4
            default: throw CameraCardError.malformedList
            }
        }
        return result
    }
    private static func readVarint(_ data: Data, _ offset: inout Int) throws -> UInt64 {
        var value: UInt64 = 0
        for shift in stride(from: 0, to: 70, by: 7) {
            guard offset < data.count else { throw CameraCardError.malformedList }
            let byte = data[offset]; offset += 1
            guard shift < 63 || byte <= 1 else { throw CameraCardError.malformedList }
            value |= UInt64(byte & 0x7f) << shift
            if byte & 0x80 == 0 { return value }
        }
        throw CameraCardError.malformedList
    }
    private static func appendVarint(_ value: UInt64, to data: inout Data) {
        var value = value
        repeat {
            var byte = UInt8(value & 0x7f); value >>= 7
            if value != 0 { byte |= 0x80 }
            data.append(byte)
        } while value != 0
    }
    private static func readUInt32(_ data: Data, _ offset: Int) -> UInt32 {
        data[offset..<(offset + 4)].enumerated().reduce(UInt32(0)) { $0 | (UInt32($1.element) << (8 * $1.offset)) }
    }
}

private final class CameraCardRedirectGuard: NSObject, URLSessionTaskDelegate, URLSessionDownloadDelegate, @unchecked Sendable {
    private let expectedBytes: UInt64
    private let lock = NSLock()
    private var recordedSizeViolation: CameraCardError?

    init(expectedBytes: UInt64) { self.expectedBytes = expectedBytes }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    // download(for:) returns the completed temporary URL to the caller.
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {}

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesWritten >= 0, UInt64(totalBytesWritten) > expectedBytes else { return }
        lock.lock()
        recordedSizeViolation = .sizeMismatch(expected: expectedBytes, actual: UInt64(totalBytesWritten))
        lock.unlock()
        downloadTask.cancel()
    }

    var sizeViolation: CameraCardError? {
        lock.lock()
        defer { lock.unlock() }
        return recordedSizeViolation
    }
}

enum CameraCardDownloader {
    static func download(item: CameraCardItem, host: String, resourceTimeout: TimeInterval = 60 * 60) async throws -> URL {
        guard let expected = item.size, expected > 0 else { throw CameraCardError.missingSize }
        guard expected <= CameraCardWire.maximumOriginalBytes else { throw CameraCardError.tooLarge }
        let url = try CameraCardWire.originalURL(uri: item.uri, host: host)
        let guardDelegate = CameraCardRedirectGuard(expectedBytes: expected)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = resourceTimeout
        configuration.allowsCellularAccess = false
        configuration.allowsExpensiveNetworkAccess = false
        configuration.allowsConstrainedNetworkAccess = false
        let session = URLSession(configuration: configuration, delegate: guardDelegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let downloaded: (URL, URLResponse)
        do { downloaded = try await session.download(for: URLRequest(url: url), delegate: guardDelegate) }
        catch {
            if let violation = guardDelegate.sizeViolation { throw violation }
            if Task.isCancelled { throw CameraCardError.cancelled }
            throw error
        }
        let (downloadedURL, response) = downloaded
        defer { try? FileManager.default.removeItem(at: downloadedURL) }
        guard let http = response as? HTTPURLResponse else { throw CameraCardError.invalidResponse }
        if (300...399).contains(http.statusCode) { throw CameraCardError.unsafeRedirect }
        if !(200...299).contains(http.statusCode) { throw CameraCardError.wrongStatus(http.statusCode) }
        guard http.url?.host == url.host, http.url?.scheme == "http" else { throw CameraCardError.unsafeRedirect }
        guard http.statusCode == 200 else { throw CameraCardError.wrongStatus(http.statusCode) }
        if let rawLength = http.value(forHTTPHeaderField: "Content-Length") {
            guard let length = UInt64(rawLength) else { throw CameraCardError.invalidResponse }
            guard length == expected else { throw CameraCardError.sizeMismatch(expected: expected, actual: length) }
        }
        try Task.checkCancellation()
        let values = try downloadedURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let actual = values.fileSize, actual >= 0 else { throw CameraCardError.invalidResponse }
        guard UInt64(actual) == expected else { throw CameraCardError.sizeMismatch(expected: expected, actual: UInt64(actual)) }
        let ext = (item.uri as NSString).pathExtension.lowercased()
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("luna-\(UUID().uuidString).\(ext)")
        do {
            try Task.checkCancellation()
            try FileManager.default.moveItem(at: downloadedURL, to: temp)
            return temp
        } catch {
            try? FileManager.default.removeItem(at: downloadedURL)
            try? FileManager.default.removeItem(at: temp)
            if error is CancellationError { throw CameraCardError.cancelled }
            throw error
        }
    }
}

@MainActor
final class CameraCardMedia: ObservableObject {
    @Published private(set) var refreshing = false
    private var listingID = UUID()
    @Published private(set) var files: [CameraCardItem] = []
    @Published private(set) var thumbnails: [String: UIImage] = [:]
    @Published private(set) var thumbnailLoading = Set<String>()
    @Published private(set) var downloading = false
    @Published private(set) var progress: Double = 0
    @Published var message = ""
    private var thumbnailQueue: [String] = []
    private var visible = Set<String>()
    private var thumbnailTask: Task<Void, Never>?
    private var downloadTask: Task<Void, Never>?
    private var downloadQueue: [CameraCardItem] = []
    @Published private(set) var selected = Set<String>()
    private var thumbnailGeneration = UUID()
    private var thumbnailOrder: [String] = []
    private var referenceReading = false
    private var thumbnailBytes = 0
    private let thumbnailCacheLimit = 8 * 1024 * 1024
    @Published private(set) var lastImportedSourceIDs = Set<String>()

    func refresh(model: TrackingViewModel) async {
        guard !downloading, !Task.isCancelled else { return }
        let request = UUID()
        listingID = request
        refreshing = true
        defer { if listingID == request { refreshing = false } }
        do {
            let body = try await model.cardRequest(38, CameraCardWire.listRequestBody())
            guard listingID == request, !Task.isCancelled else { return }
            files = try CameraCardWire.parseList(body)
            let currentIDs = Set(files.map(\.id))
            for id in Array(thumbnails.keys) where !currentIDs.contains(id) { removeThumbnail(id) }
            selected.formIntersection(currentIDs)
            message = LP.text("SD 卡：\(files.count) 个原片", "SD card: \(files.count) originals")
        } catch {
            guard listingID == request, !Task.isCancelled else { return }
            if let mediaError = error as? CameraCardError { message = mediaError.localizedDescription }
            else { message = LP.text("读取 SD 卡失败，请确认已连接相机 Wi-Fi 后重试。", "Could not read the SD card. Connect to the camera Wi-Fi and try again.") }
        }
    }

    func setVisible(_ item: CameraCardItem, visible: Bool, model: TrackingViewModel) {
        if visible { self.visible.insert(item.id) }
        else { self.visible.remove(item.id); thumbnailQueue.removeAll { $0 == item.id } }
        guard visible, thumbnails[item.id] == nil, !thumbnailLoading.contains(item.id),
              !thumbnailQueue.contains(item.id) else { return }
        thumbnailQueue.append(item.id)
        pumpThumbnails(model: model)
    }

    func toggle(_ item: CameraCardItem) {
        if !selected.insert(item.id).inserted { selected.remove(item.id) }
    }

    func isSelected(_ item: CameraCardItem) -> Bool { selected.contains(item.id) }
    func sourceID(for item: CameraCardItem) -> String {
        "luna:\(item.uri)|\(item.size.map { String($0) } ?? "unknown")|\(item.stamp.map { String($0) } ?? "unknown")"
    }
    func selectedFiles(library: PhoneLibrary) -> [CameraCardItem] {
        files.filter { selected.contains($0.id) && !isImported($0, library: library) }
    }
    func isImported(_ item: CameraCardItem, library: PhoneLibrary) -> Bool {
        library.items.contains { $0.sourceID == sourceID(for: item) }
    }

    func importSelected(model: TrackingViewModel, library: PhoneLibrary) {
        guard !downloading, !selectedFiles(library: library).isEmpty else { return }
        downloadQueue = selectedFiles(library: library)
        progress = 0
        downloading = true
        lastImportedSourceIDs.removeAll()
        thumbnailGeneration = UUID()
        thumbnailQueue.removeAll()
        downloadTask = Task { [weak self] in
            guard let self else { return }
            while self.thumbnailTask != nil { await self.thumbnailTask?.value }
            var imported = 0
            var failure: String?
            let items = self.downloadQueue
            for (index, item) in items.enumerated() {
                guard !Task.isCancelled else { break }
                do {
                    let url = try await Self.downloadWithCameraAccess(item: item, model: model)
                    defer { try? FileManager.default.removeItem(at: url) }
                    try Task.checkCancellation()
                    let sourceID = self.sourceID(for: item)
                    _ = try await library.importOriginal(url, sourceID: sourceID)
                    self.lastImportedSourceIDs.insert(sourceID)
                    imported += 1
                    self.progress = Double(index + 1) / Double(items.count)
                } catch is CancellationError { break }
                catch CameraCardError.cancelled { break }
                catch {
                    if Task.isCancelled { break }
                    failure = "\(item.filename): \(self.importErrorMessage(error, filename: item.filename))"
                    break
                }
            }
            if imported > 0 {
                let success = LP.text("已验证并导入 \(imported) 个原片。", "Verified and imported \(imported) original(s).")
                self.message = failure.map { "\(success) \($0)" } ?? success
            }
            else if let failure { self.message = failure }
            else if Task.isCancelled { self.message = LP.text("下载已取消。", "Download cancelled.") }
            self.downloading = false
            self.downloadQueue.removeAll()
            self.selected.subtract(items.prefix(imported).map(\.id))
            self.pumpThumbnails(model: model)
        }
    }

    func cancelDownloads() { downloadTask?.cancel() }

    func cancelObsoleteThumbnails() {
        thumbnailGeneration = UUID()
        thumbnailQueue.removeAll()
    }

    private func pumpThumbnails(model: TrackingViewModel) {
        guard !referenceReading, !downloading, thumbnailTask == nil, !thumbnailQueue.isEmpty else { return }
        let id = thumbnailQueue.removeFirst()
        guard visible.contains(id), let file = files.first(where: { $0.id == id }) else { pumpThumbnails(model: model); return }
        let generation = thumbnailGeneration
        thumbnailLoading.insert(id)
        thumbnailTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.thumbnailLoading.remove(id)
                self.thumbnailTask = nil
                self.pumpThumbnails(model: model)
            }
            do {
                let body = try CameraCardWire.extraRequestBody(path: file.uri)
                let raw = try await model.cardRequest(11, body)
                guard !Task.isCancelled, self.thumbnailGeneration == generation,
                      self.visible.contains(id) else { return }
                let pixels = try await Task.detached(priority: .utility) { try CameraCardWire.thumbnailPixels(raw) }.value
                guard !Task.isCancelled, self.thumbnailGeneration == generation, self.visible.contains(id) else { return }
                let image = try CameraCardWire.thumbnailImage(pixels)
                self.storeThumbnail(image, for: id)
            } catch { /* A failed thumbnail stays a placeholder; never fetch the original as a fallback. */ }
        }
    }

    func resumeThumbnails(model: TrackingViewModel) {
        referenceReading = false
        pumpThumbnails(model: model)
    }

    func finishThumbnailRequests() async {
        referenceReading = true
        cancelObsoleteThumbnails()
        await thumbnailTask?.value
    }

    static func downloadWithCameraAccess(item: CameraCardItem, model: TrackingViewModel) async throws -> URL {
        do {
            _ = try await model.cardRequest(118, Data([0x08, 0x01]))
            let url = try await CameraCardDownloader.download(item: item, host: model.lunaHost)
            do {
                _ = try await model.cardRequest(118, Data([0x08, 0x05]))
                return url
            } catch {
                try? FileManager.default.removeItem(at: url)
                throw error
            }
        } catch {
            // Restore live-camera mode on HTTP failure, disconnect, or cancellation too.
            _ = try? await model.cardRequest(118, Data([0x08, 0x05]))
            throw error
        }
    }

    private func storeThumbnail(_ image: UIImage, for id: String) {
        removeThumbnail(id)
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        guard cost <= thumbnailCacheLimit else { return }
        thumbnails[id] = image
        thumbnailOrder.append(id)
        thumbnailBytes += cost
        while thumbnailBytes > thumbnailCacheLimit, let oldest = thumbnailOrder.first {
            removeThumbnail(oldest)
        }
    }

    private func removeThumbnail(_ id: String) {
        if let image = thumbnails.removeValue(forKey: id) {
            thumbnailBytes -= image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        }
        thumbnailOrder.removeAll { $0 == id }
    }

    private func importErrorMessage(_ error: Error, filename: String) -> String {
        if let camera = error as? CameraCardError { return camera.localizedDescription }
        if let library = error as? PhoneLibraryError { return library.localizedDescription ?? LP.text("媒体库导入失败。", "Media library import failed.") }
        return LP.text("\(filename) 导入失败，请检查相机连接与手机可用空间。", "Could not import \(filename). Check the camera connection and available phone storage.")
    }
}
