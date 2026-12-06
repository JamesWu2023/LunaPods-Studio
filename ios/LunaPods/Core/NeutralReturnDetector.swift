import Foundation

/// Detects a completed head-turn cycle: the wearer deliberately leaves the
/// calibrated forward pose, then returns to it and remains still. The caller
/// can use that safe forward-looking window to physically recenter an open-loop
/// gimbal and clear accumulated actuator estimation error.
struct NeutralReturnDetector {
    struct Configuration: Sendable {
        var departureYawDeg = 6.0
        var departurePitchDeg = 5.0
        var departureRateDegPerSecond = 14.0
        var neutralYawDeg = 2.0
        var neutralPitchDeg = 2.0
        var neutralRateDegPerSecond = 3.0
        var stableSeconds = 0.85
        var cooldownSeconds = 8.0
    }

    var configuration = Configuration()
    private(set) var armed = false
    private var neutralStableSeconds = 0.0
    private var cooldownRemainingSeconds = 0.0

    mutating func reset() {
        armed = false
        neutralStableSeconds = 0
        cooldownRemainingSeconds = 0
    }

    mutating func observe(pose: HeadPose, dt: TimeInterval) -> Bool {
        let safeDT = min(0.1, max(1.0 / 240.0, dt))
        cooldownRemainingSeconds = max(0, cooldownRemainingSeconds - safeDT)

        let departed = abs(pose.yawDeg) >= configuration.departureYawDeg
            || abs(pose.pitchDeg) >= configuration.departurePitchDeg
            || abs(pose.yawRateDegPerSecond) >= configuration.departureRateDegPerSecond
            || abs(pose.pitchRateDegPerSecond) >= configuration.departureRateDegPerSecond
        if departed {
            armed = true
            neutralStableSeconds = 0
            return false
        }

        guard armed, cooldownRemainingSeconds == 0 else {
            neutralStableSeconds = 0
            return false
        }

        let neutral = abs(pose.yawDeg) <= configuration.neutralYawDeg
            && abs(pose.pitchDeg) <= configuration.neutralPitchDeg
            && abs(pose.yawRateDegPerSecond) <= configuration.neutralRateDegPerSecond
            && abs(pose.pitchRateDegPerSecond) <= configuration.neutralRateDegPerSecond
        guard neutral else {
            neutralStableSeconds = 0
            return false
        }

        neutralStableSeconds += safeDT
        guard neutralStableSeconds >= configuration.stableSeconds else { return false }
        armed = false
        neutralStableSeconds = 0
        cooldownRemainingSeconds = configuration.cooldownSeconds
        return true
    }
}
