import AVFoundation
import Combine
import OSLog
import UIKit
import VideoToolbox

// One type-1 video packet contains a complete Annex-B access unit.
enum HEVCAnnexB {
    static func units(_ data: Data) -> [Data] {
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> [Data] in
            var result: [Data] = []
            var start: Int?
            var zeros = 0
            for i in 0..<bytes.count {
                if bytes[i] == 0 { zeros += 1; continue }
                if bytes[i] == 1 && zeros >= 2 {
                    if let start, i - zeros >= start + 2 {
                        result.append(Data(bytes[start..<(i - zeros)]))
                    }
                    start = i + 1
                }
                zeros = 0
            }
            if let start, bytes.count - zeros >= start + 2 {
                result.append(Data(bytes[start..<(bytes.count - zeros)]))
            }
            return result
        }
    }
}

struct PreviewSamples {
    enum Codec { case avc, hevc }
    private(set) var codec: Codec?
    mutating func requireKeyframe() { needsSync = true }

    private var parameterSets: [Int: Data] = [:]
    private var format: CMVideoFormatDescription?
    private var needsSync = true

    mutating func build(_ packet: Data) -> CMSampleBuffer? {
        var picture = Data()
        var sync = false
        var hasSlice = false
        for unit in HEVCAnnexB.units(packet) {
            let hevcType = Int((unit[0] >> 1) & 63)
            let avcType = Int(unit[0] & 31)
            var incoming = codec
            // Parameter sets identify the codec. Ordinary AVC slices may resemble HEVC NAL headers.
            if avcType == 7 && unit[0] & 0x80 == 0 { incoming = .avc }
            else if unit[0] == 0x40 && unit[1] & 7 != 0 { incoming = .hevc }
            if incoming != codec { self = PreviewSamples(); codec = incoming }
            guard let codec else { continue }
            let kind = codec == .avc ? avcType : hevcType
            if codec == .avc ? (7...8).contains(kind) : (32...34).contains(kind) {
                if parameterSets[kind] != unit {
                    parameterSets[kind] = unit
                    format = nil
                    needsSync = true
                }
            } else {
                if codec == .avc ? (1...5).contains(kind) : kind < 32 { hasSlice = true }
                if codec == .avc ? kind == 5 : (16...21).contains(kind) { sync = true }
                var size = UInt32(unit.count).bigEndian
                withUnsafeBytes(of: &size) { picture.append(contentsOf: $0) }
                picture.append(unit)
            }
        }
        guard hasSlice, sync || !needsSync else { return nil }
        if format == nil {
            let indices = codec == .avc ? [7, 8] : [32, 33, 34]
            let sets = indices.compactMap { parameterSets[$0] as NSData? }
            guard sets.count == indices.count else { return nil }
            let pointers = sets.map { $0.bytes.assumingMemoryBound(to: UInt8.self) }
            let status = withExtendedLifetime(sets) {
                if codec == .avc {
                    return CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: 2,
                        parameterSetPointers: pointers, parameterSetSizes: sets.map(\.length),
                        nalUnitHeaderLength: 4, formatDescriptionOut: &format)
                }
                return CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: nil, parameterSetCount: 3,
                    parameterSetPointers: pointers, parameterSetSizes: sets.map(\.length),
                    nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &format)
            }
            guard status == noErr else { return nil }
        }
        guard let format else { return nil }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil,
            blockLength: picture.count, blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
            offsetToData: 0, dataLength: picture.count, flags: 0, blockBufferOut: &block) == noErr,
            let block else { return nil }
        let copied = picture.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block,
                                          offsetIntoDestination: 0, dataLength: $0.count)
        }
        var sample: CMSampleBuffer?
        var count = picture.count
        var time = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                      decodeTimeStamp: .invalid)
        guard copied == noErr, CMSampleBufferCreateReady(allocator: nil, dataBuffer: block,
            formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &time,
            sampleSizeEntryCount: 1, sampleSizeArray: &count, sampleBufferOut: &sample) == noErr,
            let sample, let array = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) else { return nil }
        let attachments = unsafeBitCast(CFArrayGetValueAtIndex(array, 0), to: CFMutableDictionary.self)
        CFDictionarySetValue(attachments, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                             Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        if !sync {
            CFDictionarySetValue(attachments, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        needsSync = false
        return sample
    }
}

// Bound the socket-to-screen queue. If the main thread falls behind, skip the broken
// prediction chain and resume at the next independent picture.
final class LunaVideoInbox {
    struct Packet { let id: UUID; let data: Data; let arrival: Double; var cameraTime: UInt64? = nil }
    private let lock = NSLock()
    private var packets: [Packet] = []
    private var overflow = false
    private var scheduled = false
    var deliver: (([Packet], Bool) -> Void)?

    func push(id: UUID, data: Data, cameraTime: UInt64? = nil) {
        lock.lock()
        if packets.count >= 30 { packets.removeAll(keepingCapacity: true); overflow = true }
        packets.append(Packet(id: id, data: data, arrival: ProcessInfo.processInfo.systemUptime, cameraTime: cameraTime))
        let wake = !scheduled
        scheduled = true
        lock.unlock()
        if wake { DispatchQueue.main.async { [weak self] in self?.drain() } }
    }

    private func drain() {
        lock.lock()
        let batch = packets, dropped = overflow
        packets.removeAll(keepingCapacity: true)
        scheduled = false
        overflow = false
        lock.unlock()
        deliver?(batch, dropped)
    }
}

@MainActor
final class LunaPreviewRenderer: ObservableObject {
    private let log = Logger(subsystem: "com.lunapods.camera", category: "Preview")
    let layer = AVSampleBufferDisplayLayer()
    @Published private(set) var live = false
    @Published private(set) var aspect: CGFloat = 16 / 9
    private(set) var id: UUID?
    @Published private(set) var formatLabel = ""
    @Published private(set) var lastStallReason = ""
    var onDisplayed: ((UUID, Double) -> Void)?
    var lookSample: ((UUID, CMSampleBuffer, Double, Bool) -> Void)?
    var captureSample: ((UUID, CMSampleBuffer, Double, Bool) -> Void)?
    private var lastReported = -Double.infinity
    private var samples = PreviewSamples()
    private(set) var cameraTime: UInt64? {
        didSet { if let cameraTime { lastValidCameraTime = cameraTime } }
    }
    private(set) var lastValidCameraTime: UInt64?
    var freshCameraTime: UInt64? {
        let now = ProcessInfo.processInfo.systemUptime
        return live && now - lastOutputAt < 1.20 && now - lastEnqueued < 1.20 ? cameraTime : nil
    }
    private var lastEnqueued = -Double.infinity
    private var lastOutputAt = -Double.infinity
    private var nextOutputProbe = -Double.infinity
    private var lastDisplayedPixel: CVPixelBuffer?
    private var pendingPackets: [LunaVideoInbox.Packet] = []
    private var keyPicture: (sample: CMSampleBuffer, arrival: Double)?

    init() { layer.videoGravity = .resizeAspect }

    func reset(id: UUID?) {
        self.id = id
        samples = PreviewSamples()
        formatLabel = ""
        lastOutputAt = -.infinity
        nextOutputProbe = -.infinity
        lastDisplayedPixel = nil
        lastValidCameraTime = nil
        lastReported = -.infinity
        resynchronize(clearImage: true)
    }

    func retryDecoding(_ id: UUID) {
        guard self.id == id else { return }
        resynchronize(reason: "Phone decoder restarted on the existing camera connection")
    }

    private func resynchronize(reason: String? = nil, clearImage: Bool = false) {
        if let reason, reason != lastStallReason {
            lastStallReason = reason
            log.notice("Decoder resync: \(reason, privacy: .public)")
        }
        samples.requireKeyframe()
        pendingPackets.removeAll(keepingCapacity: true)
        lastEnqueued = -.infinity
        cameraTime = nil
        keyPicture = nil
        if clearImage {
            layer.flushAndRemoveImage()
            if live { live = false }
        } else { layer.flush() }
    }

    func receive(_ batch: [LunaVideoInbox.Packet], dropped: Bool) {
        guard let id else { return }
        let incoming = batch.filter { $0.id == id }
        guard !incoming.isEmpty else { return }
        if dropped || pendingPackets.count + incoming.count > 30 {
            resynchronize(reason: "Display queue filled; waiting for an independent frame")
        }
        pendingPackets.append(contentsOf: incoming)
        refresh(at: ProcessInfo.processInfo.systemUptime)
    }

    private func enqueuePending(at now: Double) {
        guard !pendingPackets.isEmpty else { return }
        if layer.status == .failed {
            resynchronize(reason: "The phone video decoder stopped")
            return
        }
        // Brief display backpressure is common. Keep references in order until
        // the layer accepts them or the bounded pending queue is stale.
        if let firstFresh = pendingPackets.firstIndex(where: { now - $0.arrival < 1.20 }) {
            if firstFresh > 0 {
                let fresh = Array(pendingPackets[firstFresh...])
                resynchronize(reason: "Discarded stale video; waiting for an independent frame")
                pendingPackets = fresh
            }
        } else {
            resynchronize(reason: "Display queue held stale video")
            return
        }
        while layer.isReadyForMoreMediaData, !pendingPackets.isEmpty {
            let packet = pendingPackets.removeFirst()
            guard let sample = samples.build(packet.data) else { continue }
            let flags = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[String: Any]]
            if flags?.first?[kCMSampleAttachmentKey_NotSync as String] as? Bool != true {
                keyPicture = (sample, packet.arrival)
            }
            if let format = CMSampleBufferGetFormatDescription(sample) {
                let size = CMVideoFormatDescriptionGetDimensions(format)
                if size.height > 0 {
                    let label = "\(samples.codec == .avc ? "H.264" : "HEVC") · \(size.width)×\(size.height)"
                    if label != formatLabel { formatLabel = label }
                    let ratio = CGFloat(size.width) / CGFloat(size.height)
                    if ratio != aspect { aspect = ratio }
                }
            }
            layer.enqueue(sample)
            let independent = flags?.first?[kCMSampleAttachmentKey_NotSync as String] as? Bool != true
            if samples.codec == .hevc {
                ValidationTrace.shared.recordCharacterisation(.hevc_frame, at: packet.arrival,
                                                               values: ["keyframe": independent ? 1 : 0])
            }
            lookSample?(packet.id, sample, packet.arrival, independent)
            captureSample?(packet.id, sample, packet.arrival, independent)
            lastEnqueued = packet.arrival
            cameraTime = packet.cameraTime
        }
    }

    func refresh(at now: Double) {
        enqueuePending(at: now)
        if now - lastEnqueued < 1.20, layer.status == .rendering {
            if #available(iOS 17.4, *) {
                if now >= nextOutputProbe, layer.isReadyForDisplay {
                    nextOutputProbe = now + 0.10
                    if let pixels = layer.sampleBufferRenderer.displayedPixelBuffer() {
                        if lastDisplayedPixel !== pixels {
                            lastDisplayedPixel = pixels
                            lastOutputAt = now
                            ValidationTrace.shared.record(.viewfinder_frame, at: now, stage: "display_probe", period: 0.18)
                        } else if now - lastEnqueued < 0.45 {
                            lastOutputAt = now
                        }
                    }
                }
            } else {
                // Earlier iOS versions cannot expose the displayed pixels.
                lastOutputAt = lastEnqueued
                ValidationTrace.shared.record(.viewfinder_frame, at: lastEnqueued, stage: "enqueue_only", period: 0.18)
            }
        }
        let ready = now - lastOutputAt < 2.5
        if live != ready {
            log.notice("Preview output active: \(ready, privacy: .public)")
            live = ready
        }
        if ready, let id, lastOutputAt - lastReported >= 0.4 {
            lastReported = lastOutputAt
            onDisplayed?(id, lastOutputAt)
        }
    }

    func capture(maxDimension: CGFloat? = nil, wholeFrame: Bool = false) async throws -> Data {
        let now = ProcessInfo.processInfo.systemUptime
        guard let stream = id, live, now - lastOutputAt < 0.55 else { throw TravelError.noFrame }
        let bounds = layer.bounds.size
        let crop = !wholeFrame && layer.videoGravity == .resizeAspectFill && bounds.height > 0 ? bounds.width / bounds.height : nil
        if #available(iOS 17.4, *), let pixels = layer.sampleBufferRenderer.displayedPixelBuffer() {
            return try await Task.detached(priority: .userInitiated) {
                try TravelImage.jpeg(pixels: pixels, aspect: crop, maxDimension: maxDimension)
            }.value
        }
        // Older renderers expose no displayed pixels. Decode a fresh independent picture
        // on demand without starting a second decoder during ordinary head tracking.
        while ProcessInfo.processInfo.systemUptime - now < 3 {
            try Task.checkCancellation()
            guard id == stream, live else { throw TravelError.noFrame }
            if let keyPicture, keyPicture.arrival >= now - 0.25 {
                return try await Task.detached(priority: .userInitiated) {
                    try Self.decodeKeyPicture(keyPicture.sample, crop: crop, maxDimension: maxDimension)
                }.value
            }
            try await Task.sleep(nanoseconds: 40_000_000)
        }
        throw TravelError.noFrame
    }

    struct PortraitSample {
        let jpeg: Data, time: Double
        let pixels: CVPixelBuffer?
    }

    func portraitSample(stream: UUID, after old: PortraitSample? = nil, since: Double = -.infinity) async throws -> PortraitSample {
        let deadline = ProcessInfo.processInfo.systemUptime + 3.2
        while ProcessInfo.processInfo.systemUptime < deadline {
            try Task.checkCancellation()
            guard id == stream, live else { throw TravelError.noFrame }
            let lower = max(old?.time ?? -.infinity,since)
            if #available(iOS 17.4, *), let frame = trackingFrame(after:lower), frame.pixels !== old?.pixels {
                let jpeg = try await Task.detached(priority:.userInitiated) {
                    try TravelImage.jpeg(pixels:frame.pixels,aspect:nil,maxDimension:1920)
                }.value
                return PortraitSample(jpeg:jpeg,time:frame.time,pixels:frame.pixels)
            }
            if let keyPicture, keyPicture.arrival > lower, ProcessInfo.processInfo.systemUptime-keyPicture.arrival < 0.4 {
                let jpeg = try await Task.detached(priority:.userInitiated) {
                    try Self.decodeKeyPicture(keyPicture.sample,crop:nil,maxDimension:1920)
                }.value
                return PortraitSample(jpeg:jpeg,time:keyPicture.arrival,pixels:nil)
            }
            try await Task.sleep(nanoseconds:45_000_000)
        }
        throw TravelError.noFrame
    }

    @available(iOS 17.4, *)
    func trackingFrame(after previous: Double) -> (pixels: CVPixelBuffer, time: Double)? {
        let now = ProcessInfo.processInfo.systemUptime
        guard live, lastEnqueued > previous, now - lastEnqueued < 0.24, now - lastOutputAt < 0.40,
              let pixels = layer.sampleBufferRenderer.displayedPixelBuffer() else { return nil }
        return (pixels, lastEnqueued)
    }

    private nonisolated static func decodeKeyPicture(_ sample: CMSampleBuffer, crop: CGFloat?, maxDimension: CGFloat?) throws -> Data {
        guard let format = CMSampleBufferGetFormatDescription(sample) else { throw TravelError.noFrame }
        var decoder: VTDecompressionSession?
        let attributes = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA] as CFDictionary
        guard VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil,
              imageBufferAttributes: attributes, outputCallback: nil, decompressionSessionOut: &decoder) == noErr,
              let decoder else { throw TravelError.noFrame }
        defer { VTDecompressionSessionInvalidate(decoder) }
        var pixels: CVPixelBuffer?
        let status = VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample, flags: [], infoFlagsOut: nil) {
            status, _, image, _, _ in
            if status == noErr { pixels = image }
        }
        guard status == noErr, let pixels else { throw TravelError.noFrame }
        return try TravelImage.jpeg(pixels: pixels, aspect: crop, maxDimension: maxDimension)
    }
}

