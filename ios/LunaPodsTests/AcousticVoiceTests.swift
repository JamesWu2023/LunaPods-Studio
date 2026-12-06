import XCTest
@testable import LunaPods

final class AcousticVoiceTests: XCTestCase {
    func testLocalVocabularyRejectsNegationOrMultipleCommands() {
        for intent in AcousticIntent.allCases {
            for phrase in intent.phrases {
                XCTAssertEqual(AcousticIntent.parse(phrase), intent)
            }
        }
        XCTAssertEqual(AcousticIntent.parse(" 请帮我听左边，好吗？ "), .left)
        XCTAssertEqual(AcousticIntent.parse("请帮我听形状"), .outline)
        XCTAssertNil(AcousticIntent.parse("不要停止"))
        XCTAssertNil(AcousticIntent.parse("先听左边再听右边"))
        XCTAssertNil(AcousticIntent.parse("该怎么过马路？"))
    }

    func testOnlineRequestTransmitsOnlyCommandAndSchema() throws {
        let request = try CreativeAPI.makeRequest(key: "test-example", instruction: AcousticIntentAPI.instruction(),
            text: "离我最近的是什么？", schema: AcousticIntentAPI.schema)
        XCTAssertEqual(request.url?.host, "api.deepseek.com")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-example")
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.count, 2)
        XCTAssertEqual(messages[1]["content"] as? String, "离我最近的是什么？")
        let system = try XCTUnwrap(messages[0]["content"] as? String)
        for token in AcousticIntent.allCases.map(\.rawValue) + ["unknown"] { XCTAssertTrue(system.contains(token)) }
    }

    func testModelOutputMustBeCompleteAndAllowlisted() throws {
        func reply(_ text: String) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["intent": text])
        }
        XCTAssertEqual(try AcousticIntentAPI.decode(reply("left")), .left)
        for text in ["unknown", "go_left", "向左走"] {
            XCTAssertThrowsError(try AcousticIntentAPI.decode(reply(text)))
        }
        XCTAssertThrowsError(try AcousticIntentAPI.decode(JSONSerialization.data(withJSONObject: ["intent": "left", "extra": "ignored"])))
    }

    @MainActor
    func testLocalActionsDoNotSendNetworkRequests() {
        let model = AcousticMapVoice { _, _, _ in XCTFail("Unexpected network request"); return .right }
        var received: [AcousticIntent] = []
        model.onIntent = { received.append($0) }
        model.text = "听左边"
        model.performOnline(provider: .deepseek, key: "fixture")
        XCTAssertEqual(received, [.left])
        model.suspend()
        XCTAssertEqual(model.phase, .idle)
        XCTAssertTrue(model.text.isEmpty)
    }

    @MainActor
    func testAutomaticCloudFallbackRequiresFreshConsentForEachUtterance() async {
        let routed = expectation(description: "one final transcript routed")
        var commands: [String] = []
        let model = AcousticMapVoice { command, provider, key in
            commands.append(command)
            XCTAssertEqual(provider, .deepseek)
            XCTAssertEqual(key, "demo")
            return .outline
        }
        model.onIntent = { intent in
            XCTAssertEqual(intent, .outline)
            routed.fulfill()
        }
        model.text = "换个声码听听它的外形"
        model.submitFinalTranscript()
        XCTAssertEqual(model.phase, .idle)
        model.armNextTranscript(provider: .deepseek, key: "demo")
        model.submitFinalTranscript()
        XCTAssertFalse(model.autoSendArmed)
        await fulfillment(of: [routed], timeout: 3)
        model.text = "再换个说法"
        model.submitFinalTranscript()
        XCTAssertEqual(model.phase, .idle)
        XCTAssertEqual(commands, ["换个声码听听它的外形"])
    }

    @MainActor
    func testLocalMatchCancellationAndSuspensionClearOneShotConsent() {
        let model = AcousticMapVoice { _, _, _ in XCTFail("Unexpected cloud fallback"); return .nearby }
        model.armNextTranscript(provider: .deepseek, key: " ")
        XCTAssertFalse(model.autoSendArmed)
        model.armNextTranscript(provider: .deepseek, key: "demo")
        model.text = "听颜色"
        var received: [AcousticIntent] = []
        model.onIntent = { received.append($0) }
        model.submitFinalTranscript()
        XCTAssertEqual(received, [.color])
        XCTAssertFalse(model.autoSendArmed)
        model.armNextTranscript(provider: .deepseek, key: "demo")
        model.cancel()
        XCTAssertFalse(model.autoSendArmed)
        model.armNextTranscript(provider: .deepseek, key: "demo")
        model.suspend()
        XCTAssertFalse(model.autoSendArmed)
        XCTAssertTrue(model.text.isEmpty)
    }

    @MainActor
    func testLateCloudResultDiscardedAfterDismissal() async {
        let started = expectation(description: "request started")
        let returned = expectation(description: "request returned")
        var release: CheckedContinuation<AcousticIntent, Never>?
        let model = AcousticMapVoice { _, _, _ in
            let result = await withCheckedContinuation { (continuation: CheckedContinuation<AcousticIntent, Never>) in
                release = continuation
                started.fulfill()
            }
            returned.fulfill()
            return result
        }
        model.onIntent = { _ in XCTFail("dismissed command ran") }
        model.text = "请播放旁边那个物体的声音"
        model.performOnline(provider: .deepseek, key: "fixture")
        await fulfillment(of: [started], timeout: 3)
        model.suspend()
        release?.resume(returning: .right)
        await fulfillment(of: [returned], timeout: 3)
        await Task.yield()
        XCTAssertEqual(model.phase, .idle)
        XCTAssertTrue(model.text.isEmpty)
    }
}
