import XCTest
@testable import LunaPods

final class GimbalMotionControllerTests: XCTestCase {
    func testHighFrequencyMicroMotionRaisesNoiseFloorWithoutMovingGimbal() {
        var controller = GimbalMotionController()
        let initialDeadband = controller.adaptivePanDeadbandDeg
        var largestCommand = 0

        for sample in 0..<300 {
            let phase = Double(sample) * 0.91
            let pose = HeadPose(
                yawDeg: sin(phase) * 1.4,
                yawRateDegPerSecond: cos(phase) * 2.2,
                yawAccelerationDegPerSecondSquared: sin(phase * 1.7) * 75
            )
            let command = controller.update(
                pose: pose,
                poseAgeSeconds: 0,
                dt: 0.02
            )
            largestCommand = max(largestCommand, abs(command.horizontal))
        }

        XCTAssertEqual(largestCommand, 0)
        XCTAssertGreaterThan(controller.adaptivePanDeadbandDeg, initialDeadband)
        XCTAssertLessThan(controller.panIntentConfidence, 0.2)
    }

    func testIntentionalTurnUsesVelocityAndAccelerationFeedForward() {
        var controller = GimbalMotionController()
        var commands: [Int] = []
        for sample in 0..<12 {
            let pose = HeadPose(
                yawDeg: Double(sample) * 2.0,
                yawRateDegPerSecond: 35,
                yawAccelerationDegPerSecondSquared: sample < 4 ? 350 : 0
            )
            commands.append(
                controller.update(pose: pose, poseAgeSeconds: 0, dt: 0.02).horizontal
            )
        }
        XCTAssertGreaterThan(commands.last ?? 0, 0)
        XCTAssertGreaterThan(commands.max() ?? 0, 4)
        XCTAssertGreaterThan(controller.panIntentConfidence, 0.5)
    }

    func testConservativeLunaPanModelLagsThenConvergesToThirtyDegrees() {
        var controller = GimbalMotionController()
        for sample in 0..<50 {
            let progress = Double(sample + 1) / 50.0
            _ = controller.update(
                pose: HeadPose(
                    yawDeg: 30 * progress,
                    yawRateDegPerSecond: 30,
                    yawAccelerationDegPerSecondSquared: sample < 3 ? 300 : 0
                ),
                poseAgeSeconds: 0,
                dt: 0.02
            )
        }
        // A deliberate actuator lag prevents a fast head turn from being credited
        // as instant physical gimbal travel. It must still make useful progress.
        XCTAssertGreaterThan(controller.estimatedYawDeg, 16)
        XCTAssertLessThan(controller.estimatedYawDeg, 26)

        for _ in 0..<100 {
            _ = controller.update(
                pose: HeadPose(yawDeg: 30),
                poseAgeSeconds: 0,
                dt: 0.02
            )
        }
        XCTAssertGreaterThan(controller.estimatedYawDeg, 27)
        XCTAssertLessThan(controller.estimatedYawDeg, 33)
    }

    func testActuatorLagDoesNotCreditACommandAsInstantPhysicalTravel() {
        var controller = GimbalMotionController()
        let pose = HeadPose(
            yawDeg: 30,
            yawRateDegPerSecond: 60,
            yawAccelerationDegPerSecondSquared: 500
        )
        let first = controller.update(pose: pose, poseAgeSeconds: 0, dt: 0.02)
        XCTAssertGreaterThan(first.horizontal, 0)
        XCTAssertEqual(controller.estimatedYawDeg, 0, accuracy: 0.0001)

        _ = controller.update(pose: pose, poseAgeSeconds: 0, dt: 0.02)
        XCTAssertGreaterThan(controller.estimatedYawDeg, 0)
        XCTAssertLessThan(
            controller.estimatedYawDeg,
            Double(first.horizontal) * controller.configuration.estimatedPanRatePerCommand * 0.02
        )
    }

    func testFastTurnUsesContinuousCurveUpToSeventyWithoutUsingItForMicroMotion() {
        var controller = GimbalMotionController()
        var largestFastCommand = 0
        for sample in 0..<30 {
            let command = controller.update(
                pose: HeadPose(
                    yawDeg: Double(sample) * 2,
                    yawRateDegPerSecond: 60,
                    yawAccelerationDegPerSecondSquared: sample < 4 ? 600 : 0
                ),
                poseAgeSeconds: 0,
                dt: 0.02
            )
            largestFastCommand = max(largestFastCommand, abs(command.horizontal))
        }
        XCTAssertGreaterThan(largestFastCommand, 20)
        XCTAssertLessThanOrEqual(largestFastCommand, 70)

        controller.reset()
        var largestMicroCommand = 0
        for sample in 0..<120 {
            let pose = HeadPose(
                yawDeg: sin(Double(sample)) * 0.4,
                yawRateDegPerSecond: cos(Double(sample)) * 1.2
            )
            largestMicroCommand = max(
                largestMicroCommand,
                abs(controller.update(pose: pose, poseAgeSeconds: 0, dt: 0.02).horizontal)
            )
        }
        XCTAssertEqual(largestMicroCommand, 0)
    }

    func testTiltUsesExpandedSafeTravelAndNeverExceedsSeventy() {
        var controller = GimbalMotionController()
        var largestCommand = 0
        var lastCommand = GimbalCommand.stopped
        for sample in 0..<100 {
            let progress = Double(sample + 1) / 100.0
            let command = controller.update(
                pose: HeadPose(
                    pitchDeg: 90 * progress,
                    pitchRateDegPerSecond: 55,
                    pitchAccelerationDegPerSecondSquared: sample < 4 ? 500 : 0
                ),
                poseAgeSeconds: 0,
                dt: 0.02
            )
            lastCommand = command
            largestCommand = max(largestCommand, abs(command.vertical))
        }

        XCTAssertGreaterThan(controller.estimatedPitchDeg, 55)
        XCTAssertLessThanOrEqual(controller.estimatedPitchDeg, 100)
        XCTAssertGreaterThan(largestCommand, 20)
        XCTAssertLessThanOrEqual(largestCommand, 70)
        XCTAssertGreaterThan(lastCommand.vertical, 0)
    }

    func testStaleMotionRampsToZero() {
        var controller = GimbalMotionController()
        for sample in 0..<12 {
            _ = controller.update(
                pose: HeadPose(
                    yawDeg: Double(sample) * 2,
                    yawRateDegPerSecond: 30
                ),
                poseAgeSeconds: 0,
                dt: 0.02
            )
        }
        var command = GimbalCommand.stopped
        for _ in 0..<40 {
            command = controller.update(
                pose: HeadPose(yawDeg: 30),
                poseAgeSeconds: 1,
                dt: 0.02
            )
        }
        XCTAssertEqual(command, .stopped)
    }

    func testPredictionLeadStartsMovingBeforePositionErrorAccumulates() {
        var withoutPrediction = GimbalMotionController()
        var withPrediction = GimbalMotionController()
        let pose = HeadPose(yawRateDegPerSecond: 60)

        var baseline = GimbalCommand.stopped
        var predicted = GimbalCommand.stopped
        for _ in 0..<12 {
            baseline = withoutPrediction.update(
                pose: pose,
                poseAgeSeconds: 0,
                dt: 0.02,
                predictionHorizonSeconds: 0
            )
            predicted = withPrediction.update(
                pose: pose,
                poseAgeSeconds: 0,
                dt: 0.02,
                predictionHorizonSeconds: 0.12
            )
        }
        XCTAssertGreaterThan(predicted.horizontal, baseline.horizontal)
    }

    func testHardwareLimitAnchorsOnlyTheAxisThatReachedIt() {
        var controller = GimbalMotionController()
        controller.anchorAtLimit(horizontalSign: -1)
        XCTAssertEqual(controller.estimatedYawDeg, -controller.configuration.panLimitDeg)
        XCTAssertEqual(controller.estimatedPitchDeg, 0)

        controller.anchorAtLimit(verticalSign: 1)
        XCTAssertEqual(controller.estimatedPitchDeg, controller.configuration.tiltUpLimitDeg)
        XCTAssertEqual(controller.estimatedYawDeg, -controller.configuration.panLimitDeg)
    }

    func testNeutralReturnDetectorFiresOnlyAfterDepartureAndStableReturn() {
        var detector = NeutralReturnDetector()
        for _ in 0..<100 {
            XCTAssertFalse(detector.observe(pose: HeadPose(), dt: 0.02))
        }

        for _ in 0..<15 {
            XCTAssertFalse(
                detector.observe(
                    pose: HeadPose(yawDeg: 18, yawRateDegPerSecond: 30),
                    dt: 0.02
                )
            )
        }
        XCTAssertTrue(detector.armed)

        for _ in 0..<30 {
            XCTAssertFalse(
                detector.observe(
                    pose: HeadPose(yawDeg: 1, yawRateDegPerSecond: 5),
                    dt: 0.02
                ),
                "a moving head must not trigger physical recenter"
            )
        }

        var fired = false
        for _ in 0..<50 {
            fired = detector.observe(pose: HeadPose(yawDeg: 0.5), dt: 0.02) || fired
        }
        XCTAssertTrue(fired)
        XCTAssertFalse(detector.armed)
    }
}
