import Foundation

@main struct PersonalLookTests {
    static func main() {
        let today = Date(timeIntervalSince1970: 1_735_732_800)
        let utc = Calendar(identifier: .gregorian)
        func vote(_ ago: Int, _ ev: Double) -> (date: Date, ev: Double) {
            (today.addingTimeInterval(Double(-ago) * 86_400), ev)
        }
        let consistent = [vote(1, -0.15), vote(2, -0.15), vote(3, -0.15)]
        func estimate(_ rows: [(date: Date, ev: Double)]) -> Double {
            SavedBrightnessDraft.estimate(rows, before: today, calendar: utc)
        }
        precondition(estimate(consistent) == -0.15)
        precondition(estimate(Array(repeating: vote(1, -0.15), count: 10)) == 0)
        precondition(estimate([vote(0, -0.15), vote(1, -0.15), vote(2, -0.15)]) == 0)
        precondition(estimate(consistent + [vote(4, 0.2), vote(5, 0.2)]) == 0)
        precondition(estimate([vote(1, -1), vote(2, -1), vote(3, -1)]) == -0.5)
        for phrase in ["太亮了，退一点", "Luna, too bright, dial it back.", "It's too bright"] {
            precondition(SavedBrightnessDraft.voiceStep(phrase) == -0.15)
        }
        precondition(SavedBrightnessDraft.voiceStep("Do not make the background too bright") == nil)
        var draft = SavedBrightnessDraft(firstEV: -0.15)
        let first = draft.grade(for: .initial)
        var corrected = first
        corrected.brightness -= 0.15
        draft.rendered(before: first, after: corrected, isNudge: true)
        precondition(draft.correctedEV == -0.30)
        draft.rendered(before: corrected, after: first, isNudge: true)
        precondition(draft.correctedEV == nil)
        print("RAW brightness: bilingual, undo direction, day grouping, agreement and bounds passed.")
        let name = "LunaPods.pair-test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let portrait = LookScope(scene: .portrait, scale: .close)
        let wide = LookScope(scene: .portrait, scale: .wide)
        var learned = PersonalLookBook(defaults: defaults)
        func pair(_ key: Int, warmth: Double = 0.55, scope: LookScope = .init(scene: .portrait, scale: .close),
                  light: LookLight = .balanced) -> LookTrainingSample {
            var grade = MyLookValues(warmth: warmth, colour: 0, muteBackground: 0, strength: 0.75)
            grade.contrast = warmth > 0 ? -0.12 : 0.18
            return LookTrainingSample(sourceID: String(format: "%064x", key), scope: scope, light: light, grade: grade)
        }
        learned.record(pair(1))
        learned.record(pair(1))
        learned.record(pair(2))
        learned.record(pair(3, light: .lowKey))
        learned.record(pair(4, scope: wide))
        precondition(learned.suggestions(scope: portrait, light: .balanced).isEmpty)
        learned.record(pair(5))
        for key in 6...9 { learned.record(pair(key, warmth: -0.48)) }
        let styles = PersonalLookBook(defaults: defaults).suggestions(scope: portrait, light: .balanced)
        precondition(styles.map(\.samples) == [4, 3])
        precondition(styles[0].grade.warmth < -0.30 && styles[1].grade.warmth > 0.30)
        precondition(styles.allSatisfy { $0.grade.valid && !$0.grade.requiresMask })
        precondition(learned.suggestions(scope: portrait, light: .lowKey).isEmpty)
        precondition(learned.suggestions(scope: wide, light: .balanced).isEmpty)
        precondition(LookLight.classify(Array(repeating: 0.14, count: 50)) == .lowKey)
        precondition(LookLight.classify(Array(repeating: 0.89, count: 50)) == .highKey)
        learned.forget(scope: portrait, light: .balanced)
        precondition(PersonalLookBook(defaults: defaults).pairs.count == 2)
        let imported = (10...12).map { key -> LookTrainingSample in
            var record = pair(key, scope: .initial)
            record.family = .nature
            return record
        }
        var wrongCategory = imported[2]
        wrongCategory.family = .architecture
        precondition(learned.librarySuggestions(from: [imported[0], imported[0], imported[1], wrongCategory]).isEmpty)
        let suggested = learned.librarySuggestions(from: imported)
        precondition(suggested.count == 1 && suggested[0].samples == 3)
        precondition(!learned.save(suggested[0], as: " "))
        precondition(learned.save(suggested[0], as: "Warm landscape"))
        precondition(!learned.save(suggested[0], as: "warm landscape"))
        let recovered = PersonalLookBook(defaults: defaults)
        precondition(recovered.named.first?.name == "Warm landscape")
        precondition(recovered.named.first?.grade == suggested[0].grade)
        precondition(recovered.librarySuggestions(from: imported).isEmpty)
        print("MY_LOOK_PAIRS: duplicates, applicable scene and light, independent style families, persistence and default-neutral behaviour passed.")
    }
}
