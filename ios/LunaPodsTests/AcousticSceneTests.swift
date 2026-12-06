import XCTest
@testable import LunaPods

final class AcousticSceneTests: XCTestCase {
    private let size = CGSize(width: 340, height: 240)

    func testPhoneReferenceProjectsRightUpAndDepthWithCorrectSigns() throws {
        let view = AcousticSceneProjection(size: size, yaw: 0, pitch: 26)
        let origin = try XCTUnwrap(view.project(.zero))
        let right = try XCTUnwrap(view.project(.init(1,0,0)))
        let up = try XCTUnwrap(view.project(.init(0,1,0)))
        let forward = try XCTUnwrap(view.project(.init(0,0,2)))
        XCTAssertGreaterThan(right.point.x, origin.point.x)
        XCTAssertLessThan(up.point.y, origin.point.y)
        XCTAssertGreaterThan(forward.depth, origin.depth)
        XCTAssertLessThan(forward.point.y, origin.point.y)
    }

    func testOrbitChangesProjectionAndResetsDeterministically() throws {
        let straight = AcousticSceneProjection(size: size, yaw: 0, pitch: 26)
        let orbit = AcousticSceneProjection(size: size, yaw: 45, pitch: 26)
        let world = SIMD3<Float>(0,0,3.3)
        let before = try XCTUnwrap(straight.project(world))
        let turned = try XCTUnwrap(orbit.project(world))
        let restored = try XCTUnwrap(AcousticSceneProjection(size: size, yaw: 0, pitch: 26).project(world))
        XCTAssertGreaterThan(abs(before.point.x - turned.point.x), 20)
        XCTAssertEqual(before.point, restored.point)
    }

    func testRejectsInvalidProjectionAndUnmeasuredSamples() {
        let view = AcousticSceneProjection(size: size, yaw: 0, pitch: 0)
        XCTAssertNil(view.project(.init(.nan,0,1)))
        XCTAssertNil(view.project(.init(0,0,-8)))
        XCTAssertNil(AcousticSceneProjection(size: .zero, yaw: 0, pitch: 26).project(.zero))
        var sample = AcousticSample(x: 0.16, y: 0.41, meters: 1, confidence: 2, label: "桌面")
        XCTAssertFalse(AcousticSceneProjection.measurable(sample))
        sample.position = .init(0,0,-1)
        XCTAssertFalse(AcousticSceneProjection.measurable(sample))
        sample.position = .init(0,0,1)
        XCTAssertTrue(AcousticSceneProjection.measurable(sample))
        sample.confidence = 0
        XCTAssertFalse(AcousticSceneProjection.measurable(sample))
    }

    func testHighlightOnlySelectsMeasuredSamplesFromAudiblePatch() {
        var sample = AcousticSample(x: 0.16, y: 0.41, meters: 1.1, confidence: 2, label: "桌面", position: .init(-0.2,0,1))
        let target = AcousticTarget(sector: .left, x: 0.16, y: 0.41, meters: 1.05, label: "桌面", cells: [4*18+2])
        XCTAssertTrue(AcousticSceneProjection.audible(sample, target: target))
        sample.x = 0.27 // a second surface in the same sector
        XCTAssertFalse(AcousticSceneProjection.audible(sample, target: target))
        sample.x = 0.16
        sample.meters = 2.5 // same cell, behind the selected surface
        XCTAssertFalse(AcousticSceneProjection.audible(sample, target: target))
        sample.meters = 1.1
        sample.label = "门"
        XCTAssertFalse(AcousticSceneProjection.audible(sample, target: target))
    }
}
