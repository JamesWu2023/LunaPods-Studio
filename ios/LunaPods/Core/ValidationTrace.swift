import Foundation

/// A deliberate measurement session. Events use the phone's monotonic clock;
/// they contain measurements and fixed labels, without media or transcripts.
final class ValidationTrace: @unchecked Sendable {
    enum Kind: String, Codable {
        case recording_started, sync_mark, recording_stopped, tracking_selection, framing_requested, tracking_state
        case tracking_decision, viewfinder_frame, camera_connection, tracking_reply, motion_send, motion_reply
        case head_pose, hevc_frame
        case utterance_ended, recognition_received, voice_route, camera_plan_request, camera_plan_result
        case exposure_request, exposure_write, exposure_write_ack, exposure_readback
        case preview_edit_verified, feedback_requested, audio_playback_started
    }

    struct Event: Codable {
        let sequence: Int
        let kind: Kind
        let elapsedMs: Double
        let stage: String?
        let values: [String: Double]?
    }

    struct Recording: Encodable {
        let version = 1
        let id: UUID
        let build: String
        let startedAt: String
        let events: [Event]
        let omitted: Int

        func save(in captureFolder: URL? = nil) throws -> URL {
            let directory = try captureFolder ?? FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                                                        appropriateFor: nil, create: true)
                .appendingPathComponent("Validation Traces", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let path = directory.appendingPathComponent(captureFolder == nil ? "LunaPods-\(id.uuidString).json" : "timing.json")
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            #if os(iOS)
            let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            #else
            let options: Data.WritingOptions = .atomic
            #endif
            try encoder.encode(self).write(to: path, options: options)
            return path
        }
    }

    struct MotionSample {
        fileprivate let recording: UUID
        fileprivate let sequence: Int
        fileprivate let sentAt: TimeInterval
    }

    static let shared = ValidationTrace()
    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private let mutex = NSLock()
    private struct Active {
        let id = UUID()
        let start: TimeInterval
        let wallTime: String
        let characterise: Bool
        let eventLimit: Int
        var events: [Event] = []
        var lastSample: [Kind: TimeInterval] = [:]
        var omitted = 0
    }
    private var active: Active?
    func begin(characterise: Bool = false, extendedDemo: Bool = false) -> UUID {
        let wall = ISO8601DateFormatter().string(from: Date())
        mutex.lock()
        defer { mutex.unlock() }
        if let active { return active.id }
        let now = Self.now
        let eventLimit = characterise ? (extendedDemo ? 10_000 : 1400) : 2500
        active = Active(start: now, wallTime: wall, characterise: characterise, eventLimit: eventLimit)
        append(.recording_started, at: now, stage: characterise ? "characterisation" : nil, values: nil, period: 0)
        return active!.id
    }

    @discardableResult
    func record(_ kind: Kind, at time: TimeInterval = ValidationTrace.now, stage: String? = nil,
                values: [String: Double]? = nil, period: TimeInterval = 0) -> Int? {
        mutex.lock()
        defer { mutex.unlock() }
        return append(kind, at: time, stage: stage, values: values, period: period)
    }

    func recordCharacterisation(_ kind: Kind, at time: TimeInterval, values: @autoclosure () -> [String: Double]) {
        mutex.lock()
        defer { mutex.unlock() }
        guard active?.characterise == true else { return }
        let sample = values()
        guard sample.values.allSatisfy({ abs($0) <= 1_000_000 }) else {
            active?.omitted += 1
            return
        }
        append(kind, at: time, stage: nil, values: sample.mapValues { ($0 * 1000).rounded() / 1000 }, period: 0)
    }

    func motionSent(at time: TimeInterval, stage: String, values: @autoclosure () -> [String: Double]) -> MotionSample? {
        mutex.lock()
        defer { mutex.unlock() }
        guard let id = active?.id else { return nil }
        let captureAll = active?.characterise == true
        guard let sequence = append(.motion_send, at: time, stage: captureAll ? stage : nil,
                                    values: values(), period: captureAll ? 0 : 0.16) else { return nil }
        return MotionSample(recording: id, sequence: sequence, sentAt: time)
    }

    func motionReplied(to sample: MotionSample?, stage: String, at time: TimeInterval = ValidationTrace.now) {
        guard let sample else { return }
        mutex.lock()
        defer { mutex.unlock() }
        guard active?.id == sample.recording else { return }
        append(.motion_reply, at: time, stage: stage,
               values: ["sendSequence": Double(sample.sequence), "durationMs": (time - sample.sentAt) * 1000], period: 0)
    }

    func finish() -> Recording? {
        mutex.lock()
        defer { mutex.unlock() }
        guard active != nil else { return nil }
        append(.recording_stopped, at: Self.now, stage: nil, values: nil, period: 0)
        guard let capture = active else { return nil }
        active = nil
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        return Recording(id: capture.id, build: build, startedAt: capture.wallTime,
                         events: capture.events, omitted: capture.omitted)
    }

    @discardableResult
    private func append(_ kind: Kind, at timestamp: TimeInterval, stage: String?, values: [String: Double]?, period: TimeInterval) -> Int? {
        guard let start = active?.start, let eventLimit = active?.eventLimit,
              timestamp.isFinite, timestamp >= start else { return nil }
        if period > 0, let previous = active?.lastSample[kind], timestamp - previous < period { return nil }
        if kind != .recording_stopped, (active?.events.count ?? 0) >= eventLimit - 1 {
            active?.omitted += 1
            return nil
        }
        if period > 0 { active?.lastSample[kind] = timestamp }
        let index = active?.events.count ?? 0
        active?.events.append(.init(sequence: index, kind: kind, elapsedMs: (timestamp-start)*1000,
                                    stage: stage, values: values?.filter { $0.value.isFinite }))
        return index
    }
}
