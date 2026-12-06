import Foundation
import Network

enum LocalVisionClient {
    static func origin(_ value: String) -> URL? {
        guard let url = URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme == "https", let host = url.host, host.hasSuffix(".ts.net"),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.path.isEmpty || url.path == "/" else { return nil }
        return url
    }

    static func publicTarget(_ value: String) -> Target? {
        guard let pair = WorkstationPairingCode.parse(value) else { return nil }
        return .init(url: pair.url, token: pair.token, certificateSHA256: pair.sha256)
    }

    struct Turn: Encodable {
        let words: String
        let language: String
        let image: Data
        let subjectLocked: Bool
        let look: Look
        var selection: [Double]? = nil
        var previousRequest: String? = nil
        var recentOutcome: String? = nil
        var allowFollow: Bool? = nil
        var allowSemanticAssist: Bool? = nil

        struct Look: Encodable {
            let strength, subjectEV, backgroundEV, contrast, blur: Double
            init(_ values: MyLookValues) {
                let detail = values.detail
                strength = values.strength
                subjectEV = detail?.subjectEV ?? 0
                backgroundEV = detail?.backgroundEV ?? 0
                contrast = detail?.contrast ?? 0
                blur = detail?.blur ?? 0
            }
        }
    }

    struct Target {
        let url: URL
        let token: String
        var certificateSHA256: String? = nil
        var tlsHost: String? = nil

        func captureLAN(_ configuredHost: String) -> Self? {
            guard let hash = certificateSHA256 else {
                return LocalVisionClient.origin(url.absoluteString) == nil ? nil : self
            }
            let pairedHost = url.host.flatMap { Self.isPrivateIPv4($0) ? $0 : nil }
            if pairedHost != nil, url.port != nil { return self }
            let host = pairedHost ?? configuredHost.trimmingCharacters(in: .whitespacesAndNewlines)
            guard Self.isPrivateIPv4(host), let localURL = URL(string: "https://\(host):8443") else { return nil }
            return .init(url: localURL, token: token, certificateSHA256: hash, tlsHost: tlsHost ?? url.host)
        }

        private static func isPrivateIPv4(_ host: String) -> Bool {
            guard IPv4Address(host) != nil else { return false }
            let parts = host.split(separator: ".").compactMap { Int($0) }
            guard parts.count == 4 else { return false }
            return parts[0] == 10 || (parts[0] == 192 && parts[1] == 168) ||
                (parts[0] == 172 && (16...31).contains(parts[1])) ||
                (parts[0] == 100 && (64...127).contains(parts[1]))
        }

        var authority: String { "\(url.host ?? "?"):\(url.port ?? 443)" }

        private struct GatewayError: LocalizedError {
            let detail: String
            var errorDescription: String? { detail }
        }

        private func require(_ expected: Int, status: Int, body: Data) throws {
            guard status != expected else { return }
            struct Reply: Decodable { let error: String }
            let code = (try? JSONDecoder().decode(Reply.self, from: body))?.error
            let safeCode = code.flatMap { $0.range(of: #"^[a-z0-9_]{1,48}$"#, options: .regularExpression) == nil ? nil : $0 }
            throw GatewayError(detail: "HTTP \(status)" + (safeCode.map { " (\($0))" } ?? ""))
        }

        func testCaptureConnection() async throws {
            let (body, status) = try await request("v1", "capture", "status", maximumReply: 512, timeout: 4)
            try require(200, status: status, body: body)
        }

        func uploadCaptureChunk(id: String, name: String, total: Int, at offset: Int, data: Data) async throws -> Int {
            struct Receipt: Decodable { let received: Int }
            let (bytes, status) = try await request("v1", "capture", id, name, String(total), String(offset),
                body: data, contentType: "application/octet-stream", maximumReply: 512, timeout: 20)
            try require(200, status: status, body: bytes)
            return try JSONDecoder().decode(Receipt.self, from: bytes).received
        }

        func completeCapture(id: String, manifest: Data, fileCount: Int) async throws -> Data {
            struct Receipt: Decodable { let files: Int }
            let (bytes, status) = try await request("v1", "capture", id, "complete", body: manifest, maximumReply: 512, timeout: 20)
            try require(201, status: status, body: bytes)
            guard try JSONDecoder().decode(Receipt.self, from: bytes).files == fileCount else {
                throw URLError(.badServerResponse)
            }
            return bytes
        }

        func uploadValidationTrace(_ body: Data) async throws -> Int {
            struct Receipt: Decodable { let acceptedEvents: Int }
            guard body.count <= 4_000_000 else { throw URLError(.dataLengthExceedsMaximum) }
            let (data, status) = try await request("v1", "validation-trace", body: body, maximumReply: 512, timeout: 20)
            try require(201, status: status, body: data)
            let count = try JSONDecoder().decode(Receipt.self, from: data).acceptedEvents
            guard (2...10_000).contains(count) else { throw URLError(.cannotDecodeContentData) }
            return count
        }

        func edit(_ turn: Turn) async throws -> LiveVisualAssistant.Result {
            guard turn.image.count <= LiveVisualProtocol.maximumJPEG else { throw URLError(.dataLengthExceedsMaximum) }
            let body = try JSONEncoder().encode(turn)
            let (bytes, status) = try await request("v1", "live-look", body: body)
            switch status {
            case 200:
                guard bytes.count <= 3000 else { throw URLError(.dataLengthExceedsMaximum) }
                let reply = try JSONDecoder().decode(Reply.self, from: bytes)
                guard reply.edits.count <= 3, Set(reply.edits.map(\.axis)).count == reply.edits.count,
                      reply.reply.count <= 300 else { throw URLError(.cannotDecodeContentData) }
                if !reply.edits.isEmpty && reply.reply.isEmpty {
                    let language: ConversationLanguage = turn.language == "zh" ? .mandarin : .english
                    return .plan(.init(edits: reply.edits, language: language))
                }
                if reply.edits.isEmpty && !reply.reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return .advice(reply.reply)
                }
                throw URLError(.cannotDecodeContentData)
            case 401: return .failed("The workstation rejected the pairing key.")
            case 429: return .failed("The workstation is finishing another request.")
            case 502, 503: return .failed("Windows did not return a usable Qwen result. Try once more when the model is ready.")
            case 504: return .failed("Local Qwen took too long. Wait a moment and try again.")
            default: return .failed("Local Qwen could not produce a preview edit.")
            }
        }

        func direct(_ turn: Turn) async throws -> LiveVisualAssistant.Result {
            guard turn.image.count <= LiveVisualProtocol.maximumJPEG else { throw URLError(.dataLengthExceedsMaximum) }
            let (data, status) = try await request("v1", "camera-plan", body: try JSONEncoder().encode(turn),
                                                   timeout: turn.allowSemanticAssist == true ? 15 : 9)
            switch status {
            case 200:
                guard data.count <= 3000 else { throw URLError(.dataLengthExceedsMaximum) }
                let plan = try JSONDecoder().decode(LiveVisualProtocol.CameraPlan.self, from: data)
                guard plan.valid, plan.value(.follow) == nil || turn.allowFollow == true else { throw URLError(.cannotDecodeContentData) }
                return .cameraPlan(plan)
            case 404 where turn.allowFollow == true:
                let language: ConversationLanguage = turn.language == "zh" ? .mandarin : .english
                return .failed(language.line("Update the workstation for named tracking, or double-tap the subject.",
                                             "工作站需要更新才能按名称跟拍，也可以双击主体。"))
            case 404: return try await edit(turn)
            case 401: return .failed("The workstation rejected the pairing key.")
            case 429: return .failed("The workstation is finishing another request.")
            case 504: return .failed("The workstation took too long to finish this request.")
            default: return .failed("The workstation could not produce a usable camera plan.")
            }
        }

        func reference(_ turn: ReferenceTurn) async throws -> ReferenceIntent {
            let (data, status) = try await request("v1", "reference-intent", body: try JSONEncoder().encode(turn),
                                                   maximumReply: 1_800)
            guard status == 200 else { throw URLError(.badServerResponse) }
            return try ReferenceIntent.decode(data)
        }

        func health() async throws -> Bool {
            let (bytes, status) = try await request("healthz")
            return status == 200 && (try? JSONDecoder().decode(Health.self, from: bytes))?.ready == true
        }

        func speechReady() async throws -> Bool {
            let (bytes, status) = try await request("v1", "speech", "status")
            return status == 200 && (try? JSONDecoder().decode(Health.self, from: bytes))?.ready == true
        }

        func transcribe(_ pcm: Data) async throws -> String {
            struct Input: Encodable { let pcm16: Data }
            struct Result: Decodable { let text: String }
            let body = try JSONEncoder().encode(Input(pcm16: pcm))
            let (bytes, status) = try await request("v1", "speech", "transcribe", body: body)
            guard status == 200 else { throw URLError(.badServerResponse) }
            let result = try JSONDecoder().decode(Result.self, from: bytes)
            guard result.text.count <= 320 else { throw URLError(.dataLengthExceedsMaximum) }
            return result.text
        }

        func speak(_ text: String, language: ConversationLanguage) async throws -> Data {
            struct Input: Encodable { let text, language: String }
            struct Result: Decodable { let wav: Data }
            let body = try JSONEncoder().encode(Input(text: String(text.prefix(180)), language: language == .mandarin ? "zh" : "en"))
            let (bytes, status) = try await request("v1", "speech", "speak", body: body, maximumReply: 850000)
            guard status == 200, bytes.count <= 850000 else { throw URLError(.badServerResponse) }
            let result = try JSONDecoder().decode(Result.self, from: bytes)
            guard result.wav.starts(with: [0x52, 0x49, 0x46, 0x46]) else { throw URLError(.cannotDecodeContentData) }
            return result.wav
        }

        private func request(_ parts: String..., body: Data? = nil, contentType: String = "application/json",
                             maximumReply: Int = 3000, timeout: TimeInterval = 9) async throws -> (Data, Int) {
            if let certificateSHA256 {
                guard let host = url.host, let ip = IPv4Address(host),
                      let number = UInt16(exactly: url.port ?? 443), let port = NWEndpoint.Port(rawValue: number) else {
                    throw URLError(.badURL)
                }
                let authority = url.port.map { host + ":" + String($0) } ?? host
                let path = "/" + parts.joined(separator: "/")
                var headers = (body == nil ? "GET " : "POST ") + path + " HTTP/1.1\r\n"
                headers += "Host: " + authority + "\r\nAuthorization: Bearer " + token + "\r\nConnection: close\r\n"
                if let body { headers += "Content-Type: \(contentType)\r\nContent-Length: \(body.count)\r\n" }
                var bytes = Data((headers + "\r\n").utf8)
                if let body { bytes.append(body) }
                let transport = PublicVisionTransport(address: ip, host: tlsHost ?? host, port: port, certificateSHA256: certificateSHA256,
                                                      maximumBody: maximumReply, timeout: timeout)
                return try await transport.request(bytes)
            }
            let target = parts.reduce(url) { $0.appendingPathComponent($1) }
            var request = URLRequest(url: target, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            if let body {
                request.httpMethod = "POST"
                request.setValue(contentType, forHTTPHeaderField: "Content-Type")
                request.httpBody = body
            }
            let (data, reply) = try await LocalVisionClient.session.data(for: request, delegate: NoRedirect())
            guard let response = reply as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            return (data, response.statusCode)
        }
    }

    private struct Reply: Decodable {
        let edits: [LiveLookAdjustment]
        let reply: String
    }

    private struct Health: Decodable { let ready: Bool }
    private static let session = URLSession(configuration: .ephemeral)

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
