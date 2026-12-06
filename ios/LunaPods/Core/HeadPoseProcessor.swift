import Foundation

struct HeadPoseProcessor {
    var sensitivity = 1.0
    var pitchSensitivity = 1.65
    var smoothing = 0.025
    var invertYaw = false
    var invertPitch = false
    var bodyReferenceEnabled = false
    private(set) var bodyMountTiltDeviationDeg = 0.0

    private var headBaseline: RawHeadPose?
    private var bodyBaseline: MotionQuaternion?
    private var lastTimestamp: TimeInterval?
    private var previousBodyYawDeg: Double?
    private var yawFilter = OneEuroFilter(minimumCutoff: 2.4)
    private var pitchFilter = OneEuroFilter(minimumCutoff: 2.4)
    private var rollFilter = OneEuroFilter(minimumCutoff: 2.0)
    private var yawRateFilter = OneEuroFilter(minimumCutoff: 3.0, beta: 0.02)
    private var pitchRateFilter = OneEuroFilter(minimumCutoff: 3.0, beta: 0.02)
    private var yawAccelerationFilter = OneEuroFilter(minimumCutoff: 2.0, beta: 0.01)
    private var pitchAccelerationFilter = OneEuroFilter(minimumCutoff: 2.0, beta: 0.01)
    private var previousYawRate: Double?
    private var previousPitchRate: Double?

    mutating func recenter(using pose: RawHeadPose?, bodyPose: RawBodyPose? = nil) {
        headBaseline = pose
        bodyBaseline = bodyReferenceEnabled ? bodyPose?.attitude : nil
        lastTimestamp = pose?.sensorTimestamp
        previousBodyYawDeg = nil
        bodyMountTiltDeviationDeg = 0
        yawFilter.reset()
        pitchFilter.reset()
        rollFilter.reset()
        yawRateFilter.reset()
        pitchRateFilter.reset()
        yawAccelerationFilter.reset()
        pitchAccelerationFilter.reset()
        previousYawRate = nil
        previousPitchRate = nil
    }

    mutating func process(_ raw: RawHeadPose, bodyPose: RawBodyPose? = nil,
                          observeFilter: ((HeadPose, HeadPose) -> Void)? = nil) -> HeadPose {
        guard let headBaseline else {
            recenter(using: raw, bodyPose: bodyPose)
            return HeadPose(sensorTimestamp: raw.sensorTimestamp)
        }

        yawFilter.beta = smoothing
        pitchFilter.beta = smoothing
        rollFilter.beta = smoothing
        let dt = lastTimestamp.map { raw.sensorTimestamp - $0 } ?? 0.02
        let safeDT = min(0.1, max(1.0 / 240.0, dt))
        lastTimestamp = raw.sensorTimestamp

        var bodyYawDeg = 0.0
        var bodyYawRateDegPerSecond = 0.0
        if bodyReferenceEnabled,
           let bodyBaseline,
           let bodyPose {
            let bodyRelative = bodyBaseline.relativeRotation(to: bodyPose.attitude)
            // AirPods and iPhone report attitudes in different device coordinate
            // systems. Composing their complete quaternions would therefore turn
            // phone tilt into false head pitch. Both reference frames keep Z
            // vertical, so only the world-vertical yaw delta is safely shared.
            // That is also the useful component for a chest-mounted POV camera:
            // remove torso turns, while AirPods remain authoritative for pitch.
            let bodyEuler = bodyRelative.eulerRadians
            bodyYawDeg = normalizeDegrees(radiansToDegrees(bodyEuler.yaw))
            if let previousBodyYawDeg {
                bodyYawRateDegPerSecond = shortestDifferenceDegrees(
                    bodyYawDeg,
                    previousBodyYawDeg
                ) / safeDT
            }
            previousBodyYawDeg = bodyYawDeg
            bodyMountTiltDeviationDeg = radiansToDegrees(
                hypot(bodyEuler.pitch, bodyEuler.roll)
            )
        } else {
            previousBodyYawDeg = nil
            bodyMountTiltDeviationDeg = 0
        }
        let yawSign = invertYaw ? -1.0 : 1.0
        let pitchSign = invertPitch ? -1.0 : 1.0
        let rawYaw = normalizeDegrees(
            radiansToDegrees(raw.yawRadians - headBaseline.yawRadians) - bodyYawDeg
        )
            * sensitivity * yawSign
        let rawPitch = normalizeDegrees(
            radiansToDegrees(raw.pitchRadians - headBaseline.pitchRadians)
        )
            * sensitivity * pitchSensitivity * pitchSign
        let rawRoll = normalizeDegrees(
            radiansToDegrees(raw.rollRadians - headBaseline.rollRadians)
        ) * sensitivity

        // Preserve the native AirPods Pro rate axes that were verified in the
        // previous build. Only optional torso yaw is subtracted from yaw rate.
        let yawRate = (
            radiansToDegrees(raw.yawRateRadiansPerSecond) - bodyYawRateDegPerSecond
        ) * sensitivity * yawSign
        let pitchRate = radiansToDegrees(raw.pitchRateRadiansPerSecond)
            * sensitivity * pitchSensitivity * pitchSign

        let oneEuroYawRate = yawRateFilter.update(yawRate, dt: safeDT)
        let oneEuroPitchRate = pitchRateFilter.update(pitchRate, dt: safeDT)
        let filteredYawRate = clamp(oneEuroYawRate, -720, 720)
        let filteredPitchRate = clamp(oneEuroPitchRate, -720, 720)
        let yawAcceleration = previousYawRate.map {
            (filteredYawRate - $0) / safeDT
        } ?? 0
        let pitchAcceleration = previousPitchRate.map {
            (filteredPitchRate - $0) / safeDT
        } ?? 0
        previousYawRate = filteredYawRate
        previousPitchRate = filteredPitchRate

        let oneEuroYaw = yawFilter.update(rawYaw, dt: safeDT)
        let oneEuroPitch = pitchFilter.update(rawPitch, dt: safeDT)
        observeFilter?(
            HeadPose(yawDeg: rawYaw, pitchDeg: rawPitch, yawRateDegPerSecond: yawRate,
                     pitchRateDegPerSecond: pitchRate, sensorTimestamp: raw.sensorTimestamp),
            HeadPose(yawDeg: oneEuroYaw, pitchDeg: oneEuroPitch, yawRateDegPerSecond: oneEuroYawRate,
                     pitchRateDegPerSecond: oneEuroPitchRate, sensorTimestamp: raw.sensorTimestamp)
        )
        return HeadPose(
            yawDeg: min(120, max(-120, oneEuroYaw)),
            pitchDeg: min(100, max(-55, oneEuroPitch)),
            rollDeg: rollFilter.update(rawRoll, dt: safeDT),
            yawRateDegPerSecond: filteredYawRate,
            pitchRateDegPerSecond: filteredPitchRate,
            yawAccelerationDegPerSecondSquared: clamp(
                yawAccelerationFilter.update(yawAcceleration, dt: safeDT),
                -3_000,
                3_000
            ),
            pitchAccelerationDegPerSecondSquared: clamp(
                pitchAccelerationFilter.update(pitchAcceleration, dt: safeDT),
                -3_000,
                3_000
            ),
            sensorTimestamp: raw.sensorTimestamp
        )
    }

    private func radiansToDegrees(_ radians: Double) -> Double {
        radians * 180.0 / .pi
    }

    private func normalizeDegrees(_ degrees: Double) -> Double {
        var result = degrees.truncatingRemainder(dividingBy: 360)
        if result > 180 { result -= 360 }
        if result <= -180 { result += 360 }
        return result
    }

    private func shortestDifferenceDegrees(_ current: Double, _ previous: Double) -> Double {
        normalizeDegrees(current - previous)
    }

    private func clamp(_ value: Double, _ minimum: Double, _ maximum: Double) -> Double {
        min(maximum, max(minimum, value))
    }
}
