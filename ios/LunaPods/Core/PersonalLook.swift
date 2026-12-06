import Foundation

enum LookLight: String, Codable, CaseIterable {
    case lowKey, balanced, highKey

    static func classify(_ luma: [Double]) -> Self? {
        let ordered = luma.filter { (0...1).contains($0) }.sorted()
        guard ordered.count >= 16 else { return nil }
        let middle = ordered[ordered.count / 2]
        let high = ordered[Int(Double(ordered.count - 1) * 0.90)]
        if middle < 0.30 && high < 0.69 { return .lowKey }
        if middle > 0.58 && high > 0.80 { return .highKey }
        return .balanced
    }
}

enum LookSubjectFamily: String, Codable {
    case nature, animal, architecture, food, object, interior, other
}

struct LookContext: Hashable, Codable {
    let scope: LookScope
    let light: LookLight
    var family: LookSubjectFamily? = nil

    var libraryTag: String {
        if scope.scene != .landscape { return "people" }
        switch family {
        case .animal: return "pets"
        case .food: return "food"
        case .architecture: return "architecture"
        case .interior: return "indoors"
        case .object: return "objects"
        case .other: return "other"
        case .nature, .none: return "nature"
        }
    }
}

/// A saved, whole-photo RAW edit. The original and explicit camera recipes stay separate.
struct SavedBrightnessDraft: Equatable, Codable {
    let firstEV: Double
    var correctedEV: Double? = nil

    func grade(for scope: LookScope) -> MyLookValues {
        guard firstEV != 0 else { return .baseline(scope) }
        var grade = MyLookValues(warmth: 0, colour: 0, muteBackground: 0, strength: 1)
        grade.brightness = firstEV
        return grade
    }

    mutating func rendered(before: MyLookValues, after: MyLookValues, isNudge: Bool) {
        if isNudge {
            correctedEV = abs(after.brightness - firstEV) > 0.001 ? after.brightness : nil
        } else if before.brightness != after.brightness || before.strength != after.strength {
            correctedEV = nil
        }
    }

    static func voiceStep(_ words: String) -> Double? {
        var phrase = words.lowercased().filter { $0.isLetter || $0.isNumber }
        for prefix in ["heyluna", "luna", "露娜", "路娜"] where phrase.hasPrefix(prefix) {
            phrase.removeFirst(prefix.count)
            break
        }
        let down = ["太亮了", "太亮了退一点", "太亮了退一点点", "太亮了暗一点", "太亮了调暗一点",
                    "toobright", "itstoobright", "toobrightdialitback", "itstoobrightdialitback",
                    "toobrightdialitbackabit", "toobrighttoneitdown"]
        let up = ["太暗了", "太暗了亮一点", "太暗了提亮一点", "toodark",
                  "itstoodark", "toodarkbrightenitabit", "toodarkbrightenitalittle"]
        if down.contains(phrase) { return -0.15 }
        if up.contains(phrase) { return 0.15 }
        return nil
    }

    static func estimate(_ votes: [(date: Date, ev: Double)], before now: Date,
                         calendar: Calendar = .current) -> Double {
        let today = calendar.startOfDay(for: now)
        let eligible = votes.filter { $0.date < today && $0.ev.isFinite && abs($0.ev) <= 1 }
        let days = Dictionary(grouping: eligible) { calendar.startOfDay(for: $0.date) }
        func median(_ values: [Double]) -> Double {
            let ordered = values.sorted()
            return (ordered[(ordered.count - 1) / 2] + ordered[ordered.count / 2]) / 2
        }
        let recent = days.keys.sorted().suffix(12).compactMap { day in days[day].map { median($0.map(\.ev)) } }
        guard recent.count >= 3 else { return 0 }
        let agreement = max(recent.filter { $0 < -0.001 }.count, recent.filter { $0 > 0.001 }.count)
        guard 4 * agreement >= 3 * recent.count else { return 0 }
        return max(-0.5, min(0.5, median(recent)))
    }
}

struct LookTrainingSample: Codable, Equatable {
    let sourceID: String
    let scope: LookScope
    let light: LookLight
    let grade: MyLookValues
    var family: LookSubjectFamily? = nil

    var context: LookContext { LookContext(scope: scope, light: light, family: family) }

    var vector: [Double] {
        let s = grade.strength
        return [grade.brightness, grade.contrast, grade.warmth, grade.colour, grade.fade].map { $0 * s }
    }
    var valid: Bool {
        sourceID.count == 64 && sourceID.allSatisfy { "0123456789abcdef".contains($0) }
            && grade.valid && vector.contains { abs($0) >= 0.06 }
    }
}

struct LearnedLook: Identifiable {
    let id: String
    let grade: MyLookValues
    let samples: Int
    let context: LookContext
}

struct NamedLook: Codable, Identifiable {
    let id: UUID
    let name: String
    let sourceID: String
    let grade: MyLookValues
    let context: LookContext
}

struct PersonalLookBook {
    private let defaults: UserDefaults
    private static let storage = "studio.myLook.trainingPairs.v1"
    private static let namedStorage = "studio.myLook.namedLooks.v1"
    private(set) var pairs: [LookTrainingSample] = []
    private(set) var named: [NamedLook] = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.storage),
           let prior = try? JSONDecoder().decode([LookTrainingSample].self, from: data) {
            pairs = Array(prior.suffix(180)).filter(\.valid)
        }
        if let data = defaults.data(forKey: Self.namedStorage),
           let stored = try? JSONDecoder().decode([NamedLook].self, from: data) {
            named = stored.filter { !$0.name.isEmpty && $0.grade.valid }
        }
    }

    mutating func record(_ sample: LookTrainingSample) {
        guard sample.valid else { return }
        pairs.removeAll { $0.sourceID == sample.sourceID }
        pairs.append(sample)
        pairs = Array(pairs.suffix(180))
        if let bytes = try? JSONEncoder().encode(pairs) { defaults.set(bytes, forKey: Self.storage) }
    }

    mutating func forget(scope: LookScope, light: LookLight?) {
        pairs.removeAll { $0.scope == scope && (light == nil || $0.light == light) }
        if let bytes = try? JSONEncoder().encode(pairs) { defaults.set(bytes, forKey: Self.storage) }
    }

    func suggestions(scope: LookScope, light: LookLight) -> [LearnedLook] {
        Self.cluster(pairs.filter { $0.scope == scope && $0.light == light })
    }

    func librarySuggestions(from samples: [LookTrainingSample]) -> [LearnedLook] {
        let unique = Dictionary(samples.filter(\.valid).map { ($0.sourceID, $0) }, uniquingKeysWith: { first, _ in first })
        return Dictionary(grouping: unique.values, by: \.context).values.flatMap(Self.cluster)
            .filter { suggestion in
                let vector = LookTrainingSample(sourceID: suggestion.id, scope: suggestion.context.scope,
                                                light: suggestion.context.light, grade: suggestion.grade).vector
                return !named.contains { look in
                    look.context == suggestion.context &&
                    Self.similar(vector, LookTrainingSample(sourceID: look.sourceID, scope: look.context.scope,
                                                            light: look.context.light, grade: look.grade).vector)
                }
            }.sorted {
                $0.samples == $1.samples ? $0.id < $1.id : $0.samples > $1.samples
            }
    }

    mutating func save(_ suggestion: LearnedLook, as proposed: String) -> Bool {
        let name = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 48, suggestion.grade.valid,
              !named.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else { return false }
        let next = named + [NamedLook(id: UUID(), name: name, sourceID: suggestion.id,
                                     grade: suggestion.grade, context: suggestion.context)]
        guard let data = try? JSONEncoder().encode(next) else { return false }
        defaults.set(data, forKey: Self.namedStorage)
        named = next
        return true
    }

    private static func cluster(_ samples: [LookTrainingSample]) -> [LearnedLook] {
        let cohort = samples.sorted { $0.sourceID < $1.sourceID }
        var groups: [[LookTrainingSample]] = []
        for sample in cohort {
            // Complete-link grouping keeps intermediate grades from joining opposite styles.
            if let index = groups.firstIndex(where: { group in
                group.allSatisfy { Self.similar($0.vector, sample.vector) }
            }) {
                groups[index].append(sample)
            } else {
                groups.append([sample])
            }
        }
        return groups.filter { $0.count >= 3 }.sorted {
            if $0.count != $1.count { return $0.count > $1.count }
            return $0[0].sourceID < $1[0].sourceID
        }.prefix(3).map { group in
            let dimensions = (0..<5).map { dimension in
                let values = group.map { $0.vector[dimension] }.sorted()
                return values[values.count / 2]
            }
            var grade = MyLookValues(warmth: dimensions[2], colour: dimensions[3], muteBackground: 0, strength: 1)
            grade.brightness = dimensions[0]; grade.contrast = dimensions[1]; grade.fade = dimensions[4]
            return LearnedLook(id: group[0].sourceID, grade: grade, samples: group.count, context: group[0].context)
        }
    }

    private static func similar(_ lhs: [Double], _ rhs: [Double]) -> Bool {
        let tolerance = [0.28, 0.13, 0.20, 0.20, 0.18]
        let squares = (0..<5).map { dimension in
            let delta = (lhs[dimension] - rhs[dimension]) / tolerance[dimension]
            return delta * delta
        }
        return squares.reduce(0, +) <= 2.25 && squares.allSatisfy { $0 <= 1.0 }
    }
}
