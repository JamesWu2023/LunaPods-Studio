import Foundation

enum CreativeProvider: String, CaseIterable {
    case deepseek = "DeepSeek"
    case codex = "Codex"
}

struct CreativeAPIError: LocalizedError {
    let provider: CreativeProvider
    let status: Int?
    var errorDescription: String? {
        let name = provider.rawValue
        if let status { return LP.text("\(name) 请求返回 HTTP \(status)，请核对密钥与额度。", "\(name) returned HTTP \(status). Check the API key and quota.") }
        return LP.text("\(name) 未返回完整结果。", "\(name) did not return a complete result.")
    }
}

enum CreativeAPI {
    private static let httpSession = URLSession(configuration: .ephemeral)
    static func makeRequest(key: String, instruction: String, text: String, schema: [String:Any], imageJPEG: Data? = nil, maxTokens: Int = 2400) throws -> URLRequest {
        var request = URLRequest(url: URL(string: "https://api.deepseek.com/chat/completions")!)
        request.httpMethod = "POST"; request.timeoutInterval = 45
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        let spec = String(decoding: try JSONSerialization.data(withJSONObject: strictSchema(schema)), as: UTF8.self)
        let system = instruction + "\nReturn only one JSON object matching this JSON schema: " + spec
        var content: Any = text
        if let imageJPEG {
            guard imageJPEG.count <= 4_000_000 else { throw URLError(.dataLengthExceedsMaximum) }
            content = [["type":"text","text":text],["type":"image_url","image_url":["url":"data:image/jpeg;base64," + imageJPEG.base64EncodedString()]]] as [[String:Any]]
        }
        let messages: [[String:Any]] = [["role":"system","content":system],["role":"user","content":content]]
        let body: [String:Any] = ["model":"deepseek-flash","messages":messages,"response_format":["type":"json_object"],
                                  "thinking":["type":"disabled"],"max_tokens":maxTokens,"stream":false]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    static func strictSchema(_ schema: [String: Any]) -> [String: Any] {
        var result = schema
        let type = (schema["type"] as? String)?.lowercased()
        result["type"] = type
        if type == "object" {
            result["additionalProperties"] = false
            if let fields = schema["properties"] as? [String:[String:Any]] {
                let required = Set(schema["required"] as? [String] ?? [])
                var converted: [String:[String:Any]] = [:]
                for (key, field) in fields {
                    let inner = strictSchema(field)
                    converted[key] = required.contains(key) ? inner : ["anyOf": [inner, ["type":"null"]]]
                }
                result["properties"] = converted
                result["required"] = fields.keys.sorted()
            }
        } else if type == "array", let item = schema["items"] as? [String:Any] { result["items"] = strictSchema(item) }
        return result
    }

    static func response(_ data: Data) throws -> Data {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let first = (root["choices"] as? [[String:Any]])?.first, first["finish_reason"] as? String == "stop",
              let message = first["message"] as? [String:Any], let content = message["content"] as? String,
              !content.isEmpty, content.utf8.count <= 40000 else { throw CreativeAPIError(provider: .deepseek, status: nil) }
        return Data(content.utf8)
    }

    static func generate(provider: CreativeProvider, key: String, instruction: String, text: String,
                         name: String, schema: [String:Any], imageJPEG: Data? = nil) async throws -> Data {
        if imageJPEG != nil, !["travel_guide", "follow_target", "composition"].contains(name) { throw URLError(.unsupportedURL) }
        if provider == .codex {
            return try await StationDirector.shared.submit(name: name, instruction: instruction, text: text,
                                                           schema: strictSchema(schema), imageJPEG: imageJPEG)
        }
        let budget = ["camera_assistant":200, "reference_intent":180, "photo_grade":196, "travel_guide":160, "composition":180, "camera_move":700][name] ?? 2400
        var request = try makeRequest(key: key, instruction: instruction, text: text, schema: schema, imageJPEG: imageJPEG, maxTokens: budget)
        if ["camera_assistant","reference_intent","photo_grade","travel_guide","composition"].contains(name) { request.timeoutInterval = 3.5 }
        let (data, reply) = try await httpSession.data(for: request)
        guard let http = reply as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw CreativeAPIError(provider: provider, status: (reply as? HTTPURLResponse)?.statusCode)
        }
        return try response(data)
    }
}

