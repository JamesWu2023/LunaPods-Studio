import AVFoundation
import Foundation

@MainActor
final class QwenSpeechOutput {
    enum Completion { case played, unavailable, interrupted }
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: Double(QwenSpeechProtocol.sampleRate), channels: 1)!
    private let session = URLSession(configuration: .ephemeral)
    private var socket: URLSessionWebSocketTask?
    private var task: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var active: UUID?
    private var pending = 0
    private var queuedSamples = 0
    private var bytes = Data()
    private var receivedAll = false
    private var onStart: (() -> Void)?
    private var onEnd: ((Completion) -> Void)?
    var isBusy: Bool { active != nil }
    var isPlaying: Bool { player.isPlaying && active != nil }

    init() {
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
    }

    func speak(_ text: String, language: ConversationLanguage, request: URLRequest, waitMilliseconds: UInt64,
               onStart: @escaping () -> Void, onEnd: @escaping (Completion) -> Void) {
        stop()
        let token = UUID()
        active = token
        self.onStart = onStart
        self.onEnd = onEnd
        let wire = QwenSpeechProtocol(language: language)
        let socket = session.webSocketTask(with: request)
        socket.maximumMessageSize = 512_000
        self.socket = socket
        socket.resume()
        armDeadline(token, milliseconds: waitMilliseconds)
        task = Task { [weak self] in
            do {
                try await socket.send(.string(wire.start()))
                var submitted = false
                while !Task.isCancelled {
                    let message = try await socket.receive()
                    guard let self, self.active == token else { return }
                    switch message {
                    case .string(let textFrame):
                        switch try wire.received(textFrame) {
                        case .ready:
                            guard !submitted else { continue }
                            submitted = true
                            try await socket.send(.string(wire.submit(text)))
                            try await socket.send(.string(wire.finish()))
                        case .done:
                            self.finishReceiving(token)
                            return
                        case .ignore: break
                        }
                    case .data(let pcm):
                        guard submitted else { continue }
                        try self.append(pcm, token: token)
                        if self.isPlaying { self.armDeadline(token, milliseconds: 4000) }
                    @unknown default: continue
                    }
                }
            } catch {
                self?.fail(token)
            }
        }
    }

    func stop() {
        active = nil
        deadline?.cancel()
        task?.cancel()
        socket?.cancel(with: .goingAway, reason: nil)
        deadline = nil
        task = nil
        socket = nil
        if player.isPlaying { player.stop() }
        if engine.isRunning { engine.stop() }
        pending = 0
        queuedSamples = 0
        bytes.removeAll(keepingCapacity: true)
        receivedAll = false
        onStart = nil
        onEnd = nil
    }

    private func armDeadline(_ token: UUID, milliseconds: UInt64) {
        deadline?.cancel()
        deadline = Task { [weak self] in
            try? await Task.sleep(nanoseconds: milliseconds * 1_000_000)
            guard !Task.isCancelled, let self else { return }
            self.fail(token)
        }
    }

    private func append(_ data: Data, token: UUID, flush: Bool = false) throws {
        bytes.append(data)
        let count = bytes.count / 2
        guard count > 0, count >= 1920 || flush || isPlaying else { return }
        queuedSamples += count
        guard queuedSamples <= QwenSpeechProtocol.sampleRate * 60,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
              let channel = buffer.floatChannelData?[0] else { throw URLError(.dataLengthExceedsMaximum) }
        buffer.frameLength = AVAudioFrameCount(count)
        bytes.withUnsafeBytes { (pcm: UnsafeRawBufferPointer) in
            for i in 0..<count {
                let bits = UInt16(pcm[i * 2]) | (UInt16(pcm[i * 2 + 1]) << 8)
                channel[i] = Float(Int16(bitPattern: bits)) / 32768
            }
        }
        bytes.removeFirst(count * 2)
        if !engine.isRunning { try engine.start() }
        pending += 1
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.active == token else { return }
                self.pending -= 1
                if self.receivedAll && self.pending == 0 { self.complete(token, result: .played) }
            }
        }
        if !player.isPlaying {
            player.play()
            let callback = onStart
            onStart = nil
            callback?()
        }
    }

    private func finishReceiving(_ token: UUID) {
        do { try append(Data(), token: token, flush: true) }
        catch { fail(token); return }
        receivedAll = true
        socket?.cancel(with: .normalClosure, reason: nil)
        deadline?.cancel()
        if pending == 0 { complete(token, result: isPlaying ? .played : .unavailable) }
        // An audio route interruption can prevent the last playback callback.
        else { armDeadline(token, milliseconds: UInt64(queuedSamples * 1000 / QwenSpeechProtocol.sampleRate + 3000)) }
    }

    private func fail(_ token: UUID) {
        complete(token, result: onStart == nil ? .interrupted : .unavailable)
    }

    private func complete(_ token: UUID, result: Completion) {
        guard active == token else { return }
        let callback = onEnd
        stop()
        callback?(result)
    }
}
