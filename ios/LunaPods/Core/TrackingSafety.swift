import Foundation

enum PoseFreshness {
    static func accepts(_ timestamp: TimeInterval, at now: TimeInterval, maxAge: TimeInterval) -> Bool {
        timestamp > 0 && timestamp <= now && now - timestamp <= maxAge
    }
}

/// The center sample must be measured after the audio route has finished changing.
struct CalibrationConfirmation {
    static let waitSeconds: TimeInterval = 3
    let readyAt: TimeInterval

    init(prepareAudio: () -> Void, now: () -> TimeInterval) {
        prepareAudio()
        readyAt = now()
    }

    func accepts(head: TimeInterval, body: TimeInterval?, at now: TimeInterval, maxAge: TimeInterval) -> Bool {
        guard now - readyAt < Self.waitSeconds, head >= readyAt,
              PoseFreshness.accepts(head, at: now, maxAge: maxAge) else { return false }
        guard let body else { return true }
        return body >= readyAt && PoseFreshness.accepts(body, at: now, maxAge: maxAge)
    }
}

struct RecenterQueue {
    enum Request: Equatable {
        case manual(UUID)
        case automatic
    }

    private var pending: Request?
    private var currentManualID: UUID?

    var hasPending: Bool { pending != nil }

    mutating func enqueue(_ request: Request) {
        pending = request
        if case .manual(let id) = request { currentManualID = id }
    }

    mutating func takePending() -> Request? {
        defer { pending = nil }
        return pending
    }

    mutating func cancel() {
        pending = nil
        currentManualID = nil
    }

    mutating func cancelAutomatic() {
        if pending == .automatic { pending = nil }
    }

    mutating func finishManual(_ id: UUID) -> Bool {
        guard id == currentManualID else { return false }
        currentManualID = nil
        return true
    }
}
