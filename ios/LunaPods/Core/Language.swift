import Foundation

enum LP {
    static var english: Bool { !preferMandarin }
    static let speechTag = "en-US"
    static let conversationModeKey = "conversationSpeechMode.v2"
    static let inputLanguageKey = "spokenCommandLanguage"
    static let uiLanguageKey = "lunapods.uiLanguage.mandarin"
    static var preferMandarin: Bool {
        UserDefaults.standard.bool(forKey: uiLanguageKey)
    }
    static func setSpokenLanguage(_ language: ConversationLanguage) {
        UserDefaults.standard.set(language == .mandarin, forKey: uiLanguageKey)
    }
    static var inputSpeechTag: String {
        let mode = UserDefaults.standard.string(forKey: conversationModeKey)
        if let mode, let selected = ConversationLanguage(rawValue: mode) { return selected.rawValue }
        return UserDefaults.standard.string(forKey: inputLanguageKey) == "zh-CN" ? "zh-CN" : speechTag
    }

    private static let feedbackPairs: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 160
        return cache
    }()
    static func feedback(_ zh: String, _ en: String) -> String {
        feedbackPairs.setObject(zh as NSString, forKey: en as NSString)
        return preferMandarin ? zh : en
    }
    static func mandarinFeedback(_ en: String) -> String? {
        feedbackPairs.object(forKey: en as NSString) as String?
    }
    static func text(_ chineseText: @autoclosure () -> String, _ englishText: @autoclosure () -> String) -> String {
        preferMandarin ? chineseText() : englishText()
    }
}

