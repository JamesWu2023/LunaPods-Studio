import Foundation

enum CameraAdjustment: Equatable {
    case bias(Int, relative: Bool)
    case iso(Int)
}

struct CameraDialogue {
    enum Decision: Equatable {
        case command(TravelCommand)
        case liveLook([LiveLookAdjustment])
        case reply(String, clarification: Bool)
    }

    private(set) var history = [String]()
    mutating func remember(_ role: String, _ text: String) {
        guard !text.isEmpty else { return }
        history.append(role + ": " + String(text.prefix(320)))
        history = Array(history.suffix(8))
    }

    // Fast offline controls. Non-matches go to the language model with context.
    static func local(_ spoken: String) -> TravelCommand? {
        let value = spoken.folding(options: .widthInsensitive, locale: nil).lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if let combined = exposureAndLook(value) { return combined }
        if let bias = ExposureVoice.parse(value) { return .adjustCamera(bias) }
        if let goal = portraitGoal(value) { return .portrait(goal) }
        func matches(_ pattern: String) -> Bool { value.range(of: pattern, options: .regularExpression) != nil }
        if matches(#"^(?:请|请帮我|帮我)?(?:把)?(?:这[个张]|这个|当前的?)?(?:画面|曝光|镜头|取景|照片)?(?:再|稍微)?(?:调|调得|调的|调高|提高|调成|弄|变|提)?(?:明亮|亮)(?:一?点儿?|一些)?(?:吧)?$"#) ||
            matches(#"^(?:(?:please )?(?:make|turn|bring) (?:the (?:shot|image|frame|exposure)|it|this photo) (?:a (?:little|bit) )?)?(?:brighter|brighten(?: it| the (?:shot|image|frame))?)$"#) {
            return .adjustCamera(.bias(7, relative: true))
        }
        if matches(#"^(?:请|请帮我|帮我)?(?:把)?(?:这[个张])?(?:画面|曝光|镜头|取景|照片)?(?:再|稍微)?(?:调|调得|调的|压|变)?暗(?:一?点儿?|一些)?(?:吧)?$"#) ||
            matches(#"^(?:make (?:it|the (?:shot|image|frame)) (?:a (?:little|bit) )?)?(?:darker|darken it)$"#) {
            return .adjustCamera(.bias(-7, relative: true))
        }
        if matches(#"^(?:请|帮我)?(?:把)?(?:这个|这张)?(?:滤镜|画面|镜头)(?:调得|调的|调成|调)?(?:明亮|亮)(?:一些|一点)?[，、, ]*(?:再|偏)?清新(?:一点)?(?:的)?(?:风格|感觉)?$"#) {
            return .exposureFilter(7, .fresh)
        }
        for filter in InCameraFilter.allCases {
            let name = filter.label.lowercased()
            if ["apply the " + name + " filter", "apply filter " + name, "switch to " + name,
                "use the " + name + " look", "切换到" + name, "机内滤镜换成" + name].contains(value) {
                return .cameraFilter(filter)
            }
        }
        let iso = #"^(?:(?:把|将|set (?:the )?)?iso(?:调到|调成|设为|设置为|设成| to)?\s*)(auto|自动|[0-9]{2,5})$"#
        if let match = try? NSRegularExpression(pattern: iso).firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
           let range = Range(match.range(at: 1), in: value) {
            let token = String(value[range])
            if token == "auto" || token == "自动" { return .adjustCamera(.iso(0)) }
            if let number = Int(token), (50...12800).contains(number) { return .adjustCamera(.iso(number)) }
        }
        return nil
    }

    private static func exposureAndLook(_ text: String) -> TravelCommand? {
        let separators = #"\s*[,;，；、]\s*(?:(?:and then|and|then)\s+|(?:然后|并且|再))?|\s+(?:and then|and|then)\s+|然后|并且|再(?=(?:把|调|提|加|减|降|增|压|虚化))"#
        let parts = text.replacingOccurrences(of: separators, with: "|", options: .regularExpression)
            .components(separatedBy: "|")
        guard (2...4).contains(parts.count) else { return nil }
        var bias: CameraAdjustment?
        var edits: [LiveLookAdjustment] = []
        for part in parts {
            let words = part.trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: #"^(?:先|first\s+)"#, with: "", options: .regularExpression)
            if bias == nil, let exposure = ExposureVoice.parse(words) {
                bias = exposure
            } else if let look = LiveLookAdjustment.interpret(words) {
                edits.append(contentsOf: look)
            } else {
                return nil
            }
        }
        guard let bias, (1...3).contains(edits.count), Set(edits.map(\.axis)).count == edits.count else { return nil }
        return .exposureAndLook(bias, edits)
    }

    // A compact goal describes the desired result. The frame determines the operations.
    static let portraitTerms: Set<String> = ["pop","dark","blur","muted","left","right"]
    static func validPortrait(_ goal: String) -> Bool {
        let terms = goal.split(separator: ",").map(String.init)
        let set = Set(terms)
        return !terms.isEmpty && terms.count == set.count && set.isSubset(of: portraitTerms)
            && !set.intersection(["pop","dark","blur","muted"]).isEmpty && !set.isSuperset(of: ["left","right"])
    }
    static func portraitGoal(_ words: String) -> String? {
        let t = words.lowercased()
        func has(_ list: [String]) -> Bool { list.contains { t.contains($0) } }
        guard !has(["不要","不想","别","不需要","吗","怎么","为什么","如果","don't","do not","without","how do","should i","what if","would it","why "]) else { return nil }
        let background = has(["背景","background","backdrop","behind her","behind him","behind them"])
        let person = has(["人物","这个人","人更","人像","主体","主角","person","subject","her ","him ","portrait","make her","make him","脸"])
        var steps = [String]()
        if person && has(["突出","醒目","显眼","显得更","立体","stand out","pop","emphasi","emphasiz","draw attention"]) { steps.append("pop") }
        if background && has(["压","暗","dark","dim","tone down the brightness","lower the exposure"]) { steps.append("dark") }
        if background && has(["虚","糊","模糊","柔焦","blur","bokeh","out of focus","defocus","soften","softer"]) { steps.append("blur") }
        if background && has(["淡","褪","饱和","muted","mute","desaturat","less color","less colour","less vivid","more subtle","tone down the color"]) { steps.append("muted") }
        guard !steps.isEmpty else { return nil }
        if has(["左边","左侧","on the left","left person"]) { steps.append("left") }
        if has(["右边","右侧","on the right","right person"]) { steps.append("right") }
        let goal = steps.joined(separator: ",")
        return validPortrait(goal) ? goal : nil
    }

    static func decode(_ data: Data, words: String, photo: Bool) throws -> Decision {
        struct Output: Decodable { let action: String; let value: Int; let detail, reply: String }
        let invalid = URLError(.cannotParseResponse)
        guard let keys = try JSONSerialization.jsonObject(with: data) as? [String:Any],
              Set(keys.keys) == ["action","value","detail","reply"] else { throw invalid }
        let r = try JSONDecoder().decode(Output.self, from: data)
        let detail = r.detail.trimmingCharacters(in: .whitespacesAndNewlines)
        let reply = r.reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard detail.count <= 360, reply.count <= 480 else { throw invalid }
        if ["answer","clarify"].contains(r.action) {
            guard !reply.isEmpty, detail.isEmpty, r.value == 0 else { throw invalid }
            return .reply(reply, clarification: r.action == "clarify")
        }
        guard reply.isEmpty || r.action == "portrait" else { throw invalid }
        if r.action == "liveLook" {
            let terms = detail.components(separatedBy:",").map { $0.trimmingCharacters(in:.whitespaces) }
            let edits = terms.compactMap(LiveLookAdjustment.init(rawValue:))
            guard !photo, r.value == 0, (1...3).contains(terms.count), edits.count == terms.count,
                  Set(edits.map(\.axis)).count == edits.count else { throw invalid }
            return .liveLook(edits)
        }
        if !["exposureDelta","exposureSet","exposureFilter","isoSet","portrait"].contains(r.action), r.value != 0 { throw invalid }
        // Some providers add a brief explanation to a numeric call. Only value is consumed by that tool.
        if !["exposureDelta","exposureSet","isoSet","cameraFilter","exposureFilter","photoGrade","designMove","follow","portrait"].contains(r.action), !detail.isEmpty { throw invalid }
        switch r.action {
        case "exposureDelta","exposureSet":
            guard (-40...40).contains(r.value), r.action != "exposureDelta" || r.value != 0 else { throw invalid }
            return .command(.adjustCamera(.bias(r.value, relative: r.action == "exposureDelta")))
        case "isoSet":
            guard !photo, r.value == 0 || (50...12800).contains(r.value) else { throw invalid }
            return .command(.adjustCamera(.iso(r.value)))
        case "exposureFilter","cameraFilter":
            guard !photo, let f = InCameraFilter.allCases.first(where: { $0.label.caseInsensitiveCompare(detail) == .orderedSame }) else { throw invalid }
            if r.action == "cameraFilter" { return .command(.cameraFilter(f)) }
            guard (-40...40).contains(r.value), r.value != 0 else { throw invalid }
            return .command(.exposureFilter(r.value, f))
        case "portrait":
            guard validPortrait(detail) else { throw invalid }
            // Portrait operations read only the named goals. Keep explicit combined goals
            // when a provider drops a qualifier, and ignore its unused numeric value.
            if let parsed = portraitGoal(words) { return .command(.portrait(parsed)) }
            let lower = words.lowercased()
            let explicitLeft = ["left","左"].contains { lower.contains($0) }
            let explicitRight = ["right","右"].contains { lower.contains($0) }
            let goals = detail.split(separator:",").filter { ($0 != "left" || explicitLeft) && ($0 != "right" || explicitRight) }
            return .command(.portrait(goals.joined(separator:",")))
        case "photoGrade": guard !detail.isEmpty else { throw invalid }; return .command(.recipe(.describe(detail)))
        case "designMove": guard !detail.isEmpty else { throw invalid }; return .command(.designMove(detail))
        case "follow": guard !photo, !detail.isEmpty else { throw invalid }; return .command(.follow(detail))
        case "composition": return .command(.suggestComposition)
        case "scene": return .command(.ask(.scene, words))
        case "viewpoint": return .command(.ask(.viewpoint, words))
        case "takePhoto": return .command(.capture)
        case "startVideo": return .command(.startVideo)
        case "stopVideo": return .command(.stopVideo)
        default: throw invalid
        }
    }
}

private enum ExposureVoice {
    static func parse(_ words: String) -> CameraAdjustment? {
        let text = words.replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: #"\be\s+v\b"#, with: "ev", options: .regularExpression)
        let compact = text.filter { !$0.isWhitespace }
            .replacingOccurrences(of: #"^(?:嘿luna|嘿露娜|露娜|luna)?[，,]?(?:请帮我|可以帮我|能帮我|帮我|给我|请)?(?:把|将)?"#,
                                  with: "", options: .regularExpression)
        let subject = "(?:相机)?(?:曝光补偿|曝光值|曝光|ev值|ev)"
        let end = "(?:吧|可以吗|好吗)?$"
        let amount = #"([+\-正负]?(?:[0-9零〇一二两三四五六七八九]+(?:[.点][0-9零〇一二两三四五六七八九]+)?|\.[0-9]+|半))"#
        let suffix = "(?:ev|档|挡)?"
        let higher = "(?:调高|提高|升高|加大|增加|上调|加|升)"
        let lower = "(?:调低|降低|减少|减小|下调|减|降)"
        if let value = quantity(compact, "^" + subject + "(?:设为|设成|设到|设置为|设置成|设置到|调为|调到|调成|改为|改成|到)" + amount + suffix + end) {
            return .bias(value, relative: false)
        }
        for (verb, direction) in [(higher, 1), (lower, -1)] {
            let command = "(?:" + verb + subject + "|" + subject + "(?:再)?" + verb + ")"
            if let value = quantity(compact, "^" + command + amount + suffix + end), value > 0 {
                return .bias(direction * value, relative: true)
            }
            if matches(compact, "^" + command + "(?:一?点儿?|一些)?" + end) {
                return .bias(direction * 3, relative: true)
            }
        }
        let whole = "(?:整个|整张|全局|整体|全部|全画面|全屏)"
        let frame = "(?:画面|照片|图像|取景|图|镜头)"
        let target = "(?:(?:这个|当前|现在|这一)的?)?(?:" + whole + ")?" + frame
        let degree = "(?:一?点儿?|一些|一点点)?"
        for (change, direction) in [("(?:再|稍微)*(?:调亮|提亮|调得更亮|调得亮|亮|变亮)", 1),
                                    ("(?:再|稍微)*(?:调暗|压暗|调得更暗|调得暗|暗|变暗)", -1)] {
            if matches(compact, "^(?:" + change + degree + "(?:" + target + "|" + whole + ")|" + target + change + ")" + degree + end) {
                return .bias(direction * 7, relative: true)
            }
        }

        let phrase = text.replacingOccurrences(of: #"^(?:hey\s+luna[,\s]+)?(?:(?:please|can you|could you|would you)\s+)*|\s+please$"#,
                                               with: "", options: .regularExpression)
        let enSubject = "(?:the\\s+)?(?:camera\\s+)?(?:exposure compensation|exposure|ev)"
        let enAmount = #"([+\-]?(?:\d+(?:\.\d+)?|\.\d+)|zero|one|two|half(?: a)?|a third of a)"#
        let enSuffix = #"(?:\s*(?:ev|stops?))?$"#
        if matches(phrase, #"^(?:reset|restore)\s+(?:the\s+)?(?:camera\s+)?(?:exposure|brightness)(?:\s+to\s+(?:default|normal|zero|0))?$"#) ||
            matches(compact, #"^(?:恢复|回到|重置|还原)(?:原来|原本|默认)?(?:的)?(?:默认)?(?:亮度|曝光)$"#) {
            return .bias(0, relative: false)
        }
        if let value = quantity(phrase, "^(?:set|adjust|change)\\s+" + enSubject + "\\s+to\\s+" + enAmount + enSuffix) {
            return .bias(value, relative: false)
        }
        for (verb, direction) in [("increase|raise|boost|turn up", 1), ("decrease|lower|reduce|turn down", -1)] {
            let command = "^(?:" + verb + ")\\s+" + enSubject
            if let value = quantity(phrase, command + "\\s+(?:by\\s+)?" + enAmount + enSuffix), value > 0 {
                return .bias(direction * value, relative: true)
            }
            if matches(phrase, command + #"(?:\s+(?:a little|a bit|slightly))?$"#) {
                return .bias(direction * 3, relative: true)
            }
        }
        let enFrame = #"(?:the|this|my)\s+(?:(?:whole|entire)\s+)?(?:frame|image|view|shot|picture|photo)"#
        for (verb, adjective, direction) in [("brighten|lighten", "brighter", 1), ("darken|dim", "darker", -1)] {
            if matches(phrase, "^(?:(?:" + verb + ")\\s+" + enFrame + "|make\\s+" + enFrame +
                       #"\s+(?:(?:a little|a bit|slightly)\s+)?"# + adjective + #")(?:\s+(?:a little|a bit|slightly))?$"#) {
                return .bias(direction * 7, relative: true)
            }
        }
        return nil
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    private static func quantity(_ text: String, _ pattern: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        let token = String(text[range])
        switch token {
        case "零", "〇", "zero": return 0
        case "半", "half", "half a": return 5
        case "one": return 10
        case "two": return 20
        case "a third of a": return 3
        default: break
        }
        let digits: [Character: Character] = ["零":"0","〇":"0","一":"1","二":"2","两":"2","三":"3","四":"4",
                                                "五":"5","六":"6","七":"7","八":"8","九":"9","点":".","正":"+","负":"-"]
        let ascii = String(token.map { digits[$0] ?? $0 })
        guard let value = Double(ascii), (-4...4).contains(value) else { return nil }
        return Int((value * 10).rounded())
    }
}
