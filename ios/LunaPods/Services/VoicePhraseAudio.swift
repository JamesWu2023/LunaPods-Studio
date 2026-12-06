import AVFoundation
import Foundation

/// Owns one phrase in RAM so the second locale can decode exactly the same microphone signal.
final class VoicePhraseAudio: @unchecked Sendable {
    private let lock = NSLock()
    private var buffers: [AVAudioPCMBuffer] = []
    private var elapsed = 0.0, voiced = 0.0, quiet = 0.0, floor: Float = 0.0015
    private var ended = false
    private(set) var speechEnd: TimeInterval?
    private var started = false
    private var voiceBeganAt: TimeInterval?
    var speechBeganAt: TimeInterval? {
        lock.lock(); defer { lock.unlock() }
        return started ? voiceBeganAt : nil
    }
    func append(_ buffer: AVAudioPCMBuffer) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !ended, buffer.frameLength > 0, let samples = buffer.floatChannelData?[0],
              let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return false }
        let n = Int(buffer.frameLength), dt = Double(n) / buffer.format.sampleRate
        var sum: Float = 0
        for i in stride(from: 0, to: n, by: 4) { sum += samples[i] * samples[i] }
        let rms = sqrt(sum / Float((n+3)/4))
        let loud = rms > max(0.003, floor * 2.8)
        if !started && !loud { floor += 0.07 * (rms-floor) }
        copy.frameLength = buffer.frameLength
        let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList))
        let dest = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for (a,b) in zip(source,dest) {
            guard let from = a.mData, let to = b.mData else { return false }
            memcpy(to, from, min(Int(a.mDataByteSize),Int(b.mDataByteSize)))
        }
        buffers.append(copy); elapsed += dt
        if loud {
            if voiced == 0 { voiceBeganAt = ProcessInfo.processInfo.systemUptime - dt }
            voiced += dt; quiet = 0
            if voiced >= 0.09 { started = true }
            speechEnd = ProcessInfo.processInfo.systemUptime
        } else { quiet += dt }
        if !started {
            if quiet > 0.16 { voiced = 0 }
            while elapsed > 0.38, buffers.count > 1 {
                let head = buffers.removeFirst()
                elapsed -= Double(head.frameLength)/head.format.sampleRate
            }
        }
        ended = started && (quiet >= 1.0 || elapsed >= 18)
        return ended
    }

    func snapshot() -> ([AVAudioPCMBuffer], TimeInterval?) {
        lock.lock(); defer { lock.unlock() }
        ended = true
        return started ? (buffers, speechEnd) : ([], nil)
    }
}
