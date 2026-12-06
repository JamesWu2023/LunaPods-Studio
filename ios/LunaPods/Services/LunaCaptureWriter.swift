import AVFoundation
import Foundation

/// Saves the compressed Luna viewfinder feed without an extra decode or encode pass.
final class LunaCaptureWriter: @unchecked Sendable {
    struct Part: Sendable {
        let file: URL
        let startMs: Double
    }

    private struct Segment {
        let writer: AVAssetWriter
        let input: AVAssetWriterInput
        let format: CMFormatDescription
        let stream: UUID
        let part: Part
    }

    private let folder: URL
    private let origin: Double
    private let queue = DispatchQueue(label: "LunaPods.capture.luna", qos: .utility)
    private let slots = DispatchSemaphore(value: 8)
    private let overflow = NSLock()
    private var dropped = false
    private var segment: Segment?
    private var waitingForSync = true
    private var index = 0
    private var finalizing = 0
    private var parts: [Part] = []
    private var stopped = false
    private var completion: CheckedContinuation<[Part], Never>?

    init(folder: URL, origin: Double) {
        self.folder = folder
        self.origin = origin
    }

    func append(_ sample: CMSampleBuffer, stream: UUID, at time: Double, key: Bool) {
        guard slots.wait(timeout: .now()) == .success else {
            overflow.lock()
            dropped = true
            overflow.unlock()
            return
        }
        queue.async {
            defer { self.slots.signal() }
            self.consume(sample, stream: stream, time: time, key: key)
        }
    }

    private func consume(_ sample: CMSampleBuffer, stream: UUID, time: Double, key: Bool) {
        guard !stopped, let format = CMSampleBufferGetFormatDescription(sample) else { return }
        overflow.lock()
        let lost = dropped
        dropped = false
        overflow.unlock()
        if lost { waitingForSync = true }

        if let current = segment, current.stream != stream || !CFEqual(current.format, format) {
            finishPart()
        }
        guard !waitingForSync || key else { return }
        if segment == nil {
            guard index < 24, key else { return }
            index += 1
            let file = folder.appendingPathComponent(String(format: "luna-%03d.mov", index))
            guard let writer = try? AVAssetWriter(outputURL: file, fileType: .mov) else { return }
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { return }
            writer.add(input)
            guard writer.startWriting() else { return }
            writer.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sample))
            segment = Segment(writer: writer, input: input, format: format, stream: stream,
                              part: Part(file: file, startMs: max(0, (time - origin) * 1000)))
        }
        guard let current = segment else { return }
        if current.input.isReadyForMoreMediaData {
            if current.input.append(sample) { waitingForSync = false }
            else { finishPart() }
        } else { waitingForSync = true }
    }

    private func finishPart() {
        waitingForSync = true
        guard let current = segment else { return }
        segment = nil
        guard current.writer.status == .writing else { return }
        finalizing += 1
        current.input.markAsFinished()
        current.writer.finishWriting {
            self.queue.async {
                if current.writer.status == .completed { self.parts.append(current.part) }
                self.finalizing -= 1
                self.finishIfReady()
            }
        }
    }

    func stop() async -> [Part] {
        await withCheckedContinuation { result in
            queue.async {
                self.completion = result
                self.stopped = true
                self.finishPart()
                self.finishIfReady()
            }
        }
    }

    private func finishIfReady() {
        guard stopped, finalizing == 0, let result = completion else { return }
        completion = nil
        result.resume(returning: parts.sorted { $0.startMs < $1.startMs })
    }
}
