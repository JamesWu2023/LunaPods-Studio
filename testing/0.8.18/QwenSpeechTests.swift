import Foundation

@main enum QwenSpeechTests {
    static func main() throws {
        let placeholder = "sk-test-placeholder"
        for region in QwenSpeechRegion.allCases {
            let request = region.request(workspace: "  llm-Test-123  ", key: placeholder)!
            precondition(request.url?.host == "llm-test-123.\(region.rawValue).maas.aliyuncs.com")
            precondition(request.url?.scheme == "wss")
            precondition(request.value(forHTTPHeaderField:"Authorization") == "Bearer " + placeholder)
        }
        for rejected in ["invalid.com","x@other.example","name/..","name?q=other","-bad", "bad-", ""] {
            precondition(QwenSpeechRegion.singapore.request(workspace:rejected,key:placeholder) == nil)
        }
        func json(_ text: String) throws -> [String:Any] {
            try JSONSerialization.jsonObject(with:Data(text.utf8)) as! [String:Any]
        }
        for (language, voice) in [(ConversationLanguage.english,"Luna_v3.1"),(.mandarin,"longanhuan_v3.1")] {
            let wire = QwenSpeechProtocol(language:language)
            let start = try json(wire.start()), submit = try json(wire.submit("Try a little wider.")), finish = try json(wire.finish())
            let payload = start["payload"] as! [String:Any], parameters = payload["parameters"] as! [String:Any]
            precondition(payload["model"] as? String == "qwen-audio-3.1-tts-flash")
            precondition(parameters["voice"] as? String == voice)
            precondition(parameters["format"] as? String == "pcm" && parameters["sample_rate"] as? Int == 24_000)
            for (message, action) in [(start,"run-task"),(submit,"continue-task"),(finish,"finish-task")] {
                let header = message["header"] as! [String:String]
                precondition(header == ["task_id":wire.id,"action":action,"streaming":"duplex"])
            }
            let ready = try wire.received(#"{"header":{"task_id":"\#(wire.id)","event":"task-started"}}"#)
            let done = try wire.received(#"{"header":{"task_id":"\#(wire.id)","event":"task-finished"}} "#)
            let stale = try wire.received(#"{"header":{"task_id":"older","event":"task-finished"}}"#)
            let invalid = try? wire.received(#"{"header":{"task_id":"\#(wire.id)","event":"task-failed"}}"#)
            precondition(ready == .ready && done == .done && stale == .ignore && invalid == nil)
        }
        print("QWEN_WIRE: bilingual presets, region isolation, PCM format and task correlation passed.")
    }
}
