import XCTest
@testable import LunaPods

final class FocusCueTests: XCTestCase {
    func testTimingFromSpeechRefinesAndPersists() async throws {
        let expected = [FocusCue(time: 0, target: "A"), .init(time: 3, target: "B"), .init(time: 6, target: "A")]
        for words in ["第三秒切到 B，第六秒回到 A", "Switch to B at three seconds, then A at six seconds"] {
            let plan = try await FocusCue.plan(words, current: [], provider: nil, key: "")
            XCTAssertEqual(plan, expected)
        }
        let later = try await FocusCue.plan("最后一次晚一秒", current: expected, provider: nil, key: "")
        XCTAssertEqual(later.last, .init(time: 7, target: "A"))
        let stored = try JSONEncoder().encode([FocusPreset(name: "Reveal", cues: later)])
        XCTAssertEqual(FocusPreset.load(stored).first?.cues, later)
        XCTAssertFalse(FocusCue.valid([.init(time: 0, target: "A"), .init(time: 0.2, target: "B")]))
        do { _ = try await FocusCue.plan("第3秒切到A", current: [], provider: nil, key: ""); XCTFail("Wrong focus target") } catch {}
    }

    func testFocusTriggerBoundsAndWire() throws {
        XCTAssertNil(FocusCue.trigger(x: .nan, y: 1, bank: 7))
        XCTAssertNil(FocusCue.trigger(x: 0, y: 1, bank: 99))
        let trigger = try XCTUnwrap(FocusCue.trigger(x: 0, y: 0, bank: 7))
        XCTAssertEqual(Array(trigger.prefix(10)), [10,1,94,18,15,0xf2,0x05,12,8,1])
        XCTAssertEqual(trigger[10], 0x25)
        XCTAssertEqual(trigger[15], 0x2d)
        XCTAssertEqual(Array(trigger.suffix(2)), [24,7])
    }
}
