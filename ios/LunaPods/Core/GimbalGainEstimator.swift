import Foundation

/// Passive pan gain identification. Supply a synchronized, acknowledged command
/// and a foreground-masked background flow rate in degrees per second.
struct GimbalGainEstimator {
    private(set) var gain = 1.15
    private(set) var accepted = 0
    private var variance = 0.25
    private var laggedCommand = 0.0

    var calibratedGain: Double? { accepted >= 12 ? gain : nil }

    mutating func observe(command: Double, yawRate: Double, inlierRatio: Double,
                          dt: Double, safelyInsideLimits: Bool) {
        guard safelyInsideLimits, (-20...20).contains(command), (0.015...0.10).contains(dt) else {
            laggedCommand = 0
            return
        }
        laggedCommand += dt / (0.14 + dt) * (command - laggedCommand)
        let phi = laggedCommand
        guard (2.5...20).contains(abs(command)), (2.5...20).contains(abs(phi)),
              command * phi > 0, (0.75...1).contains(inlierRatio), (-60...60).contains(yawRate) else { return }
        let correction = variance * phi / (0.985 + variance * phi * phi)
        gain = min(2.20, max(0.65, gain + correction * (yawRate - gain * phi)))
        variance = max(0.00001, (variance - correction * phi * variance) / 0.985)
        if accepted < 12 { accepted += 1 }
    }
}
