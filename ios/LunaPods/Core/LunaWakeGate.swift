import Foundation

/// One address to Luna authorises one command in the viewfinder.
struct LunaWakeGate {
    enum Result: Equatable { case ignore, listen, command(String) }

    static let responseWindow: TimeInterval = 8
    private(set) var deadline: TimeInterval?

    private static let prefix = try! NSRegularExpression(
        pattern: #"^\s*(?:(?:hey\b|嘿|嗨)[\s,，、!！]*)?(?:luna(?![a-z0-9_'’])|[露路录卢璐陆鲁]\s*[娜纳那])(?!\s*(?:ultra|pro|pods|studio)\b)"#,
        options: .caseInsensitive)

    private static let homophoneFixes: [(String, String)] = [
        ("续话", "虚化"), ("须化", "虚化"), ("需化", "虚化"), ("虚话", "虚化"),
        ("泥光", "逆光"), ("匿光", "逆光"), ("拟光", "逆光"),
        ("爆光", "曝光"), ("报光", "曝光"),
        ("压按", "压暗"), ("押暗", "压暗"),
        ("体亮", "提亮"), ("题亮", "提亮"),
        ("钩图", "构图"), ("够图", "构图"),
        ("三份线", "三分线"), ("三粉线", "三分线"),
        ("变交", "变焦"), ("边焦", "变焦"),
        ("对交", "对焦"), ("队焦", "对焦"),
        ("开起头盔", "开启头控"), ("打开头盔", "打开头控"), ("关闭头盔", "关闭头控"), ("停止头盔", "停止头控"),
    ]

    static func normalizeCommand(_ words: String) -> String {
        var result = words
        for (wrong, right) in homophoneFixes where result.contains(wrong) {
            result = result.replacingOccurrences(of: wrong, with: right)
        }
        return result
    }

    static func request(afterAddressIn words: String) -> String? {
        let range = NSRange(words.startIndex..<words.endIndex, in: words)
        guard let match = prefix.firstMatch(in: words, range: range),
              let address = Range(match.range, in: words) else { return nil }
        // Strip only the separator after the name. Commands can end in a signed EV value.
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",，。.!！?？:：、;；"))
        let tail = words[address.upperBound...].unicodeScalars.drop(while: { separators.contains($0) })
        return String(tail).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func withinWindow(speechBeganAt: TimeInterval?, now: TimeInterval) -> Bool {
        guard let deadline else { return false }
        let start = speechBeganAt ?? now
        return start >= deadline - Self.responseWindow && start < deadline
    }

    mutating func receive(_ words: String, speechBeganAt: TimeInterval?, now: TimeInterval) -> Result {
        let addressed = Self.request(afterAddressIn: words)
        guard addressed != nil || withinWindow(speechBeganAt: speechBeganAt, now: now) else { return .ignore }
        let command = addressed ?? words.trimmingCharacters(in: .whitespacesAndNewlines)
        let activation = command.lowercased().filter { $0.isLetter || $0.isNumber }
        if addressed != nil && (activation.isEmpty || ["开启语音", "打开语音", "开启语音助手", "打开语音助手",
            "startlistening", "turnonvoice", "turnonvoicecontrol"].contains(activation)) {
            deadline = now + Self.responseWindow
            return .listen
        }
        guard !command.isEmpty else { return .ignore }
        deadline = nil
        return .command(command)
    }

    mutating func reset() { deadline = nil }

    mutating func microphoneReady(at now: TimeInterval) {
        if deadline != nil { deadline = now + Self.responseWindow }
    }
}
