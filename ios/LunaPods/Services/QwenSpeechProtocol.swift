import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum QwenSpeechRegion: String, CaseIterable {
    case singapore = "ap-southeast-1"
    case beijing = "cn-beijing"

    var label: String { self == .singapore ? "Singapore" : "Beijing" }

    static func workspace(_ value: String) -> String? {
        let id = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard (3...63).contains(id.utf8.count),
              id.utf8.first != 45, id.utf8.last != 45,
              id.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }) else { return nil }
        return id
    }

    func request(workspace: String, key: String) -> URLRequest? {
        authorizedRequest(workspace: workspace, key: key, scheme: "wss", path: "/api-ws/v1/inference")
    }

    func previewRequest(workspace: String, key: String) -> URLRequest? {
        guard var request = authorizedRequest(workspace: workspace, key: key, scheme: "https",
                                              path: "/compatible-mode/v1/chat/completions") else { return nil }
        request.httpMethod = "POST"
        request.timeoutInterval = 8
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return request
    }

    private func authorizedRequest(workspace: String, key: String, scheme: String, path: String) -> URLRequest? {
        guard let id = Self.workspace(workspace), !key.isEmpty,
              var endpoint = URLComponents(string: "\(scheme)://\(id).\(rawValue).maas.aliyuncs.com") else { return nil }
        endpoint.path = path
        guard let url = endpoint.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        return request
    }
}

struct QwenSpeechProtocol {
    static let sampleRate = 24_000
    let id = UUID().uuidString.lowercased()
    let language: ConversationLanguage

    func start() throws -> String {
        let english = language == .english
        return try event("run-task", [
            "task_group": "audio", "task": "tts", "function": "SpeechSynthesizer", "model": "qwen-audio-3.1-tts-flash",
            "input": [:],
            "parameters": [
                "text_type": "PlainText", "voice": english ? "Luna_v3.1" : "longanhuan_v3.1",
                "format": "pcm", "sample_rate": Self.sampleRate, "rate": 1.05,
                "instruction": english ? "Speak clearly and conversationally, as if helping someone take a photo." : "像在现场帮人拍照一样，自然、清楚地说话。"
            ]
        ])
    }

    func submit(_ text: String) throws -> String { try event("continue-task", ["input": ["text": text]]) }
    func finish() throws -> String { try event("finish-task", ["input": [:]]) }

    private func event(_ action: String, _ payload: [String: Any]) throws -> String {
        let header = ["action": action, "task_id": id, "streaming": "duplex"]
        return String(decoding: try JSONSerialization.data(withJSONObject: ["header": header, "payload": payload]), as: UTF8.self)
    }

    func received(_ text: String) throws -> Event {
        struct Response: Decodable {
            let header: Header
            struct Header: Decodable { let event: String; let task_id: String? }
        }
        let header = try JSONDecoder().decode(Response.self, from: Data(text.utf8)).header
        if let task = header.task_id, task != id { return .ignore }
        switch header.event {
        case "task-started": return header.task_id == id ? .ready : .ignore
        case "task-finished": return header.task_id == id ? .done : .ignore
        case "task-failed", "error": throw URLError(.badServerResponse)
        default: return .ignore
        }
    }

    enum Event { case ready, done, ignore }
}
