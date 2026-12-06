import Foundation
#if canImport(UIKit)
import AVFAudio
import UIKit
#endif

/// Planar float PCM shared by the app and the offline listening-sample exporter.
struct AcousticPCM {
    static let sampleRate = 24_000.0
    var left: [Float]
    var right: [Float]

    init(frames: Int) {
        left = Array(repeating: 0, count: frames)
        right = left
    }
}

/// Two soft pulses. The interval represents distance; left/right level represents
/// direction relative to the phone. These are prototype thresholds, not calibrated ranges.
struct AcousticMapTone {
    static let sampleRate = AcousticPCM.sampleRate
    let family: AcousticFamily
    let secondPulse: Double
    let pan: Double
    let peak: Double
    let firstHz: Double
    let secondHz: Double
    let directionClicks: Int

    init?(direction: Double, meters: Double, stereo: Bool, family: AcousticFamily, color: AcousticColor? = nil,
          singleEar: Bool = false) {
        guard direction.isFinite, meters.isFinite, meters > 0 else { return nil }
        self.family = family
        pan = stereo && !singleEar ? min(1, max(-1, direction)) * 0.75 : 0
        let third = 1.0 / 3.0
        directionClicks = singleEar ? (direction < -third ? 1 : (direction < third ? 2 : 3)) : 0
        let distance = min(1, max(0, (meters - 0.4) / 2.6))
        secondPulse = 0.14 + distance * 0.19
        peak = 0.16 - distance * 0.05
        let semitones: Double
        switch color {
        case .red: (firstHz, semitones) = (520, 7)
        case .yellow: (firstHz, semitones) = (520, 4)
        case .green: (firstHz, semitones) = (520, 0)
        case .blue: (firstHz, semitones) = (520, -7)
        case .neutral: (firstHz, semitones) = (520, -3)
        case .dark: (firstHz, semitones) = (330, 0)
        case .light: (firstHz, semitones) = (780, 0)
        case nil:
            semitones = 0
            switch family {
            case .surface: firstHz = 510
            case .furniture: firstHz = 440
            case .enclosure: firstHz = 345
            case .opening: firstHz = 675
            }
        }
        secondHz = firstHz * pow(2, semitones / 12)
    }

    private var pulseSeconds: Double {
        switch family {
        case .surface: return 0.075
        case .furniture: return 0.070
        case .enclosure: return 0.110
        case .opening: return 0.105
        }
    }

    private func sample(phase: Double, progress: Double) -> Float {
        let fade = sin(.pi * progress)
        let fundamental = sin(phase)
        switch family {
        case .surface:
            return Float(fade * fade * fundamental)
        case .furniture:
            let knock = 0.60 * fundamental + 0.27 * sin(2 * phase) + 0.13 * sin(4 * phase)
            return Float(knock * min(1, progress * 14) * (1 - progress) * exp(-2 * progress))
        case .enclosure:
            let resonance = 0.73 * fundamental + 0.18 * sin(3 * phase) + 0.09 * sin(5 * phase)
            return Float(fade * resonance)
        case .opening:
            let bell = 0.75 * fundamental + 0.25 * sin(2.6 * phase)
            return Float(bell * min(1, progress * 18) * (1 - progress))
        }
    }

    func render() -> AcousticPCM {
        let rate = Self.sampleRate
        let pulseFrames = Int(pulseSeconds * rate)
        let secondStart = Int(secondPulse * rate)
        let clickFrames = Int(0.023 * rate), clickInterval = Int(0.075 * rate)
        let prefix = directionClicks == 0 ? 0 : (directionClicks - 1) * clickInterval + clickFrames + Int(0.08 * rate)
        let frames = prefix + secondStart + pulseFrames
        var pcm = AcousticPCM(frames: frames)
        for click in 0..<directionClicks {
            for i in 0..<clickFrames {
                let fade = sin(.pi * Double(i) / Double(clickFrames - 1))
                let tick = Float(0.10 * fade * fade * sin(2 * .pi * 1_480 * Double(i) / rate))
                let j = click * clickInterval + i
                pcm.left[j] = tick
                pcm.right[j] = tick
            }
        }
        let angle = (pan + 1) * .pi / 4
        let left = Float(peak * cos(angle))
        let right = Float(peak * sin(angle))
        for frame in 0..<(frames-prefix) {
            let tick = frame < secondStart ? frame : frame - secondStart
            var value: Float = 0
            if tick < pulseFrames {
                let hz = frame < secondStart ? firstHz : secondHz
                let phase = 2 * .pi * hz * Double(tick) / rate
                value = sample(phase: phase, progress: Double(tick) / Double(pulseFrames - 1))
            }
            pcm.left[prefix+frame] = value * left
            pcm.right[prefix+frame] = value * right
        }
        return pcm
    }
}

struct AcousticOutlineTone {
    static let duration = 0.8
    let vertices: [CGPoint]
    private let cumulative: [Double]

    init?(vertices input: [CGPoint]) {
        guard (3...193).contains(input.count), input.allSatisfy({
            $0.x.isFinite && $0.y.isFinite && (0...1).contains($0.x) && (0...1).contains($0.y)
        }) else { return nil }
        var path = input
        // ARKit lists boundary vertices without repeating the start; accept both conventions.
        if path.first == path.last { path.removeLast() }
        guard (3...192).contains(path.count) else { return nil }
        var area = 0.0
        for i in path.indices {
            let a = path[i], b = path[(i + 1) % path.count], c = path[(i + 2) % path.count]
            guard hypot(b.x - a.x, b.y - a.y) > 0.00001 else { return nil }
            area += a.x * b.y - a.y * b.x
            if abs(Self.cross(a, b, c)) < 1e-10 && (b.x-a.x)*(c.x-b.x) + (b.y-a.y)*(c.y-b.y) < 0 {
                return nil // Adjacent edges backtrack along each other.
            }
            for j in path.indices where j > i + 1 && !(i == 0 && j == path.count - 1) {
                if Self.intersects(a, b, path[j], path[(j + 1) % path.count]) { return nil }
            }
        }
        guard abs(area) >= 0.001 else { return nil }
        if area < 0 { path.reverse() } // clockwise in screen coordinates (y down)
        guard let start = path.indices.min(by: {
            let a = path[$0], b = path[$1]
            return a.y == b.y ? a.x < b.x : a.y < b.y
        }) else { return nil }
        let ordered = Array(path[start...]) + Array(path[..<start])
        var lengths: [Double] = [0]
        var total = 0.0
        for i in ordered.indices {
            let a = ordered[i], b = ordered[(i + 1) % ordered.count]
            total += hypot(b.x-a.x, b.y-a.y)
            lengths.append(total)
        }
        vertices = ordered
        cumulative = lengths
    }

    private static func cross(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> Double {
        (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
    }

    private static func intersects(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> Bool {
        let epsilon = 1e-10
        guard max(min(a.x,b.x), min(c.x,d.x)) <= min(max(a.x,b.x), max(c.x,d.x)) + epsilon,
              max(min(a.y,b.y), min(c.y,d.y)) <= min(max(a.y,b.y), max(c.y,d.y)) + epsilon else { return false }
        func side(_ value: Double) -> Int { abs(value) <= epsilon ? 0 : (value > 0 ? 1 : -1) }
        return side(cross(a,b,c)) * side(cross(a,b,d)) <= 0 && side(cross(c,d,a)) * side(cross(c,d,b)) <= 0
    }

    /// Progress increases with arclength in normalized image coordinates.
    func point(at progress: Double, edge: inout Int) -> CGPoint {
        let distance = min(1, max(0, progress)) * cumulative[vertices.count]
        while edge + 1 < vertices.count && cumulative[edge + 1] < distance { edge += 1 }
        let a = vertices[edge], b = vertices[(edge + 1) % vertices.count]
        let t = (distance - cumulative[edge]) / (cumulative[edge + 1] - cumulative[edge])
        return CGPoint(x: a.x + (b.x-a.x)*t, y: a.y + (b.y-a.y)*t)
    }

    func render(stereo: Bool) -> AcousticPCM {
        let frames = Int(Self.duration * AcousticPCM.sampleRate)
        var pcm = AcousticPCM(frames: frames)
        var edge = 0, phase = 0.0
        for i in 0..<frames {
            let p = point(at: Double(i)/Double(frames-1), edge: &edge)
            let frequency = 310 * pow(3, 1 - Double(p.y))
            let pan: Double = stereo ? (2 * Double(p.x) - 1) * 0.75 : 0
            let angle: Double = (pan + 1) * Double.pi / 4
            // Only the first and last 12 ms fade; polygon corners stay continuous.
            let fade = min(1, Double(min(i,frames-1-i)) / (0.012 * AcousticPCM.sampleRate))
            let value = 0.13 * fade * sin(phase)
            pcm.left[i] = Float(value * cos(angle))
            pcm.right[i] = Float(value * sin(angle))
            phase += 2 * .pi * frequency / AcousticPCM.sampleRate
        }
        return pcm
    }
}

#if canImport(UIKit)
extension AcousticPCM {
    func buffer() -> AVAudioPCMBuffer? {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Self.sampleRate, channels: 2),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(left.count)),
              let channels = buffer.floatChannelData else { return nil }
        buffer.frameLength = AVAudioFrameCount(left.count)
        left.withUnsafeBufferPointer { if let p = $0.baseAddress { channels[0].update(from: p, count: $0.count) } }
        right.withUnsafeBufferPointer { if let p = $0.baseAddress { channels[1].update(from: p, count: $0.count) } }
        return buffer
    }
}

@MainActor
final class AcousticMapAudio {
    var isPlaying: Bool { player?.isPlaying == true || speech?.isSpeaking == true }
    var onInterruption: (() -> Void)?
    var isExpectedVoiceRoute: (() -> Bool)?
    var singleEarMode = false {
        didSet { if oldValue != singleEarMode { stop() } }
    }

    private let notifications: NotificationCenter
    private var observers = [NSObjectProtocol]()
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var speech: AVSpeechSynthesizer?
    private var generation: UInt64 = 0
    private var ownsActiveSession = false

    init(notifications: NotificationCenter = .default) {
        self.notifications = notifications
        // Listening must not change the global audio session or select a route.
        for name in [AVAudioSession.routeChangeNotification, AVAudioSession.interruptionNotification,
                     AVAudioSession.mediaServicesWereLostNotification, AVAudioSession.mediaServicesWereResetNotification] {
            observers.append(notifications.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated { self?.audioChanged(note) }
            })
        }
    }

    deinit {
        for observer in observers { notifications.removeObserver(observer) }
    }

    /// A single AirPod may still advertise stereo. Each ear carries the whole two-pulse pattern.
    func play(direction: Double, meters: Double, family: AcousticFamily, color: AcousticColor? = nil) throws {
        stop()
        guard direction.isFinite, meters.isFinite, meters > 0 else { throw OutputError.invalidCue }
        try playPCM { stereo in
            AcousticMapTone(direction: direction, meters: meters, stereo: stereo, family: family, color: color,
                            singleEar: singleEarMode)?.render()
        }
    }

    func playOutline(vertices: [CGPoint]) throws {
        stop()
        guard let outline = AcousticOutlineTone(vertices: vertices) else { throw OutputError.invalidCue }
        try playPCM { stereo in outline.render(stereo: stereo) }
    }

    private func playPCM(_ render: (Bool) -> AcousticPCM?) throws {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            ownsActiveSession = true
            guard session.outputNumberOfChannels > 0, !session.currentRoute.outputs.isEmpty else {
                throw OutputError.noOutput
            }
            let stereo = !singleEarMode && !UIAccessibility.isMonoAudioEnabled && session.outputNumberOfChannels >= 2
                && session.currentRoute.outputs.contains { [.headphones, .bluetoothA2DP, .bluetoothLE].contains($0.portType) }
            guard let buffer = render(stereo)?.buffer() else { throw OutputError.invalidCue }
            let engine = AVAudioEngine()
            let player = AVAudioPlayerNode()
            self.engine = engine
            self.player = player
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: buffer.format)
            engine.prepare()
            try engine.start()
            let ticket = generation
            player.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.generation == ticket else { return }
                    self.finishTone()
                }
            }
            player.play()
        } catch {
            stop()
            throw error
        }
    }

    func speak(_ words: String) {
        stop()
        guard !words.isEmpty else { return }
        if speech == nil {
            speech = AVSpeechSynthesizer()
            speech?.usesApplicationAudioSession = false
        }
        let utterance = AVSpeechUtterance(string: words)
        utterance.voice = AVSpeechSynthesisVoice(language: LP.speechTag)
        utterance.prefersAssistiveTechnologySettings = true
        // One cancellable utterance, including when VoiceOver supplies speech settings.
        speech?.speak(utterance)
    }

    func stop() {
        generation &+= 1
        speech?.stopSpeaking(at: .immediate)
        finishTone()
    }

    private func finishTone() {
        player?.stop()
        engine?.stop()
        player = nil
        engine = nil
        if ownsActiveSession {
            ownsActiveSession = false
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        }
    }

    private func audioChanged(_ note: Notification) {
        if note.name == AVAudioSession.interruptionNotification,
           let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
           raw == AVAudioSession.InterruptionType.ended.rawValue { return }
        if note.name == AVAudioSession.routeChangeNotification {
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            let reason = raw.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            switch reason {
            case .categoryChange, .routeConfigurationChange:
                // Switching between the command microphone and playback reconfigures AirPods.
                // These events alone do not identify physical removal.
                return
            case .newDeviceAvailable, .oldDeviceUnavailable:
                if isExpectedVoiceRoute?() == true { return }
            case .noSuitableRouteForCategory:
                break
            default:
                if player != nil || speech?.isSpeaking == true { stop() }
                return
            }
        }
        stop()
        onInterruption?()
    }

    private enum OutputError: LocalizedError {
        case invalidCue, noOutput
        var errorDescription: String? {
            switch self {
            case .invalidCue: return LP.text("无法生成空间提示音。", "Unable to generate the spatial audio cue.")
            case .noOutput: return LP.text("没有可用的声音输出设备。", "No audio output is available.")
            }
        }
    }
}
#endif
