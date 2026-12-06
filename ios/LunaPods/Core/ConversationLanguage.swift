import Foundation

enum ConversationLanguage: String {
    case english = "en-US", mandarin = "zh-CN"
    var other: Self { self == .english ? .mandarin : .english }
    func line(_ en: String, _ zh: String) -> String { self == .english ? en : zh }
    static func inferred(_ words: String, fallback: Self) -> Self {
        var han = 0, latinWords = 0
        for scalar in words.unicodeScalars where (0x3400...0x9fff).contains(scalar.value) { han += 1 }
        for word in words.split(whereSeparator: { !$0.isASCII || !$0.isLetter }) where word.count > 1 { latinWords += 1 }
        if han == 0 { return latinWords == 0 ? fallback : .english }
        if latinWords >= 4 && latinWords > han { return .english }
        return .mandarin
    }
}

enum VoiceDialoguePolicy {
    static func likelyEcho(_ heard: String, of reply: String, secondsSincePlayback: Double, speaking: Bool, confirmationCommand: Bool) -> Bool {
        func letters(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
        let a = letters(heard), b = letters(reply)
        guard !a.isEmpty, !b.isEmpty, speaking || secondsSincePlayback < 1.2 else { return false }
        if a == b { return true }
        if confirmationCommand && speaking && b.contains(a) { return true }
        let hasPhrase = a.count >= 7 || a.unicodeScalars.filter { (0x3400...0x9fff).contains($0.value) }.count >= 4
        return hasPhrase && b.contains(a)
    }

    static func spokenLine(_ reply: String, limit: Int = 170) -> String {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"^(?:好的|没问题|当然可以)[，。！,！! ]+|^(?:okay|ok|sure|of course)[,!. ]+"#,
                                  with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count > limit else { return text }
        let head = text.prefix(limit - 1)
        if let stop = head.indices.last(where: { index in
            "。！？!?".contains(head[index]) ||
                (head[index] == "." && head.index(after: index) < head.endIndex && head[head.index(after: index)].isWhitespace)
        }), head.distance(from: head.startIndex, to: stop) >= 20 {
            return String(head[...stop])
        }
        if let space = head.lastIndex(of: " "), head.distance(from: head.startIndex, to: space) > limit - 20 {
            return String(head[..<space]) + "…"
        }
        return String(head) + "…"
    }
}

struct HeardPhrase {
    let text: String
    let language: ConversationLanguage
    let confidence: Float
    let needsConfirmation: Bool
    var isFinal = true
    var reversibleLook = false

    private var normalized: String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
    private var matchesLanguage: Bool {
        !normalized.isEmpty && ConversationLanguage.inferred(text, fallback: language) == language
    }
    private var hasWords: Bool {
        switch language {
        case .mandarin: return text.unicodeScalars.filter { (0x3400...0x9fff).contains($0.value) }.count >= 2
        case .english: return text.split { !$0.isASCII || !$0.isLetter }.contains { $0.count >= 2 }
        }
    }
    private var eligible: Bool {
        isFinal && matchesLanguage && hasWords && (!needsConfirmation || confidence >= 0.62)
    }
    var canSkipOtherLocale: Bool { eligible && !needsConfirmation && (reversibleLook || confidence >= 0.6) }
    private var rank: Float { confidence + (reversibleLook ? 0.15 : 0) }

    static func select(_ options: [Self]) -> Self? {
        let ranked = options.filter(\.eligible).sorted { $0.rank > $1.rank }
        guard let first = ranked.first else { return nil }
        if let alternate = ranked.dropFirst().first(where: { $0.normalized != first.normalized }),
           (first.needsConfirmation || alternate.needsConfirmation), first.rank - alternate.rank < 0.055 { return nil }
        return first
    }

    static func draft(_ options: [Self]) -> String? {
        options.filter(\.matchesLanguage).max {
            ($0.isFinal ? 1 + $0.rank : $0.rank) < ($1.isFinal ? 1 + $1.rank : $1.rank)
        }?.text
    }
}

struct SpeechRepairGate {
    private var prompted = false

    mutating func requestPrompt() -> Bool {
        guard !prompted else { return false }
        prompted = true
        return true
    }

    mutating func reset() { prompted = false }
}
