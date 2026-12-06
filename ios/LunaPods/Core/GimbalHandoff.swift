import Foundation

struct GimbalHandoff {
    enum Target: Equatable { case head, subject, playback, manual }
    enum Owner: CaseIterable { case manual, head, subject, playback, calibrating, centering, marking }
    struct Ticket: Equatable { let id: UUID; let target: Target }
    private(set) var pending: Ticket?

    static func inputReady(_ target: Target, cameraReady: Bool, previewLive: Bool) -> Bool {
        cameraReady && (target == .head || previewLive)
    }

    static func allows(_ target: Target, from owner: Owner, ready: Bool) -> Bool {
        guard ready else { return false }
        switch owner {
        case .playback, .centering, .marking, .calibrating: return false
        case .head: return target == .subject || target == .playback
        case .subject: return target != .manual
        case .manual: return true
        }
    }

    mutating func request(_ target: Target, from owner: Owner, ready: Bool) -> Ticket? {
        guard Self.allows(target, from: owner, ready: ready) else { return nil }
        let ticket = Ticket(id: UUID(), target: target)
        pending = ticket
        return ticket
    }

    mutating func commit(_ ticket: Ticket, from owner: Owner, ready: Bool) -> Bool {
        guard pending == ticket else { return false }
        pending = nil
        return Self.allows(ticket.target, from: owner, ready: ready)
    }

    mutating func cancel(_ target: Target? = nil) {
        if target == nil || pending?.target == target { pending = nil }
    }
}
