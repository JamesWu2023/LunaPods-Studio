import Combine
import Foundation

@MainActor
final class StationDirector: ObservableObject {
    static let shared = StationDirector()
    enum Failure: LocalizedError {
        case offline, busy, timeout, worker
        var errorDescription: String? {
            switch self {
            case .offline: return LP.text("请开启电脑联动并在电脑上连接 Codex，或选择 DeepSeek。", "Connect the Codex worker in the computer studio, or choose DeepSeek.")
            case .busy: return LP.text("Codex 正在处理上一项请求。", "Codex is finishing another request.")
            case .timeout: return LP.text("Codex 没有及时返回结果。", "Codex did not return a result in time.")
            case .worker: return LP.text("电脑上的 Codex 无法完成这项请求。", "Codex on the computer could not complete this request.")
            }
        }
    }
    private struct Job {
        let id: UUID
        let body: Data
        let continuation: CheckedContinuation<Data, Error>
        var leased = false
    }
    @Published private(set) var available = false
    private var lastContact = Date.distantPast
    private var job: Job?
    private var presence: Task<Void, Never>?
    private var timeout: Task<Void, Never>?

    func reset() {
        presence?.cancel(); presence = nil
        available = false; lastContact = .distantPast
        finish(.failure(Failure.offline))
    }
    private func finish(_ value: Result<Data,Error>) {
        timeout?.cancel(); timeout = nil
        let old = job; job = nil
        if Date().timeIntervalSince(lastContact) >= 20 { available = false }
        old?.continuation.resume(with: value)
    }
    func submit(name: String, instruction: String, text: String, schema: [String:Any], imageJPEG: Data?) async throws -> Data {
        guard available, Date().timeIntervalSince(lastContact) < 20 else { throw Failure.offline }
        guard job == nil else { throw Failure.busy }
        try Task.checkCancellation()
        let id = UUID()
        var payload: [String:Any] = ["id":id.uuidString, "name":name, "instruction":instruction, "text":text, "schema":schema]
        if let imageJPEG {
            guard imageJPEG.count <= 4_000_000 else { throw URLError(.dataLengthExceedsMaximum) }
            payload["imageJPEG"] = imageJPEG.base64EncodedString()
        }
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                job = Job(id: id, body: data, continuation: continuation)
                timeout = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 90_000_000_000)
                    guard !Task.isCancelled, self?.job?.id == id else { return }
                    self?.finish(.failure(Failure.timeout))
                }
            }
        }, onCancel: { Task { @MainActor in if self.job?.id == id { self.finish(.failure(CancellationError())) } } })
    }
    private func contacted() {
        lastContact = Date()
        if !available { available = true }
        presence?.cancel()
        presence = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard !Task.isCancelled, let self, self.job == nil else { return }
            self.available = false
        }
    }

    func handle(_ request: StationRequest) -> StationResponse {
        guard request.method == "POST" else { return .init(status: 400) }
        if request.path == "/api/director/poll" {
            contacted()
            guard var take = job, !take.leased else { return .init(status: 204) }
            take.leased = true; job = take
            return .init(status: 200, type: "application/json", data: take.body)
        }
        struct Reply: Decodable { let id: UUID; let output: String?; let error: String? }
        guard request.path == "/api/director/result" else { return .init(status: 404) }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: request.body), let current = job,
              current.id == reply.id, current.leased else { return .init(status: 409) }
        contacted()
        if reply.error != nil { finish(.failure(Failure.worker)) }
        else if let output = reply.output, !output.isEmpty, output.utf8.count <= 40000,
                let data = output.data(using: .utf8), (try? JSONSerialization.jsonObject(with: data)) is [String:Any] {
            finish(.success(data))
        } else { finish(.failure(Failure.worker)); return .init(status: 400) }
        return .init(status: 200)
    }
}

