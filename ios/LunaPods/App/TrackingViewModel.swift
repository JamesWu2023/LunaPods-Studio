import Combine
import Foundation
import OSLog

@MainActor
final class TrackingViewModel: ObservableObject {
    @Published private(set) var motionState: MotionState = .idle
    @Published private(set) var bodyMotionState: BodyMotionState = .idle
    @Published private(set) var bridgeState: BridgeState = .disconnected
    @Published private(set) var lunaState: LunaConnectionState = .disconnected
    @Published private(set) var lunaMetrics = LunaControlMetrics()
    @Published private(set) var pose = HeadPose()
    @Published private(set) var sampleRateHz = 0.0
    @Published private(set) var backgroundAudioActive = false
    @Published private(set) var backgroundError: String?
    @Published private(set) var lastLunaNotification = LP.text("等待 Luna 通知", "Waiting for Luna")
    @Published private(set) var trackingArmed = false
    @Published private(set) var calibrationPending = false
    @Published private(set) var recenterReadyForConfirmation = false
    @Published private(set) var trackingStopReason: String?
    let preview = LunaPreviewRenderer()
    private let inbox = LunaVideoInbox()
    @Published private(set) var recording = CameraRecording.unknown
    @Published private(set) var shot = ShotStatus()
    private var unsynchronizedSubject: (id: UUID, since: Double, hidden: Bool)?
    let subjectEvents = PassthroughSubject<(UUID, LunaDeepTrack.Event), Never>()
    let recordingCues = PassthroughSubject<RecordingCue, Never>()
    @Published private(set) var previewHint = ""
    @Published private(set) var previewTraffic = ""
    @Published private(set) var lastLinkFailure = ""
    private let cameraLinkLog = Logger(subsystem: "com.lunapods.camera", category: "Control link")
    @Published private(set) var retryDelay: Int?
    @Published private(set) var cameraMessage: String?
    @Published private(set) var manualCenterID: UUID?
    private var viewfinderOpen = true
    @Published private(set) var pendingPlayback: UUID?
    private var sensorProbe: UUID?
    private var probeBegan = 0.0
    private var probeSampleAt = 0.0
    private var probeHasSample = false

    @Published var controlTarget: ControlTarget {
        didSet {
            defaults.set(controlTarget.rawValue, forKey: Keys.controlTarget)
            switchControlTarget()
        }
    }
    @Published var lunaHost: String {
        didSet { defaults.set(lunaHost, forKey: Keys.lunaHost) }
    }
    @Published var lunaPort: String {
        didSet { defaults.set(lunaPort, forKey: Keys.lunaPort) }
    }
    @Published var bridgeHost: String {
        didSet { defaults.set(bridgeHost, forKey: Keys.bridgeHost) }
    }
    @Published var bridgePort: String {
        didSet { defaults.set(bridgePort, forKey: Keys.bridgePort) }
    }
    @Published var sensitivity: Double {
        didSet { defaults.set(sensitivity, forKey: Keys.sensitivity) }
    }
    @Published var smoothing: Double {
        didSet { defaults.set(smoothing, forKey: Keys.smoothing) }
    }
    @Published var pitchSensitivity: Double {
        didSet { defaults.set(pitchSensitivity, forKey: Keys.pitchSensitivity) }
    }
    @Published private var invertLunaYaw: Bool {
        didSet { defaults.set(invertLunaYaw, forKey: Keys.invertLunaYaw) }
    }
    @Published private var invertBridgeYaw: Bool {
        didSet { defaults.set(invertBridgeYaw, forKey: Keys.invertYaw) }
    }
    var invertYaw: Bool {
        get { controlTarget == .lunaDirect ? invertLunaYaw : invertBridgeYaw }
        set {
            if controlTarget == .lunaDirect { invertLunaYaw = newValue }
            else { invertBridgeYaw = newValue }
        }
    }
    @Published var invertPitch: Bool {
        didSet { defaults.set(invertPitch, forKey: Keys.invertPitch) }
    }
    @Published var backgroundTrackingEnabled: Bool {
        didSet {
            defaults.set(backgroundTrackingEnabled, forKey: Keys.backgroundTrackingEnabled)
            updateBackgroundKeeper()
        }
    }
    @Published var autoStartEnabled: Bool {
        didSet { defaults.set(autoStartEnabled, forKey: Keys.autoStartEnabled) }
    }
    @Published var bodyReferenceMode: BodyReferenceMode {
        didSet {
            defaults.set(bodyReferenceMode.rawValue, forKey: Keys.bodyReferenceMode)
            requireFreshCalibration()
            updateBodyMotionService()
        }
    }
    @Published var automaticRecenteringEnabled: Bool {
        didSet {
            defaults.set(automaticRecenteringEnabled, forKey: Keys.automaticRecenteringEnabled)
            luna.setAutomaticRecenteringEnabled(automaticRecenteringEnabled)
        }
    }

    private enum Keys {
        static let controlTarget = "controlTarget"
        static let lunaHost = "lunaHost"
        static let lunaPort = "lunaPort"
        static let bridgeHost = "bridgeHost"
        static let bridgePort = "bridgePort"
        static let sensitivity = "sensitivity"
        static let smoothing = "smoothing"
        static let pitchSensitivity = "pitchSensitivity"
        static let invertYaw = "invertYaw"
        static let invertLunaYaw = "luna.invertCorrectedHeadPan"
        static let invertPitch = "invertPitch"
        static let backgroundTrackingEnabled = "backgroundTrackingEnabled"
        static let autoStartEnabled = "autoStartEnabled"
        static let bodyReferenceMode = "bodyReferenceMode"
        static let automaticRecenteringEnabled = "automaticRecenteringEnabled"
        static let tuningSchemaVersion = "tuningSchemaVersion"
    }

    private let defaults = UserDefaults.standard
    private let motionService = HeadphoneMotionService()
    private let bodyMotionService = DeviceMotionService()
    private let bridge = BridgeConnection()
    private let luna = LunaDirectService()
    private let backgroundKeeper = BackgroundAudioKeeper()
    private var processor = HeadPoseProcessor()
    private var latestRawPose: RawHeadPose?
    private var latestBodyPose: RawBodyPose?
    private var previousSensorTimestamp: TimeInterval?
    private var lastSentTimestamp: TimeInterval = -.infinity
    private var sequence: UInt64 = 0
    private var directConnectionWanted = false
    private var reconnectTask: Task<Void, Never>?
    private var reconnectAttempt = 0
    private var calibrationCommandSent = false
    private var appIsActive = true
    private var calibrationConfirmation: CalibrationConfirmation?
    var waitingForConfirmedPose: Bool { calibrationPending && calibrationConfirmation != nil }
    private var trackingSessionID: UUID?
    private let maximumCalibrationSampleAge = 0.25
    private var calibrationSessionID: UUID?

    init() {
        let storedDefaults = UserDefaults.standard
        controlTarget = ControlTarget(
            rawValue: storedDefaults.string(forKey: Keys.controlTarget) ?? ""
        ) ?? .lunaDirect
        lunaHost = storedDefaults.string(forKey: Keys.lunaHost) ?? "192.168.42.1"
        lunaPort = storedDefaults.string(forKey: Keys.lunaPort) ?? "6666"
        bridgeHost = storedDefaults.string(forKey: Keys.bridgeHost) ?? "192.168.42.2"
        bridgePort = storedDefaults.string(forKey: Keys.bridgePort) ?? "43152"
        sensitivity = storedDefaults.object(forKey: Keys.sensitivity) as? Double ?? 1.0
        smoothing = storedDefaults.object(forKey: Keys.smoothing) as? Double ?? 0.025
        let storedPitchSensitivity = storedDefaults.object(
            forKey: Keys.pitchSensitivity
        ) as? Double
        let tuningSchemaVersion = storedDefaults.integer(forKey: Keys.tuningSchemaVersion)
        pitchSensitivity = tuningSchemaVersion < 2
            ? max(1.65, storedPitchSensitivity ?? 1.65)
            : storedPitchSensitivity ?? 1.65
        // Older builds shared one toggle with the bridge. The corrected
        // Luna default already includes the old manual sign workaround.
        invertLunaYaw = storedDefaults.bool(forKey: Keys.invertLunaYaw)
        invertBridgeYaw = storedDefaults.bool(forKey: Keys.invertYaw)
        invertPitch = storedDefaults.object(forKey: Keys.invertPitch) as? Bool ?? false
        backgroundTrackingEnabled = storedDefaults.object(
            forKey: Keys.backgroundTrackingEnabled
        ) as? Bool ?? true
        autoStartEnabled = storedDefaults.object(forKey: Keys.autoStartEnabled) as? Bool ?? true
        bodyReferenceMode = BodyReferenceMode(
            rawValue: storedDefaults.string(forKey: Keys.bodyReferenceMode) ?? ""
        ) ?? .headOnly
        automaticRecenteringEnabled = storedDefaults.object(
            forKey: Keys.automaticRecenteringEnabled
        ) as? Bool ?? true
        storedDefaults.set(pitchSensitivity, forKey: Keys.pitchSensitivity)
        storedDefaults.set(2, forKey: Keys.tuningSchemaVersion)
        storedDefaults.removeObject(forKey: "motorCalibration")

        motionService.onState = { [weak self] state in
            guard let self else { return }
            let wasTracking = self.motionState == .tracking
            self.motionState = state
            if wasTracking, state != .tracking, self.trackingArmed || self.waitingForConfirmedPose {
                self.requireFreshCalibration(reason: "AirPods stopped sending head motion. Tap Head track to calibrate again.")
            }
            self.attemptCalibrationIfReady()
        }
        motionService.onPose = { [weak self] rawPose in self?.handle(rawPose) }
        bodyMotionService.onState = { [weak self] state in
            DispatchQueue.main.async {
                guard let self else { return }
                let wasTracking = self.bodyMotionState == .tracking
                self.bodyMotionState = state
                if self.bodyReferenceMode == .phoneRelative, wasTracking, state != .tracking {
                    self.requireFreshCalibration(reason: LP.text("iPhone 身体姿态中断，请重新校准。", "iPhone reference motion interrupted. Calibrate again."))
                }
                self.attemptCalibrationIfReady()
            }
        }
        bodyMotionService.onPose = { [weak self] bodyPose in
            DispatchQueue.main.async {
                guard let self, self.trackingArmed || self.calibrationPending,
                      PoseFreshness.accepts(
                          bodyPose.sensorTimestamp,
                          at: ProcessInfo.processInfo.systemUptime,
                          maxAge: self.maximumCalibrationSampleAge
                      ),
                      bodyPose.sensorTimestamp > (self.latestBodyPose?.sensorTimestamp ?? 0) else { return }
                self.latestBodyPose = bodyPose
                self.attemptCalibrationIfReady()
            }
        }
        bridge.onState = { [weak self] state in
            DispatchQueue.main.async {
                guard let self else { return }
                let wasConnected = self.bridgeState == .connected
                self.bridgeState = state
                guard self.controlTarget == .computerBridge else { return }
                if state == .connected {
                    self.attemptCalibrationIfReady()
                } else if wasConnected {
                    self.requireFreshCalibration(reason: state.label)
                }
            }
        }
        luna.onState = { [weak self] state in
            DispatchQueue.main.async {
                guard let self else { return }
                let wasConnected = self.lunaState == .connected
                self.lunaState = state
                guard self.controlTarget == .lunaDirect else { return }
                if state == .connected {
                    self.cameraLinkLog.notice("Camera control connected")
                    self.cancelDirectRetry()
                    self.reconnectAttempt = 0
                    self.attemptCalibrationIfReady()
                } else if case .failed(let detail) = state {
                    if wasConnected || self.lastLinkFailure.isEmpty {
                        self.lastLinkFailure = [detail, self.lunaMetrics.previewAges].filter { !$0.isEmpty }.joined(separator: "\n")
                        self.cameraLinkLog.notice("Camera control failed. \(detail, privacy: .public) · \(self.lunaMetrics.previewAges, privacy: .public)")
                    }
                    self.requireFreshCalibration(reason: "Luna camera control disconnected. Reconnect to the camera and calibrate again.")
                    self.scheduleDirectReconnect()
                } else if wasConnected {
                    self.requireFreshCalibration(reason: state.label)
                }
            }
        }
        preview.onDisplayed = { [weak self] id, time in self?.luna.previewDisplayed(id, at: time) }
        inbox.deliver = { [weak self] batch, dropped in self?.preview.receive(batch, dropped: dropped) }
        luna.onCameraVideo = { [inbox] id, data, time in inbox.push(id: id, data: data, cameraTime: time) }
        luna.onSubject = { [weak self] id, frameTime, event in
            DispatchQueue.main.async {
                guard let self else { return }
                if case .locked = event, let frameTime {
                    guard let displayed = self.preview.freshCameraTime,
                          LunaDeepTrack.framesAligned(displayed, frameTime) else {
                        let now = ProcessInfo.processInfo.systemUptime
                        if self.unsynchronizedSubject?.id != id { self.unsynchronizedSubject = (id, now, false) }
                        if let gap = self.unsynchronizedSubject, !gap.hidden, now - gap.since >= 0.30 {
                            self.unsynchronizedSubject = (id, gap.since, true)
                            self.subjectEvents.send((id, .previewUnavailable))
                            ValidationTrace.shared.record(.tracking_decision, stage: "preview_box_out_of_sync",
                                                          values: ["gapMs": (now - gap.since) * 1000], period: 1)
                        }
                        return
                    }
                }
                self.unsynchronizedSubject = nil
                self.subjectEvents.send((id, event))
            }
        }
        luna.onShotStatus = { [weak self] status in DispatchQueue.main.async { self?.shot = status } }
        luna.onCameraEvent = { [weak self] event in
            DispatchQueue.main.async {
                guard let self else { return }
                switch event {
                case .preview(let id, let hint):
                    self.preview.reset(id: id)
                    self.previewHint = hint
                    self.previewTraffic = ""
                    self.manualCenterID = nil
                    self.cameraMessage = nil
                case .previewHint(let text): self.previewHint = text
                case .resetPreviewDecoder(let id): self.preview.retryDecoding(id)
                case .traffic(let text): self.previewTraffic = text
                case .recording(let state): self.recording = state
                case .recordingCue(let cue): self.recordingCues.send(cue)
                case .message(let text): self.cameraMessage = text
                }
            }
        }
        luna.onMetrics = { [weak self] metrics in
            DispatchQueue.main.async { self?.lunaMetrics = metrics }
        }
        luna.onRawNotification = { [weak self] notification in
            DispatchQueue.main.async { self?.lastLunaNotification = notification }
        }
        luna.onRecenterReady = { [weak self] sessionID in
            DispatchQueue.main.async {
                if let self, self.manualCenterID == sessionID {
                    self.luna.readCenterPosition { [weak self] message in
                        DispatchQueue.main.async {
                            guard let self, self.manualCenterID == sessionID else { return }
                            self.manualCenterID = nil
                            self.cameraMessage = message
                        }
                    }
                    return
                }
                guard let self, self.calibrationPending, self.calibrationCommandSent,
                      self.calibrationSessionID == sessionID else { return }
                self.recenterReadyForConfirmation = true
            }
        }
        luna.onTrackingInterrupted = { [weak self] sessionID, reason in
            DispatchQueue.main.async {
                guard let self, self.trackingSessionID == sessionID else { return }
                self.requireFreshCalibration(reason: reason)
            }
        }
        backgroundKeeper.onState = { [weak self] active, error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.backgroundAudioActive = active
                self.backgroundError = error
                if !active, !self.appIsActive {
                    self.requireFreshCalibration(reason: LP.text("后台音频中断，已停止跟随。请重新校准。", "Background audio interrupted. Tracking stopped. Calibrate again."))
                }
            }
        }

        luna.setAutomaticRecenteringEnabled(automaticRecenteringEnabled)

        Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, self.autoStartEnabled, !self.directConnectionWanted, !self.isTargetConnected else { return }
            self.connectSelectedTarget()
        }
    }

    deinit {
        reconnectTask?.cancel()
    }

    var isTracking: Bool { trackingArmed }
    var isTargetConnected: Bool {
        switch controlTarget {
        case .lunaDirect: lunaState == .connected
        case .computerBridge: bridgeState == .connected
        }
    }
    var isLive: Bool {
        trackingArmed && motionState == .tracking && isTargetConnected && bodyReferenceReady
    }
    var bodyReferenceReady: Bool {
        bodyReferenceMode == .headOnly || bodyMotionState == .tracking
    }

    func toggleTargetConnection() {
        if isTargetConnected {
            disconnectSelectedTarget()
        } else {
            reconnectAttempt = 0
            connectSelectedTarget()
        }
    }

    func connectSelectedTarget() {
        switch controlTarget {
        case .lunaDirect:
            guard let port = UInt16(lunaPort),
                  !lunaHost.trimmingCharacters(in: .whitespaces).isEmpty else {
                lunaState = .failed(LP.text("请输入有效 Luna IP 和端口", "Enter a valid Luna address and port"))
                return
            }
            cancelDirectRetry()
            directConnectionWanted = true
            bridge.disconnect()
            luna.connect(host: lunaHost.trimmingCharacters(in: .whitespaces), port: port)
        case .computerBridge:
            guard let port = UInt16(bridgePort),
                  !bridgeHost.trimmingCharacters(in: .whitespaces).isEmpty else {
                bridgeState = .failed(LP.text("请输入有效电脑 IP 和端口", "Enter a valid computer address and port"))
                return
            }
            directConnectionWanted = false
            cancelDirectRetry()
            reconnectAttempt = 0
            luna.disconnect()
            bridge.connect(host: bridgeHost.trimmingCharacters(in: .whitespaces), port: port)
        }
    }

    func disconnectSelectedTarget() {
        requireFreshCalibration()
        switch controlTarget {
        case .lunaDirect:
            directConnectionWanted = false
            cancelDirectRetry()
            luna.disconnect()
        case .computerBridge:
            bridge.disconnect()
        }
    }

    func cancelHeadProbe() {
        guard sensorProbe != nil else { return }
        sensorProbe = nil
        if !trackingArmed && !calibrationPending { motionService.stop() }
    }

    @Published private(set) var headProbeMessage = ""
    func hasFreshHeadInput(for ticket: UUID) async -> Bool {
        guard !Task.isCancelled else { return false }
        cancelHeadProbe()
        sensorProbe = ticket
        probeBegan = ProcessInfo.processInfo.systemUptime
        probeHasSample = false
        motionService.start()
        headProbeMessage = ""
        var activeWait = 0.0
        var previous = probeBegan
        while sensorProbe == ticket && !Task.isCancelled && activeWait < 8 {
            let now = ProcessInfo.processInfo.systemUptime
            if appIsActive {
                activeWait += now - previous
                if probeHasSample && now - probeSampleAt <= maximumCalibrationSampleAge { return true }
                motionService.refreshAcquisition()
                if motionState == .denied { break }
            }
            previous = now
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        if sensorProbe == ticket { headProbeMessage = motionService.startupMessage }
        if sensorProbe == ticket { cancelHeadProbe() }
        return false
    }

    func calibrateAndStart() {
        headProbeMessage = ""
        guard appIsActive else { return }
        sensorProbe = nil
        luna.releaseStick()
        manualCenterID = nil
        trackingStopReason = nil
        trackingArmed = false
        trackingSessionID = nil
        calibrationPending = true
        calibrationCommandSent = false
        recenterReadyForConfirmation = false
        calibrationConfirmation = nil
        calibrationSessionID = UUID()
        latestRawPose = nil
        latestBodyPose = nil
        previousSensorTimestamp = nil
        sampleRateHz = 0
        luna.stopTracking()
        bridge.send(ControlPacket(type: "stop"))
        if backgroundTrackingEnabled { backgroundKeeper.start() } else { backgroundKeeper.stop() }
        motionService.start()
        updateBodyMotionService()
        if !isTargetConnected { connectSelectedTarget() }
        attemptCalibrationIfReady()
    }

    func stopTracking() {
        cancelHeadProbe()
        trackingArmed = false
        trackingSessionID = nil
        calibrationPending = false
        recenterReadyForConfirmation = false
        calibrationConfirmation = nil
        calibrationCommandSent = false
        calibrationSessionID = nil
        luna.stopTracking()
        bridge.send(ControlPacket(type: "stop"))
        motionService.stop()
        sampleRateHz = 0
        previousSensorTimestamp = nil
        bodyMotionService.stop()
        latestRawPose = nil
        latestBodyPose = nil
        backgroundKeeper.stop()
    }

    func stopAllMotion() {
        cancelShot()
        manualCenterID = nil
        releaseStick()
        stopTracking()
    }

    func recenter() {
        calibrateAndStart()
    }

    func setViewfinderOpen(_ open: Bool) {
        viewfinderOpen = open
        let visible = open && appIsActive && controlTarget == .lunaDirect
        if !visible, manualCenterID != nil {
            manualCenterID = nil
            luna.stopTracking()
        }
        luna.setViewfinderVisible(visible)
    }

    func retryViewfinder() { luna.retryPreview() }
    func armShutterMarks() { luna.armShutterMarks() }
    func markShot(start: Bool) { luna.markShot(start: start) }
    func playShot(seconds: Double) {
        guard !shot.running, !shot.marking, shot.start != nil, shot.end != nil else { return }
        if trackingArmed || calibrationPending { stopTracking() }
        let token = UUID()
        pendingPlayback = token
        luna.playShot(seconds: seconds) { [weak self] in
            DispatchQueue.main.async { if self?.pendingPlayback == token { self?.pendingPlayback = nil } }
        }
    }
    func playReference(_ frames: [ClipKeyframe]) {
        guard appIsActive, viewfinderOpen, preview.live, !shot.running, !shot.marking, !calibrationPending,
              manualCenterID == nil, shot.shutter == .off else { return }
        if trackingArmed { stopTracking() }
        let token = UUID()
        pendingPlayback = token
        luna.playReference(frames) { [weak self] in
            DispatchQueue.main.async { if self?.pendingPlayback == token { self?.pendingPlayback = nil } }
        }
    }
    func cancelShot() { pendingPlayback = nil; luna.cancelShot() }

    func moveStick(id: UUID, command: GimbalCommand, began: Bool, sampledAt: Double? = nil, stream: UUID? = nil) {
        guard appIsActive, viewfinderOpen, !shot.running, !trackingArmed, !calibrationPending,
              manualCenterID == nil, preview.live, let previewID = preview.id,
              stream == nil || stream == previewID else { return }
        luna.updateStick(id: id, previewID: previewID, command: command, began: began,
                         sampledAt: sampledAt ?? ProcessInfo.processInfo.systemUptime)
    }

    func releaseStick(id: UUID? = nil) { luna.releaseStick(id: id) }

    func centerFromViewfinder() {
        guard viewfinderOpen, appIsActive, lunaState == .connected, !trackingArmed,
              !calibrationPending, manualCenterID == nil else { return }
        cameraMessage = nil
        let id = UUID()
        manualCenterID = id
        luna.recenter(sessionID: id)
    }

    func recordFromViewfinder() {
        guard appIsActive, viewfinderOpen, controlTarget == .lunaDirect,
              lunaState == .connected, preview.live || recording == .recording else { return }
        luna.toggleRecording()
    }

    func setRecording(_ enabled: Bool) {
        guard appIsActive, viewfinderOpen, controlTarget == .lunaDirect, lunaState == .connected,
              !enabled || preview.live else { return }
        luna.setRecording(enabled)
    }

    var canBrowseReferences: Bool {
        controlTarget == .lunaDirect && lunaState == .connected && !trackingArmed && !calibrationPending &&
            !shot.running && !shot.marking && shot.shutter == .off && manualCenterID == nil && recording == .idle
    }

    func flip(stream: UUID) async throws { try await luna.flip(stream: stream) }
    func startSubject(id: UUID, stream: UUID, time: UInt64, box: CGRect) {
        luna.startSubject(id: id, stream: stream, time: time, box: box)
    }
    func stopSubject(_ id: UUID) { luna.stopSubject(id) }

    func framingThumbnail(after time: Double) -> (time: Double, image: [UInt8])? {
        guard #available(iOS 17.4, *), let frame = preview.trackingFrame(after: time),
              let image = AdaptiveThirds.thumbnail(frame.pixels) else { return nil }
        return (frame.time, image)
    }
    func composeSubject(id: UUID, rect: CGRect, time: UInt64, completion: @escaping (Bool) -> Void) {
        luna.composeSubject(id: id, rect: rect, time: time) { accepted in DispatchQueue.main.async { completion(accepted) } }
    }

    func cardRequest(_ code: UInt16, _ body: Data, timeout: Double = 5) async throws -> Data {
        guard controlTarget == .lunaDirect, lunaState == .connected else { throw URLError(.notConnectedToInternet) }
        return try await luna.cardRequest(code, body: body, timeout: timeout)
    }

    func takePhoto(stream: UUID, directoryRequest: Data? = nil) async -> PhotoShutterResult {
        guard appIsActive, viewfinderOpen, controlTarget == .lunaDirect,
              lunaState == .connected, preview.live, preview.id == stream, shot.shutter == .off else {
            return .unavailable
        }
        return await luna.takePhoto(stream: stream, directoryRequest: directoryRequest)
    }

    func confirmRecenter() {
        guard appIsActive, calibrationPending, recenterReadyForConfirmation else { return }
        recenterReadyForConfirmation = false
        prepareConfirmedCalibration()
    }

    private func prepareConfirmedCalibration() {
        guard calibrationPending, calibrationConfirmation == nil, let sessionID = calibrationSessionID else { return }
        calibrationConfirmation = CalibrationConfirmation(prepareAudio: {}, now: { ProcessInfo.processInfo.systemUptime })
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(CalibrationConfirmation.waitSeconds * 1_000_000_000))
            guard let self, self.calibrationSessionID == sessionID, self.waitingForConfirmedPose else { return }
            let reason = self.bodyReferenceMode == .phoneRelative
                ? "No fresh, synchronized AirPods and iPhone motion after centering. Tracking did not start."
                : "No fresh AirPods motion after centering. Tracking did not start."
            self.requireFreshCalibration(reason: reason)
        }
    }

    func handleAppActive(_ active: Bool, background: Bool = false) {
        appIsActive = active
        setViewfinderOpen(viewfinderOpen)
        if !active { if background { cancelHeadProbe() }; cancelDirectRetry(); cancelShot() }
        if active {
            if case .failed = lunaState { scheduleDirectReconnect() }
            if trackingArmed || calibrationPending {
                motionService.start()
                updateBodyMotionService()
                updateBackgroundKeeper()
            }
        } else if calibrationPending || !backgroundTrackingEnabled || !backgroundAudioActive {
            requireFreshCalibration(reason: LP.text("应用离开前台，已停止跟随。请重新校准。", "App inactive. Tracking stopped. Calibrate again."))
        }
    }

    private func switchControlTarget() {
        setViewfinderOpen(viewfinderOpen)
        requireFreshCalibration()
        directConnectionWanted = false
        cancelDirectRetry()
        reconnectAttempt = 0
        luna.disconnect()
        bridge.disconnect()
        connectSelectedTarget()
    }

    private func attemptCalibrationIfReady() {

        let now = ProcessInfo.processInfo.systemUptime
        guard appIsActive, calibrationPending, motionState == .tracking, isTargetConnected,
              let latestRawPose,
              PoseFreshness.accepts(latestRawPose.sensorTimestamp, at: now,
                                    maxAge: maximumCalibrationSampleAge) else { return }
        let bodyPose = bodyReferenceMode == .phoneRelative ? validBodyPose(for: latestRawPose) : nil
        if bodyReferenceMode == .phoneRelative, bodyPose == nil { return }

        if let confirmation = calibrationConfirmation {
            guard confirmation.accepts(head: latestRawPose.sensorTimestamp, body: bodyPose?.sensorTimestamp,
                                       at: now, maxAge: maximumCalibrationSampleAge) else { return }
            finishCalibration(using: latestRawPose, bodyPose: bodyPose)
            return
        }

        guard !calibrationCommandSent, let calibrationSessionID else { return }
        calibrationCommandSent = true
        pose = HeadPose()
        switch controlTarget {
        case .lunaDirect:
            luna.recenter(sessionID: calibrationSessionID)
        case .computerBridge:
            bridge.send(ControlPacket(type: "recenter"))
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self, self.calibrationPending, self.calibrationCommandSent,
                      self.calibrationSessionID == calibrationSessionID else { return }
                self.prepareConfirmedCalibration()
            }
        }
    }

    private func finishCalibration(using rawPose: RawHeadPose, bodyPose: RawBodyPose?) {
        guard let sessionID = calibrationSessionID else { return }
        processor.bodyReferenceEnabled = bodyReferenceMode == .phoneRelative
        processor.recenter(using: rawPose, bodyPose: bodyPose)
        pose = HeadPose(sensorTimestamp: rawPose.sensorTimestamp)
        calibrationPending = false
        calibrationCommandSent = false
        recenterReadyForConfirmation = false
        calibrationConfirmation = nil
        calibrationSessionID = nil
        trackingSessionID = sessionID
        trackingArmed = true
        if controlTarget == .lunaDirect { luna.startTracking(sessionID: sessionID, centeredAt: rawPose.sensorTimestamp) }
        lastLunaNotification = LP.text("校准成功，已建立姿态零点。", "Calibrated. Head position is now zeroed.")
    }

    private func requireFreshCalibration(reason: String = LP.text("连接中断：请重新校准", "Connection interrupted. Calibrate again.")) {
        guard trackingArmed || calibrationPending else { return }
        stopTracking()
        trackingStopReason = reason
        lastLunaNotification = reason
    }

    private func updateBackgroundKeeper() {
        if backgroundTrackingEnabled && (trackingArmed || calibrationPending) {
            backgroundKeeper.start()
        } else {
            backgroundKeeper.stop()
        }
    }

    private func updateBodyMotionService() {
        let shouldRun = bodyReferenceMode == .phoneRelative
            && (trackingArmed || calibrationPending)
        if shouldRun {
            bodyMotionService.start()
        } else {
            bodyMotionService.stop()
            latestBodyPose = nil
        }
    }

    private func cancelDirectRetry() {
        reconnectTask?.cancel()
        reconnectTask = nil
        retryDelay = nil
    }

    private func scheduleDirectReconnect() {
        guard appIsActive, directConnectionWanted, controlTarget == .lunaDirect,
              reconnectTask == nil else { return }
        let delaySeconds = min(8.0, pow(2.0, Double(reconnectAttempt)))
        reconnectAttempt += 1
        retryDelay = Int(delaySeconds)
        reconnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(
                nanoseconds: UInt64(delaySeconds * 1_000_000_000)
            )
            guard !Task.isCancelled, let self,
                  self.directConnectionWanted,
                  self.controlTarget == .lunaDirect else { return }
            self.reconnectTask = nil
            self.connectSelectedTarget()
        }
    }

    private func handle(_ rawPose: RawHeadPose) {
        if sensorProbe != nil, rawPose.sensorTimestamp >= probeBegan,
           PoseFreshness.accepts(rawPose.sensorTimestamp, at: ProcessInfo.processInfo.systemUptime, maxAge: maximumCalibrationSampleAge) { probeHasSample = true; probeSampleAt = rawPose.sensorTimestamp }
        guard trackingArmed || calibrationPending,
              PoseFreshness.accepts(rawPose.sensorTimestamp, at: ProcessInfo.processInfo.systemUptime,
                                    maxAge: maximumCalibrationSampleAge),
              rawPose.sensorTimestamp > (latestRawPose?.sensorTimestamp ?? 0) else { return }
        latestRawPose = rawPose
        if calibrationPending {
            attemptCalibrationIfReady()
        }
        guard trackingArmed else { return }
        processor.sensitivity = sensitivity
        processor.pitchSensitivity = pitchSensitivity
        processor.smoothing = smoothing
        processor.invertYaw = invertYaw
        processor.invertPitch = invertPitch
        processor.bodyReferenceEnabled = bodyReferenceMode == .phoneRelative
        let bodyPose: RawBodyPose?
        if bodyReferenceMode == .phoneRelative {
            guard let validPose = validBodyPose(for: rawPose) else {
                if let latestBodyPose,
                   abs(rawPose.sensorTimestamp - latestBodyPose.sensorTimestamp) > 0.25 {
                    let reason = LP.text("iPhone 姿态数据中断，请重新校准", "iPhone motion interrupted. Calibrate again.")
                    bodyMotionState = .failed(reason)
                    requireFreshCalibration(reason: reason)
                }
                return
            }
            bodyPose = validPose
        } else {
            bodyPose = nil
        }
        let processedPose = processor.process(rawPose, bodyPose: bodyPose) { input, filtered in
            ValidationTrace.shared.recordCharacterisation(.head_pose, at: input.sensorTimestamp, values: [
                "rawYawDeg": input.yawDeg, "rawPitchDeg": input.pitchDeg,
                "rawYawRate": input.yawRateDegPerSecond, "rawPitchRate": input.pitchRateDegPerSecond,
                "filteredYawDeg": filtered.yawDeg, "filteredPitchDeg": filtered.pitchDeg,
                "filteredYawRate": filtered.yawRateDegPerSecond, "filteredPitchRate": filtered.pitchRateDegPerSecond,
            ])
        }
        if bodyReferenceMode == .phoneRelative,
           processor.bodyMountTiltDeviationDeg > 35 {
            let reason = LP.text("手机固定角度变化过大，请固定后重新校准", "Phone reference moved. Secure it and calibrate again.")
            bodyMotionState = .failed(reason)
            requireFreshCalibration(reason: reason)
            return
        }
        pose = processedPose

        if let previousSensorTimestamp {
            let instantRate = 1.0 / max(1.0 / 240.0, rawPose.sensorTimestamp - previousSensorTimestamp)
            sampleRateHz = sampleRateHz == 0 ? instantRate : sampleRateHz * 0.9 + instantRate * 0.1
        }
        previousSensorTimestamp = rawPose.sensorTimestamp

        if controlTarget == .lunaDirect {
            luna.updatePose(pose)
            return
        }

        guard rawPose.sensorTimestamp - lastSentTimestamp >= 0.019 else { return }
        lastSentTimestamp = rawPose.sensorTimestamp
        bridge.send(
            PosePacket(
                seq: sequence,
                sentAtMs: Date().timeIntervalSince1970 * 1_000,
                yawDeg: pose.yawDeg,
                pitchDeg: pose.pitchDeg,
                rollDeg: pose.rollDeg
            )
        )
        sequence &+= 1
    }

    private func validBodyPose(for headPose: RawHeadPose) -> RawBodyPose? {
        guard bodyMotionState == .tracking, let latestBodyPose,
              PoseFreshness.accepts(latestBodyPose.sensorTimestamp,
                                    at: ProcessInfo.processInfo.systemUptime,
                                    maxAge: maximumCalibrationSampleAge),
              abs(headPose.sensorTimestamp - latestBodyPose.sensorTimestamp) <= 0.15 else {
            return nil
        }
        return latestBodyPose
    }
}
