import Foundation

/// Speed-adaptive low-pass filter (Casiez et al., CHI 2012) for 50 Hz AirPods IMU streams.
/// Holds jitter low when the user's head is still while raising cutoff frequency during fast turns.
struct OneEuroFilter {
    /// Base cutoff frequency (Hz) when angular velocity is near zero.
    var minimumCutoff: Double = 1.2
    /// Velocity slope coefficient: larger beta reduces lag on rapid head turns.
    var beta: Double = 0.025
    /// Low-pass cutoff (Hz) applied to the raw angular derivative before computing adaptive cutoff.
    var derivativeCutoff: Double = 1.0

    private var initialized = false
    private var value = 0.0
    private var derivative = 0.0

    init(
        minimumCutoff: Double = 1.2,
        beta: Double = 0.025,
        derivativeCutoff: Double = 1.0
    ) {
        self.minimumCutoff = minimumCutoff
        self.beta = beta
        self.derivativeCutoff = derivativeCutoff
    }

    /// Snap filter state to `newValue` (called on recenter or session start).
    mutating func reset(to newValue: Double = 0) {
        initialized = true
        value = newValue
        derivative = 0
    }

    /// Filter one incoming sample `newValue` spaced by `dt` seconds since the previous sample.
    mutating func update(_ newValue: Double, dt: TimeInterval) -> Double {
        // Clamp dt to [4.17 ms, 250 ms] so BLE jitter bursts cannot explode the derivative.
        let safeDT = min(0.25, max(1.0 / 240.0, dt))
        guard initialized else {
            reset(to: newValue)
            return newValue
        }

        // 1. Estimate and low-pass filter the signal derivative (angular speed).
        let rawDerivative = (newValue - value) / safeDT
        let derivativeAlpha = alpha(cutoff: derivativeCutoff, dt: safeDT)
        derivative += derivativeAlpha * (rawDerivative - derivative)

        // 2. Raise cutoff proportionally to speed: f_c = f_min + beta * |dx/dt|.
        let cutoff = minimumCutoff + beta * abs(derivative)
        let valueAlpha = alpha(cutoff: cutoff, dt: safeDT)
        value += valueAlpha * (newValue - value)
        return value
    }

    /// Convert cutoff frequency (Hz) and sample interval `dt` into exponential smoothing factor alpha in (0, 1].
    private func alpha(cutoff: Double, dt: TimeInterval) -> Double {
        let timeConstant = 1.0 / (2.0 * .pi * cutoff)
        return 1.0 / (1.0 + timeConstant / dt)
    }
}
