import Foundation

struct GimbalCommand: Equatable, Sendable {
    var horizontal: Int
    var vertical: Int

    static let stopped = GimbalCommand(horizontal: 0, vertical: 0)
}

struct GimbalMotionController {
    struct Configuration: Sendable {
        var panLimitDeg = 100.0
        // Luna's published controllable tilt range is -57...+120 degrees.
        // Keep a small margin from both ends while allowing substantially
        // more upward POV travel than the original symmetric +/-50 limit.
        var tiltDownLimitDeg = -55.0
        var tiltUpLimitDeg = 100.0
        var deadbandDeg = 0.65
        var minimumIdleDeadbandDeg = 1.5
        var maximumIdleDeadbandDeg = 4.0
        var minimumRateThresholdDegPerSecond = 2.2
        var minimumAccelerationThresholdDegPerSecondSquared = 70.0
        var intentAttackTimeSeconds = 0.025
        var intentReleaseTimeSeconds = 0.20
        // These gains produce one continuous joystick curve. There is no
        // low-speed/high-speed gear change: after the adaptive deadband the
        // result scales smoothly from command 0 through command 70.
        var panProportionalGain = 0.032
        var tiltProportionalGain = 0.068
        // The motor does not jump to the requested joystick speed. Keep this
        // model deliberately conservative and include actuator acceleration,
        // otherwise a fast command is credited as travel before Luna has
        // physically completed it and the controller stops short.
        var estimatedPanRatePerCommand = 0.52
        var calibratedPanGain: Double?

        var panRatePerCommand: Double {
            if let calibratedPanGain, (0.65...2.20).contains(calibratedPanGain) { return calibratedPanGain }
            return estimatedPanRatePerCommand
        }
        var estimatedTiltRatePerCommand = 0.65
        var estimatedPanMaximumRateDegPerSecond = 38.0
        var estimatedTiltMaximumRateDegPerSecond = 52.0
        var actuatorTimeConstantSeconds = 0.14
        var panAngularVelocityGain = 1.0 / 75.0
        var tiltAngularVelocityGain = 1.0 / 32.0
        var angularAccelerationGain = 0.00010
        var terminalRateThresholdDegPerSecond = 7.0
        var terminalErrorThresholdDeg = 12.0
        var terminalPanMaxCommand = 18
        var terminalTiltMaxCommand = 30
        var minimumNormalizedChangePerSecond = 5.0
        var maximumNormalizedChangePerSecond = 18.0
        var maxCommand = 70
        var staleAfterSeconds = 0.45
    }

    private(set) var estimatedYawDeg = 0.0
    private(set) var estimatedPitchDeg = 0.0
    private(set) var adaptivePanDeadbandDeg = 1.5
    private(set) var adaptiveTiltDeadbandDeg = 1.5
    private(set) var panIntentConfidence = 0.0
    private(set) var tiltIntentConfidence = 0.0
    private var panOutput = 0.0
    private var tiltOutput = 0.0
    private var lastHorizontalCommand = 0
    private var lastVerticalCommand = 0
    private var estimatedPanVelocityDegPerSecond = 0.0
    private var estimatedTiltVelocityDegPerSecond = 0.0
    private var accumulatedPanTravelDeg = 0.0
    private var accumulatedTiltTravelDeg = 0.0
    private var panIntent = AdaptiveAxisIntent()
    private var tiltIntent = AdaptiveAxisIntent()
    var configuration = Configuration()

    var estimatedOpenLoopUncertaintyDeg: Double {
        max(accumulatedPanTravelDeg, accumulatedTiltTravelDeg) * 0.12
    }

    mutating func reset() {
        estimatedYawDeg = 0
        estimatedPitchDeg = 0
        panOutput = 0
        tiltOutput = 0
        lastHorizontalCommand = 0
        lastVerticalCommand = 0
        estimatedPanVelocityDegPerSecond = 0
        estimatedTiltVelocityDegPerSecond = 0
        accumulatedPanTravelDeg = 0
        accumulatedTiltTravelDeg = 0
        adaptivePanDeadbandDeg = configuration.minimumIdleDeadbandDeg
        adaptiveTiltDeadbandDeg = configuration.minimumIdleDeadbandDeg
        panIntentConfidence = 0
        tiltIntentConfidence = 0
        panIntent.reset()
        tiltIntent.reset()
    }

    mutating func stop() -> GimbalCommand {
        panOutput = 0
        tiltOutput = 0
        lastHorizontalCommand = 0
        lastVerticalCommand = 0
        estimatedPanVelocityDegPerSecond = 0
        estimatedTiltVelocityDegPerSecond = 0
        return .stopped
    }

    /// A hardware limit is a rare absolute landmark in an otherwise open-loop
    /// protocol. Snap only the axis that reached it and clear its actuator
    /// momentum so estimation error cannot survive the endpoint event.
    mutating func anchorAtLimit(horizontalSign: Int = 0, verticalSign: Int = 0) {
        if horizontalSign != 0 {
            estimatedYawDeg = horizontalSign > 0
                ? configuration.panLimitDeg
                : -configuration.panLimitDeg
            estimatedPanVelocityDegPerSecond = 0
            accumulatedPanTravelDeg = 0
            panOutput = 0
            lastHorizontalCommand = 0
        }
        if verticalSign != 0 {
            estimatedPitchDeg = verticalSign > 0
                ? configuration.tiltUpLimitDeg
                : configuration.tiltDownLimitDeg
            estimatedTiltVelocityDegPerSecond = 0
            accumulatedTiltTravelDeg = 0
            tiltOutput = 0
            lastVerticalCommand = 0
        }
    }

    /// Reconciles the controller's actuator model with the command that the
    /// transport actually emitted after limit-direction suppression.
    mutating func noteCommandSent(_ command: GimbalCommand) {
        lastHorizontalCommand = command.horizontal
        lastVerticalCommand = command.vertical
    }

    mutating func update(
        pose: HeadPose?,
        poseAgeSeconds: TimeInterval,
        dt: TimeInterval,
        predictionHorizonSeconds: TimeInterval = 0
    ) -> GimbalCommand {
        let config = configuration
        let safeDT = clamp(dt, 1.0 / 240.0, 0.1)

        // Luna does not expose an absolute PTZ angle. Model the motor response
        // to the last acknowledged command with a first-order acceleration
        // lag, then integrate that estimated physical velocity. This remains
        // open-loop, but no longer assumes every command moves instantly.
        let actuatorAlpha = 1 - exp(-safeDT / config.actuatorTimeConstantSeconds)
        let targetPanVelocity = modeledVelocity(
            command: lastHorizontalCommand,
            ratePerCommand: config.panRatePerCommand,
            maximumRate: config.estimatedPanMaximumRateDegPerSecond
        )
        let targetTiltVelocity = modeledVelocity(
            command: lastVerticalCommand,
            ratePerCommand: config.estimatedTiltRatePerCommand,
            maximumRate: config.estimatedTiltMaximumRateDegPerSecond
        )
        estimatedPanVelocityDegPerSecond += actuatorAlpha
            * (targetPanVelocity - estimatedPanVelocityDegPerSecond)
        estimatedTiltVelocityDegPerSecond += actuatorAlpha
            * (targetTiltVelocity - estimatedTiltVelocityDegPerSecond)
        let estimatedPanTravel = estimatedPanVelocityDegPerSecond * safeDT
        let estimatedTiltTravel = estimatedTiltVelocityDegPerSecond * safeDT
        accumulatedPanTravelDeg += abs(estimatedPanTravel)
        accumulatedTiltTravelDeg += abs(estimatedTiltTravel)
        estimatedYawDeg = clamp(
            estimatedYawDeg + estimatedPanTravel,
            -config.panLimitDeg,
            config.panLimitDeg
        )
        estimatedPitchDeg = clamp(
            estimatedPitchDeg + estimatedTiltTravel,
            config.tiltDownLimitDeg,
            config.tiltUpLimitDeg
        )

        guard let pose, poseAgeSeconds <= config.staleAfterSeconds else {
            let maxDelta = config.minimumNormalizedChangePerSecond * safeDT
            panOutput = approach(panOutput, target: 0, maxDelta: maxDelta)
            tiltOutput = approach(tiltOutput, target: 0, maxDelta: maxDelta)
            return quantizedCommand()
        }

        let lead = clamp(poseAgeSeconds + predictionHorizonSeconds, 0, 0.22)
        let targetYaw = clamp(
            pose.yawDeg + pose.yawRateDegPerSecond * lead,
            -config.panLimitDeg,
            config.panLimitDeg
        )
        let targetPitch = clamp(
            pose.pitchDeg + pose.pitchRateDegPerSecond * lead,
            config.tiltDownLimitDeg,
            config.tiltUpLimitDeg
        )
        let rawYawError = targetYaw - estimatedYawDeg
        let rawPitchError = targetPitch - estimatedPitchDeg
        let panIntentState = panIntent.update(
            error: rawYawError,
            rate: pose.yawRateDegPerSecond,
            acceleration: pose.yawAccelerationDegPerSecondSquared,
            dt: safeDT,
            config: config
        )
        let tiltIntentState = tiltIntent.update(
            error: rawPitchError,
            rate: pose.pitchRateDegPerSecond,
            acceleration: pose.pitchAccelerationDegPerSecondSquared,
            dt: safeDT,
            config: config
        )
        adaptivePanDeadbandDeg = panIntentState.adaptiveDeadbandDeg
        adaptiveTiltDeadbandDeg = tiltIntentState.adaptiveDeadbandDeg
        panIntentConfidence = panIntentState.confidence
        tiltIntentConfidence = tiltIntentState.confidence
        let yawError = applyDeadband(
            rawYawError,
            mix(
                panIntentState.adaptiveDeadbandDeg,
                config.deadbandDeg,
                panIntentState.confidence
            )
        )
        let pitchError = applyDeadband(
            rawPitchError,
            mix(
                tiltIntentState.adaptiveDeadbandDeg,
                config.deadbandDeg,
                tiltIntentState.confidence
            )
        )

        let yawRate = suppressSmall(
            pose.yawRateDegPerSecond,
            threshold: panIntentState.rateThreshold * 0.45
        ) * panIntentState.confidence
        let pitchRate = suppressSmall(
            pose.pitchRateDegPerSecond,
            threshold: tiltIntentState.rateThreshold * 0.45
        ) * tiltIntentState.confidence
        let yawAcceleration = panIntentState.confidence > 0.15 && yawRate != 0
            ? clamp(pose.yawAccelerationDegPerSecondSquared, -1_000, 1_000)
                * panIntentState.confidence
            : 0
        let pitchAcceleration = tiltIntentState.confidence > 0.15 && pitchRate != 0
            ? clamp(pose.pitchAccelerationDegPerSecondSquared, -1_000, 1_000)
                * tiltIntentState.confidence
            : 0

        // Position error provides accuracy at rest. AirPods angular velocity and
        // derived angular acceleration are feed-forward terms, so a fast head
        // turn accelerates the gimbal before a large position error accumulates.
        var requestedPan =
            config.panProportionalGain * yawError
            + config.panAngularVelocityGain * yawRate
            + config.angularAccelerationGain * yawAcceleration
        var requestedTilt =
            config.tiltProportionalGain * pitchError
            + config.tiltAngularVelocityGain * pitchRate
            + config.angularAccelerationGain * pitchAcceleration

        if panIntentState.confidence < 0.15,
           abs(rawYawError) <= panIntentState.adaptiveDeadbandDeg {
            requestedPan = 0
        }
        if tiltIntentState.confidence < 0.15,
           abs(rawPitchError) <= tiltIntentState.adaptiveDeadbandDeg {
            requestedTilt = 0
        }

        // Once head rotation has settled near the target, finish with a slower
        // correction instead of carrying high feed-forward speed into the end
        // of the move. This trades a little latency for repeatability.
        if abs(pose.yawRateDegPerSecond) < config.terminalRateThresholdDegPerSecond,
           abs(rawYawError) < config.terminalErrorThresholdDeg {
            let limit = Double(config.terminalPanMaxCommand) / Double(config.maxCommand)
            requestedPan = clamp(requestedPan, -limit, limit)
        }
        if abs(pose.pitchRateDegPerSecond) < config.terminalRateThresholdDegPerSecond,
           abs(rawPitchError) < config.terminalErrorThresholdDeg {
            let limit = Double(config.terminalTiltMaxCommand) / Double(config.maxCommand)
            requestedTilt = clamp(requestedTilt, -limit, limit)
        }

        if (estimatedYawDeg >= config.panLimitDeg && requestedPan > 0)
            || (estimatedYawDeg <= -config.panLimitDeg && requestedPan < 0) {
            requestedPan = 0
        }
        if (estimatedPitchDeg >= config.tiltUpLimitDeg && requestedTilt > 0)
            || (estimatedPitchDeg <= config.tiltDownLimitDeg && requestedTilt < 0) {
            requestedTilt = 0
        }

        let panMaxDelta = mix(
            config.minimumNormalizedChangePerSecond,
            config.maximumNormalizedChangePerSecond,
            panIntentState.confidence
        ) * safeDT
        let tiltMaxDelta = mix(
            config.minimumNormalizedChangePerSecond,
            config.maximumNormalizedChangePerSecond,
            tiltIntentState.confidence
        ) * safeDT
        panOutput = approach(
            panOutput,
            target: clamp(requestedPan, -1, 1),
            maxDelta: panMaxDelta
        )
        tiltOutput = approach(
            tiltOutput,
            target: clamp(requestedTilt, -1, 1),
            maxDelta: tiltMaxDelta
        )

        return quantizedCommand()
    }

    private mutating func quantizedCommand() -> GimbalCommand {
        let horizontal = quantizeAxis(panOutput)
        let vertical = quantizeAxis(tiltOutput)
        lastHorizontalCommand = horizontal
        lastVerticalCommand = vertical
        return GimbalCommand(horizontal: horizontal, vertical: vertical)
    }

    private func quantizeAxis(_ output: Double) -> Int {
        Int((clamp(output, -1, 1) * Double(configuration.maxCommand)).rounded())
    }

    private func modeledVelocity(
        command: Int,
        ratePerCommand: Double,
        maximumRate: Double
    ) -> Double {
        return clamp(Double(command) * ratePerCommand, -maximumRate, maximumRate)
    }

    private func approach(_ value: Double, target: Double, maxDelta: Double) -> Double {
        value + clamp(target - value, -maxDelta, maxDelta)
    }

    private func applyDeadband(_ value: Double, _ deadband: Double) -> Double {
        guard abs(value) > deadband else { return 0 }
        return value.sign == .minus ? value + deadband : value - deadband
    }

    private func suppressSmall(_ value: Double, threshold: Double) -> Double {
        guard abs(value) > threshold else { return 0 }
        return value.sign == .minus ? value + threshold : value - threshold
    }

    private func mix(_ start: Double, _ end: Double, _ amount: Double) -> Double {
        start + (end - start) * clamp(amount, 0, 1)
    }

    private func clamp(_ value: Double, _ minimum: Double, _ maximum: Double) -> Double {
        min(maximum, max(minimum, value))
    }
}

private struct AdaptiveIntentState {
    let confidence: Double
    let adaptiveDeadbandDeg: Double
    let rateThreshold: Double
}

private struct AdaptiveAxisIntent {
    private var confidence = 0.0
    private var smoothedError = 0.0
    private var angleNoise = AdaptiveNoiseFloor(initialVariance: 0.04)
    private var rateNoise = AdaptiveNoiseFloor(initialVariance: 0.25)
    private var accelerationNoise = AdaptiveNoiseFloor(initialVariance: 400.0)

    mutating func reset() {
        confidence = 0
        smoothedError = 0
        angleNoise.reset()
        rateNoise.reset()
        accelerationNoise.reset()
    }

    mutating func update(
        error: Double,
        rate: Double,
        acceleration: Double,
        dt: TimeInterval,
        config: GimbalMotionController.Configuration
    ) -> AdaptiveIntentState {
        let safeDT = min(0.1, max(1.0 / 240.0, dt))
        let errorAlpha = 1 - exp(-safeDT / 0.35)
        smoothedError += errorAlpha * (error - smoothedError)
        let highFrequencyError = error - smoothedError
        if confidence < 0.28 {
            angleNoise.observe(highFrequencyError, dt: safeDT)
            rateNoise.observe(rate, dt: safeDT)
            accelerationNoise.observe(acceleration, dt: safeDT)
        }

        let adaptiveDeadband = clamp(
            config.minimumIdleDeadbandDeg
                + angleNoise.standardDeviation * 2.4
                + rateNoise.standardDeviation * 0.035,
            config.minimumIdleDeadbandDeg,
            config.maximumIdleDeadbandDeg
        )
        let rateThreshold = max(
            config.minimumRateThresholdDegPerSecond,
            abs(rateNoise.mean) + rateNoise.standardDeviation * 4.0
        )
        let accelerationThreshold = max(
            config.minimumAccelerationThresholdDegPerSecondSquared,
            abs(accelerationNoise.mean) + accelerationNoise.standardDeviation * 4.0
        )
        let evidence = max(
            abs(error) / adaptiveDeadband,
            max(
                abs(rate) / rateThreshold,
                abs(acceleration) / accelerationThreshold
            )
        )
        let targetConfidence = clamp((evidence - 0.62) / 0.78, 0, 1)
        let timeConstant = targetConfidence > confidence
            ? config.intentAttackTimeSeconds
            : config.intentReleaseTimeSeconds
        let alpha = 1 - exp(-safeDT / max(0.01, timeConstant))
        confidence += alpha * (targetConfidence - confidence)

        return AdaptiveIntentState(
            confidence: clamp(confidence, 0, 1),
            adaptiveDeadbandDeg: adaptiveDeadband,
            rateThreshold: rateThreshold
        )
    }

    private func clamp(_ value: Double, _ minimum: Double, _ maximum: Double) -> Double {
        min(maximum, max(minimum, value))
    }
}

private struct AdaptiveNoiseFloor {
    private let initialVariance: Double
    private(set) var mean = 0.0
    private var variance: Double

    init(initialVariance: Double) {
        self.initialVariance = initialVariance
        variance = initialVariance
    }

    var standardDeviation: Double { sqrt(max(variance, 1e-6)) }

    mutating func reset() {
        mean = 0
        variance = initialVariance
    }

    mutating func observe(_ sample: Double, dt: TimeInterval) {
        let alpha = 1 - exp(-dt / 1.5)
        let maximumResidual = max(standardDeviation * 3.5, 0.01)
        let residual = min(maximumResidual, max(-maximumResidual, sample - mean))
        mean += alpha * residual
        variance += alpha * (residual * residual - variance)
    }
}
