import Foundation

struct GimbalAngle: Equatable {
    var pitch: Double
    var yaw: Double

    // A successful GET_ANGLE at neutral may omit both proto3 zero-valued axes.
    init?(reply: Data) {
        guard let fields = CameraFields(reply), reply.isEmpty || fields.floats[3] != nil || fields.floats[4] != nil else { return nil }
        self.init(pitch: Double(fields.floats[3] ?? 0), yaw: Double(fields.floats[4] ?? 0))
        guard pitch.isFinite, yaw.isFinite, abs(pitch) <= 90.1, abs(yaw) <= 180.1 else { return nil }
    }

    init(pitch: Double, yaw: Double) { self.pitch = pitch; self.yaw = yaw }

    private func yawDelta(to other: Self) -> Double {
        let delta = other.yaw - yaw
        return delta > 180 ? delta - 360 : (delta < -180 ? delta + 360 : delta)
    }

    func distance(to other: Self) -> Double { max(abs(other.pitch - pitch), abs(yawDelta(to: other))) }

    func allowsPath(to other: Self) -> Bool {
        // On the verified firmware the unreachable yaw sector includes -90°.
        // Never interpolate a short arc through it, which would send the head the long way round.
        let end = yaw + yawDelta(to: other)
        let span = min(yaw, end)...max(yaw, end)
        return ![-450.0, -90.0, 270.0].contains(where: { span.contains($0) })
    }

    func towards(_ other: Self, fraction: Double) -> Self {
        let t = min(1, max(0, fraction))
        let ease = t * t * (3 - 2 * t)
        var nextYaw = yaw + yawDelta(to: other) * ease
        if nextYaw > 180 { nextYaw -= 360 }
        if nextYaw < -180 { nextYaw += 360 }
        return .init(pitch: pitch + (other.pitch - pitch) * ease, yaw: nextYaw)
    }

    var setBody: Data {
        var body = Data([8, 5, 42, 10])
        for (tag, value) in [(UInt8(21), pitch), (UInt8(29), yaw)] {
            body.append(tag)
            let bits = Float(value).bitPattern
            for shift in stride(from: 0, to: 32, by: 8) { body.append(UInt8(truncatingIfNeeded: bits >> shift)) }
        }
        return body
    }
}

enum ShutterTeach: Equatable { case off, startNext, readingStart, endNext, readingEnd }

struct ShotStatus: Equatable {
    var shutter: ShutterTeach = .off
    var start: GimbalAngle?
    var end: GimbalAngle?
    var running = false
    var marking = false
    var message = ""
}

// Runs on the camera's serial queue. At most one angle request is outstanding.
// The replay clock starts only after a fresh reading confirms the camera reached A.
final class ShotMotion {
    typealias Send = (Data, @escaping (Data?) -> Void) -> Void
    typealias CameraSend = (UInt16, Data, @escaping (Data?) -> Void) -> Void
    private enum Phase { case idle, locate, returning, checkStart, playing, checkEnd, setStartZoom, checkStartZoom }
    private var phase = Phase.idle
    private(set) var state = ShotStatus()
    var changed: ((ShotStatus) -> Void)?
    var brake: (() -> Void)?
    private var generation = UUID()
    private var waiting = false
    private var clip: [(time: Double, pose: GimbalAngle, zoom: Double?, easing: ZoomEasing?)] = []
    private var origin = GimbalAngle(pitch: 0, yaw: 0)
    private var began = 0.0
    private var duration = 5.0
    private var returnTime = 0.0
    private var lastRequest = -Double.infinity
    private var lastPoseAt = -Double.infinity
    private var lastZoomAt = -Double.infinity
    private var lastModeCheckAt = -Double.infinity
    private var lastZoomPollAt = -Double.infinity
    private var modeSnapshot: Data?
    private var zoomBank: UInt64?
    private var startZoom: Double?
    private var endZoom: Double?
    private var latestZoomTarget: Double?
    private var stopZoomWhenIdle = false
    private let now: () -> Double
    private let sendCamera: CameraSend
    init(now: @escaping () -> Double, send: @escaping Send, sendCamera: CameraSend? = nil) {
        self.now = now
        self.sendCamera = sendCamera ?? { _, body, reply in send(body, reply) }
    }

    private func publish(_ message: String) { state.message = message; changed?(state) }

    func armShutter() {
        guard !state.running, !state.marking else { return }
        state.start = nil; state.end = nil
        state.shutter = .startNext
        publish(LP.text("按机身录像键记起点，再按一次记终点。示范会保留一段录像。", "Press the camera record button for start, then again for end. The camera saves a rehearsal clip."))
    }

    func captureEdge(_ cue: RecordingCue) {
        switch (state.shutter, cue) {
        case (.startNext, .started): state.shutter = .readingStart; mark(start: true)
        case (.endNext, .stopped): state.shutter = .readingEnd; mark(start: false)
        case (.readingStart, .stopped), (.readingEnd, .started):
            cancel(LP.text("两次按键间隔太短，请重新示范。", "Marks were too close together. Teach the move again."))
        case (_, .uncertain) where state.shutter != .off:
            cancel(LP.text("相机状态未知，请重新示范。", "Camera state unknown. Teach the move again."))
        default: break
        }
    }

    func mark(start: Bool) {
        guard !state.running, !state.marking, !waiting else { return }
        state.marking = true
        changed?(state)
        request(Data([8, 6])) { [weak self] body in
            guard let self else { return }
            self.state.marking = false
            guard let body, let angle = GimbalAngle(reply: body) else {
                self.state.shutter = .off
                self.publish(LP.text("未能读取云台角度，请稳住后重试。", "Could not read the gimbal angle. Hold still and try again.")); return
            }
            if start { self.state.start = angle } else { self.state.end = angle }
            if self.state.shutter == .readingStart { self.state.shutter = .endNext }
            else if self.state.shutter == .readingEnd { self.state.shutter = .off }
            self.publish(start ? LP.text("已记起点", "Start marked") : LP.text("已记终点", "End marked"))
        }
    }

    static func acceptsReplay(from a: GimbalAngle, to b: GimbalAngle, seconds: Double) -> Bool {
        a.distance(to: b) >= 1 && seconds.isFinite && (1...60).contains(seconds) &&
            a.distance(to: b) * 1.5 / seconds <= 55 && a.allowsPath(to: b)
    }

    func play(seconds: Double) {
        guard !state.running, !state.marking, !waiting else { return }
        guard let a = state.start, let b = state.end else {
            publish(LP.text("请先记起点和终点", "Mark both the start and end first")); return
        }
        guard a.distance(to: b) >= 1 else {
            publish(LP.text("两个机位太接近，请转动云台再记终点。", "Marks are too close. Move the camera and mark the end again.")); return
        }
        guard Self.acceptsReplay(from: a, to: b, seconds: seconds) else {
            publish(LP.text("请延长运镜时间，或选择更近、避开后方限位的机位。", "Use a longer duration or closer marks away from the rear stop.")); return
        }
        clip.removeAll()
        duration = seconds
        phase = .locate
        state.running = true
        lastRequest = -Double.infinity
        lastPoseAt = -Double.infinity
        publish(LP.text("正在回到起点", "Returning to start"))
    }

    func playReference(_ frames: [ClipKeyframe]) {
        guard !state.running, !state.marking, !waiting, state.shutter == .off, FilmMoveDirector.valid(frames) else { return }
        clip.removeAll()
        modeSnapshot = nil; zoomBank = nil; startZoom = nil; endZoom = nil; latestZoomTarget = nil
        state.running = true; phase = .idle
        publish(LP.text("读取运镜起始机位", "Reading starting position"))
        request(Data([8, 6])) { [weak self] reply in
            guard let self else { return }
            guard let reply, let anchor = GimbalAngle(reply: reply) else { self.readFailed(); return }
            let path = frames.map { frame -> (time: Double, pose: GimbalAngle, zoom: Double?, easing: ZoomEasing?) in
                var yaw = anchor.yaw + frame.yaw
                if yaw > 180 { yaw -= 360 }; if yaw < -180 { yaw += 360 }
                return (frame.time, GimbalAngle(pitch: anchor.pitch + frame.pitch, yaw: yaw), frame.zoom, frame.zoomEasing)
            }
            guard path.allSatisfy({ (-55...87).contains($0.pose.pitch) && !(-128 ... -55).contains($0.pose.yaw) }),
                  zip(path, path.dropFirst()).allSatisfy({ $0.0.pose.allowsPath(to: $0.1.pose) }) else {
                self.cancel(LP.text("运镜会碰到云台限位。转动手柄重新构图后再试。", "Move reaches a gimbal limit. Turn the handle, reframe and try again.")); return
            }
            self.clip = path; self.duration = frames.last!.time
            guard let firstZoom = frames.first?.zoom, let finalZoom = frames.last?.zoom else {
                self.beginReferencePlayback()
                return
            }
            self.startZoom = firstZoom; self.endZoom = finalZoom
            self.readZoomSnapshot { snapshot in
                guard let snapshot else { self.zoomFailed(); return }
                self.modeSnapshot = snapshot.modeResponse; self.zoomBank = snapshot.functionMode
                if abs(snapshot.zoom - firstZoom) <= 0.1 {
                    self.beginReferencePlayback()
                } else {
                    self.latestZoomTarget = firstZoom
                    guard let body = LunaZoomProtocol.setRequest(firstZoom, functionMode: snapshot.functionMode) else { self.zoomFailed(); return }
                    self.phase = .setStartZoom
                    self.request(body, command: LunaZoomProtocol.setPhotographyOptionsCommand) { response in
                        guard LunaZoomProtocol.optionTypes(from: response ?? Data()).contains(LunaZoomProtocol.zoomOption) else { self.zoomFailed(); return }
                        self.phase = .checkStartZoom; self.began = self.now(); self.lastZoomPollAt = -Double.infinity
                        self.publish(LP.text("正在确认变焦起点", "Confirming zoom start"))
                    }
                }
            }
        }
    }

    private func beginReferencePlayback() {
        phase = .playing; began = now()
        lastPoseAt = -Double.infinity; lastZoomAt = -Double.infinity; lastModeCheckAt = now()
        publish(LP.text("正在回放运镜", "Replaying move"))
    }

    private func clipPosition(elapsed: Double) -> GimbalAngle? {
        guard let last = clip.last else { return nil }
        guard let i = clip.indices.dropFirst().first(where: { clip[$0].time > elapsed }) else { return last.pose }
        let a = clip[i-1], b = clip[i]
        let t = max(0, min(1, (elapsed-a.time)/(b.time-a.time)))
        var delta = b.pose.yaw - a.pose.yaw
        if delta > 180 { delta -= 360 }; if delta < -180 { delta += 360 }
        var yaw = a.pose.yaw + delta*t
        if yaw > 180 { yaw -= 360 }; if yaw < -180 { yaw += 360 }
        return GimbalAngle(pitch: a.pose.pitch + (b.pose.pitch-a.pose.pitch)*t, yaw: yaw)
    }

    private var clipHasZoom: Bool { clip.first?.zoom != nil }
    private var clipHasPanTilt: Bool {
        zip(clip, clip.dropFirst()).contains { abs($0.1.pose.yaw - $0.0.pose.yaw) > 0.05 || abs($0.1.pose.pitch - $0.0.pose.pitch) > 0.05 }
    }

    private func clipZoom(elapsed: Double) -> Double? {
        guard let first = clip.first, let start = first.zoom, let last = clip.last, let end = last.zoom else { return nil }
        if let easing = first.easing {
            let lastDifferent = clip.lastIndex { frame in frame.zoom.map { abs($0 - end) >= 0.05 } ?? false }
            let rampEnd = lastDifferent.flatMap { $0 + 1 < clip.count ? clip[$0 + 1].time : nil } ?? duration
            if elapsed >= rampEnd { return end }
            return start + (end - start) * easing.value(at: elapsed / rampEnd)
        }
        guard let index = clip.indices.dropFirst().first(where: { clip[$0].time > elapsed }) else { return end }
        let a = clip[index - 1], b = clip[index]
        guard let from = a.zoom, let to = b.zoom else { return nil }
        let progress = max(0, min(1, (elapsed - a.time) / (b.time - a.time)))
        return from + (to - from) * (b.easing?.value(at: progress) ?? progress)
    }

    private struct ZoomSnapshot {
        let zoom: Double
        let functionMode: UInt64
        let modeResponse: Data
    }

    private func readZoomSnapshot(_ completion: @escaping (ZoomSnapshot?) -> Void) {
        request(LunaZoomProtocol.modeRequest(), command: LunaZoomProtocol.getOptionsCommand) { [weak self] modes in
            guard let self, let modes, let bank = LunaFilterProtocol.functionMode(from: modes) else { completion(nil); return }
            self.request(LunaZoomProtocol.getRequest(functionMode: bank), command: LunaZoomProtocol.getPhotographyOptionsCommand) { reply in
                guard let reply, let zoom = LunaZoomProtocol.zoom(from: reply) else { completion(nil); return }
                self.request(LunaZoomProtocol.modeRequest(), command: LunaZoomProtocol.getOptionsCommand) { verifiedModes in
                    guard let verifiedModes, LunaFilterProtocol.sameCaptureMode(modes, verifiedModes),
                          LunaFilterProtocol.functionMode(from: verifiedModes) == bank else { completion(nil); return }
                    completion(ZoomSnapshot(zoom: zoom, functionMode: bank, modeResponse: verifiedModes))
                }
            }
        }
    }

    func cancel(_ message: String = "", clearMarks: Bool = false) {
        let wasMoving = state.running
        guard wasMoving || state.marking || state.shutter != .off || clearMarks else { return }
        if wasMoving, clipHasZoom, latestZoomTarget != nil { stopZoomWhenIdle = true }
        generation = UUID(); clip.removeAll()
        phase = .idle
        if clearMarks { state = ShotStatus() }
        state.shutter = .off
        state.running = false
        state.marking = false
        if wasMoving { brake?() }
        if stopZoomWhenIdle, !waiting { stopZoomWhenIdle = false; stopZoomAtCurrent() }
        publish(message)
    }

    func tick() {
        guard state.running, !waiting, let a = clip.first?.pose ?? state.start, let b = clip.last?.pose ?? state.end else { return }
        let time = now()
        if lastRequest.isFinite, time - lastRequest > 0.75 {
            cancel(LP.text("连接响应过慢，运镜已停止", "Camera link too slow. Move stopped.")); return
        }
        guard time - lastRequest >= 1.0 / 30.0 else { return }
        switch phase {
        case .locate, .checkStart, .checkEnd:
            guard time - lastRequest >= 0.08 else { return }
            request(Data([8, 6])) { [weak self] body in
                guard let self else { return }
                guard let body, let p = GimbalAngle(reply: body) else { self.readFailed(); return }
                let time = self.now()
                switch self.phase {
                case .locate:
                    guard p.allowsPath(to: a) else {
                        self.cancel(LP.text("回到起点会经过后方限位，请重新选点。", "Return path crosses the rear stop. Choose new marks.")); return
                    }
                    self.origin = p
                    self.began = time
                    self.returnTime = max(0.3, p.distance(to: a) / 30)
                    self.phase = .returning
                case .checkStart, .checkEnd:
                    let atStart = self.phase == .checkStart
                    if p.distance(to: atStart ? a : b) <= 1.2 {
                        if atStart {
                            self.phase = .playing; self.began = time
                            self.publish(LP.text("正在回放运镜", "Replaying move"))
                        } else if self.clipHasZoom {
                            self.readZoomSnapshot { snapshot in
                                guard let snapshot, let expected = self.endZoom,
                                      snapshot.functionMode == self.zoomBank,
                                      self.modeSnapshot.map({ LunaFilterProtocol.sameCaptureMode($0, snapshot.modeResponse) }) == true else {
                                    self.cancel(LP.text("变焦回读失败或拍摄模式已改变。", "Zoom read-back failed or the shooting mode changed.")); return
                                }
                                if abs(snapshot.zoom - expected) <= 0.12 {
                                    self.phase = .idle; self.state.running = false
                                    self.publish(LP.text("运镜与变焦已确认完成", "Move and zoom confirmed"))
                                } else if self.now() - self.began > 3 {
                                    self.cancel(LP.text("相机未能确认最终变焦，运镜已停止。", "Final zoom was not confirmed. Move stopped."))
                                } else {
                                    self.lastRequest = self.now()
                                }
                            }
                        } else {
                            self.phase = .idle; self.state.running = false
                            self.publish(LP.text("运镜完成", "Move complete"))
                        }
                    } else if time - self.began > 2.5 {
                        self.cancel(LP.text("未能确认到位，运镜已停止", "Position not confirmed. Move stopped."))
                    }
                default: break
                }
            }
        case .checkStartZoom:
            guard time - lastZoomPollAt >= 0.25 else { return }
            lastZoomPollAt = time
            readZoomSnapshot { [weak self] snapshot in
                guard let self, let snapshot, let expected = self.startZoom,
                      snapshot.functionMode == self.zoomBank,
                      self.modeSnapshot.map({ LunaFilterProtocol.sameCaptureMode($0, snapshot.modeResponse) }) == true else {
                    self?.cancel(LP.text("变焦起点无法确认，运镜已停止。", "Zoom start could not be confirmed. Move stopped.")); return
                }
                if abs(snapshot.zoom - expected) <= 0.1 {
                    self.beginReferencePlayback()
                } else if self.now() - self.began > 3 {
                    self.cancel(LP.text("相机未能到达变焦起点，运镜已停止。", "Camera did not reach the zoom start. Move stopped."))
                }
            }
        case .returning, .playing:
            let returning = phase == .returning
            let t = (time - began) / (returning ? returnTime : duration)
            let point = clipPosition(elapsed: time - began) ?? (returning ? origin : a).towards(returning ? a : b, fraction: t)
            if !returning, clipHasZoom {
                if time - lastModeCheckAt >= 0.6, let modeSnapshot {
                    lastModeCheckAt = time
                    request(LunaZoomProtocol.modeRequest(), command: LunaZoomProtocol.getOptionsCommand) { [weak self] response in
                        guard let self, let response,
                              LunaFilterProtocol.sameCaptureMode(modeSnapshot, response),
                              LunaFilterProtocol.functionMode(from: response) == self.zoomBank else {
                            self?.cancel(LP.text("拍摄模式已改变，变焦运镜停止。", "Shooting mode changed. Zoom move stopped.")); return
                        }
                    }
                    return
                }
                let targetZoom = clipZoom(elapsed: time - began)
                let zoomDue: Bool
                if let targetZoom {
                    zoomDue = (time - lastZoomAt >= 0.15 || t >= 1) &&
                        (latestZoomTarget.map { abs($0 - targetZoom) >= 0.04 } ?? true)
                } else { zoomDue = false }
                let poseDue = clipHasPanTilt && time - lastPoseAt >= 0.05
                if zoomDue, let targetZoom, let zoomBank, let body = LunaZoomProtocol.setRequest(targetZoom, functionMode: zoomBank) {
                    latestZoomTarget = targetZoom; lastZoomAt = time
                    request(body, command: LunaZoomProtocol.setPhotographyOptionsCommand) { [weak self] response in
                        guard LunaZoomProtocol.optionTypes(from: response ?? Data()).contains(LunaZoomProtocol.zoomOption) else { self?.zoomFailed(); return }
                    }
                    return
                }
                if poseDue {
                    lastPoseAt = time
                    sendAngle(point, t: t, returning: false)
                    return
                }
                if t >= 1 { phase = .checkEnd; began = time }
                return
            }
            guard time - lastPoseAt >= 0.04 else { return }
            lastPoseAt = time
            sendAngle(point, t: t, returning: returning)
        case .setStartZoom, .idle: break
        }
    }

    private func sendAngle(_ point: GimbalAngle, t: Double, returning: Bool) {
        request(point.setBody) { [weak self] body in
            guard let self else { return }
            guard let body, !body.isEmpty, let fields = CameraFields(body),
                  fields.numbers[1] == 1 || GimbalAngle(reply: body) != nil else { self.readFailed(); return }
            if t >= 1 {
                self.phase = returning ? .checkStart : .checkEnd
                self.began = self.now()
            }
        }
    }

    private func request(_ body: Data, command: UInt16 = LunaUcd2Protocol.gimbalCommand, completion: @escaping (Data?) -> Void) {
        guard !waiting else { return }
        let token = generation
        waiting = true
        lastRequest = now()
        sendCamera(command, body) { [weak self] reply in
            guard let self else { return }
            self.waiting = false
            guard self.generation == token else {
                if self.stopZoomWhenIdle { self.stopZoomWhenIdle = false; self.stopZoomAtCurrent() }
                return
            }
            completion(reply)
        }
    }

    private func stopZoomAtCurrent() {
        guard let expectedMode = modeSnapshot, let bank = zoomBank else { return }
        request(LunaZoomProtocol.modeRequest(), command: LunaZoomProtocol.getOptionsCommand) { [weak self] modes in
            guard let self, let modes, LunaFilterProtocol.sameCaptureMode(expectedMode, modes),
                  LunaFilterProtocol.functionMode(from: modes) == bank else { return }
            self.request(LunaZoomProtocol.getRequest(functionMode: bank), command: LunaZoomProtocol.getPhotographyOptionsCommand) { response in
                guard let response, let current = LunaZoomProtocol.zoom(from: response),
                      let body = LunaZoomProtocol.setRequest(current, functionMode: bank) else { return }
                self.request(body, command: LunaZoomProtocol.setPhotographyOptionsCommand) { _ in }
            }
        }
    }
    private func readFailed() {
        cancel(LP.text("相机未确认角度命令，运镜已停止。", "Angle command unconfirmed. Move stopped."))
    }

    private func zoomFailed() {
        cancel(LP.text("相机未确认变焦，运镜已停止。", "Camera did not confirm zoom. Move stopped."))
    }
}

