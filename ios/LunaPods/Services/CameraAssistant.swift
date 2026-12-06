import Foundation

enum CameraAssistant {
    static func reference(_ turn: ReferenceTurn, key: String, provider: CreativeProvider) async throws -> ReferenceIntent {
        guard let url = Bundle.main.url(forResource: "ReferenceIntentContract", withExtension: "json"),
              let contract = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
              let instruction = contract["instruction"] as? String, let schema = contract["schema"] as? [String: Any] else {
            throw URLError(.cannotDecodeContentData)
        }
        let text = String(decoding: try JSONEncoder().encode(turn), as: UTF8.self)
        let data = try await CreativeAPI.generate(provider: provider, key: key, instruction: instruction, text: text,
                                                  name: "reference_intent", schema: schema)
        return try ReferenceIntent.decode(data)
    }

    static func interpret(_ words: String, history: [String], screen: String, camera: String,
                          language: ConversationLanguage, key: String, provider: CreativeProvider) async throws -> Data {
        guard let url = Bundle.main.url(forResource: "CameraAssistantContract", withExtension: "json"),
              let contract = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
              let instruction = contract["instruction"] as? String, let schema = contract["schema"] as? [String:Any] else {
            throw URLError(.cannotDecodeContentData)
        }
        let context: [String: Any] = ["screen":screen, "camera":camera, "replyLanguage":language.rawValue,
                                      "history":Array(history.dropLast().suffix(7)), "latest":String(words.prefix(360))]
        let text = String(decoding: try JSONSerialization.data(withJSONObject: context), as: UTF8.self)
        return try await CreativeAPI.generate(provider: provider, key: key, instruction: instruction, text: text,
                                              name: "camera_assistant", schema: schema)
    }
}
