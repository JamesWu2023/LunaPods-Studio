import SwiftUI
import UIKit
import AVFAudio

@MainActor
final class AcousticMapModel: ObservableObject {
    enum Mode { case idle, live, practice }
    @Published private(set) var mode = Mode.idle
    @Published private(set) var status = LP.text("原地拿稳手机，后摄朝向你想了解的位置。", "Hold still with the rear camera facing the area you want to explore.")
    @Published private(set) var frame: AcousticInputFrame?
    @Published private(set) var targets: [AcousticTarget] = []
    @Published private(set) var selectedSector: AcousticSector?
    @Published private(set) var lastCue = ""
    @Published private(set) var automatic = false
    @Published private(set) var playing = false
    @Published var singleEar: Bool {
        didSet {
            audio.singleEarMode = singleEar
            UserDefaults.standard.set(singleEar, forKey: "acoustic.singleEar")
            silence()
        }
    }
    @Published private(set) var orientation: UIInterfaceOrientation = .portrait

    private let source = AcousticDepthSource()
    private let audio = AcousticMapAudio()
    private var filter = AcousticMapFilter()
    private var startedAt: TimeInterval = 0
    private var lastIssue: String?
    private var soundedSector: AcousticSector?
    private var soundIsColor = false
    private var soundIsOutline = false
    private var pacer = AcousticScanPacer()
    private var soundTarget: AcousticTarget?
    private var voiceBluetooth: Set<String> = []
    private var voiceTransitionUntil: TimeInterval = 0
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    var focused: AcousticTarget? {
        if let sector = selectedSector { return targets.first { $0.sector == sector } }
        return targets.first
    }
    var supported: Bool { AcousticDepthSource.supported }
    var visualTarget: AcousticTarget? { playing ? soundTarget : focused }

    init() {
        singleEar = UserDefaults.standard.bool(forKey: "acoustic.singleEar")
        audio.singleEarMode = singleEar
        source.onFrame = { [weak self] frame in self?.receive(frame) }
        source.onIssue = { [weak self] message in self?.issue(message) }
        audio.onInterruption = { [weak self] in
            guard let self, self.mode != .idle else { return }
            self.stop(LP.text("音频设备已改变或中断，探查已暂停。", "Audio output changed or was interrupted. Exploration paused."))
        }
        audio.isExpectedVoiceRoute = { [weak self] in
            guard let self, self.now <= self.voiceTransitionUntil else { return false }
            return !self.voiceBluetooth.isDisjoint(with: self.bluetoothOutputs)
        }
    }

    private var bluetoothOutputs: Set<String> {
        Set(AVAudioSession.sharedInstance().currentRoute.outputs.filter {
            [.bluetoothA2DP, .bluetoothHFP, .bluetoothLE].contains($0.portType)
        }.map(\.portName))
    }

    func beginVoice() {
        setAutomatic(false)
        voiceBluetooth = bluetoothOutputs
        voiceTransitionUntil = .infinity
    }

    func endVoice() {
        voiceTransitionUntil = now + 0.75
    }

    func start() {
        guard supported else { stop(LP.text("这台设备没有可用的场景深度。可以先试听练习。", "Scene depth is unavailable on this device. You can try the listening practice.")); return }
        stop()
        mode = .live
        startedAt = now
        status = LP.text("正在等待后摄深度。", "Waiting for rear-camera depth.")
        updateOrientation()
        source.start(orientation: orientation)
    }

    func practice() {
        stop()
        mode = .practice
        filter.ingest(AcousticPractice.frame(at: now - 0.15), now: now)
        receive(AcousticPractice.frame(at: now))
        status = LP.text("练习场景。左侧桌面、前方墙面、右侧门。", "Practice scene. Table on the left, wall ahead, door on the right.")
    }

    func stop(_ message: String = LP.text("已停止。", "Stopped.")) {
        mode = .idle
        voiceTransitionUntil = 0
        voiceBluetooth = []
        automatic = false
        pacer = AcousticScanPacer()
        source.stop()
        silence()
        filter.clear()
        frame = nil
        targets = []
        selectedSector = nil
        lastIssue = nil
        status = message
    }

    func silence() {
        audio.stop()
        soundTarget = nil
        playing = false
        soundedSector = nil
        lastCue = ""
    }

    func setAutomatic(_ enabled: Bool) {
        silence()
        automatic = enabled && mode == .live
        pacer = AcousticScanPacer()
    }

    func tick() {
        let audible = soundTarget != nil && audio.isPlaying
        if audible != playing { playing = audible }
        guard mode == .live else { return }
        updateOrientation()
        if !filter.isFresh(at: now), filter.timestamp != nil || (lastIssue == nil && now - startedAt > 2) {
            issue(LP.text("暂时没有新鲜的深度数据。请拿稳手机。", "No fresh depth data. Hold the phone steady."))
        }
    }

    private func updateOrientation() {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }),
            scene.interfaceOrientation != .unknown, scene.interfaceOrientation != orientation else { return }
        orientation = scene.interfaceOrientation
        if mode == .live {
            issue(LP.text("手机方向已改变，正在重新测量。", "Phone orientation changed. Measuring again."))
            source.setOrientation(orientation)
        }
    }

    private func receive(_ input: AcousticInputFrame) {
        guard mode != .idle else { return }
        filter.ingest(input, now: now)
        guard filter.timestamp == input.timestamp else {
            if !filter.isFresh(at: now) { issue(LP.text("深度数据过期，正在重新测量。", "Depth data is stale. Measuring again.")) }
            return
        }
        lastIssue = nil
        frame = input
        targets = filter.targets
        if let old = soundTarget, let sector = soundedSector {
            let new = targets.first { $0.sector == sector }
            if new == nil || new?.family != old.family || (soundIsColor && new?.color != old.color) ||
                (soundIsOutline && new.flatMap({ input.outline(for: $0) }) == nil) ||
                abs((new?.meters ?? 0) - old.meters) > max(0.25, old.meters * 0.2) {
                silence()
            }
        }
        if mode == .live {
            status = targets.isEmpty ? LP.text("当前视野还没有稳定的测量。", "No stable measurements in the current view.") : LP.text("手机视野内有\(targets.count)个方向可听。", "\(targets.count) directions in the phone's view can be heard.")
            if automatic, pacer.next(targets.first, at: now) { listen() }
        }
    }

    private func issue(_ message: String) {
        guard mode == .live else { return }
        if lastIssue != message || frame != nil {
            let hadMeasurement = !targets.isEmpty
            silence()
            _ = pacer.next(nil, at: now)
            filter.clear()
            frame = nil
            targets = []
            status = message
            lastIssue = message
            if hadMeasurement && automatic { feedback(LP.text("测量已暂停。", "Measurement paused.")) }
            else if UIAccessibility.isVoiceOverRunning && (hadMeasurement ||
                    (LP.english ? message.localizedCaseInsensitiveContains("permission") || message.localizedCaseInsensitiveContains("settings") : message.contains("权限") || message.contains("设置"))) {
                UIAccessibility.post(notification: .announcement, argument: message)
            }
        }
    }

    func listen(sector: AcousticSector? = nil, color: Bool = false, explain: Bool = false, outline: Bool = false) {
        silence()
        selectedSector = sector
        guard mode == .practice || (mode == .live && filter.isFresh(at: now)) else {
            feedback(LP.text("当前没有可用测量。", "No measurement is available.")); return
        }
        guard let target = focused else { feedback(LP.text("这个方向还没有稳定的测量。", "There is no stable measurement in this direction.")); return }
        selectedSector = target.sector
        if color && target.color == nil { feedback(LP.text("这处表面的颜色尚不确定。", "The surface color is uncertain.")); return }
        if outline {
            guard let vertices = frame?.outline(for: target) else {
                feedback(LP.text("还没有这处表面完整、可区分的轮廓。", "A complete, distinct outline is not available for this surface.")); return
            }
            do { try audio.playOutline(vertices: vertices); lastCue = LP.text("平面轮廓 · ", "Plane outline · ") + AcousticFamily.displayLabel(target.label) }
            catch { feedback(LP.text("轮廓暂时无法播放。", "Could not play the outline right now.")); return }
        } else if explain {
            let appearance = target.color.map { LP.text("，颜色约为\($0.title)", ", color appears to be \($0.title.lowercased())") } ?? LP.text("，颜色不确定", ", color uncertain")
            lastCue = target.phrase + appearance
            audio.speak(lastCue)
        } else {
            do {
                try audio.play(direction: target.x * 2 - 1, meters: target.meters,
                               family: target.family, color: color ? target.color : nil)
                lastCue = color ? LP.text("颜色声码 · \(target.color?.title ?? "")", "Color cue · \(target.color?.title.lowercased() ?? "")") : target.phrase
            } catch { feedback(LP.text("声音未能播放。请检查音量和输出设备，再点一次。", "Could not play audio. Check the volume and output device, then try again.")); return }
        }
        soundedSector = target.sector
        soundTarget = target
        playing = audio.isPlaying
        soundIsColor = color
        soundIsOutline = outline
    }

    func example(family: AcousticFamily, color: AcousticColor? = nil) {
        silence()
        do {
            try audio.play(direction: 0, meters: 1.6, family: family, color: color)
            lastCue = LP.text("试听 · ", "Preview · ") + (color?.title ?? family.title)
        } catch { feedback(LP.text("声音未能播放。", "Could not play audio.")) }
    }

    func command(_ intent: AcousticIntent) {
        switch intent {
        case .stop: stop()
        case .nearby: listen()
        case .left: listen(sector: .left)
        case .center: listen(sector: .center)
        case .right: listen(sector: .right)
        case .color: listen(sector: selectedSector, color: true)
        case .outline: listen(sector: selectedSector, outline: true)
        case .explain: listen(sector: selectedSector, explain: true)
        }
    }

    private func feedback(_ message: String) {
        lastCue = message
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        if UIAccessibility.isVoiceOverRunning { UIAccessibility.post(notification: .announcement, argument: message) }
        else { audio.speak(message) }
    }
}
