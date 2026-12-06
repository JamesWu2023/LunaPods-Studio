import Foundation

enum CameraRecording: Equatable {
    case unknown, idle, recording, busy, starting, stopping

    var label: String {
        if LP.english {
            switch self {
            case .unknown: return "Waiting for camera status"
            case .idle: return "Ready to record"
            case .recording: return "Recording"
            case .busy: return "Camera busy"
            case .starting: return "Starting recording"
            case .stopping: return "Stopping recording"
            }
        }
        switch self {
        case .unknown: return "等待录像状态"
        case .idle: return "录像待命"
        case .recording: return "录像中"
        case .busy: return "相机忙"
        case .starting: return "正在开始录像"
        case .stopping: return "正在停止录像"
        }
    }
}

enum PhotoShutterResult: Equatable, Sendable {
    case originalAcknowledged(directoryBeforeShutter: Data?), requiresPhotoMode, unknownPhotoMode, rawFormatUnconfirmed, originalUnconfirmed, unavailable
}

enum RecordingCue: Equatable {
    case started, stopped, uncertain
}

// Luna's command 15 wraps the status message in field 1. Notice 8208 sends it directly.
struct CameraFields {
    var numbers: [Int: UInt64] = [:]
    var messages: [Int: Data] = [:]
    var floats: [Int: Float] = [:]

    init?(_ data: Data) {
        guard data.count <= 64 * 1024 else { return nil }
        var i = data.startIndex
        func varint() -> UInt64? {
            var value: UInt64 = 0
            for shift in stride(from: 0, through: 63, by: 7) {
                guard i < data.endIndex else { return nil }
                let byte = data[i]
                i += 1
                if shift == 63 && byte > 1 { return nil }
                value |= UInt64(byte & 127) << shift
                if byte < 128 { return value }
            }
            return nil
        }
        while i < data.endIndex {
            guard let key = varint(), key >> 3 > 0, key >> 3 <= 0x1fff_ffff else { return nil }
            let field = Int(key >> 3)
            switch key & 7 {
            case 0:
                guard let v = varint() else { return nil }
                numbers[field] = v
            case 1:
                guard data.endIndex - i >= 8 else { return nil }
                i += 8
            case 2:
                guard let n = varint(), n <= UInt64(data.endIndex - i) else { return nil }
                messages[field] = Data(data[i..<(i + Int(n))])
                i += Int(n)
            case 5:
                guard data.endIndex - i >= 4 else { return nil }
                var bits: UInt32 = 0
                for j in 0..<4 { bits |= UInt32(data[i + j]) << (8 * j) }
                floats[field] = Float(bitPattern: bits)
                i += 4
            default: return nil
            }
        }
    }

    static func recording(_ data: Data, notification: Bool) -> CameraRecording? {
        guard var fields = CameraFields(data) else { return nil }
        if !notification {
            if let nested = fields.messages[1], let status = CameraFields(nested) { fields = status }
            else if !data.isEmpty { return nil }
        }
        if fields.messages[1] != nil || fields.floats[1] != nil { return nil }
        switch fields.numbers[1] ?? 0 {
        case 0: return .idle
        case 1: return .recording
        default: return .busy
        }
    }
}

// All methods and callbacks run on the direct connection's serial queue.
final class LunaCameraSession {
    typealias Reply = (Result<Ucd2Frame, Error>) -> Void
    typealias Send = (UInt16, Data, TimeInterval, @escaping Reply) -> Void
    enum Event {
        case preview(UUID?, String)
        case previewHint(String)
        case resetPreviewDecoder(UUID)
        case traffic(String)
        case recording(CameraRecording)
        case recordingCue(RecordingCue)
        case message(String?)
    }

    var onEvent: ((Event) -> Void)?
    var onVideo: ((UUID, Data) -> Void)?
    var onStatusTimeout: ((Error) -> Void)?
    private let now: () -> Double
    private var nextRecovery = Double.infinity
    private var recoveryCount = 0
    private var meterStart: Double?
    private var meterBytes = 0
    private var meterFrames = 0
    private(set) var lastDisplayedAt = -Double.infinity
    private var decoderRecoveryRequested = false
    private var healthySince: Double?
    private var stopping: UUID?
    private var queuedOpen = false
    private var wakeOnOpen = true
    let send: Send
    private(set) var visible = true
    private(set) var previewID: UUID?
    private(set) var lastVideoAt = -Double.infinity
    private var online = false
    private var startSent = false
    private var nextPoll = 0.0
    private var polling = false
    private var photoRequest: UUID?
    private var revision = 0
    private var session = UUID()
    private var observed: CameraRecording = .unknown
    private var lastConfirmedCaptureState: CameraRecording?
    private var outstanding: (id: UUID, target: CameraRecording, deadline: Double)?
    private var lastReported: CameraRecording?

    var isConfirmedIdle: Bool { online && outstanding == nil && observed == .idle }

    init(now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }, send: @escaping Send) {
        self.now = now
        self.send = send
    }

    func connected() {
        online = true
        if visible { openPreview() }
    }

    func disconnected() {
        if outstanding != nil || observed == .recording {
            onEvent?(.recordingCue(.uncertain))
        }
        online = false
        stopping = nil
        queuedOpen = false
        recoveryCount = 0
        session = UUID()
        outstanding = nil
        photoRequest = nil
        observed = .unknown
        lastConfirmedCaptureState = nil
        polling = false
        nextPoll = 0
        startSent = false
        invalidatePreview("")
        report()
    }

    func setVisible(_ value: Bool) {
        guard value != visible else { return }
        visible = value
        if value {
            recoveryCount = 0
            if online { openPreview() }
        } else {
            closePreview()
        }
    }

    func closePreview() {
        queuedOpen = false
        invalidatePreview("")
        guard startSent, online else { return }
        startSent = false
        let token = UUID()
        stopping = token
        send(2, Data(), 2) { [weak self] _ in
            guard let self, self.stopping == token else { return }
            self.stopping = nil
            if self.queuedOpen && self.visible && self.online { self.openPreview(wake: self.wakeOnOpen) }
        }
    }

    func retry() {
        guard online, visible else { return }
        recoveryCount = 0
        closePreview()
        openPreview()
    }

    func displayed(_ id: UUID, at time: Double) {
        guard previewID == id, time > lastDisplayedAt else { return }
        if time - lastDisplayedAt > 1 { healthySince = time }
        lastDisplayedAt = time
        decoderRecoveryRequested = false
        if let healthySince, time - healthySince >= 8 { recoveryCount = 0 }
    }

    private func maintainPreview(at time: Double) {
        guard visible, let id = previewID, time >= nextRecovery,
              time - lastDisplayedAt >= 6, outstanding == nil, photoRequest == nil else { return }
        let videoArriving = time - lastVideoAt < 2.5
        if videoArriving, !decoderRecoveryRequested {
            decoderRecoveryRequested = true
            nextRecovery = time + 4 // allow an independent picture to arrive after a local flush
            onEvent?(.resetPreviewDecoder(id))
            onEvent?(.previewHint("Video packets are arriving. Recovering the phone decoder…"))
            return
        }
        let cause = videoArriving ? "Decoder has not recovered" : "No recent video packets"
        recoveryCount = min(3, recoveryCount + 1)
        closePreview()
        openPreview(wake: false)
        onEvent?(.previewHint("\(cause). Reconnecting the viewfinder…"))
    }

    private func invalidatePreview(_ reason: String) {
        meterStart = nil
        meterFrames = 0
        meterBytes = 0
        nextRecovery = .infinity
        lastDisplayedAt = -.infinity
        decoderRecoveryRequested = false
        healthySince = nil
        previewID = nil
        lastVideoAt = -.infinity
        onEvent?(.preview(nil, reason))
    }

    private func openPreview(wake: Bool = true) {
        guard stopping == nil else {
            queuedOpen = true
            wakeOnOpen = wake
            return
        }
        queuedOpen = false
        let id = UUID()
        previewID = id
        lastVideoAt = -.infinity
        onEvent?(.preview(id, recoveryCount == 0 ? "Connected. Waiting for the first camera frame…" : "Reopening the preview stream…"))
        func startStream() {
            guard previewID == id else { return }
            startSent = true
            nextRecovery = now() + min(20, 4 * pow(2, Double(recoveryCount)))
            send(1, Data([0x10,1,0x20,0x80,0xf7,2,0x38,0x2b,0x50,0x0e,0x60,1]), 4) { [weak self] result in
                guard let self, self.previewID == id else { return }
                if case .failure = result, self.lastDisplayedAt == -.infinity {
                    self.onEvent?(.previewHint("Preview start unconfirmed. Checking for frames…"))
                }
            }
        }
        if wake {
            send(118, Data([8, 5]), 3) { [weak self] result in
                guard let self, self.previewID == id else { return }
                if case .failure = result {
                    self.onEvent?(.previewHint("Camera wake unconfirmed. Trying the video stream…"))
                }
                startStream()
            }
        } else { startStream() }
        nextPoll = 0
    }

    func receiveVideo(_ data: Data, at now: Double) {
        guard let id = previewID, startSent else { return }
        lastVideoAt = now
        if meterStart == nil { meterStart = now }
        meterBytes += data.count
        meterFrames += 1
        if let start = meterStart, now - start >= 2 {
            let duration = now - start
            onEvent?(.traffic(String(format: "%.1f fps · %.2f Mb/s", Double(meterFrames) / duration, Double(meterBytes) * 8e-6 / duration)))
            meterBytes = 0
            meterFrames = 0
            meterStart = now
        }
        onVideo?(id, data)
    }

    func observeNotice(_ data: Data) {
        guard let state = CameraFields.recording(data, notification: true) else { return }
        revision += 1
        accept(state)
    }

    func tick(at now: Double, controlBusy: Bool = false) {
        guard online, visible || outstanding != nil else { return }
        if let pending = outstanding, now >= pending.deadline {
            outstanding = nil
            observed = .unknown
            onEvent?(.recordingCue(.uncertain))
            onEvent?(.message(LP.text("录像状态待确认，请查看相机或等待读回", "Recording state is unconfirmed. Check the camera or wait for a status update.")))
            report()
        }
        maintainPreview(at: now)
        guard !polling, now >= nextPoll else { return }
        polling = true
        nextPoll = now + (outstanding != nil ? 0.5 : controlBusy ? 4.5 : 4.0)
        let generation = session
        let baseline = revision
        send(15, Data(), 2) { [weak self] result in
            guard let self, self.session == generation else { return }
            self.polling = false
            if case .failure(let error) = result { self.onStatusTimeout?(error) }
            guard self.online, self.session == generation, self.revision == baseline else { return }
            if case .success(let frame) = result,
               let state = CameraFields.recording(frame.body, notification: false) {
                self.accept(state)
            } else {
                self.observed = .unknown
                self.report()
            }
        }
    }

    func toggleRecording(at now: Double) {
        guard online, visible, photoRequest == nil, outstanding == nil,
              observed == .idle || observed == .recording else { return }
        let starting = observed == .idle
        let id = UUID()
        outstanding = (id, starting ? .recording : .idle, now + 8)
        revision += 1
        nextPoll = 0
        onEvent?(.message(nil))
        report()
        send(starting ? 4 : 5, Data(starting ? [8, 1] : [16, 1]), 6) { [weak self] result in
            guard let self, self.outstanding?.id == id else { return }
            self.nextPoll = 0
            if case .failure(let error) = result {
                self.onEvent?(.message(LP.text("录像指令未确认，正在读取相机状态（\(error.localizedDescription)）", "Recording command not acknowledged. Checking camera status (\(error.localizedDescription)).")))
            }
        }
    }

    func setRecording(_ enabled: Bool, at now: Double) {
        guard outstanding == nil else { return }
        if enabled, observed == .idle { toggleRecording(at: now) }
        else if !enabled, observed == .recording { toggleRecording(at: now) }
    }

    func takePhoto(stream: UUID, directoryRequest: Data? = nil, completion: @escaping (PhotoShutterResult) -> Void) {
        guard online, visible, startSent, previewID == stream, outstanding == nil, photoRequest == nil else {
            completion(.unavailable)
            return
        }
        guard observed == .idle else { completion(.unavailable); return }

        let id = UUID()
        photoRequest = id
        var finished = false
        var rawReady = false
        var directoryReady = directoryRequest == nil
        var shutterSent = false
        var directory: Data?
        func finish(_ outcome: PhotoShutterResult) {
            guard !finished else { return }
            finished = true
            if photoRequest == id { photoRequest = nil }
            completion(outcome)
        }
        func sendWhenReady() {
            guard !finished, !shutterSent, rawReady, directoryReady else { return }
            guard photoRequest == id, visible, previewID == stream, isConfirmedIdle else {
                finish(.unavailable)
                return
            }
            shutterSent = true
            let beforeShutter = directory
            send(3, Data(), 6) { result in
                switch result {
                case .success where self.photoRequest == id:
                    finish(.originalAcknowledged(directoryBeforeShutter: beforeShutter))
                default: finish(.originalUnconfirmed)
                }
            }
        }
        func current() -> Bool {
            !finished && photoRequest == id && online && visible && previewID == stream && isConfirmedIdle
        }
        func confirmRawFormat(canEnable: Bool) {
            let wire = LunaFilterProtocol.self
            guard current() else { finish(.unavailable); return }
            send(wire.getPhotographyOptionsCommand, wire.rawFormatRead(), 1.2) { reply in
                guard current() else { finish(.unavailable); return }
                guard let body = (try? reply.get())?.body, let format = wire.rawCaptureFormat(body) else {
                    finish(.rawFormatUnconfirmed)
                    return
                }
                switch format {
                case .includesRaw:
                    rawReady = true
                    sendWhenReady()
                case .jpegOnly where canEnable:
                    self.send(wire.setPhotographyOptionsCommand, wire.enableRawFormat(), 1.2) { result in
                        guard current() else { finish(.unavailable); return }
                        guard let ack = (try? result.get())?.body, wire.successfulTypes(from: ack).contains(wire.rawFormatOption) else {
                            finish(.rawFormatUnconfirmed)
                            return
                        }
                        confirmRawFormat(canEnable: false)
                    }
                case .jpegOnly: finish(.rawFormatUnconfirmed)
                }
            }
        }
        // Run both reads together. A pre-shutter listing can identify this DNG
        // even when the mode reply wins the race. The directory timeout still
        // releases the shutter, with automatic pairing disabled for that shot.
        if let directoryRequest {
            send(38, directoryRequest, 1.2) { result in
                guard !finished, !directoryReady else { return }
                directory = (try? result.get())?.body
                directoryReady = true
                sendWhenReady()
            }
        }
        send(LunaFilterProtocol.getOptionsCommand, LunaFilterProtocol.getModeAndResolutionRequest(), 1.5) { result in
            guard !finished else { return }
            guard self.photoRequest == id, self.visible, self.previewID == stream, self.isConfirmedIdle else {
                finish(.unavailable)
                return
            }
            guard let body = (try? result.get())?.body,
                  let mode = LunaFilterProtocol.state(from: body, filterResponse: nil)?.mode, mode != .unknown else {
                finish(.unknownPhotoMode)
                return
            }
            guard mode == .photo else {
                finish(.requiresPhotoMode)
                return
            }
            confirmRawFormat(canEnable: true)
        }
    }

    private func accept(_ state: CameraRecording) {
        let previous = lastConfirmedCaptureState
        observed = state
        if let pending = outstanding, pending.target == state {
            outstanding = nil
            onEvent?(.recordingCue(state == .recording ? .started : .stopped))
            onEvent?(.message(nil))
        } else if previous == .idle && state == .recording {
            onEvent?(.recordingCue(.started))
        } else if previous == .recording && state == .idle {
            onEvent?(.recordingCue(.stopped))
        }
        lastConfirmedCaptureState = (state == .idle || state == .recording) ? state : nil
        report()
    }

    private func report() {
        let state = outstanding.map { $0.target == .recording ? CameraRecording.starting : .stopping } ?? observed
        if state != lastReported { lastReported = state; onEvent?(.recording(state)) }
    }
}

