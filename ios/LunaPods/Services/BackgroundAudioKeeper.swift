import AVFAudio
import Foundation

final class BackgroundAudioKeeper {
    private(set) static var holdsAudioSession = false
    var onState: ((Bool, String?) -> Void)?

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var silentBuffer: AVAudioPCMBuffer?
    private var configured = false
    private var shouldRun = false
    private var observers: [NSObjectProtocol] = []

    init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            self?.handleInterruption(notification)
        })
        observers.append(center.addObserver(
            forName: AVAudioSession.mediaServicesWereLostNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.shouldRun else { return }
            self.onState?(false, LP.text("系统音频服务中断", "System audio service interrupted"))
        })
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    func start() {
        if shouldRun && engine.isRunning && player.isPlaying { return }
        shouldRun = true
        do {
            try configureIfNeeded()
            try AVAudioSession.sharedInstance().setActive(true)
            if !engine.isRunning {
                try engine.start()
            }
            if !player.isPlaying {
                guard let silentBuffer else { throw KeeperError.bufferUnavailable }
                player.scheduleBuffer(silentBuffer, at: nil, options: .loops)
                player.play()
            }
            Self.holdsAudioSession = true
            onState?(true, nil)
        } catch {
            onState?(false, LP.text("后台音频启动失败：\(error.localizedDescription)", "Could not start background audio: \(error.localizedDescription)"))
        }
    }

    func stop() {
        guard shouldRun || engine.isRunning else { return }
        shouldRun = false
        Self.holdsAudioSession = false
        player.stop()
        engine.stop()
        let session = AVAudioSession.sharedInstance()
        if session.category != .playAndRecord {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
        }
        onState?(false, nil)
    }

    private func configureIfNeeded() throws {
        guard !configured else { return }
        let session = AVAudioSession.sharedInstance()
        if session.category != .playAndRecord {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        }

        guard let format = AVAudioFormat(
            standardFormatWithSampleRate: 8_000,
            channels: 1
        ), let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_000) else {
            throw KeeperError.bufferUnavailable
        }
        buffer.frameLength = buffer.frameCapacity
        if let channel = buffer.floatChannelData?[0] {
            channel.initialize(repeating: 0, count: Int(buffer.frameLength))
        }

        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = 0
        engine.prepare()
        silentBuffer = buffer
        configured = true
    }

    private func handleInterruption(_ notification: Notification) {
        guard shouldRun,
              let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
        switch type {
        case .began:
            onState?(false, LP.text("后台音频被中断", "Background audio interrupted"))
        case .ended:
            let options = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            if AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume) {
                start()
            }
        @unknown default:
            onState?(false, LP.text("后台音频状态未知", "Background audio state unknown"))
        }
    }

    private enum KeeperError: LocalizedError {
        case bufferUnavailable

        var errorDescription: String? { LP.text("无法创建后台音频保活缓冲区", "Could not create the background audio buffer") }
    }
}
