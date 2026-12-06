import XCTest
@testable import LunaPods

final class LunaWakeGateTests: XCTestCase {
    func testConversationAndSimilarNamesCannotOperateCamera() {
        var gate = LunaWakeGate()
        for words in ["开启语音", "开启头追", "take a photo", "请帮我跟拍", "我刚才说的是 Luna，拍照",
                      "the word Luna", "Lunar eclipse", "LunaPods Studio", "Luna Ultra is recording",
                      "Hey Luna Pro", "Luna’s camera", ""] {
            XCTAssertEqual(gate.receive(words, speechBeganAt: nil, now: 50), .ignore, words)
            XCTAssertNil(gate.deadline)
        }
    }

    func testAddressAndCommandInOneBreath() {
        var gate = LunaWakeGate()
        for (words, expected) in [("Luna，开启头追", "开启头追"), ("露娜拍照", "拍照"),
                                  ("录娜打开头追", "打开头追"), ("录 娜跟踪白色鼠标", "跟踪白色鼠标"),
                                  ("嘿，路纳，调亮一点", "调亮一点"), ("hey, LUNA: start head tracking", "start head tracking"),
                                  ("Luna提高 EV", "提高 EV"), ("Luna, set exposure to -0.3 EV", "set exposure to -0.3 EV")] {
            XCTAssertEqual(gate.receive(words, speechBeganAt: nil, now: 50), .command(expected))
            XCTAssertNil(gate.deadline)
        }
    }

    func testStandaloneAddressAuthorisesExactlyOneTurn() {
        var gate = LunaWakeGate()
        XCTAssertEqual(gate.receive("Luna！", speechBeganAt: nil, now: 10), .listen)
        XCTAssertTrue(gate.withinWindow(speechBeganAt: 17.9, now: 24))
        XCTAssertEqual(gate.receive("开启头追", speechBeganAt: 17.9, now: 24), .command("开启头追"))
        XCTAssertEqual(gate.receive("take a photo", speechBeganAt: nil, now: 25), .ignore)
    }

    func testExpiredAndPreWakeAudioCannotAuthoriseUpload() {
        var gate = LunaWakeGate()
        XCTAssertEqual(gate.receive("Luna，开启语音", speechBeganAt: nil, now: 10), .listen)
        XCTAssertFalse(gate.withinWindow(speechBeganAt: 9, now: 11))
        XCTAssertFalse(gate.withinWindow(speechBeganAt: 18, now: 20))
        XCTAssertEqual(gate.receive("take a photo", speechBeganAt: 18.5, now: 21), .ignore)
        XCTAssertEqual(gate.receive("Luna, take a photo", speechBeganAt: 22, now: 23), .command("take a photo"))
    }

    func testManualStopAndRepeatedWake() {
        var gate = LunaWakeGate()
        XCTAssertEqual(gate.receive("露娜", speechBeganAt: nil, now: 10), .listen)
        XCTAssertEqual(gate.receive("Hey Luna", speechBeganAt: 11, now: 12), .listen)
        XCTAssertEqual(gate.deadline, 20)
        gate.reset()
        XCTAssertFalse(gate.withinWindow(speechBeganAt: 14, now: 15))
        XCTAssertEqual(gate.receive("start head tracking", speechBeganAt: 14, now: 15), .ignore)
    }

    func testResponseWindowStartsWhenMicrophoneIsReady() {
        var gate = LunaWakeGate()
        gate.microphoneReady(at: 1)
        XCTAssertNil(gate.deadline)
        XCTAssertEqual(gate.receive("Luna", speechBeganAt: nil, now: 10), .listen)
        gate.microphoneReady(at: 12)
        XCTAssertEqual(gate.deadline, 20)
        XCTAssertFalse(gate.withinWindow(speechBeganAt: 11, now: 14))
        XCTAssertEqual(gate.receive("take a photo", speechBeganAt: 19, now: 22), .command("take a photo"))
    }

    func testOfflinePhotographyHomophoneNormalization() {
        var gate = LunaWakeGate()
        XCTAssertEqual(gate.receive("路那，续话背景", speechBeganAt: nil, now: 10), .command("续话背景"))
        XCTAssertEqual(LunaWakeGate.normalizeCommand("续话背景，泥光体亮，打开头盔"), "虚化背景，逆光提亮，打开头控")
        XCTAssertEqual(LunaWakeGate.normalizeCommand("把主体放到三份线"), "把主体放到三分线")
        XCTAssertEqual(LunaWakeGate.normalizeCommand("Brighten the subject"), "Brighten the subject")
    }
}
