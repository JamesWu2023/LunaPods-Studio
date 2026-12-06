import Foundation

struct NamedMove: Codable, Identifiable {
    let id: UUID
    let name: String
    let frames: [ClipKeyframe]
}

@MainActor enum MovePresets {
    private static let store = "studio.namedMoves.v1"
    static func all() -> [NamedMove] {
        guard let data = UserDefaults.standard.data(forKey: store),
              let values = try? JSONDecoder().decode([NamedMove].self, from: data) else { return [] }
        return values.filter { FilmMoveDirector.valid($0.frames) }
    }
    static func save(name: String, frames: [ClipKeyframe]) throws {
        let title = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        guard !title.isEmpty, FilmMoveDirector.valid(frames) else { throw FilmMoveDirector.Issue.unavailable }
        var values = all()
        let existing = values.first { $0.name.localizedCaseInsensitiveCompare(title) == .orderedSame }
        guard existing != nil || values.count < 100 else { throw CocoaError(.fileWriteOutOfSpace) }
        values.removeAll { $0.id == existing?.id }
        values.insert(NamedMove(id: existing?.id ?? UUID(), name: title, frames: frames), at: 0)
        UserDefaults.standard.set(try JSONEncoder().encode(values), forKey: store)
    }
}

