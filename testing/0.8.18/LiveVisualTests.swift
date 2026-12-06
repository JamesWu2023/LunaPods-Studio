import Foundation

@main enum LiveVisualTests {
    static func main() throws {
        let request = QwenSpeechRegion.singapore.previewRequest(workspace: "llm-test", key: "sk-placeholder")!
        precondition(request.url?.absoluteString == "https://llm-test.ap-southeast-1.maas.aliyuncs.com/compatible-mode/v1/chat/completions")
        precondition(request.httpMethod == "POST")
        precondition(QwenSpeechRegion.beijing.previewRequest(workspace: "invalid.workspace", key: "sk-placeholder") == nil)
        precondition(MyLookVoice.parse("把画面调得清新明亮一点") == .freshBright)
        precondition(MyLookVoice.parse("把画面调得更清新明亮一点，就不要这么压抑") == .freshBright)
        precondition(MyLookVoice.parse("Make the preview look a bit fresher and brighter.") == .freshBright)
        precondition(MyLookVoice.parse("不要把画面调得清新明亮") == nil)
        precondition(MyLookVoice.parse("反差高一点") == .globalTone(.contrast(0.17)))
        precondition(MyLookVoice.parse("Brighten the whole frame.") == .globalTone(.brightness(0.25)))
        precondition(MyLookVoice.parse("Increase camera exposure") == nil)
        let draft = MyLookValues.baseline(.initial).freshBrightDraft()
        precondition(draft.brightness > 0 && draft.fade > 0 && draft.strength == 0.8 && draft.valid)
        var manual = draft
        manual.brightness = 0.6; manual.fade = 0.3; manual.strength = 0.5
        let tuned = LiveLookAmounts().apply([.moreContrast], to: manual)
        precondition(tuned.contrast > manual.contrast && tuned.brightness == manual.brightness &&
                     tuned.fade == manual.fade && tuned.strength == manual.strength)
        manual.strength = 0
        let mutedDraft = LiveLookAmounts().apply([.moreContrast], to: manual)
        precondition(mutedDraft.strength == 0 && mutedDraft.brightness == manual.brightness &&
                     mutedDraft.fade == manual.fade && mutedDraft.contrast > manual.contrast)
        let previous = Data(#"{"warmth":0,"colour":0,"muteBackground":0,"strength":0.6,"detail":{"subjectEV":0,"contrast":0.2,"blur":0}}"#.utf8)
        let migrated = try JSONDecoder().decode(MyLookValues.self, from: previous)
        precondition(migrated.valid && migrated.contrast == 0.2 && migrated.brightness == 0 && migrated.fade == 0)
        let saved = try JSONDecoder().decode(MyLookValues.self, from: JSONEncoder().encode(tuned))
        precondition(saved == tuned)
        print("MY_LOOK_DRAFT: spoken controls, scalar strength, independent adjustments and saved look compatibility passed.")
        precondition(LiveVisualProtocol.refersToPreview("让画面里的背景安静一点"))
        precondition(LiveVisualProtocol.refersToPreview("What would improve this composition?"))
        precondition(!LiveVisualProtocol.refersToPreview("What is depth of field?"))
        precondition(!LiveVisualProtocol.refersToPreview("What is tomorrow's date?"))
        precondition(LiveVisualProtocol.avoidsPreview("不要把画面发给云端"))
        precondition(LiveVisualProtocol.avoidsPreview("Answer without looking at the frame"))
        precondition(LiveVisualProtocol.adviceOnly("只给建议，背景应该怎么调"))
        let jpeg = Data([255, 216, 255, 217])
        let body = try LiveVisualProtocol.cloudBody(words: "右边的人", previous: "提亮画面里的人", language: .mandarin,
                                                   jpeg: jpeg, subjectLocked: false, look: draft)
        let json = try JSONSerialization.jsonObject(with: body) as! [String:Any]
        let messages = json["messages"] as! [[String:Any]]
        let content = messages[1]["content"] as! [[String:Any]]
        precondition(json["model"] as? String == LiveVisualProtocol.model && messages.count == 2 &&
                     content.count == 2 && content.map { $0["type"] as! String } == ["text","image_url"])
        let story = try JSONSerialization.jsonObject(with: Data((content[0]["text"] as! String).utf8)) as! [String:Any]
        precondition(story["transcript"] as? String == "右边的人" && story["previousRequest"] as? String == "提亮画面里的人")
        precondition((try? LiveVisualProtocol.cloudBody(words: "别上传画面", previous: nil, language: .mandarin,
                                                        jpeg: jpeg, subjectLocked: false, look: draft)) == nil)

        func response(_ mode: String, _ edits: [String], _ text: String = "") throws -> Data {
            let plan = try JSONSerialization.data(withJSONObject: ["mode":mode,"edits":edits,"reply":text])
            return try JSONSerialization.data(withJSONObject: [
                "choices":[["finish_reason":"stop","message":["content":String(decoding:plan,as:UTF8.self)]]]
            ])
        }
        let editBody = try response("apply", ["brighterSubject","shallowerFocus"])
        let shadows = try LiveVisualProtocol.cloudOutcome(editBody, language: .mandarin, allowsEdits: true)
        precondition(shadows == .plan(.init(edits:[.brighterSubject,.shallowerFocus],language:.mandarin)))
        precondition((try? LiveVisualProtocol.cloudOutcome(editBody, language: .mandarin, allowsEdits: false)) == nil)
        let clarify = try LiveVisualProtocol.cloudOutcome(response("clarify", [], "Which person?"),
                                                          language: .english, allowsEdits: true)
        precondition(clarify == .clarify("Which person?"))
        for (mode, edits) in [("apply", ["move_gimbal"]),("apply", ["brighterSubject","darkerSubject"]),
                              ("apply", ["iso400"]),("advice", ["moreContrast"]),("apply", [])] {
            let reply = try response(mode, edits)
            precondition((try? LiveVisualProtocol.cloudOutcome(reply, language: .english, allowsEdits: true)) == nil)
        }
        func cameraPlan(_ json: String) throws -> LiveVisualProtocol.CameraPlan {
            try JSONDecoder().decode(LiveVisualProtocol.CameraPlan.self, from: Data(json.utf8))
        }
        let localTone = try cameraPlan(#"{"mode":"apply","subject":{"label":"person","box":[0.1,0.1,0.3,0.7]},"actions":[{"tool":"subjectEV","value":0.3},{"tool":"backgroundEV","value":-0.5},{"tool":"blur","value":0.35}],"reply":"","note":"Optical focus kept."}"#)
        precondition(localTone.valid && localTone.value(.backgroundEV) == -0.5)
        let protected = try cameraPlan(#"{"mode":"apply","subject":null,"actions":[{"tool":"contrast","value":0.15}],"reply":"","toneShape":{"shadows":0.14,"pivot":0.44,"highlights":0.83}}"#)
        let unsafe = try cameraPlan(#"{"mode":"apply","subject":null,"actions":[{"tool":"contrast","value":0.15}],"reply":"","toneShape":{"shadows":0.33,"pivot":0.36,"highlights":0.83}}"#)
        precondition(protected.valid && !unsafe.valid)
        let protectedLook = LiveLookAmounts(contrast: 0.15,toneShape: protected.toneShape).apply([.moreContrast],to:draft)
        precondition(protectedLook.detail?.toneShape == protected.toneShape)
        let levels = LiveLookAmounts(blur: 0.35, subject: 0.3, background: -0.5)
        let resultingLook = levels.apply([.brighterSubject,.darkerBackground,.shallowerFocus],to:.baseline(.initial))
        precondition(resultingLook.detail?.subjectEV == 0.3 && resultingLook.detail?.backgroundEV == -0.5 && resultingLook.detail?.blur == 0.35)
        let nextLook = LiveLookAmounts(background: -0.5).apply([.darkerBackground],to:resultingLook)
        precondition(nextLook.detail?.subjectEV == 0.3 && nextLook.detail?.backgroundEV == -1 && nextLook.detail?.blur == 0.35)
        let follow = try cameraPlan(#"{"mode":"apply","subject":{"label":"white mouse","box":[0.2,0.25,0.3,0.25]},"actions":[{"tool":"follow","value":0}],"reply":""}"#)
        precondition(follow.valid && follow.value(.follow) == 0 && follow.subject?.bounds?.midY == 0.625)
        let mixedFollow = try cameraPlan(#"{"mode":"apply","subject":{"label":"cat","box":[0.2,0.25,0.3,0.25]},"actions":[{"tool":"follow","value":0},{"tool":"focus","value":0}],"reply":""}"#)
        precondition(!mixedFollow.valid)
        let missingSubject = try cameraPlan(#"{"mode":"apply","subject":null,"actions":[{"tool":"backgroundEV","value":-0.5}],"reply":""}"#)
        precondition(!missingSubject.valid)
        let unavailable = try cameraPlan(#"{"mode":"unavailable","subject":null,"actions":[],"reply":"No subject is visible."}"#)
        precondition(unavailable.valid)
        print("LIVE_VISUAL_WIRE: single-frame transcript requests, device and cloud plans, clarification and advice-only enforcement passed.")
    }
}
