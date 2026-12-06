import Foundation
import Network

final class LunaDirectService {
    var onState: ((LunaConnectionState) -> Void)?
    var onMetrics: ((LunaControlMetrics) -> Void)?
    var onRawNotification: ((String) -> Void)?
    var onTrackingInterrupted: ((UUID, String) -> Void)?
    var onRecenterReady: ((UUID) -> Void)?
    var onCameraEvent: ((LunaCameraSession.Event) -> Void)?
    var onCameraVideo: ((UUID, Data, UInt64?) -> Void)?
    private var interruptedFlip: (() -> Void)?
    var onSubject: ((UUID, UInt64?, LunaDeepTrack.Event) -> Void)?
    private var videoTime: UInt64?
    private var subjectID: UUID?
    private var subjectStream: UUID?
    private var subjectTime: UInt64 = 0
    private var subjectAcknowledged = false
    private var subjectObserved = false
    private var subjectSearching = false
    private var subjectHeartbeat = 0.0
    private var pendingSubject: (id: UUID, stream: UUID, time: UInt64, box: CGRect)?
    private var cancelRequired = false
    private var cancellingSubject = false
    private lazy var camera: LunaCameraSession = {
        let session = LunaCameraSession { [unowned self] code, body, timeout, reply in
            self.sendRequestLocked(timeoutSeconds: timeout, { seq, id in
                LunaUcd2Protocol.fileCommand(sequence: seq, command: code, requestID: id, body: body)
            }, completion: reply)
        }
        session.onEvent = { [weak self] event in
            guard let self else { return }
            if case .recordingCue(let cue) = event, self.shot.state.shutter != .off {
                if self.canReadShotPosition { self.shot.captureEdge(cue) }
                else { self.shot.cancel(LP.text("无法读取机位，请重新示范", "Position unavailable. Teach the move again.")) }
            }
            self.onCameraEvent?(event)
        }
        session.onStatusTimeout = { [weak self] error in
            self?.noteStatusFailureLocked(error)
        }
        session.onVideo = { [weak self] id, data in self?.onCameraVideo?(id, data, self?.videoTime) }
        return session
    }()
    var onShotStatus: ((ShotStatus) -> Void)?
    private lazy var shot: ShotMotion = {
        let motion = ShotMotion(now: Self.now, send: { [weak self] body, reply in
            guard let self else { reply(nil); return }
            self.sendRequestLocked(timeoutSeconds: 0.7, { seq, id in
                LunaUcd2Protocol.fileCommand(sequence: seq, command: LunaUcd2Protocol.gimbalCommand,
                                              requestID: id, body: body)
            }, completion: { result in reply((try? result.get())?.body) })
        }, sendCamera: { [weak self] command, body, reply in
            guard let self else { reply(nil); return }
            self.sendRequestLocked(timeoutSeconds: 0.7, { seq, id in
                LunaUcd2Protocol.fileCommand(sequence: seq, command: command, requestID: id, body: body)
            }, completion: { result in reply((try? result.get())?.body) })
        })
        motion.changed = { [weak self] in self?.onShotStatus?($0) }
        motion.brake = { [weak self] in self?.requestStopLocked(force: true) }
        return motion
    }()

    private var shotReady: Bool {
        !subjectBusy && canReadShotPosition && camera.previewID != nil && Self.now() - camera.lastVideoAt < 1
    }

    private var canReadShotPosition: Bool {
        connected && !disconnectRequested && pathCheck == nil && brakeAttempts == 0 && camera.visible && !limits.anyActive && !recenterInFlight &&
        !recenterQueue.hasPending && Self.now() >= recenterUntil
    }

    func armShutterMarks() {
        queue.async {
            guard self.shotReady, self.camera.isConfirmedIdle else { return }
            self.shot.armShutter()
        }
    }

    func markShot(start: Bool) {
        queue.async {
            guard self.shotReady else { return }
            guard self.shot.state.shutter == .off else { return }
            self.shot.mark(start: start)
        }
    }

    private var playbackTicket: UUID?
    private func afterSubjectRelease(submitted: @escaping () -> Void, perform: @escaping () -> Void) {
        queue.async {
            let ticket = UUID()
            self.playbackTicket = ticket
            let deadline = Self.now() + 1.6
            func attempt() {
                guard self.playbackTicket == ticket, self.connected, self.camera.visible, !self.disconnectRequested else { submitted(); return }
                if self.cancellingSubject, Self.now() < deadline {
                    self.queue.asyncAfter(deadline: .now() + 0.04) { attempt() }
                    return
                }
                self.playbackTicket = nil
                perform()
            }
            attempt()
        }
    }

    func playShot(seconds: Double, submitted: @escaping () -> Void) {
        afterSubjectRelease(submitted: submitted) {
            defer { submitted() }
            guard self.shotReady, self.trackingSessionID == nil else { return }
            self.releaseStickLocked()
            self.shot.play(seconds: seconds)
            self.startControlTimerLocked()
        }
    }

    func playReference(_ frames: [ClipKeyframe], submitted: @escaping () -> Void) {
        afterSubjectRelease(submitted: submitted) {
            defer { submitted() }
            guard self.shotReady, self.trackingSessionID == nil else { return }
            self.releaseStickLocked()
            self.shot.playReference(frames)
            self.startControlTimerLocked()
        }
    }

    func cancelShot() {
        queue.async { self.playbackTicket = nil; self.shot.cancel(LP.text("运镜已停止", "Move stopped")) }
    }

    private var subjectBusy: Bool { subjectID != nil || pendingSubject != nil || cancelRequired }

    func startSubject(id: UUID, stream: UUID, time: UInt64, box: CGRect) {
        queue.async {
            self.stopSubjectLocked()
            self.pendingSubject = (id, stream, time, box)
            self.serviceSubject(at: Self.now())
        }
    }

    func stopSubject(_ id: UUID) {
        queue.async {
            if self.subjectID == id || self.pendingSubject?.id == id { self.stopSubjectLocked() }
        }
    }

    private func subjectRequest(_ code: UInt16, _ body: Data, completion: @escaping (Result<Ucd2Frame, Error>) -> Void) {
        sendRequestLocked(timeoutSeconds: 1.5, { seq, id in
            LunaUcd2Protocol.fileCommand(sequence: seq, command: code, requestID: id, body: body)
        }, completion: completion)
    }

    private func stopSubjectLocked(_ reason: String? = nil) {
        if let id = pendingSubject?.id ?? subjectID, let reason { onSubject?(id, nil, .failed(reason)) }
        pendingSubject = nil
        if subjectID != nil { cancelRequired = true }
        subjectID = nil
        subjectStream = nil
        guard connected, cancelRequired, !cancellingSubject else { return }
        cancellingSubject = true
        subjectRequest(238, Data()) { [weak self] result in
            guard let self else { return }
            self.cancellingSubject = false
            switch result {
            case .success:
                self.cancelRequired = false
                self.drainUrgentActionsLocked()
            case .failure(let error): self.failLocked(error, stage: "Stop camera tracking")
            }
        }
    }

    func composeSubject(id: UUID, rect: CGRect, time: UInt64, completion: @escaping (Bool) -> Void) {
        queue.async {
            let now = Self.now()
            guard self.subjectID == id, self.subjectStream == self.camera.previewID,
                  self.subjectAcknowledged, self.subjectObserved, !self.subjectSearching,
                  now - self.camera.lastVideoAt < 0.45, now - self.subjectHeartbeat < 0.45,
                  let latest = self.videoTime, latest >= time, LunaDeepTrack.framesAligned(latest, time),
                  LunaDeepTrack.framesAligned(time, self.subjectTime),
                  let body = LunaDeepTrack.rectangle(rect) else { completion(false); return }
            self.subjectRequest(244, body) { result in
                if case .success = result, self.subjectID == id { completion(true) } else { completion(false) }
            }
        }
    }

    private func serviceSubject(at now: Double) {
        if let pending = pendingSubject, !cancelRequired {
            guard connected, !disconnectRequested, pathCheck == nil, brakeAttempts == 0, camera.previewID == pending.stream,
                  camera.visible, !limits.anyActive, trackingSessionID == nil, !shot.state.running,
                  !recenterInFlight, !recenterQueue.hasPending, now >= recenterUntil,
                  let current = videoTime, current >= pending.time, current - pending.time <= 750,
                  now - camera.lastVideoAt < 0.45, let body = LunaDeepTrack.rectangle(pending.box) else {
                stopSubjectLocked("The selection expired. Double-tap the subject again.")
                return
            }
            guard !commandInFlight, !stopRequested, stick.id == nil, manualBrakeUntil == 0 else { return }
            pendingSubject = nil
            subjectID = pending.id
            subjectStream = pending.stream
            subjectTime = pending.time
            subjectHeartbeat = now
            subjectObserved = false
            subjectSearching = false
            subjectAcknowledged = false
            subjectRequest(237, body) { [weak self] result in
                guard let self, self.subjectID == pending.id else { return }
                switch result {
                case .success:
                    self.subjectTime = max(self.subjectTime, self.videoTime ?? 0)
                    self.subjectAcknowledged = true
                case .failure: self.stopSubjectLocked("Camera did not confirm Deep Track. Double-tap to retry.")
                }
            }
        }
        guard subjectID != nil else { return }
        let freshVideo = now - camera.lastVideoAt <= 1
        let recentFeedback = now - subjectHeartbeat <= 2.5
        // A short media gap can coexist with an active camera-native track. Only
        // advancing observations for this stream can stand in for missing video.
        let nativeTrackAlive = subjectAcknowledged && subjectObserved && recentFeedback
        let cameraSearching = freshVideo && subjectSearching && now - lastControlReplyAt < 8
        if subjectStream != camera.previewID || (!freshVideo && !nativeTrackAlive) ||
            (!recentFeedback && !cameraSearching) {
            stopSubjectLocked("Camera tracking feedback interrupted. Double-tap to select again.")
        }
    }

    private var stick = ManualStick()
    private var manualBrakeUntil = 0.0
    private var waitingForGreeting = false

    func setViewfinderVisible(_ visible: Bool) {
        queue.async {
            if !visible { self.playbackTicket = nil; self.stopSubjectLocked(); self.shot.cancel(); self.releaseStickLocked() }
            self.camera.setVisible(visible)
        }
    }

    func previewDisplayed(_ id: UUID, at time: Double) {
        queue.async { self.camera.displayed(id, at: time) }
    }

    func retryPreview() {
        queue.async {
            self.releaseStickLocked()
            self.shot.cancel()
            self.stopSubjectLocked("Preview restarted. Choose the subject again.")
            self.camera.retry()
        }
    }

    func toggleRecording() { queue.async { if self.shot.state.shutter == .off { self.camera.toggleRecording(at: Self.now()) } } }
    func setRecording(_ enabled: Bool) {
        queue.async { if self.shot.state.shutter == .off { self.camera.setRecording(enabled, at: Self.now()) } }
    }

    func cardRequest(_ code: UInt16, body: Data, timeout: Double = 5) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard self.connected, !self.disconnectRequested else { continuation.resume(throwing: DirectError.closed); return }
                var completed = false
                func finish(_ result: Result<Data, Error>) {
                    guard !completed else { return }
                    completed = true
                    continuation.resume(with: result)
                }
                self.sendRequestLocked(timeoutSeconds: timeout, onDisconnect: {
                    finish(.failure(DirectError.closed))
                }, { seq, id in
                    LunaUcd2Protocol.fileCommand(sequence: seq, command: code, requestID: id, body: body)
                }) { result in finish(result.map(\.body)) }
                // Disconnect clears the shared pending-request table.
                self.queue.asyncAfter(deadline: .now() + timeout + 0.2) { finish(.failure(DirectError.timeout)) }
            }
        }
    }
    private var reversedScreenPan = false

    func flip(stream: UUID) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                let end = Self.now() + 1
                func attempt() {
                    guard self.connected, !self.disconnectRequested, self.pathCheck == nil, self.brakeAttempts == 0, self.camera.visible, self.camera.previewID == stream,
                          Self.now() - self.camera.lastVideoAt < 0.5, !self.shot.state.running, !self.limits.anyActive,
                          self.trackingSessionID == nil, self.subjectID == nil, self.pendingSubject == nil,
                          self.stick.id == nil, !self.recenterInFlight, !self.recenterQueue.hasPending else {
                        continuation.resume(throwing: DirectError.rejected); return
                    }
                    if self.commandInFlight || self.stopRequested || self.cancelRequired || self.manualBrakeUntil != 0 {
                        guard Self.now() < end else { continuation.resume(throwing: DirectError.timeout); return }
                        self.queue.asyncAfter(deadline: .now() + 0.04) { attempt() }
                        return
                    }
                    self.commandInFlight = true
                    self.interruptedFlip = { continuation.resume(throwing: DirectError.closed) }
                    self.subjectRequest(226, Data([8, 3])) { result in
                        if case .success = result { self.reversedScreenPan.toggle() }
                        self.interruptedFlip = nil
                        self.commandInFlight = false
                        self.drainUrgentActionsLocked()
                        continuation.resume(with: result.map { _ in () })
                    }
                }
                attempt()
            }
        }
    }

    func takePhoto(stream: UUID, directoryRequest: Data? = nil) async -> PhotoShutterResult {
        await withCheckedContinuation { reply in
            queue.async {
                self.camera.takePhoto(stream: stream, directoryRequest: directoryRequest) { result in
                    reply.resume(returning: result)
                }
            }
        }
    }

    func updateStick(id: UUID, previewID: UUID, command: GimbalCommand, began: Bool, sampledAt: Double) {
        queue.async {
            let now = Self.now()
            guard self.subjectID == nil, self.pendingSubject == nil, !self.shot.state.running, self.connected, !self.disconnectRequested, self.camera.previewID == previewID,
                  self.trackingSessionID == nil, !self.recenterInFlight, !self.recenterQueue.hasPending, now >= self.recenterUntil,
                  now - self.camera.lastVideoAt < 1, now - sampledAt < ManualStick.lease else { return }
            let directed = GimbalCommand(horizontal: self.reversedScreenPan ? -command.horizontal : command.horizontal, vertical: command.vertical)
            self.stick.update(id: id, command: directed, began: began, at: sampledAt)
        }
    }

    func releaseStick(id: UUID? = nil) {
        queue.async { self.releaseStickLocked(id: id) }
    }

    private func releaseStickLocked(id: UUID? = nil) {
        guard stick.release(id: id) else { return }
        requestStopLocked(force: true)
        let until = Self.now() + 0.15
        manualBrakeUntil = until
        queue.asyncAfter(deadline: .now() + 0.15) { [weak self, weak link = connection] in
            guard let self, let link, self.connection === link, self.connected,
                  self.manualBrakeUntil == until else { return }
            self.requestStopLocked(force: true)
            self.manualBrakeUntil = 0
            self.drainUrgentActionsLocked()
        }
    }

    func readCenterPosition(completion: @escaping (String) -> Void) {
        queue.async {
            self.sendRequestLocked { seq, id in
                LunaUcd2Protocol.fileCommand(sequence: seq, command: 226, requestID: id, body: Data([8, 6]))
            } completion: { result in
                guard case .success(let frame) = result, !frame.body.isEmpty,
                      let fields = CameraFields(frame.body),
                      fields.floats[3] != nil || fields.floats[4] != nil || fields.numbers[1] != nil else {
                    completion(LP.text("回中指令已确认，请看画面确认位置", "Center command acknowledged. Check the picture to confirm."))
                    return
                }
                let pitch = fields.floats[3] ?? 0, yaw = fields.floats[4] ?? 0
                guard pitch.isFinite, yaw.isFinite else { completion(LP.text("请看画面确认回中位置", "Check the picture to confirm the center position")); return }
                completion(String(format: LP.text("回中后读数  水平 %.1f°  ·  俯仰 %.1f°", "Centered reading  Pan %.1f°  ·  Tilt %.1f°"), yaw, pitch))
            }
        }
    }

    private final class PendingRequest {
        let timeout: DispatchWorkItem
        let sentAt: TimeInterval
        let completion: (Result<Ucd2Frame, Error>) -> Void
        var onDisconnect: (() -> Void)?

        init(
            timeout: DispatchWorkItem,
            sentAt: TimeInterval,
            completion: @escaping (Result<Ucd2Frame, Error>) -> Void
        ) {
            self.timeout = timeout
            self.sentAt = sentAt
            self.completion = completion
        }
    }

    private enum DirectError: LocalizedError {
        case invalidPort
        case timeout
        case rejected
        case closed

        var errorDescription: String? {
            switch self {
            case .invalidPort: LP.text("Luna 端口无效", "Invalid Luna port")
            case .timeout: LP.text("Luna 命令响应超时", "Luna command timed out")
            case .rejected: LP.text("Luna 拒绝了控制命令", "Luna rejected the control command")
            case .closed: LP.text("Luna 控制连接已关闭", "Luna control connection closed")
            }
        }
    }

    private let queue = DispatchQueue(label: "com.example.LunaPods.luna-direct", qos: .userInteractive)
    private var connection: NWConnection?
    // Each connection owns its decoder. Only one chunk is outstanding, so a
    // heavy keyframe never runs on the motion timer queue or builds a backlog.
    private final class PacketReader {
        let queue = DispatchQueue(label: "LunaPods.camera.decode", qos: .userInitiated)
        var decoder = Ucd2Decoder()
    }

    private var pathCheck: UUID?
    private var brakeAttempts = 0
    private var resumeAfter = -Double.infinity
    private var unconfirmedMoves = 0
    private var lastMissAt = -Double.infinity
    private var pending: [UInt16: PendingRequest] = [:]
    private var keepaliveTimer: DispatchSourceTimer?
    private var controlTimer: DispatchSourceTimer?
    private var sequence: UInt8 = 0x24
    private var requestID: UInt16 = 100
    private var socketReady = false
    private var connected = false
    private var streamHelloRequired = false
    private var commandInFlight = false
    private var healthProbeInFlight = false
    private var consecutiveHealthFailures = 0
    private var smoothedRTT = 0.08
    private var rttVariation = 0.20
    private var requestTimeoutSeconds = 1.20
    private var lastReceivedAt = 0.0
    private var lastWireAt = 0.0
    private var lastControlReplyAt = 0.0
    private var lastHelloAt = 0.0
    private var stopRequested = false
    private var forceStopRequested = false
    private var recenterQueue = RecenterQueue()
    private var recenterInFlight = false
    private var recenterUntil = 0.0
    private var disconnectRequested = false
    private var closingAfterFailure = false
    private var stopRequiredOnReconnect = false
    private var trackingSessionID: UUID?
    private var latestPose: HeadPose?
    private var previousPoseAt = 0.0
    private var averagePosePeriod = 0.02
    private var previousTickAt = 0.0
    private var lastMotionSentAt = 0.0
    private var effectiveCommandPeriod = 1.0 / 25.0
    private var lastMotionBeforeBrake = GimbalCommand.stopped
    private var lastCommand = GimbalCommand.stopped
    private var blockedHorizontalSign = 0
    private var blockedVerticalSign = 0
    private var limits = LunaLimitState(tiltActive: false, panActive: false)
    private var metrics = LunaControlMetrics()
    private var lastAdaptiveMetricsAt = 0.0
    private var controller = GimbalMotionController()
    private var neutralReturnDetector = NeutralReturnDetector()
    private var automaticRecenteringEnabled = true

    private let motionMinimumInterval = 1.0 / 25.0

    func connect(host: String, port: UInt16) {
        queue.async { [weak self] in
            self?.connectLocked(host: host, port: port)
        }
    }

    func disconnect() {
        queue.async { [weak self] in
            guard let self else { return }
            self.shot.cancel(clearMarks: true)
            self.stopSubjectLocked()
            self.disconnectRequested = true
            if self.connected {
                self.releaseStickLocked()
                self.camera.closePreview()
                self.stopTrackingLocked()
            } else {
                self.finishDisconnectLocked(notify: true)
            }
        }
    }

    func startTracking(sessionID: UUID, centeredAt: TimeInterval) {
        queue.async { [weak self] in
            guard let self, self.connected, !self.disconnectRequested,
                  self.trackingSessionID == nil else { return }
            self.shot.cancel()
            self.trackingSessionID = sessionID
            self.releaseStickLocked()
            let now = Self.now()
            self.controller.configuration.staleAfterSeconds = GimbalMotionController.Configuration().staleAfterSeconds
            guard PoseFreshness.accepts(centeredAt, at: now, maxAge: self.controller.configuration.staleAfterSeconds) else {
                self.interruptTrackingLocked(reason: "The centered motion sample expired before tracking could start. Calibrate again.")
                return
            }
            self.controller.reset()
            self.clearLimitLatchesAfterRecenterLocked()
            self.previousTickAt = now
            self.previousPoseAt = centeredAt
            self.averagePosePeriod = 0.02
            self.latestPose = HeadPose(sensorTimestamp: centeredAt)
            self.neutralReturnDetector.reset()
            self.startControlTimerLocked()
        }
    }

    func stopTracking() {
        queue.async { [weak self] in self?.stopTrackingLocked() }
    }

    private func stopTrackingLocked() {
        trackingSessionID = nil
        latestPose = nil
        recenterQueue.cancel()
        neutralReturnDetector.reset()
        _ = controller.stop()
        requestStopLocked(force: recenterInFlight || Self.now() < recenterUntil)
    }

    private func interruptTrackingLocked(reason: String) {
        let sessionID = trackingSessionID
        stopTrackingLocked()
        if let sessionID { onTrackingInterrupted?(sessionID, reason) }
    }

    func setAutomaticRecenteringEnabled(_ enabled: Bool) {
        queue.async { [weak self] in
            self?.automaticRecenteringEnabled = enabled
            if !enabled {
                self?.neutralReturnDetector.reset()
                self?.recenterQueue.cancelAutomatic()
            }
        }
    }

    func updatePose(_ pose: HeadPose) {
        queue.async { [weak self] in
            guard let self, self.trackingSessionID != nil else { return }
            let now = Self.now()
            guard !self.expireTrackingIfNeeded(at: now) else { return }
            let sourceTimestamp = pose.sensorTimestamp
            guard PoseFreshness.accepts(sourceTimestamp, at: now,
                                        maxAge: self.controller.configuration.staleAfterSeconds),
                  sourceTimestamp > self.previousPoseAt else { return }
            if self.previousPoseAt > 0 {
                let period = min(0.1, max(1.0 / 240.0, sourceTimestamp - self.previousPoseAt))
                self.averagePosePeriod += 0.08 * (period - self.averagePosePeriod)
                self.controller.configuration.staleAfterSeconds = min(
                    0.65,
                    max(0.45, self.averagePosePeriod * 12.0)
                )
            }
            self.previousPoseAt = sourceTimestamp
            self.latestPose = pose.forLunaMotor(screenPanReversed: self.reversedScreenPan)
            self.driveTrackingLocked(at: now)
        }
    }

    func recenter(sessionID: UUID) {
        queue.async { [weak self] in
            guard let self, self.connected, !self.disconnectRequested else { return }
            self.stopSubjectLocked("Tracking stopped for centering.")
            self.neutralReturnDetector.reset()
            self.shot.cancel()
            self.recenterQueue.enqueue(.manual(sessionID))
            self.releaseStickLocked()
            self.requestStopLocked(force: self.recenterInFlight || Self.now() < self.recenterUntil)
        }
    }

    private func connectLocked(host: String, port: UInt16) {
        finishDisconnectLocked(notify: false)
        guard let endpointPort = NWEndpoint.Port(rawValue: port) else {
            publishState(.failed(DirectError.invalidPort.localizedDescription))
            return
        }

        sequence = 0x24
        requestID = 100
        metrics = LunaControlMetrics()
        controller.reset()
        disconnectRequested = false
        streamHelloRequired = false
        consecutiveHealthFailures = 0
        smoothedRTT = 0.08
        rttVariation = 0.20
        requestTimeoutSeconds = 1.20
        lastReceivedAt = Self.now()
        lastWireAt = 0
        lastControlReplyAt = 0
        metrics.previewLink = "Opening Wi-Fi TCP"
        lastHelloAt = 0
        neutralReturnDetector.reset()
        lastMotionSentAt = 0
        effectiveCommandPeriod = motionMinimumInterval
        publishMetrics()
        publishState(.connecting)

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        tcpOptions.enableKeepalive = true
        tcpOptions.keepaliveIdle = 4
        tcpOptions.keepaliveInterval = 2
        tcpOptions.keepaliveCount = 3
        let parameters = NWParameters(tls: nil, tcp: tcpOptions)
        #if targetEnvironment(simulator)
        if host != "127.0.0.1" { parameters.requiredInterfaceType = .wifi }
        #else
        parameters.requiredInterfaceType = .wifi
        #endif
        parameters.allowLocalEndpointReuse = true
        let newConnection = NWConnection(
            host: NWEndpoint.Host(host),
            port: endpointPort,
            using: parameters
        )
        connection = newConnection
        let reader = PacketReader()
        let reportPath: (Bool) -> Void = { [weak self, weak newConnection] viable in
            guard let self, let link = newConnection, self.connection === link else { return }
            self.metrics.previewLink = viable ? "Wi-Fi TCP path ready" : "Wi-Fi TCP path interrupted"
            self.updatePreviewDiagnostics(at: Self.now())
            guard self.connected, !viable, self.pathCheck == nil else { return }
            if self.recenterInFlight || self.shot.state.running || self.subjectBusy || self.interruptedFlip != nil {
                self.failLocked(DirectError.closed, stage: "Wi-Fi path lost during camera operation")
                return
            }
            // A path callback alone cannot tell us whether the camera can still
            // receive commands. Immediately brake and require a correlated reply.
            let ticket = UUID()
            self.pathCheck = ticket
            self.metrics.pathChecks += 1
            self.publishMetrics()
            self.brakeAttempts = max(1,self.brakeAttempts)
            _ = self.controller.stop()
            self.requestStopLocked(force: true)
            self.queue.asyncAfter(deadline: .now() + 2.0) { [weak self, weak link] in
                guard let self, let link, self.connection === link, self.connected, self.pathCheck == ticket else { return }
                self.failLocked(DirectError.timeout, stage: "Wi-Fi path check unanswered")
            }
        }
        newConnection.stateUpdateHandler = { [weak self, weak newConnection] state in
            guard let self, let newConnection, self.connection === newConnection else { return }
            switch state {
            case .ready:
                reportPath(true)
                if self.socketReady { return }
                self.socketReady = true
                self.receiveLocked(on: newConnection, reader: reader)
                if self.camera.visible {
                    self.waitingForGreeting = true
                    self.sendRawLocked(LunaUcd2Protocol.tcpPreface)
                    self.queue.asyncAfter(deadline: .now() + 0.8) { [weak self, weak newConnection] in
                        guard let self, let newConnection, self.connection === newConnection,
                              self.waitingForGreeting else { return }
                        self.waitingForGreeting = false
                        self.performHandshakeLocked(attempt: 0, helloSent: false)
                    }
                    return
                }
                // First try a control-only request. If this Luna firmware
                // accepts it, no STREAM hello is sent and the camera's own
                // viewfinder remains the active preview link.
                self.performHandshakeLocked(attempt: 0, helloSent: false)
            case .failed(let error):
                self.failLocked(error, stage: "TCP connection")
            case .waiting where self.connected:
                reportPath(false)
            case .cancelled:
                if !self.disconnectRequested { self.failLocked(DirectError.closed) }
            default:
                break
            }
        }
        newConnection.viabilityUpdateHandler = reportPath
        newConnection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 8) { [weak self, weak newConnection] in
            guard let self, let newConnection, self.connection === newConnection,
                  !self.socketReady, !self.disconnectRequested else { return }
            self.failLocked(DirectError.timeout, stage: "Wi-Fi connection")
        }
    }

    private func performHandshakeLocked(attempt: Int, helloSent: Bool) {
        guard let link = connection else { return }
        sendRequestLocked { sequence, requestID in
            LunaUcd2Protocol.readCaptureStatus(sequence: sequence, requestID: requestID)
        } completion: { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                self.streamHelloRequired = helloSent
                self.finishHandshakePreservingPreviewLocked()
            case .failure(let error):
                guard self.socketReady else {
                    self.failLocked(error)
                    return
                }
                if !helloSent {
                    self.streamHelloRequired = true
                    self.sendRawLocked(
                        LunaUcd2Protocol.streamHello(sequence: self.nextSequence())
                    )
                    self.lastHelloAt = Self.now()
                    self.queue.asyncAfter(deadline: .now() + 0.12) { [weak self, weak link] in
                        guard let self, let link, self.connection === link, self.socketReady, !self.connected else { return }
                        self.performHandshakeLocked(attempt: 0, helloSent: true)
                    }
                    return
                }
                guard attempt < 2 else {
                    self.failLocked(error)
                    return
                }
                self.sendRawLocked(
                    LunaUcd2Protocol.streamHello(sequence: self.nextSequence())
                )
                self.lastHelloAt = Self.now()
                let backoff = 0.10 * pow(2.0, Double(attempt))
                self.queue.asyncAfter(deadline: .now() + backoff) { [weak self, weak link] in
                    guard let self, let link, self.connection === link, self.socketReady, !self.connected else { return }
                    self.performHandshakeLocked(attempt: attempt + 1, helloSent: true)
                }
            }
        }
    }

    private func finishHandshakePreservingPreviewLocked() {
        // A control-only handshake has not started a phone live stream. Sending
        // STOP here makes some Luna firmware leave the built-in shooting page,
        // forcing the user to reopen its preview manually. Complete directly.
        if camera.visible || !streamHelloRequired {
            completeHandshakeLocked()
            return
        }

        // Legacy firmware needs STREAM hello authorization. Clear only that
        // transport before completing, then keep later hello refreshes paired
        // with STOP so a phone liveview cannot remain latched.
        sendRequestLocked { sequence, requestID in
            LunaUcd2Protocol.stopLiveStream(sequence: sequence, requestID: requestID)
        } completion: { [weak self] _ in
            self?.completeHandshakeLocked()
        }
    }

    private func completeHandshakeLocked() {
        guard socketReady, !connected, !closingAfterFailure else { return }
        if cancelRequired {
            guard !cancellingSubject else { return }
            cancellingSubject = true
            subjectRequest(238, Data()) { [weak self] result in
                guard let self else { return }
                self.cancellingSubject = false
                if case .failure(let error) = result { self.failLocked(error, stage: "Reset camera tracking"); return }
                self.cancelRequired = false
                self.completeHandshakeLocked()
            }
            return
        }
        if stopRequiredOnReconnect {
            sendRequestLocked { sequence, requestID in
                LunaUcd2Protocol.gimbalVelocity(
                    sequence: sequence, requestID: requestID, horizontal: 0, vertical: 0
                )
            } completion: { [weak self] result in
                guard let self else { return }
                switch result {
                case .success:
                    self.stopRequiredOnReconnect = false
                    self.completeHandshakeLocked()
                case .failure(let error):
                    self.failLocked(error)
                }
            }
            return
        }
        connected = true
        lastControlReplyAt = Self.now()
        camera.connected()
        consecutiveHealthFailures = 0
        publishState(.connected)
        startKeepaliveLocked()
        startControlTimerLocked()
    }

    private func startKeepaliveLocked() {
        keepaliveTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in
            guard let self, self.connected, self.socketReady else { return }
            let now = Self.now()
            if self.camera.visible {
                if now - self.lastHelloAt >= 2 {
                    self.sendRawLocked(LunaUcd2Protocol.heartbeat(sequence: self.nextSequence()))
                    self.lastHelloAt = now
                }
            }
            self.camera.tick(at: now, controlBusy: self.trackingSessionID != nil || self.stick.id != nil || self.brakeAttempts > 0)
            self.updatePreviewDiagnostics(at: now)
            guard
                  !self.commandInFlight, !self.healthProbeInFlight,
                  self.pending.isEmpty else { return }
            if !self.camera.visible, self.streamHelloRequired, now - self.lastHelloAt >= 2.75 {
                self.refreshLegacySessionPreservingPreviewLocked()
                return
            }
            guard now - self.lastReceivedAt >= 1.75 || now - self.lastControlReplyAt >= 5 else { return }
            self.performHealthProbeLocked()
        }
        keepaliveTimer = timer
        timer.resume()
    }

    private func performHealthProbeLocked() {
        guard connected, socketReady, !healthProbeInFlight else { return }
        healthProbeInFlight = true
        sendRequestLocked { sequence, requestID in
            LunaUcd2Protocol.readCaptureStatus(sequence: sequence, requestID: requestID)
        } completion: { [weak self] result in
            guard let self else { return }
            self.healthProbeInFlight = false
            switch result {
            case .success:
                self.consecutiveHealthFailures = 0
            case .failure(let error):
                self.noteStatusFailureLocked(error)
                if self.connected && self.streamHelloRequired && !self.camera.visible {
                    self.refreshLegacySessionPreservingPreviewLocked()
                }
            }
        }
    }

    private func noteStatusFailureLocked(_ error: Error) {
        guard connected else { return }
        metrics.statusReplyTimeouts += 1
        let now = Self.now()
        updatePreviewDiagnostics(at: now)
        // A missing status reply and a lost transport are different. Parsed
        // video still arriving on this same TCP socket is live transport evidence.
        guard now - lastReceivedAt >= 4 else {
            consecutiveHealthFailures = 0
            return
        }
        consecutiveHealthFailures += 1
        if consecutiveHealthFailures >= 5 { failLocked(error, stage: "Camera status and video unresponsive") }
    }

    private func updatePreviewDiagnostics(at now: Double) {
        func age(_ stamp: Double) -> String {
            guard stamp > 0, stamp.isFinite else { return "—" }
            return String(format: "%.1fs", max(0, now - stamp))
        }
        metrics.previewAges = "TCP data \(age(lastWireAt)) · ACK \(age(lastControlReplyAt)) · video \(age(camera.lastVideoAt)) · shown \(age(camera.lastDisplayedAt))"
        publishMetrics()
    }

    private func refreshLegacySessionPreservingPreviewLocked() {
        sendRawLocked(LunaUcd2Protocol.streamHello(sequence: nextSequence()))
        lastHelloAt = Self.now()
        sendRequestLocked { sequence, requestID in
            LunaUcd2Protocol.stopLiveStream(sequence: sequence, requestID: requestID)
        } completion: { _ in }
    }

    private func startControlTimerLocked() {
        guard controlTimer == nil else { return }
        previousTickAt = Self.now()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        // The timer is a safety/staleness clock. Motion remains capped at 25 Hz,
        // while new poses and ACK completions may wake the latest-value sender
        // without waiting for another full 40 ms timer slot.
        timer.schedule(deadline: .now(), repeating: 1.0 / 50.0, leeway: .milliseconds(3))
        timer.setEventHandler { [weak self] in self?.tickLocked() }
        controlTimer = timer
        timer.resume()
    }

    private func tickLocked() {
        let now = Self.now()
        serviceSubject(at: now)
        if subjectBusy { return }
        if shot.state.running {
            guard shotReady else {
                shot.cancel(LP.text("取景或云台不可用，运镜已停止", "Live view or gimbal unavailable. Move stopped.")); return
            }
            if !commandInFlight && !stopRequested && manualBrakeUntil == 0 { shot.tick() }
            return
        }
        if stick.id != nil {
            if !stick.isFresh(at: now) || now - camera.lastVideoAt >= 1 {
                releaseStickLocked()
            } else if connected, stick.sampledAt > resumeAfter, pathCheck == nil, brakeAttempts == 0, !commandInFlight, !stopRequested, manualBrakeUntil == 0,
                      !disconnectRequested, now - lastMotionSentAt >= 0.05 {
                var command = stick.command
                if blockedHorizontalSign == command.horizontal.signum() { command.horizontal = 0 }
                if blockedVerticalSign == command.vertical.signum() { command.vertical = 0 }
                if command != .stopped || lastCommand != .stopped { sendVelocityLocked(command) }
            }
        }
        driveTrackingLocked(at: now)
    }

    private func expireTrackingIfNeeded(at now: TimeInterval) -> Bool {
        let lastSampleAt = latestPose?.sensorTimestamp ?? 0
        guard !PoseFreshness.accepts(lastSampleAt, at: now,
                                     maxAge: controller.configuration.staleAfterSeconds) else { return false }
        let gap = max(0, now - lastSampleAt)
        interruptTrackingLocked(reason: String(format: "No fresh tracking pose for %.0f ms. Gimbal stopped. Calibrate again.", gap * 1_000))
        return true
    }

    private func driveTrackingLocked(at now: TimeInterval) {
        guard !subjectBusy, connected, trackingSessionID != nil, !disconnectRequested,
              !expireTrackingIfNeeded(at: now),
              (latestPose?.sensorTimestamp ?? 0) > resumeAfter, pathCheck == nil, brakeAttempts == 0,
              !commandInFlight, !stopRequested, !recenterQueue.hasPending,
              now >= recenterUntil, manualBrakeUntil == 0 else { return }
        let age = now - (latestPose?.sensorTimestamp ?? 0)
        guard now - lastMotionSentAt >= motionMinimumInterval else { return }
        let dt = min(0.1, max(1.0 / 240.0, now - previousTickAt))
        previousTickAt = now

        var command: GimbalCommand
        if let latestPose,
           automaticRecenteringEnabled,
           neutralReturnDetector.observe(pose: latestPose, dt: dt) {
            if controller.estimatedOpenLoopUncertaintyDeg >= 1.8 {
                recenterQueue.enqueue(.automatic)
                publishRawMessageLocked("auto_neutral_recenter_pending")
                requestStopLocked()
                return
            }
            publishRawMessageLocked("auto_neutral_recenter_deferred_low_risk")
        }
        let predictionLead = min(
            0.18,
            max(0.03, smoothedRTT * 0.5 + averagePosePeriod + 0.04)
        )
        command = controller.update(
            pose: latestPose,
            poseAgeSeconds: age,
            dt: dt,
            predictionHorizonSeconds: predictionLead
        )
        metrics.adaptivePanDeadbandDeg = controller.adaptivePanDeadbandDeg
        metrics.adaptiveTiltDeadbandDeg = controller.adaptiveTiltDeadbandDeg
        metrics.panIntentConfidence = controller.panIntentConfidence
        metrics.tiltIntentConfidence = controller.tiltIntentConfidence
        metrics.predictedLeadMilliseconds = predictionLead * 1_000
        metrics.estimatedOpenLoopUncertaintyDeg = controller.estimatedOpenLoopUncertaintyDeg
        if now - lastAdaptiveMetricsAt >= 0.20 {
            lastAdaptiveMetricsAt = now
            publishMetrics()
        }

        if blockedHorizontalSign != 0,
           command.horizontal.signum() == blockedHorizontalSign {
            command.horizontal = 0
        }
        if blockedVerticalSign != 0,
           command.vertical.signum() == blockedVerticalSign {
            command.vertical = 0
        }
        if command == .stopped, lastCommand == .stopped { return }
        sendVelocityLocked(command, headPoseTimestamp: latestPose?.sensorTimestamp)
    }

    private func requestStopLocked(force: Bool = false) {
        if !stopRequested, connected, commandInFlight {
            // Queue zero behind the current write without waiting for its ACK.
            // The correlated stop still follows so a delayed ACK cannot re-arm output.
            sendRawLocked(makeStopFrameLocked())
            forceStopRequested = true
        }
        stopRequested = true
        forceStopRequested = forceStopRequested || force
        drainUrgentActionsLocked()
    }

    private func makeStopFrameLocked() -> Data {
        LunaUcd2Protocol.gimbalVelocity(
            sequence: nextSequence(), requestID: nextRequestID(), horizontal: 0, vertical: 0
        )
    }

    private func sendVelocityLocked(_ command: GimbalCommand, headPoseTimestamp: TimeInterval? = nil) {
        guard connected, !commandInFlight else { return }
        let now = Self.now()
        if lastMotionSentAt > 0 {
            let period = min(1.0, max(1.0 / 120.0, now - lastMotionSentAt))
            effectiveCommandPeriod += 0.12 * (period - effectiveCommandPeriod)
            metrics.effectiveCommandRateHz = 1.0 / effectiveCommandPeriod
        }
        lastMotionSentAt = now
        if command != .stopped { lastMotionBeforeBrake = command }
        controller.noteCommandSent(command)
        commandInFlight = true
        let probe = pathCheck
        let timeout = brakeAttempts > 0 ? min(requestTimeoutSeconds, 0.65) : min(requestTimeoutSeconds, 1.2)
        var traceSample: ValidationTrace.MotionSample?
        sendRequestLocked(timeoutSeconds: timeout, onSend: { sentAt in
            var values = ["pan": Double(command.horizontal), "tilt": Double(command.vertical)]
            if let headPoseTimestamp {
                values["poseAgeMs"] = (sentAt - headPoseTimestamp) * 1000
                values["estYaw"] = self.controller.estimatedYawDeg
                values["estPitch"] = self.controller.estimatedPitchDeg
            }
            traceSample = ValidationTrace.shared.motionSent(at: sentAt,
                stage: headPoseTimestamp == nil ? "velocity" : "head_track", values: values)
        }) { sequence, requestID in
            LunaUcd2Protocol.gimbalVelocity(
                sequence: sequence,
                requestID: requestID,
                horizontal: command.horizontal,
                vertical: command.vertical
            )
        } completion: { [weak self] result in
            guard let self else { return }
            self.commandInFlight = false
            switch result {
            case .success:
                ValidationTrace.shared.motionReplied(to: traceSample, stage: "ack")
                self.lastCommand = command
                self.metrics.acknowledgedCommands += 1
                self.publishMetrics()
                if command == .stopped {
                    // A brake already in flight before a path change cannot
                    // verify that change. Send another on the current path.
                    let needsNewBrake = self.pathCheck != nil && self.pathCheck != probe
                    if !needsNewBrake { self.lastMotionBeforeBrake = .stopped }
                    self.stopRequested = needsNewBrake
                    self.forceStopRequested = needsNewBrake
                    if !needsNewBrake && self.brakeAttempts > 0 {
                        self.pathCheck = nil
                        self.brakeAttempts = 0
                        self.resumeAfter = Self.now()
                        self.previousTickAt = self.resumeAfter
                        self.metrics.gimbalRecoveries += 1
                        self.publishMetrics()
                    }
                } else { self.unconfirmedMoves = 0 }
                self.drainUrgentActionsLocked()
                self.driveTrackingLocked(at: Self.now())
            case .failure(let error):
                let stage: String
                switch error as? DirectError {
                case .timeout: stage = "timeout"
                case .rejected: stage = "rejected"
                default: stage = "transport"
                }
                ValidationTrace.shared.motionReplied(to: traceSample, stage: stage)
                guard (error as? DirectError) == .timeout else {
                    self.failLocked(error, stage: "Gimbal command rejected or transport unavailable")
                    return
                }
                self.metrics.gimbalAckTimeouts += 1
                self.publishMetrics()
                let now = Self.now()
                if command != .stopped {
                    self.unconfirmedMoves = now - self.lastMissAt < 6 ? self.unconfirmedMoves + 1 : 1
                    self.lastMissAt = now
                }
                guard self.brakeAttempts < 2, self.unconfirmedMoves <= 2 else {
                    self.failLocked(error, stage: "Gimbal control unconfirmed after retry")
                    return
                }
                self.brakeAttempts += 1
                _ = self.controller.stop() // retain the calibrated head and estimated camera angles
                self.requestStopLocked(force: true)
            }
        }
    }


    private func drainUrgentActionsLocked() {
        guard connected, !commandInFlight else { return }
        if stopRequested {
            if forceStopRequested || lastCommand != .stopped {
                sendVelocityLocked(.stopped)
                return
            }
            stopRequested = false
        }
        if cancellingSubject { return }
        if disconnectRequested {
            finishDisconnectLocked(notify: true)
            return
        }
        if !subjectBusy { sendRecenterLocked() }
    }

    private func sendRecenterLocked() {
        guard connected, pathCheck == nil, brakeAttempts == 0, !commandInFlight, manualBrakeUntil == 0,
              let request = recenterQueue.takePending() else { return }
        commandInFlight = true
        recenterInFlight = true
        sendRequestLocked { sequence, requestID in
            LunaUcd2Protocol.gimbalRecenter(sequence: sequence, requestID: requestID)
        } completion: { [weak self] result in
            guard let self else { return }
            self.commandInFlight = false
            self.recenterInFlight = false
            switch result {
            case .success:
                self.lastCommand = .stopped
                self.recenterUntil = Self.now() + 2.0
                self.metrics.acknowledgedCommands += 1
                if request == .automatic { self.metrics.automaticRecenters += 1 }
                self.publishMetrics()
                if case .manual(let sessionID) = request {
                    self.queue.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                        guard let self, self.connected,
                              self.recenterQueue.finishManual(sessionID) else { return }
                        self.onRecenterReady?(sessionID)
                    }
                } else {
                    self.controller.reset()
                    self.clearLimitLatchesAfterRecenterLocked()
                }
                self.drainUrgentActionsLocked()
            case .failure(let error):
                self.failLocked(error)
            }
        }
    }

    private func sendRequestLocked(
        timeoutSeconds: Double? = nil,
        onDisconnect: (() -> Void)? = nil,
        onSend: ((TimeInterval) -> Void)? = nil,
        _ build: (UInt8, UInt16) -> Data,
        completion: @escaping (Result<Ucd2Frame, Error>) -> Void
    ) {
        guard socketReady, let activeConnection = connection, !closingAfterFailure else {
            completion(.failure(DirectError.closed))
            return
        }
        let requestID = nextRequestID()
        let frame = build(nextSequence(), requestID)
        let sentAt = Self.now()
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.connection === activeConnection, let pending = self.pending.removeValue(forKey: requestID) else { return }
            pending.completion(.failure(DirectError.timeout))
        }
        pending[requestID] = PendingRequest(
            timeout: timeout,
            sentAt: sentAt,
            completion: completion
        )
        pending[requestID]?.onDisconnect = onDisconnect
        queue.asyncAfter(deadline: .now() + (timeoutSeconds ?? requestTimeoutSeconds), execute: timeout)
        onSend?(sentAt)
        activeConnection.send(content: frame, completion: .contentProcessed { [weak self, weak activeConnection] error in
            guard let self, let activeConnection, self.connection === activeConnection, let error,
                  let pending = self.pending.removeValue(forKey: requestID) else { return }
            pending.timeout.cancel()
            pending.completion(.failure(error))
        })
    }

    private func sendRawLocked(_ data: Data) {
        connection?.send(content: data, completion: .idempotent)
    }

    private func receiveLocked(on activeConnection: NWConnection, reader: PacketReader) {
        activeConnection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) {
            [weak self, weak activeConnection] content, _, isComplete, error in
            guard let self, let activeConnection, self.connection === activeConnection,
                  !self.closingAfterFailure else { return }
            if let content, !content.isEmpty { self.lastWireAt = Self.now() }
            reader.queue.async {
                let frames = content.map { reader.decoder.push($0) } ?? []
                self.queue.async {
                    guard self.connection === activeConnection, !self.closingAfterFailure else { return }
                    for frame in frames { self.handleFrameLocked(frame) }
                    if let error { self.failLocked(error, stage: "TCP receive"); return }
                    if isComplete { self.failLocked(DirectError.closed, stage: "Camera closed TCP session"); return }
                    self.receiveLocked(on: activeConnection, reader: reader)
                }
            }
        }
    }

    private func handleFrameLocked(_ frame: Ucd2Frame) {
        if frame.type == 5, waitingForGreeting {
            waitingForGreeting = false
            sendRawLocked(LunaUcd2Protocol.heartbeat(sequence: nextSequence()))
            performHandshakeLocked(attempt: 0, helloSent: false)
            return
        }
        if let data = frame.trackingData, let id = subjectID, subjectAcknowledged,
           subjectStream == camera.previewID, let mediaTime = frame.mediaTime, mediaTime > subjectTime, let sample = LunaDeepTrack.observation(data) {
            subjectTime = mediaTime
            if sample.event == .idle && !subjectObserved { return }
            subjectHeartbeat = Self.now()
            lastReceivedAt = subjectHeartbeat
            subjectObserved = true
            subjectSearching = sample.event == .lost
            onSubject?(id, mediaTime, sample.event)
            if sample.event == .idle { stopSubjectLocked() }
            return
        }
        if let video = frame.video {
            videoTime = frame.mediaTime
            lastReceivedAt = Self.now()
            camera.receiveVideo(video, at: Self.now())
            return
        }
        // A corrupt command frame cannot consume a request or renew control health.
        // Leave the request pending for a valid reply or its normal timeout.
        guard frame.checksumValid, let command = frame.command else { return }
        if command < 8192, let requestID = frame.requestID,
           let request = pending.removeValue(forKey: requestID) {
            request.timeout.cancel()
            lastReceivedAt = Self.now()
            lastControlReplyAt = lastReceivedAt
            consecutiveHealthFailures = 0
            observeRoundTripLocked(lastReceivedAt - request.sentAt)
            if command == LunaUcd2Protocol.responseCommand {
                request.completion(.success(frame))
            } else {
                request.completion(.failure(DirectError.rejected))
            }
            return
        }
        lastReceivedAt = Self.now()
        if command == 8208 { camera.observeNotice(frame.body) }
        publishRawNotification(command: command, body: frame.body)
        if command == LunaUcd2Protocol.ptzStateNotification,
           let state = LunaUcd2Protocol.decodeLimitState(frame.body) {
            handleLimitLocked(state)
        }
    }

    private func handleLimitLocked(_ state: LunaLimitState) {
        let panBecameActive = state.panActive && !limits.panActive
        let tiltBecameActive = state.tiltActive && !limits.tiltActive
        let horizontalSign = lastMotionBeforeBrake.horizontal.signum()
        let verticalSign = lastMotionBeforeBrake.vertical.signum()
        let newlyActive = state.anyActive && !limits.anyActive
        limits = state
        metrics.panLimitActive = state.panActive
        metrics.tiltLimitActive = state.tiltActive

        if state.panActive, lastMotionBeforeBrake.horizontal != 0 {
            blockedHorizontalSign = lastMotionBeforeBrake.horizontal.signum()
        }
        if state.tiltActive, lastMotionBeforeBrake.vertical != 0 {
            blockedVerticalSign = lastMotionBeforeBrake.vertical.signum()
        }
        // Firmware variants have not exposed a schema for 8302. On any limit,
        // conservatively latch every axis that was moving and stop first.
        if state.anyActive {
            if lastMotionBeforeBrake.horizontal != 0 {
                blockedHorizontalSign = lastMotionBeforeBrake.horizontal.signum()
            }
            if lastMotionBeforeBrake.vertical != 0 {
                blockedVerticalSign = lastMotionBeforeBrake.vertical.signum()
            }
        } else {
            blockedHorizontalSign = 0
            blockedVerticalSign = 0
        }
        if panBecameActive || tiltBecameActive {
            controller.anchorAtLimit(
                horizontalSign: panBecameActive ? horizontalSign : 0,
                verticalSign: tiltBecameActive ? verticalSign : 0
            )
        }
        if newlyActive {
            stopSubjectLocked("Gimbal limit reached. Tracking stopped.")
            shot.cancel(LP.text("云台已到限位，运镜已停止", "Gimbal limit reached. Move stopped."))
            releaseStickLocked()
            metrics.limitStops += 1
            _ = controller.stop()
            requestStopLocked()
        }
        publishMetrics()
    }

    private func clearLimitLatchesAfterRecenterLocked() {
        blockedHorizontalSign = 0
        blockedVerticalSign = 0
        limits = LunaLimitState(tiltActive: false, panActive: false)
        metrics.panLimitActive = false
        metrics.tiltLimitActive = false
        publishMetrics()
    }

    private func failLocked(_ error: Error, stage: String = "Camera control") {
        guard !closingAfterFailure else { return }
        let message = "\(stage): \(error.localizedDescription)"
        metrics.previewLink = stage
        updatePreviewDiagnostics(at: Self.now())
        guard connected, socketReady, let failedConnection = connection else {
            finishDisconnectLocked(notify: false)
            publishState(.failed(message))
            return
        }

        stopRequiredOnReconnect = shot.state.running || stick.id != nil || trackingSessionID != nil || commandInFlight
            || stopRequested || lastCommand != .stopped || Self.now() < recenterUntil
        if subjectID != nil || cancelRequired {
            cancelRequired = true
            sendRawLocked(LunaUcd2Protocol.fileCommand(sequence: nextSequence(), command: 238, requestID: nextRequestID(), body: Data()))
        }
        closingAfterFailure = true
        connected = false
        trackingSessionID = nil
        latestPose = nil
        recenterQueue.cancel()
        publishState(.failed(message))
        let stop = makeStopFrameLocked()
        failedConnection.send(content: stop, completion: .contentProcessed { [weak self, weak failedConnection] _ in
            self?.finishFailedConnectionLocked(failedConnection)
        })
        queue.asyncAfter(deadline: .now() + 0.15) { [weak self, weak failedConnection] in
            self?.finishFailedConnectionLocked(failedConnection)
        }
    }

    private func finishFailedConnectionLocked(_ failedConnection: NWConnection?) {
        guard closingAfterFailure, let failedConnection, connection === failedConnection else { return }
        finishDisconnectLocked(notify: false)
    }

    private func observeRoundTripLocked(_ sample: TimeInterval) {
        let bounded = min(2.0, max(0.001, sample))
        let error = abs(smoothedRTT - bounded)
        rttVariation += 0.25 * (error - rttVariation)
        smoothedRTT += 0.125 * (bounded - smoothedRTT)
        requestTimeoutSeconds = min(2.50, max(0.60, smoothedRTT + 4 * rttVariation))
        metrics.roundTripMilliseconds = smoothedRTT * 1_000
    }

    private func finishDisconnectLocked(notify: Bool) {
        playbackTicket = nil
        if subjectID != nil { cancelRequired = true }
        pendingSubject = nil
        subjectID = nil
        subjectStream = nil
        videoTime = nil
        cancellingSubject = false
        shot.cancel(clearMarks: true)
        camera.disconnected()
        stick = ManualStick()
        manualBrakeUntil = 0
        waitingForGreeting = false
        keepaliveTimer?.cancel()
        keepaliveTimer = nil
        controlTimer?.cancel()
        controlTimer = nil
        interruptedFlip?()
        interruptedFlip = nil
        for request in pending.values {
            request.timeout.cancel()
            request.onDisconnect?()
        }
        pending.removeAll()
        connection?.stateUpdateHandler = nil
        connection?.viabilityUpdateHandler = nil
        connection?.cancel()
        connection = nil
        socketReady = false
        connected = false
        streamHelloRequired = false
        commandInFlight = false
        healthProbeInFlight = false
        consecutiveHealthFailures = 0
        smoothedRTT = 0.08
        rttVariation = 0.20
        requestTimeoutSeconds = 1.20
        lastReceivedAt = 0
        lastHelloAt = 0
        stopRequested = false
        forceStopRequested = false
        recenterQueue.cancel()
        recenterInFlight = false
        recenterUntil = 0
        disconnectRequested = false
        closingAfterFailure = false
        trackingSessionID = nil
        latestPose = nil
        previousPoseAt = 0
        averagePosePeriod = 0.02
        lastMotionSentAt = 0
        effectiveCommandPeriod = motionMinimumInterval
        lastAdaptiveMetricsAt = 0
        neutralReturnDetector.reset()
        lastCommand = .stopped
        blockedHorizontalSign = 0
        blockedVerticalSign = 0
        limits = LunaLimitState(tiltActive: false, panActive: false)
        controller.reset()
        lastMotionBeforeBrake = .stopped
        pathCheck = nil
        brakeAttempts = 0
        resumeAfter = -.infinity
        unconfirmedMoves = 0
        lastMissAt = -.infinity
        if notify { publishState(.disconnected) }
    }

    private func nextSequence() -> UInt8 {
        let value = sequence
        sequence &+= 1
        return value
    }

    private func nextRequestID() -> UInt16 {
        let value = requestID
        requestID &+= 1
        return value
    }

    private func publishState(_ state: LunaConnectionState) {
        onState?(state)
    }

    private func publishMetrics() {
        onMetrics?(metrics)
    }

    private func publishRawNotification(command: UInt16, body: Data) {
        let hex = body.map { String(format: "%02x", $0) }.joined()
        onRawNotification?("\(command):\(hex)")
    }

    private func publishRawMessageLocked(_ message: String) {
        onRawNotification?(message)
    }

    private static func now() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }
}
