import XCTest
import simd
@testable import LunaPods

final class AcousticRouteTests: XCTestCase {
    func testPlanningAvoidsFurnitureWithClearanceAndBlocksSealedPassages() throws {
        for layout in [BoxLayout.left, .right] {
            let room = RouteRoom(layout), path = try XCTUnwrap(room.waypoints())
            XCTAssertEqual(path.first, room.start)
            XCTAssertEqual(path.last, room.goal)
            XCTAssertGreaterThan(path.count, 2)
            XCTAssertEqual(path[1].x > 0, layout == .left)
            let inflated = room.objects.map { $0.expanded(by: room.clearance) }
            XCTAssertTrue(inflated.contains { $0.blocks(room.start, room.goal) })
            for (a, b) in zip(path, path.dropFirst()) {
                XCTAssertFalse(inflated.contains { $0.blocks(a, b) })
            }
        }
        XCTAssertNil(RouteRoom(.blocked).waypoints())
    }

    func testBeaconAnticipatesTurnContinuouslyAndStopsAtDestination() throws {
        let route = try XCTUnwrap(RoutePlayback([.zero, .init(0, 1), .init(1, 1)]))
        let first = try XCTUnwrap(route.frame(at: 0))
        XCTAssertEqual(first.listener, .zero)
        XCTAssertEqual(first.beacon.y, 0.8, accuracy: 1e-8)
        let before = try XCTUnwrap(route.frame(at: 0.99 / route.speed))
        let after = try XCTUnwrap(route.frame(at: 1.01 / route.speed))
        XCTAssertEqual(before.nextIndex, 1)
        XCTAssertEqual(after.nextIndex, 2)
        XCTAssertGreaterThan(before.beacon.x, 0)
        XCTAssertLessThan(simd_distance(before.beacon, after.beacon), 0.021)
        XCTAssertEqual(try XCTUnwrap(route.frame(at: 1.9 / route.speed)).beacon, FloorPoint(1, 1))
        XCTAssertNil(route.frame(at: route.length / route.speed + 0.01))
        XCTAssertNil(RoutePlayback([.zero, .zero]))
    }
}
