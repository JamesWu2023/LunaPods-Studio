import Foundation
import XCTest
@testable import LunaPods

final class ViewfinderDragTests: XCTestCase {
    private let origin = CGPoint(x: 100, y: 100)
    func testTapSmallDriftHoldAndDeliberateDrag() {
        var touch = ViewfinderDrag(.manual, at: origin, time: 1)
        XCTAssertEqual(touch.update(CGPoint(x: 106, y: 101), time: 1.1), .none)
        XCTAssertEqual(touch.finish(at: origin, time: 1.2), .tap)
        XCTAssertEqual(touch.update(origin, time: 2), .none)
        XCTAssertEqual(touch.finish(at: origin, time: 2), .cancel)
        let right = CGPoint(x: 150, y: 100)
        guard case .turn(let speed) = touch.update(right, time: 2.1) else { return XCTFail("Expected a manual turn") }
        XCTAssertGreaterThan(speed.horizontal, 0)
        XCTAssertEqual(speed.vertical, 0)
        XCTAssertEqual(touch.finish(at: right, time: 2.2), .release)
    }
    func testSubjectPlacementNeedsAHoldAndASeparateDrop() {
        var early = ViewfinderDrag(.subject, at: origin, time: 1)
        let right = CGPoint(x: 150, y: 100)
        XCTAssertEqual(early.update(right, time: 1.15), .none)
        XCTAssertEqual(early.finish(at: right, time: 2), .cancel)
        var held = ViewfinderDrag(.subject, at: origin, time: 1)
        XCTAssertEqual(held.update(origin, time: 1.4), .pickedUp)
        XCTAssertEqual(held.finish(at: origin, time: 1.45), .cancel)
        XCTAssertEqual(held.update(right, time: 1.5), .none)
        XCTAssertEqual(held.finish(at: right, time: 1.6), .place)
        var background = ViewfinderDrag(.tapOnly, at: origin, time: 1)
        XCTAssertEqual(background.update(right, time: 1.5), .none)
        XCTAssertEqual(background.finish(at: right, time: 2), .cancel)
    }
    func testMotionOwnershipMatrixAndFreshIntent() throws {
        for owner in GimbalHandoff.Owner.allCases {
            for target in [GimbalHandoff.Target.manual, .head, .subject, .playback] {
                XCTAssertFalse(GimbalHandoff.allows(target, from: owner, ready: false))
                let allowed: Bool
                switch owner {
                case .manual: allowed = true
                case .head: allowed = target == .subject || target == .playback
                case .subject: allowed = target != .manual
                case .playback, .centering, .calibrating, .marking: allowed = false
                }
                XCTAssertEqual(GimbalHandoff.allows(target, from: owner, ready: true), allowed)
            }
        }
        var switcher = GimbalHandoff()
        let first = try XCTUnwrap(switcher.request(.subject, from: .head, ready: true))
        let second = try XCTUnwrap(switcher.request(.subject, from: .head, ready: true))
        XCTAssertFalse(switcher.commit(first, from: .head, ready: true))
        XCTAssertTrue(switcher.commit(second, from: .head, ready: true))
        XCTAssertFalse(switcher.commit(second, from: .head, ready: true))
        let third = try XCTUnwrap(switcher.request(.head, from: .subject, ready: true))
        switcher.cancel()
        XCTAssertFalse(switcher.commit(third, from: .manual, ready: true))
        let fourth = try XCTUnwrap(switcher.request(.subject, from: .manual, ready: true))
        XCTAssertFalse(switcher.commit(fourth, from: .playback, ready: true))
    }

    func testDoubleTapTimingAndLocation() {
        XCTAssertTrue(ViewfinderDrag.isSecondTap(origin, CGPoint(x: 104, y: 100), elapsed: 0.18))
        XCTAssertFalse(ViewfinderDrag.isSecondTap(origin, CGPoint(x: 160, y: 100), elapsed: 0.18))
        XCTAssertFalse(ViewfinderDrag.isSecondTap(origin, origin, elapsed: 0.4))
    }
    func testCompositionRespectsCropAndInvertedYAxis() throws {
        let subject = CGRect(x: 0.43, y: 0.44, width: 0.14, height: 0.12)
        let canvas = CGSize(width: 390, height: 800)
        for fill in [false, true] {
            let center = CGPoint(x: subject.midX, y: subject.midY)
            let point = try XCTUnwrap(SubjectFraming.placement(center: center, drag: CGSize(width: -100, height: 60), box: subject, sourceAspect: 16.0/9, canvas: canvas, fill: fill))
            XCTAssertLessThan(point.x, 0.5); XCTAssertLessThan(point.y, 0.5)
            let command = SubjectFraming.command(for: subject, style: .custom, anchor: point)
            XCTAssertGreaterThan(command.horizontal, 0)
            let edge = try XCTUnwrap(SubjectFraming.placement(center: center, drag: CGSize(width: -5000, height: 5000), box: subject, sourceAspect: 16.0/9, canvas: canvas, fill: fill))
            let box = CGRect(x: edge.x-subject.width/2, y: edge.y-subject.height/2, width: subject.width, height: subject.height)
            XCTAssertTrue(CGRect(origin: .zero, size: canvas).contains(SubjectFraming.overlay(box, sourceAspect: 16.0/9, canvas: canvas, fill: fill)))
        }
    }
}
