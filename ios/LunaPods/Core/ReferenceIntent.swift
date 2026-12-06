import Foundation

struct ReferenceTurn: Encodable, Sendable {
    let words: String
    let language: String
    let media: String
    let previous: String?

    init(words: String, language: String, media: String, previous: String?) {
        self.words = String(words.prefix(320))
        self.language = language
        self.media = media
        self.previous = previous.map { String($0.prefix(320)) }
    }
}

struct ReferenceIntent: Decodable, Equatable, Sendable {
    enum Route: String, Decodable, Sendable { case tone, composition, motion, clarify, unrelated }
    enum Focus: String, Decodable, Sendable { case all, shadows, highlights }
    let route: Route
    let brief: String
    let focus: Focus

    var valid: Bool {
        let trimmed = brief.trimmingCharacters(in: .whitespacesAndNewlines)
        let meaningful = route == .unrelated ? trimmed.isEmpty : route == .clarify || !trimmed.isEmpty
        return brief.count <= 180 && meaningful && (route == .tone || focus == .all)
    }

    static func explicit(_ text: String) -> Route? {
        let words = text.lowercased().trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        switch words {
        case "色调", "学色调", "模仿色调", "tone", "match the tone", "colour grade", "color grade": return .tone
        case "构图", "学构图", "模仿构图", "composition", "framing", "match the framing": return .composition
        case "运镜", "学运镜", "模仿运镜", "movement", "camera movement", "match the movement": return .motion
        default: return nil
        }
    }

    static func mentionsSelection(_ words: String) -> Bool {
        words.range(of: #"(?i)参考|这(段|张|条|个镜头)的|那(段|张)的|像(它|这个|那个)|\b(the reference|the selected (photo|clip|video)|this (reference|clip|video)|like (this one|the clip|the reference))\b"#,
                    options: .regularExpression) != nil
    }

    static func decode(_ bytes: Data) throws -> Self {
        guard bytes.count <= 1_800,
              let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              Set(object.keys) == ["route", "brief", "focus"] else { throw URLError(.cannotDecodeContentData) }
        let result = try JSONDecoder().decode(Self.self, from: bytes)
        guard result.valid else { throw URLError(.cannotDecodeContentData) }
        return result
    }
}
