import XCTest
import simd
@testable import LunaPods

final class SpatialTrialGeometryTests: XCTestCase {
    func testRightTurnAndLookUpFromNonIdentityReference() {
        let right = SIMD3<Double>(1, 0, 0), forward = SIMD3<Double>(0, 1, 0), up = SIMD3<Double>(0, 0, 1)
        let baseline = simd_quatd(angle: 1.1, axis: up) * simd_quatd(angle: 0.22, axis: right)
        let turnRight = simd_quatd(angle: -.pi / 2, axis: up)
        let lookUp = simd_quatd(angle: .pi / 6, axis: right)
        let target = SpatialTrialGeometry.direction(azimuth: 90, elevation: 30)
        let aimed = SpatialTrialGeometry.headRelative(target: target, reference: baseline, current: baseline * turnRight * lookUp)
        let heading = SpatialTrialGeometry.heading(reference: baseline, current: baseline * turnRight * lookUp)
        XCTAssertEqual(heading.azimuth, 90, accuracy: 0.00001)
        XCTAssertEqual(heading.elevation, 30, accuracy: 0.00001)
        XCTAssertEqual(SpatialTrialGeometry.errorDegrees(aimed), 0, accuracy: 0.00001)
        let frontAfterRight = SpatialTrialGeometry.headRelative(target: forward, reference: baseline, current: baseline * turnRight)
        XCTAssertEqual(frontAfterRight.x, -1, accuracy: 0.00001)
        XCTAssertEqual(SpatialTrialGeometry.errorDegrees(-forward), 180, accuracy: 0.00001)
        let rolled = SpatialTrialGeometry.headRelative(target: up, reference: baseline,
            current: baseline * simd_quatd(angle: .pi / 2, axis: forward))
        XCTAssertEqual(rolled.x, -1, accuracy: 0.00001)
    }

    func testRecordedDirectionsWrapAndCompareWithSameTargetsOnly() throws {
        let rear = TrialReading(field: .surround, target: .init(azimuth: 179, elevation: 0),
                                aim: .init(azimuth: -179, elevation: 0))
        let front = TrialReading(field: .front, target: .init(azimuth: 0, elevation: 25),
                                 aim: .init(azimuth: 0, elevation: 0))
        XCTAssertEqual(rear.horizontalOffset, 2, accuracy: 1e-8)
        XCTAssertEqual(front.verticalOffset, -25)
        let history = try JSONDecoder().decode([TrialReading].self, from: JSONEncoder().encode([rear, front]))
        let summary = try XCTUnwrap(TrialSummary(history: history, field: .surround))
        XCTAssertEqual(summary.mean, 2, accuracy: 1e-8)
        XCTAssertEqual(summary.median, 2, accuracy: 1e-8)
        XCTAssertEqual(summary.frontMean, 179, accuracy: 1e-8)
        XCTAssertEqual(summary.csv.split(separator: "\n").count, 2)
        XCTAssertNil(TrialSummary(history: history, field: .horizontal))
        XCTAssertEqual(TrialField.horizontal.sample().elevation, 0)
        XCTAssertEqual(TrialField.vertical.sample().azimuth, 0)
    }
}
