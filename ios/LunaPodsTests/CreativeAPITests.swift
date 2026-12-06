import XCTest
@testable import LunaPods

final class CreativeAPITests: XCTestCase {
    func testDeepSeekTextAndExplicitFrame() throws {
        let schema: [String:Any] = ["type":"OBJECT", "properties":["name":["type":"STRING"]], "required":["name"]]
        let request = try CreativeAPI.makeRequest(key: "test", instruction: "Plan", text: "pan right", schema: schema)
        XCTAssertEqual(request.url?.host, "api.deepseek.com")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test")
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String:Any])
        let messages = try XCTUnwrap(body["messages"] as? [[String:Any]])
        XCTAssertEqual((body["response_format"] as? [String:String])?["type"], "json_object")
        XCTAssertEqual(messages[1]["content"] as? String, "pan right")
        XCTAssertTrue((messages[0]["content"] as? String)?.contains("additionalProperties") == true)
        let image = Data([1,2,3])
        let visual = try CreativeAPI.makeRequest(key: "test", instruction: "Identify", text: "chair", schema: schema, imageJPEG: image)
        XCTAssertTrue(String(decoding: try XCTUnwrap(visual.httpBody), as: UTF8.self).contains(image.base64EncodedString()))
    }

    func testStrictSchemaCanExpressNoZoomForAPanOnlyMove() throws {
        let frame: [String:Any] = ["type":"OBJECT","properties":["pan":["type":"NUMBER"],"zoom":["type":"NUMBER"]],"required":["pan"]]
        let strict = CreativeAPI.strictSchema(frame)
        XCTAssertEqual(strict["required"] as? [String], ["pan", "zoom"])
        let properties = try XCTUnwrap(strict["properties"] as? [String:[String:Any]])
        XCTAssertEqual((properties["zoom"]?["anyOf"] as? [[String:String]])?.map { $0["type"] ?? "" }, ["number", "null"])
        XCTAssertEqual(properties["pan"]?["type"] as? String, "number")
    }

    func testRepeatedRecipesUseTheSameContextAndIsolateChanges() throws {
        let a = try CreativeBaseline.signature(task: "camera_move", provider: .deepseek, context: ["p": 1, "h": ["start"]])
        let b = try CreativeBaseline.signature(task: "camera_move", provider: .deepseek, context: ["h": ["start"], "p": 1])
        let c = try CreativeBaseline.signature(task: "camera_move", provider: .deepseek, context: ["p": 1, "h": ["other"]])
        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, c)
        let path = try XCTUnwrap(FilmMoveDirector.onDevice("slow zoom in", previous: []))
        XCTAssertTrue(FilmMoveDirector.valid(path))
        XCTAssertEqual(path.last?.zoom, 2)
        XCTAssertNil(try FilmMoveDirector.onDevice("pan right but only after the actor leaves", previous: []))
        CreativeBaseline.remember(path, id: a)
        XCTAssertEqual(CreativeBaseline.saved([ClipKeyframe].self, id: b), path)
    }

    func testOnlyCompleteOutputIsReturned() throws {
        let complete = Data(#"{"choices":[{"finish_reason":"stop","message":{"reasoning_content":"ignore","content":"{}"}}]}"#.utf8)
        XCTAssertEqual(try CreativeAPI.response(complete), Data("{}".utf8))
        for json in [#"{"choices":[{"finish_reason":"length","message":{"content":"{}"}}]}"#, #"{"choices":[]}"#] {
            XCTAssertThrowsError(try CreativeAPI.response(Data(json.utf8)))
        }
    }

    @MainActor func testCodexLeaseAndLateResponse() async throws {
        let director = StationDirector()
        func call(_ path: String, _ body: [String:String] = [:]) -> StationResponse {
            director.handle(.init(method: "POST", path: "/api/director/" + path, headers: [:],
                                  body: (try? JSONEncoder().encode(body)) ?? Data()))
        }
        XCTAssertEqual(call("poll").status, 204)
        let task = Task { try await director.submit(name: "focus_cues", instruction: "plan", text: "B at 3", schema: [:], imageJPEG: nil) }
        var result = call("poll")
        for _ in 0..<100 where result.status == 204 { await Task.yield(); result = call("poll") }
        XCTAssertEqual(result.status, 200)
        let packet = try XCTUnwrap(try JSONSerialization.jsonObject(with: result.data) as? [String:Any])
        let id = try XCTUnwrap(packet["id"] as? String)
        XCTAssertEqual(call("poll").status, 204)
        XCTAssertEqual(call("result", ["id":UUID().uuidString,"output":"{}"]).status, 409)
        XCTAssertEqual(call("result", ["id":id,"output":"{}"]).status, 200)
        let bytes = try await task.value
        XCTAssertEqual(bytes, Data("{}".utf8))
        XCTAssertEqual(call("result", ["id":id,"output":"{}"]).status, 409)
        let pending = Task { try await director.submit(name: "focus_cues", instruction: "plan", text: "B at 3", schema: [:], imageJPEG: nil) }
        for _ in 0..<100 { await Task.yield(); if call("poll").status == 200 { break } }
        director.reset()
        do { _ = try await pending.value; XCTFail("A disconnected worker cannot finish a job") } catch {}
        XCTAssertFalse(director.available)
    }

    func testLargeBodiesRestrictedToResultRoute() throws {
        let data = Data(repeating: 65, count: 3200)
        func message(_ path: String) -> Data { Data("POST \(path) HTTP/1.1\r\nContent-Length: \(data.count)\r\n\r\n".utf8) + data }
        XCTAssertEqual(try StationRequest.read(message("/api/director/result"))?.body, data)
        XCTAssertThrowsError(try StationRequest.read(message("/api/director/poll")))
    }
}

