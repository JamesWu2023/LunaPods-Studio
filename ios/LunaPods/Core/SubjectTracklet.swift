import Foundation

enum SubjectTracklet {
    // Both observations must have independently passed the appearance check.
    // Compare displacement in subject widths over actual time, including lateral walking.
    static func confirmsReturn(_ next: CGRect, after previous: CGRect, elapsed: Double) -> Bool {
        let width = min(next.width, previous.width), height = min(next.height, previous.height)
        guard elapsed > 0, elapsed <= 0.85, width > 0, height > 0,
              width >= 0.62 * max(next.width, previous.width),
              height >= 0.62 * max(next.height, previous.height) else { return false }
        let allowance = min(0.85, 0.2 + 1.8 * elapsed)
        return hypot((next.midX - previous.midX) / width,
                     (next.midY - previous.midY) / height) <= allowance
    }

    // Match motion between recent preview frames; a full-scene candidate uses a
    // separate, stricter identity check before it can steer the gimbal.
    static func isAdjacent(_ next: CGRect, to previous: CGRect, elapsed: Double) -> Bool {
        guard elapsed > 0, elapsed <= 0.26, next.width > 0, next.height > 0,
              previous.width > 0, previous.height > 0 else { return false }
        let width = min(previous.width, next.width)
        let height = min(previous.height, next.height)
        guard width >= 0.62 * max(previous.width, next.width),
              height >= 0.62 * max(previous.height, next.height) else { return false }
        let fastestStep = min(1, 0.28 + 5 * elapsed)
        return abs(next.midX - previous.midX) <= max(0.018, width * fastestStep) &&
            abs(next.midY - previous.midY) <= max(0.018, height * fastestStep)
    }
}
