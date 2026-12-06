import XCTest
@testable import LunaPods

final class TrackingSafetyTests: XCTestCase {
    func testCenterWaitsForMotionMeasuredAfterSlowAudioStartup() {
        var now = 100.0
        let confirmation = CalibrationConfirmation(prepareAudio: { now += 0.8 }, now: { now })
        XCTAssertFalse(confirmation.accepts(head: 100.79, body: nil, at: now, maxAge: 0.25))
        now += 0.02
        XCTAssertTrue(confirmation.accepts(head: now, body: nil, at: now, maxAge: 0.25))
        XCTAssertFalse(confirmation.accepts(head: now, body: 100.79, at: now, maxAge: 0.25))
        XCTAssertTrue(confirmation.accepts(head: now, body: now, at: now, maxAge: 0.25))
    }

    func testCenterRejectsStaleFutureAndLateSamples() {
        let confirmation = CalibrationConfirmation(prepareAudio: {}, now: { 10 })
        XCTAssertFalse(confirmation.accepts(head: 10.01, body: nil, at: 10.4, maxAge: 0.25))
        XCTAssertFalse(confirmation.accepts(head: 10.2, body: nil, at: 10.1, maxAge: 0.25))
        XCTAssertFalse(confirmation.accepts(head: 13.01, body: nil, at: 13.01, maxAge: 0.25))
    }

    func testNewCalibrationSurvivesCompletionOfOldRequest() {
        var queue = RecenterQueue()
        let old = UUID()
        let new = UUID()

        queue.enqueue(.manual(old))
        XCTAssertEqual(queue.takePending(), .manual(old))
        queue.enqueue(.manual(new))

        XCTAssertFalse(queue.finishManual(old))
        XCTAssertEqual(queue.takePending(), .manual(new))
        XCTAssertTrue(queue.finishManual(new))
        XCTAssertFalse(queue.finishManual(new))
    }

    func testCancelDropsQueuedRecenterAndIgnoresCompletionInFlight() {
        var queue = RecenterQueue()
        let inFlight = UUID()
        queue.enqueue(.manual(inFlight))
        XCTAssertEqual(queue.takePending(), .manual(inFlight))
        queue.enqueue(.manual(UUID()))

        queue.cancel()

        XCTAssertNil(queue.takePending())
        XCTAssertFalse(queue.finishManual(inFlight))
    }

    func testStaleFutureAndMissingSamplesAreRejectedWithoutRetimestamping() {
        XCTAssertTrue(PoseFreshness.accepts(99.9, at: 100, maxAge: 0.25))
        XCTAssertFalse(PoseFreshness.accepts(92, at: 100, maxAge: 0.25))
        XCTAssertFalse(PoseFreshness.accepts(100.01, at: 100, maxAge: 0.25))
        XCTAssertFalse(PoseFreshness.accepts(0, at: 100, maxAge: 0.25))
        XCTAssertFalse(PoseFreshness.accepts(.nan, at: 100, maxAge: 0.25))
    }
}
