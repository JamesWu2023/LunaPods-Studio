import XCTest
@testable import LunaPods

final class AcousticMapFilterTests: XCTestCase {
    private func map(_ frames: [AcousticInputFrame]) -> AcousticMapFilter {
        var result = AcousticMapFilter()
        for frame in frames { result.ingest(frame, now: frame.timestamp) }
        return result
    }

    func testPracticeCrossesSameFilterAndChoosesNearest() {
        let frame = AcousticPractice.frame(at: 1)
        XCTAssertTrue(map([frame]).targets.isEmpty)
        let stable = map([frame, AcousticPractice.frame(at: 1.15)])
        XCTAssertEqual(stable.targets.map(\.sector), [.left,.right,.center])
        XCTAssertEqual(stable.targets.map(\.family), [.furniture,.opening,.enclosure])
        XCTAssertEqual(stable.targets.map(\.color), [.red,.blue,.neutral])
    }

    func testStaleFutureDuplicateOutOfOrderAndLongGap() {
        var m = map([AcousticPractice.frame(at: 1), AcousticPractice.frame(at: 1)])
        XCTAssertTrue(m.targets.isEmpty)
        m.ingest(AcousticPractice.frame(at: 1.15), now: 1.16)
        XCTAssertFalse(m.targets.isEmpty)
        m.ingest(.init(timestamp: 1.10, samples: [], outlines: []), now: 1.18)
        XCTAssertEqual(m.timestamp, 1.15)
        XCTAssertFalse(m.isFresh(at: 1.8))
        m.ingest(AcousticPractice.frame(at: 2), now: 2.01)
        XCTAssertTrue(m.targets.isEmpty)
        m.ingest(AcousticPractice.frame(at: 4), now: 3)
        XCTAssertNil(m.timestamp)
        m.ingest(AcousticPractice.frame(at: 1), now: 4)
        XCTAssertNil(m.timestamp)
    }

    func testRejectsDuplicatesDisconnectedSamplesNonfiniteAndLowConfidence() {
        var f = AcousticPractice.frame(at: 8)
        let p = f.samples[0]
        f.samples = Array(repeating: p, count: 100)
        f.samples += [AcousticSample(x: .nan,y: 0.1,meters: 1,confidence: 2,label: nil),
                      AcousticSample(x: 0.2,y: 0.1,meters: .infinity,confidence: 2,label: nil)]
        f.samples += AcousticPractice.frame(at: 8).samples.map { sample in
            var v = sample; v.confidence = 1; return v
        }
        var f2 = f; f2.timestamp = 8.15
        XCTAssertTrue(map([f, f2]).targets.isEmpty)
    }

    func testClassificationAndColorRequireConsensusAndTwoFrames() throws {
        let initial = AcousticPractice.frame(at: 5)
        var altered = AcousticPractice.frame(at: 5.15)
        for idx in altered.samples.indices where altered.samples[idx].x < 0.3 {
            altered.samples[idx].label = "墙面"; altered.samples[idx].color = .blue
        }
        let unstable = try XCTUnwrap(map([initial, altered]).targets.first)
        XCTAssertNil(unstable.label); XCTAssertNil(unstable.color)
        var mixed = altered
        for idx in 0..<5 { mixed.samples[idx].color = nil }
        var next = mixed; next.timestamp = 5.30
        XCTAssertNil(map([mixed, next]).targets.first?.color)
    }

    func testNoReplayOfMissingTargetAndChangePacer() throws {
        let a = AcousticPractice.frame(at: 1), b = AcousticPractice.frame(at: 1.15)
        var m = map([a,b])
        let nearest = try XCTUnwrap(m.targets.first)
        var pacer = AcousticScanPacer()
        XCTAssertTrue(pacer.next(nearest, at: 1))
        XCTAssertFalse(pacer.next(nearest, at: 5))
        var far = nearest; far.meters += 0.5
        XCTAssertTrue(pacer.next(far, at: 5.01))
        XCTAssertFalse(pacer.next(nil, at: 5.1))
        XCTAssertFalse(pacer.next(nearest, at: 5.2))
        XCTAssertTrue(pacer.next(nearest, at: 6.3))
        m.ingest(.init(timestamp: 1.3, samples: [], outlines: []), now: 1.31)
        XCTAssertTrue(m.targets.isEmpty)
    }

    func testOutlineMustMatchLabelPositionAndBeUniqueAndFullyVisible() throws {
        var f = AcousticPractice.frame(at: 1.2)
        let t = try XCTUnwrap(map([AcousticPractice.frame(at: 1),f]).targets.first)
        XCTAssertNotNil(f.outline(for: t))
        f.outlines += [f.outlines[0]]
        XCTAssertNil(f.outline(for: t))
        f.outlines.removeLast()
        f.outlines[0].vertices[0].x = -0.1
        XCTAssertNil(f.outline(for: t))
    }
}
