import AVFAudio
import CoreMotion
import SwiftUI
import simd

@MainActor
final class SpatialTrial: ObservableObject {
    enum Phase { case idle, waiting, checkingPose, listening, submitting, following }
    enum Purpose { case localization, poseCheck, route(RoutePlayback) }
    @Published private(set) var phase = Phase.idle
    @Published private(set) var status: String
    @Published private(set) var history: [TrialReading]
    @Published private(set) var displayedHeading: TrialBearing?
    @Published var field = TrialField.surround
    private static let storageKey = "spatialTrial.readings.v1"
    @Published private(set) var routeFrame: RoutePlayback.Frame?
    @Published private(set) var routeCompleted = false
    private var purpose = Purpose.localization
    private var routeStarted = 0.0
    private var latestRouteFrame: RoutePlayback.Frame?
    private var firstSample: Double?
    private var submitAt: Double?
    private var motion: HeadphoneMotionService?
    private var generation = UUID()
    private var reference: simd_quatd?
    private var aim = TrialBearing(azimuth: 0, elevation: 0)
    private var target = TrialBearing(azimuth: 0, elevation: 0)
    private var started = 0.0, lastSample = 0.0
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var sessionActive = false
    private var outputID: String?
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    init(status: String = LP.text("正视前方，点开始。保持原地，转头寻找一个固定声源。", "Face forward and tap Start. Stay still and turn your head to locate a fixed sound.")) {
        self.status = status
        history = UserDefaults.standard.data(forKey: Self.storageKey)
            .flatMap { try? JSONDecoder().decode([TrialReading].self, from: $0) } ?? []
    }

    func start(_ purpose: Purpose = .localization) {
        guard phase == .idle else { return }
        self.purpose = purpose
        routeCompleted = false
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            sessionActive = true
            guard let port = headphonePort, session.outputNumberOfChannels >= 2, !UIAccessibility.isMonoAudioEnabled else {
                stop(LP.text("请戴好两只支持头追的 AirPods，把 iPhone 播放输出切到耳机，并使用双声道。", "Wear both AirPods with head tracking. Set iPhone audio output to the earbuds and use stereo.")); return
            }
            outputID = port.uid
        } catch { stop(LP.text("音频输出启动失败。\(error.localizedDescription)", "Could not start audio output. \(error.localizedDescription)")); return }
        reference = nil
        firstSample = nil
        if case .localization = purpose { target = field.sample() }
        phase = .waiting
        status = LP.text("抬头正视前方。收到耳机姿态两秒后，以当时的朝向为零点。", "Look straight ahead. After two seconds of headset motion data, the current direction becomes zero.")
        started = now
        let ticket = UUID()
        generation = ticket
        let service = HeadphoneMotionService()
        motion = service
        service.onPose = { [weak self] pose in
            Task { @MainActor in self?.receive(pose, ticket: ticket) }
        }
        service.onState = { [weak self] state in
            Task { @MainActor in
                guard let self, self.generation == ticket else { return }
                switch state {
                case .denied: self.stop(LP.text("请在 iPhone 设置里允许 LunaPods 使用运动与健身。", "Allow LunaPods to access Motion & Fitness in iPhone Settings."))
                case .failed(let message): self.stop(LP.text("耳机姿态不可用。\(message)", "Headset motion is unavailable. \(message)"))
                case .waitingForAirPods where self.reference != nil: self.stop(LP.text("耳机已断开，本轮未计分。", "Headphones disconnected. This trial was not scored."))
                default: break
                }
            }
        }
        service.start()
    }

    private var headphonePort: AVAudioSessionPortDescription? {
        AVAudioSession.sharedInstance().currentRoute.outputs.first { [.bluetoothA2DP, .bluetoothLE].contains($0.portType) }
    }

    private func receive(_ pose: RawHeadPose, ticket: UUID) {
        guard generation == ticket, phase != .idle, pose.sensorTimestamp > lastSample,
              (0..<0.35).contains(now - pose.sensorTimestamp) else { return }
        let raw = pose.attitude
        let q = simd_quatd(ix: raw.x, iy: raw.y, iz: raw.z, r: raw.w)
        guard q.length.isFinite, q.length > 0.9 else { return }
        if reference != nil, pose.sensorTimestamp - lastSample > 0.35 {
            stop(LP.text("姿态数据已中断，本轮未计分。", "Motion data was interrupted. This trial was not scored.")); return
        }
        if phase == .waiting, pose.sensorTimestamp - lastSample > 0.35 { firstSample = nil }
        lastSample = pose.sensorTimestamp
        let attitude = q.normalized
        if reference == nil {
            if firstSample == nil { firstSample = lastSample }
            guard let firstSample, lastSample - firstSample >= 2 else { return }
            reference = attitude
            routeStarted = lastSample
        }
        guard let reference else { return }
        aim = SpatialTrialGeometry.heading(reference: reference, current: attitude)
        if case .poseCheck = purpose {
            if phase == .waiting {
                phase = .checkingPose
                status = LP.text("向右转，看水平方位是否变正；再回正、抬头，看仰角是否变正。", "Turn right and check that azimuth becomes positive. Face forward, then look up and check that elevation becomes positive.")
                displayedHeading = aim
            }
            return
        }
        let direction: SIMD3<Double>
        let playingPhase: Phase
        switch purpose {
        case .route(let playback):
            guard let frame = playback.frame(at: lastSample - routeStarted) else {
                check()
                guard phase == .following else { return }
                stop(LP.text("轨迹播放完毕。虚拟听者已到达洗衣机前。", "Route complete. The virtual listener has reached the washing machine."))
                routeCompleted = true
                return
            }
            latestRouteFrame = frame
            let offset = simd_normalize(frame.beacon - frame.listener)
            direction = SIMD3(offset.x, offset.y, 0)
            playingPhase = .following
        case .localization:
            direction = target.direction
            playingPhase = .listening
        case .poseCheck: return
        }
        let relative = SpatialTrialGeometry.headRelative(target: direction, reference: reference, current: attitude)
        let point = AVAudio3DPoint(x: Float(relative.x), y: Float(relative.z), z: -Float(relative.y))
        if phase == .waiting {
            do { try startSound(at: point) }
            catch { stop(LP.text("空间声音启动失败。\(error.localizedDescription)", "Could not start spatial audio. \(error.localizedDescription)")); return }
            phase = playingPhase
            status = playingPhase == .following ? LP.text("保持原地，听声音沿路线拐向哪里。", "Stay still and listen for which way the sound turns along the route.") : LP.text("头部姿态已接入。保持原地，转向你听到的声源。", "Head tracking is connected. Stay still and turn toward the sound source.")
        } else {
            player?.position = point
        }
        if phase == .submitting, let submitAt, lastSample >= submitAt { finish() }
    }

    /// A seamless, continuously audible, broad-band texture. Same signal at every angle.
    private func startSound(at point: AVAudio3DPoint) throws {
        let graph = AVAudioEngine(), environment = AVAudioEnvironmentNode(), node = AVAudioPlayerNode()
        let rate = graph.outputNode.outputFormat(forBus: 0).sampleRate
        guard rate > 0,
              let mono = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let stereo = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2),
              let buffer = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(rate * 2)),
              let samples = buffer.floatChannelData?[0] else { throw TrialAudioError.output }
        buffer.frameLength = buffer.frameCapacity
        var seed: UInt32 = 817, low: Float = 0
        for i in 0..<Int(buffer.frameLength) {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let noise = Float(seed) / Float(UInt32.max) * 2 - 1
            low += 0.25 * (noise - low)
            let phase = Double(i) / Double(buffer.frameLength)
            let edge = min(1, Double(min(i, Int(buffer.frameLength) - 1 - i)) / (rate * 0.004))
            samples[i] = Float(edge * (0.16 + 0.035 * cos(4 * .pi * phase))) * (0.55 * noise + low)
        }
        engine = graph; player = node
        graph.attach(environment); graph.attach(node)
        graph.connect(node, to: environment, format: mono)
        graph.connect(environment, to: graph.mainMixerNode, format: stereo)
        // Leave automatic listener tracking disabled; the IMU already rotates the source.
        node.renderingAlgorithm = .HRTFHQ
        node.position = point
        graph.prepare()
        try graph.start()
        node.scheduleBuffer(buffer, at: nil, options: .loops)
        node.play()
    }

    func check() {
        guard phase != .idle else { return }
        if headphonePort?.uid != outputID || UIAccessibility.isMonoAudioEnabled {
            stop(LP.text("耳机输出已改变，本轮未计分。", "Audio output changed. This trial was not scored."))
        } else if phase == .waiting, now - started > 20 {
            stop(LP.text("没有收到 AirPods 姿态。请检查耳机佩戴、型号和运动权限，再开始。", "No AirPods motion data received. Check fit, model, and Motion permissions, then try again."))
        } else if phase != .waiting, now - lastSample > 0.35 {
            stop(LP.text("姿态数据已中断，本轮未计分。", "Motion data was interrupted. This trial was not scored."))
        } else if (phase == .listening || phase == .submitting || phase == .following), engine?.isRunning != true {
            stop(LP.text("音频已中断，本轮未计分。", "Audio was interrupted. This trial was not scored."))
        } else if phase == .checkingPose {
            displayedHeading = aim
        } else if phase == .following {
            routeFrame = latestRouteFrame
        }
    }

    func submit() {
        check()
        guard phase == .listening else { return }
        phase = .submitting
        submitAt = now + 3
        status = LP.text("保持鼻尖正对你听到的位置。三秒后记录，声音随即停止。", "Keep your nose pointed toward the sound. Your direction will be recorded in three seconds, then the sound will stop.")
    }

    private func finish() {
        check()
        guard phase == .submitting else { return }
        let result = TrialReading(field: field, target: target, aim: aim)
        history.append(result)
        if history.count > 200 { history.removeFirst(history.count - 200) }
        if let data = try? JSONEncoder().encode(history) { UserDefaults.standard.set(data, forKey: Self.storageKey) }
        stop(LP.text(String(format: "本轮误差 %.0f°。水平偏差 %+.0f°，高低偏差 %+.0f°。", result.angle, result.horizontalOffset, result.verticalOffset),
                     String(format: "Error %.0f°. Horizontal offset %+.0f°, vertical offset %+.0f°.", result.angle, result.horizontalOffset, result.verticalOffset)))
    }

    func stop(_ reason: String) {
        generation = UUID()
        motion?.stop(); motion = nil
        player?.stop(); engine?.stop()
        engine = nil; player = nil; reference = nil; lastSample = 0; outputID = nil
        firstSample = nil; submitAt = nil; displayedHeading = nil
        latestRouteFrame = nil; routeFrame = nil; routeCompleted = false
        if sessionActive {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            sessionActive = false
        }
        phase = .idle
        status = reason
    }

    private enum TrialAudioError: LocalizedError {
        case output
        var errorDescription: String? { LP.text("没有可用的双声道输出。", "No stereo audio output is available.") }
    }
}

struct SpatialTrialView: View {
    @StateObject private var trial = SpatialTrial()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(trial.status).font(.title3).accessibilityIdentifier("trial.status")
                if trial.phase == .idle {
                    Picker(LP.text("测试范围", "Test range"), selection: $trial.field) {
                        ForEach(TrialField.allCases, id: \.self) { field in Text(field.title).tag(field) }
                    }.pickerStyle(.menu)
                    Button(LP.text("面朝正前方，开始一轮", "Face forward and start a trial")) { trial.start() }.buttonStyle(.borderedProminent)
                    Button(LP.text("无声核对头姿", "Check head tracking without sound")) { trial.start(.poseCheck) }.buttonStyle(.bordered)
                    if let summary = TrialSummary(history: trial.history, field: trial.field) {
                        results(summary)
                    }
                } else {
                    if let heading = trial.displayedHeading {
                        Text(LP.text(String(format: "水平方位 %+.0f° · 仰角 %+.0f°", heading.azimuth, heading.elevation), String(format: "Azimuth %+.0f° · elevation %+.0f°", heading.azimuth, heading.elevation)))
                            .monospacedDigit().font(.title3)
                    }
                    if trial.phase == .listening {
                        Button(LP.text("三秒后记录我的指向", "Record my direction in 3 seconds")) { trial.submit() }.buttonStyle(.borderedProminent)
                    }
                    Button(LP.text("结束，不计分", "End without scoring")) { trial.stop(LP.text("已结束，未计分。", "Ended. This trial was not scored.")) }
                }
                Text(LP.text("原地试听。听到声源后可转动身体面向身后。点记录后把头对准目标，等声音停止再看屏幕。", "Listen while standing still. Turn your body toward sounds behind you. After tapping Record, point your head at the target. Wait for the sound to stop before checking the screen."))
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding().frame(maxWidth: 620, alignment: .leading)
        }
        .navigationTitle(LP.text("AirPods 声源定位", "AirPods sound localization"))
        .modifier(SpatialPlaybackLifecycle(trial: trial))
    }

    private func results(_ summary: TrialSummary) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(LP.text("\(trial.field.title) · \(summary.samples.count) 轮", "\(trial.field.title) · \(summary.samples.count) trials")).font(.headline)
            Text(LP.text(String(format: "平均 %.1f° · 中位数 %.1f°", summary.mean, summary.median), String(format: "Mean %.1f° · median %.1f°", summary.mean, summary.median)))
            Text(LP.text(String(format: "同一批目标，每轮朝正前方会差 %.1f°（平均）。", summary.frontMean), String(format: "For the same targets, facing forward varies by %.1f° on average.", summary.frontMean)))
            Text(LP.text("误差 ≤10° 的有 \(summary.samples.filter { $0.angle <= 10 }.count) 轮。", "\(summary.samples.filter { $0.angle <= 10 }.count) trials were within 10°."))
            if let last = summary.samples.last {
                Text(LP.text(String(format: "上轮目标：方位 %+.0f°，仰角 %+.0f°。\n实际指向：方位 %+.0f°，仰角 %+.0f°。", last.target.azimuth, last.target.elevation, last.aim.azimuth, last.aim.elevation),
                             String(format: "Last target: azimuth %+.0f°, elevation %+.0f°.\nActual direction: azimuth %+.0f°, elevation %+.0f°.", last.target.azimuth, last.target.elevation, last.aim.azimuth, last.aim.elevation)))
            }
            ShareLink(LP.text("分享本范围逐轮数据", "Share trial data for this range"), item: summary.csv)
            Text(LP.text("本机保留最近 200 轮。角度向右、向上为正。", "The last 200 trials are stored on this phone. Right and up angles are positive.")).font(.footnote).foregroundStyle(.secondary)
        }
    }
}

struct SpatialPlaybackLifecycle: ViewModifier {
    let trial: SpatialTrial
    @Environment(\.scenePhase) private var scenePhase
    private let timer = Timer.publish(every: 0.1, on: .main, in: .common).autoconnect()

    func body(content: Content) -> some View {
        content
            .onReceive(timer) { _ in trial.check() }
            .onChange(of: scenePhase) { phase in
                if phase == .background { trial.stop(LP.text("回到前台后可重新开始。", "Return to the app to start again.")) }
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { event in
                if trial.phase != .idle,
                   let code = event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                   code == AVAudioSession.InterruptionType.began.rawValue { trial.stop(LP.text("音频被中断，请重新开始。", "Audio was interrupted. Please start again.")) }
            }
            .onDisappear { trial.stop(LP.text("已退出。", "Closed.")) }
    }
}
