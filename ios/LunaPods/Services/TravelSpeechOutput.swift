import AVFoundation

enum TravelSpeechOutput {
    static func utterance(_ text: String, language: ConversationLanguage) -> AVSpeechUtterance {
        let result = AVSpeechUtterance(string: text)
        let preferred = Locale.preferredLanguages.first?.lowercased()
        let system = AVSpeechSynthesisVoice(language: language.rawValue)
        let voices = AVSpeechSynthesisVoice.speechVoices().filter {
            let tag = $0.language.lowercased()
            return language == .english ? tag.hasPrefix("en-") :
                ["zh-cn", "zh-tw", "zh-sg"].contains(tag)
        }
        let selected = voices.sorted { a, b in
            if a.quality != b.quality { return a.quality.rawValue > b.quality.rawValue }
            let preferredA = a.language.lowercased() == preferred, preferredB = b.language.lowercased() == preferred
            if preferredA != preferredB { return preferredA }
            if (a.identifier == system?.identifier) != (b.identifier == system?.identifier) { return a.identifier == system?.identifier }
            if a.language != b.language { return a.language == language.rawValue || (b.language != language.rawValue && a.language < b.language) }
            return a.identifier < b.identifier
        }.first
        result.voice = selected ?? system
        result.rate = AVSpeechUtteranceDefaultSpeechRate
        return result
    }
}
