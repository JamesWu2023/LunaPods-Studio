import XCTest
@testable import LunaPods

final class HeadPoseProcessorTests: XCTestCase {
    func testQuaternionRelativeYawCrossesWrapWithoutJumping() {
        var processor = HeadPoseProcessor()
        processor.pitchSensitivity = 1
        processor.recenter(using: raw(yaw: 170, timestamp: 0))

        var pose = HeadPose()
        for sample in 1...120 {
            pose = processor.process(raw(yaw: -170, timestamp: Double(sample) * 0.02))
        }
        XCTAssertEqual(pose.yawDeg, 20, accuracy: 0.5)
    }

    func testPhoneReferenceCancelsACommonTorsoTurn() {
        var processor = HeadPoseProcessor()
        processor.pitchSensitivity = 1
        processor.bodyReferenceEnabled = true
        processor.recenter(
            using: raw(yaw: 0, timestamp: 0),
            bodyPose: body(yaw: 0, timestamp: 0)
        )

        var pose = HeadPose()
        for sample in 1...120 {
            let timestamp = Double(sample) * 0.02
            pose = processor.process(
                raw(yaw: 35, timestamp: timestamp),
                bodyPose: body(yaw: 35, timestamp: timestamp)
            )
        }
        XCTAssertEqual(pose.yawDeg, 0, accuracy: 0.5)
    }

    func testPhoneReferenceKeepsHeadRelativeToTorso() {
        var processor = HeadPoseProcessor()
        processor.pitchSensitivity = 1
        processor.bodyReferenceEnabled = true
        processor.recenter(
            using: raw(yaw: 0, timestamp: 0),
            bodyPose: body(yaw: 0, timestamp: 0)
        )

        var pose = HeadPose()
        for sample in 1...120 {
            let timestamp = Double(sample) * 0.02
            pose = processor.process(
                raw(yaw: 35, timestamp: timestamp),
                bodyPose: body(yaw: 12, timestamp: timestamp)
            )
        }
        XCTAssertEqual(pose.yawDeg, 23, accuracy: 0.5)
    }

    func testVerticalPhoneYawCancelsWithoutInjectingPitch() {
        var processor = HeadPoseProcessor()
        processor.pitchSensitivity = 1
        processor.bodyReferenceEnabled = true
        let verticalPhone = body(yaw: 0, pitch: 90, timestamp: 0)
        processor.recenter(
            using: raw(yaw: 0, pitch: 18, timestamp: 0),
            bodyPose: verticalPhone
        )

        var pose = HeadPose()
        for sample in 1...120 {
            let timestamp = Double(sample) * 0.02
            pose = processor.process(
                raw(yaw: 30, pitch: 28, timestamp: timestamp),
                bodyPose: body(yaw: 30, pitch: 90, timestamp: timestamp)
            )
        }
        XCTAssertEqual(pose.yawDeg, 0, accuracy: 0.5)
        XCTAssertEqual(pose.pitchDeg, 10, accuracy: 0.5)
    }

    func testPhoneTiltDoesNotCreateFalseHeadPitch() {
        var processor = HeadPoseProcessor()
        processor.pitchSensitivity = 1
        processor.bodyReferenceEnabled = true
        processor.recenter(
            using: raw(yaw: 0, timestamp: 0),
            bodyPose: body(yaw: 0, pitch: 0, timestamp: 0)
        )

        var pose = HeadPose()
        for sample in 1...120 {
            let timestamp = Double(sample) * 0.02
            pose = processor.process(
                raw(yaw: 0, timestamp: timestamp),
                bodyPose: body(yaw: 0, pitch: 25, timestamp: timestamp)
            )
        }
        XCTAssertEqual(pose.yawDeg, 0, accuracy: 0.5)
        XCTAssertEqual(pose.pitchDeg, 0, accuracy: 0.5)
    }

    func testReportsAChangedPhoneMountAngle() {
        var processor = HeadPoseProcessor()
        processor.bodyReferenceEnabled = true
        processor.recenter(
            using: raw(yaw: 0, timestamp: 0),
            bodyPose: body(yaw: 0, pitch: 0, timestamp: 0)
        )
        _ = processor.process(
            raw(yaw: 0, timestamp: 0.02),
            bodyPose: body(yaw: 0, pitch: 40, timestamp: 0.02)
        )
        XCTAssertGreaterThan(processor.bodyMountTiltDeviationDeg, 35)
    }

    func testUsesVerifiedNativeHeadphonePitchAxisAndRate() {
        var processor = HeadPoseProcessor()
        processor.pitchSensitivity = 1
        let baseline = nativeRaw(
            reportedPitch: 0,
            quaternionPitch: 0,
            pitchRate: 0,
            timestamp: 0
        )
        processor.recenter(using: baseline)

        var pose = HeadPose()
        for sample in 1...120 {
            pose = processor.process(
                nativeRaw(
                    reportedPitch: 25,
                    // Deliberately contradictory: this catches a regression
                    // back to reconstructing pitch from CMQuaternion.
                    quaternionPitch: -25,
                    pitchRate: 30,
                    timestamp: Double(sample) * 0.02
                )
            )
        }
        XCTAssertEqual(pose.pitchDeg, 25, accuracy: 0.5)
        XCTAssertEqual(pose.pitchRateDegPerSecond, 30, accuracy: 0.5)
    }

    private func raw(yaw: Double, pitch: Double = 0, timestamp: TimeInterval) -> RawHeadPose {
        RawHeadPose(
            yawRadians: yaw * .pi / 180,
            pitchRadians: pitch * .pi / 180,
            sensorTimestamp: timestamp
        )
    }

    private func body(yaw: Double, pitch: Double = 0, timestamp: TimeInterval) -> RawBodyPose {
        RawBodyPose(
            attitude: .fromEulerRadians(
                yaw: yaw * .pi / 180,
                pitch: pitch * .pi / 180,
                roll: 0
            ),
            sensorTimestamp: timestamp
        )
    }

    private func nativeRaw(
        reportedPitch: Double,
        quaternionPitch: Double,
        pitchRate: Double,
        timestamp: TimeInterval
    ) -> RawHeadPose {
        RawHeadPose(
            attitude: .fromEulerRadians(
                yaw: 0,
                pitch: quaternionPitch * .pi / 180,
                roll: 0
            ),
            yawRadians: 0,
            pitchRadians: reportedPitch * .pi / 180,
            rollRadians: 0,
            yawRateRadiansPerSecond: 0,
            pitchRateRadiansPerSecond: pitchRate * .pi / 180,
            sensorTimestamp: timestamp
        )
    }
}
