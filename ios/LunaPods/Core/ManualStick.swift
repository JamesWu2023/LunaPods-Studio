import Foundation

struct ManualStick {
    static let lease = 0.30
    private(set) var id: UUID?
    private(set) var command = GimbalCommand.stopped
    private(set) var sampledAt = 0.0

    static func command(x: Double, y: Double) -> GimbalCommand {
        guard x.isFinite, y.isFinite else { return .stopped }
        let radius = hypot(x, y)
        guard radius > 0.10 else { return .stopped }
        let t = min(1, (radius - 0.10) / 0.90)
        let speed = 70 * (0.25 * t + 0.75 * t * t)
        return GimbalCommand(horizontal: Int((x / radius * speed).rounded()),
                             vertical: Int((-y / radius * speed).rounded()))
    }

    mutating func update(id: UUID, command: GimbalCommand, began: Bool, at time: Double) {
        if began, self.id == nil { self.id = id }
        guard self.id == id, time >= sampledAt else { return }
        sampledAt = time
        self.command = command
    }

    func isFresh(at now: Double) -> Bool { id != nil && now - sampledAt < Self.lease }

    mutating func release(id: UUID?) -> Bool {
        guard let active = self.id, id == nil || active == id else { return false }
        self.id = nil
        command = .stopped
        return true
    }
}

