import Foundation

/// Distances are in UIKit points. A contact keeps its role until lift or cancellation.
struct ViewfinderDrag {
    enum Role { case manual, subject, tapOnly }
    enum Phase: Equatable { case waiting, turning, placing, rejected }
    enum Event: Equatable { case none, turn(GimbalCommand), pickedUp, place, tap, release, cancel }

    let role: Role
    let origin: CGPoint
    let started: TimeInterval
    private(set) var phase = Phase.waiting
    private(set) var current: CGPoint
    private var travel: CGFloat = 0
    static let holdTime = 0.34
    static let doubleTime = 0.24
    static let radius: CGFloat = 78

    init(_ role: Role, at point: CGPoint, time: TimeInterval) {
        self.role = role; origin = point; current = point; started = time
    }

    mutating func update(_ point: CGPoint, time: TimeInterval) -> Event {
        current = point
        let dx = point.x - origin.x, dy = point.y - origin.y
        let distance = hypot(dx, dy)
        travel = max(travel, distance)
        if phase == .waiting {
            switch role {
            case .manual where distance >= 10: phase = .turning
            case .subject where travel > 9: phase = .rejected
            case .subject where time - started >= Self.holdTime:
                phase = .placing
                return .pickedUp
            case .tapOnly where travel > 9: phase = .rejected
            default: return .none
            }
        }
        if phase == .turning {
            return .turn(ManualStick.command(x: Double(dx / Self.radius), y: Double(dy / Self.radius)))
        }
        return .none
    }

    func finish(at point: CGPoint, time: TimeInterval) -> Event {
        let distance = hypot(point.x - origin.x, point.y - origin.y)
        switch phase {
        case .waiting: return max(travel, distance) <= 9 && time - started <= 0.30 ? .tap : .cancel
        case .placing: return distance >= 10 ? .place : .cancel
        case .turning: return .release
        case .rejected: return .cancel
        }
    }

    static func isSecondTap(_ a: CGPoint, _ b: CGPoint, elapsed: TimeInterval) -> Bool {
        elapsed >= 0 && elapsed <= doubleTime && hypot(a.x - b.x, a.y - b.y) <= 26
    }
}
