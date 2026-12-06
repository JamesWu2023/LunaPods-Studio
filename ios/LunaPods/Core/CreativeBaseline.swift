import CryptoKit
import Foundation

/// Only a digest and the validated numeric result survive a session.
enum CreativeBaseline {
    static func signature(task: String, provider: CreativeProvider, context: [String: Any]) throws -> String {
        let payload: [String: Any] = ["version": 1, "task": task, "provider": provider.rawValue, "context": context]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private struct Entry: Codable { let id: String; let value: Data }
    private static let lock = NSLock()
    private static let storage = "studio.creativeRecipes.v1"

    private static func entries() -> [Entry] {
        guard let data = UserDefaults.standard.data(forKey: storage) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }

    static func saved<T: Decodable>(_ type: T.Type, id: String) -> T? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries().first(where: { $0.id == id }) else { return nil }
        return try? JSONDecoder().decode(type, from: entry.value)
    }

    static func remember<T: Encodable>(_ value: T, id: String) {
        guard let bytes = try? JSONEncoder().encode(value), bytes.count <= 12_000 else { return }
        lock.lock()
        defer { lock.unlock() }
        let list = [Entry(id: id, value: bytes)] + entries().filter { $0.id != id }.prefix(31)
        if let data = try? JSONEncoder().encode(list) { UserDefaults.standard.set(data, forKey: storage) }
    }
}
