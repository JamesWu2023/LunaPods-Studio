import Foundation

/// A conservative bilingual vocabulary for the bundled COCO model. Unparsed
/// attributes (e.g. "holding a cup") are left to the existing visual director.
struct SpokenSubjectQuery {
    enum Side { case left, right }
    enum Colour: String, CaseIterable {
        case white, black, red, green, blue, yellow
        func matches(r: Int, g: Int, b: Int) -> Bool {
            let high = max(r, g, b), low = min(r, g, b)
            switch self {
            case .white: return low >= 145 && high - low <= 53
            case .black: return high <= 82
            case .red: return r > 85 && r - g > 32 && r - b > 24
            case .green: return g > 55 && g - r > 16 && g - b > 12
            case .blue: return b > 72 && b - r > 27 && b - g > 12
            case .yellow: return min(r,g) > 92 && min(r,g) - b > 38 && abs(r-g) < 82
            }
        }
    }

    let category: Int
    let side: Side?
    let colour: Colour?

    private static let names = [
        (0, ["person", "people", "someone", "人物", "行人", "人"]),
        (1, ["bicycle", "bike", "自行车"]), (2, ["car", "汽车", "轿车"]),
        (3, ["motorcycle", "摩托车"]), (5, ["bus", "公交车", "公共汽车", "巴士"]),
        (14, ["bird", "小鸟", "鸟"]), (15, ["cat", "kitten", "小猫", "猫咪", "猫"]),
        (16, ["dog", "puppy", "小狗", "狗狗", "狗"]), (24, ["backpack", "背包"]),
        (25, ["umbrella","雨伞"]), (32, ["ball","球"]), (39, ["bottle","水瓶","瓶子"]),
        (41, ["cup","mug","水杯","杯子"]), (56, ["chair","椅子"]),
        (63, ["laptop","笔记本电脑"]), (64, ["computer mouse","mouse","电脑鼠标","滑鼠","鼠标"]),
        (65, ["remote control","remote","遥控器"]), (66, ["keyboard","键盘"]),
        (67, ["mobile phone","cell phone","phone","手机"]), (73, ["book","书本","书"])
    ]
    init?(_ words: String) {
        var text = words.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        func take(_ literal: String) -> Bool {
            let latin = literal.first?.isASCII == true
            let escaped = NSRegularExpression.escapedPattern(for: literal)
            let pattern = latin ? "\\b" + escaped + "\\b" : escaped
            guard let range = text.range(of: pattern, options: .regularExpression) else { return false }
            text.replaceSubrange(range, with: " ")
            return true
        }
        var found: Int?
        for (id, names) in Self.names {
            if names.contains(where: take) {
                guard found == nil else { return nil }
                found = id
            }
        }
        guard let found else { return nil }
        let left = ["leftmost","left","左边","左侧","最左","左"].contains(where: take)
        let right = ["rightmost","right","右边","右侧","最右","右"].contains(where: take)
        guard !(left && right) else { return nil }
        var colour: Colour?
        for (value, chinese) in [(Colour.white,"白"), (.black,"黑"), (.red,"红"), (.green,"绿"), (.blue,"蓝"), (.yellow,"黄")] {
            if [value.rawValue, chinese + "色", chinese].contains(where: take) {
                guard colour == nil else { return nil }
                colour = value
            }
        }
        for filler in ["the","a","an","on","at","side","one","please","follow","track","最","画面中","画面里","画面","那只","这只","那个","这个","那辆","这辆","那个人","左手边","右手边","的","边","侧","那","这","只","个","请","跟踪","跟拍","追踪"] {
            while take(filler) {}
        }
        guard text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).isEmpty else { return nil }
        self.category = found
        self.side = left ? .left : (right ? .right : nil)
        self.colour = colour
    }

    struct Candidate {
        let bounds: CGRect  // Vision coordinates, bottom-left origin.
        let colourFraction: Double
    }

    enum Issue: Error { case missing, ambiguous, model }
    func select(_ candidates: [Candidate]) throws -> CGRect {
        let matches = candidates.filter { colour == nil || $0.colourFraction >= 0.30 }
        guard !matches.isEmpty else { throw Issue.missing }
        if matches.count == 1 { return matches[0].bounds }
        guard let side else { throw Issue.ambiguous }
        let ordered = matches.sorted { side == .left ? $0.bounds.midX < $1.bounds.midX : $0.bounds.midX > $1.bounds.midX }
        guard abs(ordered[0].bounds.midX - ordered[1].bounds.midX) >= 0.055 else { throw Issue.ambiguous }
        return ordered[0].bounds
    }
}
