import Foundation

struct FocusCue: Codable, Equatable {
    let time: Double
    let target: String

    static func valid(_ values: [Self]) -> Bool {
        guard (2...8).contains(values.count), values.first == Self(time: 0, target: "A"),
              values.contains(where: { $0.target == "B" }),
              values.allSatisfy({ ["A","B"].contains($0.target) && $0.time.isFinite && (0...20).contains($0.time) }) else { return false }
        return zip(values, values.dropFirst()).allSatisfy { a, b in b.time - a.time >= 0.599999 && a.target != b.target }
    }

    static func plan(_ direction: String, current: [Self], provider: CreativeProvider?, key: String) async throws -> [Self] {
        if let provider {
            let point: [String:Any] = ["type":"OBJECT","properties":["time":["type":"NUMBER"],"target":["type":"STRING","enum":["A","B"]]],"required":["time","target"]]
            let schema: [String:Any] = ["type":"OBJECT","properties":["cues":["type":"ARRAY","items":point] as [String:Any]],"required":["cues"]]
            let prior = String(decoding: try JSONEncoder().encode(current), as: UTF8.self)
            let instruction = "Revise a timed focus cue sheet for two locations already tapped in the frame. Initial focus is A at 0. Then alternate A or B; 2..8 cues, times in seconds through 20, gaps >=0.6 s. The camera supports switching autofocus regions, not motor distance or pull speed. If the request requires lens speed or measured focus distance return empty cues."
            struct Result: Decodable { let cues: [FocusCue] }
            let data = try await CreativeAPI.generate(provider: provider, key: key, instruction: instruction, text: prior + "\n" + String(direction.prefix(360)), name: "focus_cues", schema: schema)
            let cues = try JSONDecoder().decode(Result.self, from: data).cues
            guard valid(cues) else { throw FilmMoveDirector.Issue.unavailable }
            return cues
        }
        var t = direction.lowercased()
        for (word,value) in [("twenty",20),("twelve",12),("eleven",11),("nine",9),("eight",8),("seven",7),("six",6),("five",5),("four",4),("three",3),("two",2),("one",1),("ten",10),("二十",20),("十九",19),("十八",18),("十七",17),("十六",16),("十五",15),("十四",14),("十三",13),("十二",12),("十一",11),("十",10),("九",9),("八",8),("七",7),("六",6),("五",5),("四",4),("三",3),("两",2),("二",2),("一",1)] {
            t = t.replacingOccurrences(of: word, with: String(value))
        }
        let expr = try NSRegularExpression(pattern: #"\d+(?:\.\d+)?\s*(?:秒|seconds?|secs?)"#)
        let hits = expr.matches(in: t, range: NSRange(t.startIndex..., in: t))
        let times = hits.compactMap { match -> Double? in
            guard let range = Range(match.range, in: t) else { return nil }
            return Double(t[range].prefix { $0.isNumber || $0 == "." })
        }
        if let delta = times.first, times.count == 1, valid(current) {
            let later = ["推迟","延后","晚","later","delay"].contains { t.contains($0) }
            let earlier = ["提前","早","earlier"].contains { t.contains($0) }
            if later != earlier {
                var revised = current
                let i = revised.count - 1
                revised[i] = Self(time: revised[i].time + (later ? delta : -delta), target: revised[i].target)
                guard valid(revised) else { throw FilmMoveDirector.Issue.unavailable }
                return revised
            }
        }
        guard !times.isEmpty, t.contains("b") || t.contains("切") || t.contains("转焦") || t.contains("switch") else { throw FilmMoveDirector.Issue.unavailable }
        if ["米","metres","meters","lens speed","pull speed","速度"].contains(where: { t.contains($0) }) { throw FilmMoveDirector.Issue.unavailable }
        let labels = try NSRegularExpression(pattern: #"(?<![a-z])[ab](?![a-z])"#)
        let targets = labels.matches(in: t, range: NSRange(t.startIndex..., in: t)).compactMap { m in
            Range(m.range, in: t).map { String(t[$0]).uppercased() }
        }
        if !targets.isEmpty {
            let expected = times.indices.map { $0.isMultiple(of: 2) ? "B" : "A" }
            guard targets == expected || targets == ["A"] + expected else { throw FilmMoveDirector.Issue.unavailable }
        }
        var result = [Self(time: 0, target: "A")]
        for (i,time) in times.enumerated() { result.append(Self(time: time, target: i.isMultiple(of: 2) ? "B" : "A")) }
        guard valid(result) else { throw FilmMoveDirector.Issue.unavailable }
        return result
    }

    static func trigger(x: Double, y: Double, bank: UInt64) -> Data? {
        guard (0...1).contains(x), (0...1).contains(y), [6,7,27].contains(bank) else { return nil }
        let w = 0.1545, h = 0.2727
        let roi = [min(1-w,max(0,x-w/2)),min(1-h,max(0,y-h/2)),w,h]
        var params = Data([8,1])
        for (i,v) in roi.enumerated() where v != 0 {
            params.append(UInt8((i+2)*8+5))
            var bits = Float(v).bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { params.append(contentsOf: $0) }
        }
        let field = Data([0xf2,0x05,UInt8(params.count)]) + params
        return Data([0x0a,1,94,0x12,UInt8(field.count)]) + field + Data([0x18,UInt8(bank)])
    }
}

struct FocusPreset: Codable, Identifiable {
    var id: String { name }
    let name: String
    let cues: [FocusCue]
    static func load(_ data: Data) -> [Self] {
        ((try? JSONDecoder().decode([Self].self, from: data)) ?? []).filter { !$0.name.isEmpty && FocusCue.valid($0.cues) }
    }
}

