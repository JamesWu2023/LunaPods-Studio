import AVKit
import Network
import ReplayKit
import SwiftUI

struct PendingDemo: Identifiable, Equatable {
    let id: String
    let folder: URL
    let createdAt: Date
    let screenVideo: URL?
    let lunaVideo: URL?
    let sizeMB: Double

    var previewVideo: URL? { screenVideo ?? lunaVideo }
    var shortTag: String { String(id.prefix(6)).uppercased() }
}

@MainActor
final class ValidationCapture: ObservableObject {
    @Published private(set) var recording = false
    @Published private(set) var uploading = false
    @Published private(set) var message = ""
    @Published private(set) var file: URL?
    @Published private(set) var tag = ""
    @Published private(set) var markNumber = 0
    @Published private(set) var preparing = false
    @Published private(set) var demoFiles: [URL] = []
    @Published private(set) var demoQueued = false
    @Published private(set) var pendingDemos: [PendingDemo] = []

    private struct Demo {
        let folder: URL
        let preview: LunaPreviewRenderer
        let writer: LunaCaptureWriter
    }

    private var demo: Demo?
    private var destination: LocalVisionClient.Target?
    private var retryTask: Task<Void, Never>?
    private var recordingLimit: Task<Void, Never>?
    private var active = true
    private let pathMonitor = NWPathMonitor()
    private var pathChangedDuringUpload = false

    init() {
        refreshPendingDemos()
        pathMonitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor [weak self] in
                guard let self, self.active else { return }
                self.refreshPendingDemos()
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "LunaPods.CapturePath"))
    }

    func refreshPendingDemos() {
        let fm = FileManager.default
        let items: [PendingDemo] = CaptureManifest.pending().compactMap { folder in
            let id = folder.lastPathComponent
            let entries = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey, .creationDateKey])) ?? []
            let screen = entries.first { $0.lastPathComponent == "screen.mp4" }
            let luna = entries.first { $0.pathExtension.lowercased() == "mov" }
            let bytes = entries.reduce(0) { acc, u in
                acc + ((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
            let created = (try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
            return PendingDemo(id: id, folder: folder, createdAt: created, screenVideo: screen, lunaVideo: luna,
                               sizeMB: Double(bytes) / 1_048_576.0)
        }.sorted { $0.createdAt > $1.createdAt }
        pendingDemos = items
        demoQueued = !items.isEmpty
    }

    func deleteDemo(_ item: PendingDemo) {
        guard !recording, !uploading else { return }
        try? FileManager.default.removeItem(at: item.folder)
        if demoFiles.first?.deletingLastPathComponent() == item.folder { demoFiles = [] }
        refreshPendingDemos()
        message = "Deleted demo \(item.shortTag)."
    }

    func sendSingleDemo(_ item: PendingDemo, to target: LocalVisionClient.Target?) {
        guard !recording, !preparing, !uploading else { return }
        guard let dest = target ?? destination else {
            message = "Demo saved on iPhone. Pair Windows to send it."
            return
        }
        uploading = true
        message = "Sending demo \(item.shortTag) to \(dest.authority)…"
        Task {
            defer {
                uploading = false
                refreshPendingDemos()
            }
            do {
                try await CaptureManifest.send(folder: item.folder, to: dest)
                message = "Windows saved demo \(item.shortTag)."
            } catch {
                message = "Transfer failed (\(item.shortTag)): \(error.localizedDescription)"
            }
        }
    }

    deinit { pathMonitor.cancel() }

    func testWorkstationConnection(_ target: LocalVisionClient.Target?) {
        guard !recording, !preparing, !uploading else { return }
        guard let target else { message = "Pair Windows and select its capture address."; return }
        uploading = true
        message = "Testing \(target.authority)…"
        Task {
            defer {
                uploading = false
                if pathChangedDuringUpload { sendDemos() }
            }
            let start = ValidationTrace.now
            do {
                try await target.testCaptureConnection()
                let ms = Int((ValidationTrace.now - start) * 1000)
                message = "Capture gateway \(target.authority) reached in \(ms) ms."
            } catch {
                message = "\(target.authority): \(error.localizedDescription)"
            }
        }
    }

    func startDemo(preview: LunaPreviewRenderer, destination: LocalVisionClient.Target?) {
        guard !recording, !uploading, !preparing, preview.live else { return }
        let recorder = RPScreenRecorder.shared()
        guard recorder.isAvailable, !recorder.isRecording else {
            message = "Screen recording is unavailable. Stop any other screen recording and try again."
            return
        }
        self.destination = destination
        preparing = true
        message = "Starting screen recording…"
        recorder.isMicrophoneEnabled = false
        Task {
            let started = await withCheckedContinuation { (result: CheckedContinuation<Bool, Never>) in
                recorder.startRecording { error in result.resume(returning: error == nil) }
            }
            preparing = false
            guard started else {
                message = "Screen recording did not start."
                return
            }
            let origin = ValidationTrace.now
            let id = ValidationTrace.shared.begin(characterise: true, extendedDemo: true)
            do {
                let folder = try CaptureManifest.root().appendingPathComponent(id.uuidString.lowercased(), isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let writer = LunaCaptureWriter(folder: folder, origin: origin)
                demoFiles = []
                demo = Demo(folder: folder, preview: preview, writer: writer)
                preview.captureSample = { stream, sample, time, key in writer.append(sample, stream: stream, at: time, key: key) }
                beginDisplay(id)
                recordingLimit = Task {
                    try? await Task.sleep(for: .seconds(300))
                    guard !Task.isCancelled else { return }
                    stop(using: nil)
                }
            } catch {
                _ = ValidationTrace.shared.finish()
                recorder.discardRecording { }
                message = "The iPhone could not create the recording folder."
            }
        }
    }

    func start() {
        guard !recording, !uploading, !preparing else { return }
        beginDisplay(ValidationTrace.shared.begin(characterise: true))
    }

    private func beginDisplay(_ id: UUID) {
        markNumber = 0
        tag = String(id.uuidString.prefix(4))
        message = ""
        recording = true
        mark()
    }

    func mark() {
        guard recording else { return }
        markNumber += 1
        ValidationTrace.shared.record(.sync_mark, values: ["number": Double(markNumber)])
    }

    func stop(using target: LocalVisionClient.Target?) {
        guard recording, let result = ValidationTrace.shared.finish() else { return }
        recording = false
        recordingLimit?.cancel()
        recordingLimit = nil
        if let demo {
            self.demo = nil
            demo.preview.captureSample = nil
            preparing = true
            message = "Saving screen and Luna video…"
            Task { await finishDemo(demo, trace: result) }
            return
        }
        uploading = true
        message = "Saving timing log…"
        Task {
            do {
                let path = try await Task.detached(priority: .utility) { try result.save() }.value
                file = path
                await send(path, using: target)
            } catch {
                message = "The timing log could not be saved."
            }
            uploading = false
        }
    }

    func workstation(_ target: LocalVisionClient.Target?, active: Bool) {
        destination = target
        self.active = active
        retryTask?.cancel()
        retryTask = nil
        if active { refreshPendingDemos() }
    }

    private func finishDemo(_ demo: Demo, trace: ValidationTrace.Recording) async {
        let screen = demo.folder.appendingPathComponent("screen.mp4")
        async let luna = demo.writer.stop()
        let didSaveScreen = await withCheckedContinuation { (result: CheckedContinuation<Bool, Never>) in
            RPScreenRecorder.shared().stopRecording(withOutput: screen) { error in
                result.resume(returning: error == nil)
            }
        }
        let parts = await luna
        defer { preparing = false }
        var movies: [CaptureManifest.File] = []
        if didSaveScreen, let item = try? CaptureManifest.File(screen) { movies.append(item) }
        for part in parts {
            if let item = try? CaptureManifest.File(part.file, startMs: part.startMs) { movies.append(item) }
        }
        demoFiles = movies.map { demo.folder.appendingPathComponent($0.name) }
        do {
            let timing = try trace.save(in: demo.folder)
            demoFiles.append(timing)
            guard !movies.isEmpty else {
                message = "Only the timing log was saved. Neither video was available."
                return
            }
            try CaptureManifest.persist(id: trace.id, files: movies + [try CaptureManifest.File(timing)], folder: demo.folder)
            preparing = false
            refreshPendingDemos()
            message = "Demo saved on iPhone. Preview and delete bad takes before sending to Windows."
        } catch {
            message = "The available clips are on iPhone. The transfer package could not be saved."
        }
    }

    func sendDemos() {
        guard active, !recording, !preparing, !uploading else { return }
        let folders = CaptureManifest.pending()
        demoQueued = !folders.isEmpty
        guard demoQueued else { return }
        guard let destination else {
            message = "Demo saved on iPhone. Pair the Windows workstation to send it."
            return
        }
        retryTask?.cancel()
        retryTask = nil
        uploading = true
        pathChangedDuringUpload = false
        message = "Sending demo to \(destination.authority)…"
        Task {
            defer { uploading = false }
            do {
                for folder in folders { try await CaptureManifest.send(folder: folder, to: destination) }
                refreshPendingDemos()
                message = "Windows saved \(folders.count) demo(s)."
            } catch {
                refreshPendingDemos()
                message = "Demo saved on iPhone. \(destination.authority): \(error.localizedDescription)"
            }
        }
    }

    func retry(using target: LocalVisionClient.Target?) {
        guard !recording, !uploading, let file else { return }
        uploading = true
        Task { await send(file, using: target); uploading = false }
    }

    private func send(_ file: URL, using target: LocalVisionClient.Target?) async {
        guard let target else { message = "Saved on iPhone. Pair Windows to send it."; return }
        message = "Sending timing log to Windows…"
        do {
            let data = try Data(contentsOf: file)
            let count = try await target.uploadValidationTrace(data)
            message = "Windows saved \(count) timing events."
        } catch {
            message = "Saved on iPhone. \(target.authority): \(error.localizedDescription)"
        }
    }
}
