import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

enum LookScene: String, CaseIterable, Codable {
    case portrait = "Portrait", landscape = "Landscape", combined = "People & Place"
}
enum LookScale: String, CaseIterable, Codable {
    case close = "Close", medium = "Medium", wide = "Wide"
}
struct LookScope: Hashable, Codable {
    var scene: LookScene
    var scale: LookScale
    var key: String { scene.rawValue + "/" + scale.rawValue }
    static let initial = Self(scene: .landscape, scale: .wide)
}

struct MyLookValues: Codable, Equatable {
    var warmth: Double
    var colour: Double
    var muteBackground: Double
    var strength: Double
    var detail: LiveLookDetail?

    var brightness: Double {
        get { detail?.brightnessEV ?? 0 }
        set {
            var tone = detail ?? .init()
            tone.brightnessEV = newValue
            detail = tone
        }
    }
    var contrast: Double {
        get { detail?.contrast ?? 0 }
        set {
            var tone = detail ?? .init()
            tone.contrast = newValue
            detail = tone
        }
    }
    var fade: Double {
        get { detail?.fade ?? 0 }
        set {
            var tone = detail ?? .init()
            tone.fade = newValue
            detail = tone
        }
    }
    var hasEditableTone: Bool { detail?.brightnessEV != nil || detail?.fade != nil }

    func freshBrightDraft() -> Self {
        var next = self
        if strength == 0 && !hasEditableTone {
            next = Self(warmth: 0, colour: 0, muteBackground: 0, strength: 0)
        }
        next.brightness = 0.45
        next.contrast = -0.08
        next.fade = 0.18
        if next.strength == 0 { next.strength = 0.8 }
        return next
    }

    var requiresMask: Bool {
        strength > 0 && (muteBackground > 0 || (detail?.subjectEV ?? 0) != 0 ||
                         (detail?.backgroundEV ?? 0) != 0 || (detail?.blur ?? 0) > 0)
    }

    static func baseline(_ scope: LookScope) -> Self {
        Self(warmth: scope.scene == .portrait ? 0.15 : 0.07,
             colour: scope.scene == .landscape ? 0.15 : 0.04,
             muteBackground: 0,
             strength: 0)
    }
    var valid: Bool {
        (-1...1).contains(warmth) && (-1...1).contains(colour) &&
        (0...1).contains(muteBackground) && (0...1).contains(strength) && (detail?.valid ?? true)
    }
}

struct LiveLookAmounts {
    var blur: Double?
    var contrast: Double?
    var subject: Double?
    var background: Double?
    var toneShape: PreviewToneShape? = nil

    func apply(_ edits: [LiveLookAdjustment], to current: MyLookValues) -> MyLookValues {
        var updated = LiveLookAdjustment.applying(edits, to: current)
        guard blur != nil || contrast != nil || subject != nil || background != nil else { return updated }
        var detail = updated.detail ?? .init()
        if let blur { detail.blur = blur }
        if let contrast {
            detail.contrast = min(0.6, max(-0.6, (current.detail?.contrast ?? 0) + contrast))
            if let toneShape, toneShape.valid { detail.toneShape = toneShape }
        }
        if let subject { detail.subjectEV = min(2, max(-2, (current.detail?.subjectEV ?? 0) + subject)) }
        if let background { detail.backgroundEV = min(0.75, max(-1.75, (current.detail?.backgroundEV ?? 0) + background)) }
        updated.detail = detail
        return updated
    }
}

struct PreviewToneShape: Codable, Equatable {
    let shadows: Double
    let pivot: Double
    let highlights: Double

    var valid: Bool {
        (0.02...0.33).contains(shadows) && (0.28...0.72).contains(pivot) &&
        (0.67...0.98).contains(highlights) && pivot - shadows >= 0.14 && highlights - pivot >= 0.14
    }

    static func automatic(luminance: [Double]) -> Self {
        let fallback = Self(shadows: 0.13, pivot: 0.5, highlights: 0.87)
        guard luminance.count >= 16 else { return fallback }
        let ordered = luminance.sorted()
        func percentile(_ p: Double) -> Double { ordered[Int(p * Double(ordered.count - 1))] }
        let left = min(0.24, max(0.04, percentile(0.08) * 0.85))
        let right = max(0.76, min(0.96, 1 - (1 - percentile(0.92)) * 0.85))
        let mid = min(right - 0.16, max(left + 0.16, min(0.65, max(0.35, percentile(0.52)))))
        let result = Self(shadows: left, pivot: mid, highlights: right)
        return result.valid ? result : fallback
    }
}

struct LiveLookDetail: Codable, Equatable {
    var subjectEV = 0.0
    var contrast = 0.0
    var blur = 0.0
    var backgroundEV: Double?
    var brightnessEV: Double?
    var fade: Double?
    var toneShape: PreviewToneShape?
    var valid: Bool {
        (-2...2).contains(subjectEV) && (-0.6...0.6).contains(contrast) && (0...1).contains(blur) &&
        (-1.75...0.75).contains(backgroundEV ?? 0) && (-1...1).contains(brightnessEV ?? 0) &&
        (0...1).contains(fade ?? 0) && (toneShape?.valid ?? true)
    }
}

enum LiveLookAdjustment: String, CaseIterable, Decodable {
    case brighterSubject, darkerSubject, moreContrast, lessContrast, deeperFocus, shallowerFocus
    case darkerBackground, lighterBackground

    var needsSubject: Bool { self != .moreContrast && self != .lessContrast }
    var axis: Int {
        switch self {
        case .deeperFocus,.shallowerFocus: return 0
        case .brighterSubject,.darkerSubject: return 1
        case .moreContrast,.lessContrast: return 2
        case .darkerBackground,.lighterBackground: return 3
        }
    }

    static func interpret(_ words: String) -> [Self]? {
        let separators = #"\s*[,;，；、]\s*(?:(?:and then|and|then)\s+|(?:然后|并且|再))?|\s+(?:and then|and|then)\s+|然后|并且|再(?=(?:把|调|提|加|减|降|增|压|虚化))"#
        let text = words.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            .replacingOccurrences(of: separators, with: "|", options: .regularExpression)
        let clauses = text.components(separatedBy: "|")
        guard (1...3).contains(clauses.count) else { return nil }
        var edits: [Self] = []
        for clause in clauses {
            let term = clause.trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: #"^(?:(?:hey )?luna\s+)?(?:(?:can|could|would) you\s+)?(?:please\s+)?(?:first\s+)?|(?:\s+please)$"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"^(?:请帮我|帮我|请)?(?:先|再)?"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"\b(?:a little|a bit|slightly|the|my)\b"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            let edit: Self
            switch term {
            case "brighter subject","brighten subject","make subject brighter","lighten subject","brighten person","lift subject exposure","提亮主体","把主体调亮","主体再亮一点","让人物亮一点": edit = .brighterSubject
            case "darker subject","darken subject","make subject darker","主体暗一点","压暗主体": edit = .darkerSubject
            case "more contrast","increase contrast","add contrast","boost contrast","加强对比","提高对比","提高对比度","增加对比","增加对比度","增强对比度","增强一点对比度","加一点对比度","对比度再高一点","对比度高一点","反差高一点","反差再高一点","反差稍微高一点","提高反差","增加反差": edit = .moreContrast
            case "less contrast","reduce contrast","lower contrast","decrease contrast","降低对比度","减少对比度","反差低一点","反差再低一点","降低反差","减少反差": edit = .lessContrast
            case "more depth of field","increase depth of field","deeper depth of field","deeper focus","less background blur","keep more in focus","让背景更清晰","景深再深一点","增加景深","减少背景虚化": edit = .deeperFocus
            case "less depth of field","shallower depth of field","shallower focus","shallow depth of field","more background blur","blur background","soften background","虚化背景","背景虚化","背景再虚一点","背景虚一点","让背景虚一点","把背景虚化一点","减小景深": edit = .shallowerFocus
            case "darken background","make background darker","dim background","darker background","压暗背景","把背景压暗","把背景压暗一点","背景压暗一点","背景压一点","背景再暗一点","让背景暗一点": edit = .darkerBackground
            case "brighten background","lighten background","make background brighter","brighter background","提亮背景","把背景调亮","背景亮一点","让背景亮一点": edit = .lighterBackground
            default: return nil
            }
            edits.append(edit)
        }
        return Set(edits.map(\.axis)).count == edits.count ? edits : nil
    }

    static func applying(_ edits: [Self], to original: MyLookValues) -> MyLookValues {
        var next = original
        let hasDraft = original.hasEditableTone
        var detail = original.strength == 0 && !hasDraft ? LiveLookDetail() : original.detail ?? LiveLookDetail()
        let before = detail
        for edit in edits {
            switch edit {
            case .brighterSubject: detail.subjectEV = min(2, detail.subjectEV + 0.5)
            case .darkerSubject: detail.subjectEV = max(-2, detail.subjectEV - 0.5)
            case .moreContrast: detail.contrast = min(0.6, detail.contrast + 0.15)
            case .lessContrast: detail.contrast = max(-0.6, detail.contrast - 0.15)
            case .deeperFocus: detail.blur = max(0, detail.blur - 0.35)
            case .shallowerFocus: detail.blur = min(1, detail.blur + 0.35)
            case .darkerBackground: detail.backgroundEV = max(-1.75, (detail.backgroundEV ?? 0) - 0.35)
            case .lighterBackground: detail.backgroundEV = min(0.75, (detail.backgroundEV ?? 0) + 0.35)
            }
        }
        guard detail != before else { return original }
        if next.strength == 0 && !hasDraft {
            next = MyLookValues(warmth: 0, colour: 0, muteBackground: 0, strength: 1)
        }
        next.detail = detail
        return next
    }
}

// Separate a temporary change on this shoot from the user's explicit saved defaults.
struct MyLookBook {
    private let defaults: UserDefaults
    private static let key = "studio.myLook.preferences.v1"
    private(set) var saved: [String: MyLookValues]
    private var draft = [String: MyLookValues]()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let data = defaults.data(forKey: Self.key)
        saved = data.flatMap { try? JSONDecoder().decode([String: MyLookValues].self, from: $0) }?.filter { $0.value.valid } ?? [:]
    }
    func values(for scope: LookScope) -> MyLookValues {
        draft[scope.key] ?? saved[scope.key] ?? .baseline(scope)
    }
    func hasOverride(for scope: LookScope) -> Bool {
        draft[scope.key] != nil || saved[scope.key] != nil
    }
    mutating func update(_ value: MyLookValues, for scope: LookScope) {
        if value.valid { draft[scope.key] = value }
    }
    mutating func remember(_ scope: LookScope) {
        saved[scope.key] = values(for: scope)
        persist()
    }
    mutating func forget(_ scope: LookScope) {
        saved.removeValue(forKey: scope.key)
        draft.removeValue(forKey: scope.key)
        persist()
    }
    mutating func newShoot() { draft.removeAll() }
    private func persist() {
        if let data = try? JSONEncoder().encode(saved) { defaults.set(data, forKey: Self.key) }
    }
}

enum PreviewTone: Equatable {
    case brightness(Double), contrast(Double)

    static func parse(_ words: String) -> Self? {
        let value = words.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.contains("?"), !value.contains("？") else { return nil }
        let text = value.trimmingCharacters(in: .punctuationCharacters)
        func matches(_ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
        if matches(#"^(?:请|帮我)?(?:把|让)?(?:整个|整张)?(?:画面|照片|取景)?(?:再|稍微)?(?:亮一点|调亮|提亮|加亮)(?:一点儿?|一些)?$"#) ||
           matches(#"^(?:please )?(?:make (?:the (?:whole )?(?:image|frame|preview|picture)|it) )?(?:(?:a little|a bit|slightly) )?brighter(?: a little)?$|^(?:please )?brighten (?:the (?:whole )?(?:image|frame|preview|picture)|it)(?: a little)?$"#) {
            return .brightness(0.25)
        }
        if matches(#"^(?:请|帮我)?(?:把|让)?(?:整个|整张)?(?:画面|照片|取景)?(?:再|稍微)?(?:暗一点|调暗|压暗)(?:一点儿?|一些)?$"#) ||
           matches(#"^(?:please )?(?:make (?:the (?:whole )?(?:image|frame|preview|picture)|it) )?(?:(?:a little|a bit|slightly) )?darker(?: a little)?$|^(?:please )?darken (?:the (?:whole )?(?:image|frame|preview|picture)|it)(?: a little)?$"#) {
            return .brightness(-0.25)
        }
        if matches(#"^(?:请|帮我)?(?:调高|提高|增加)(?:一点)?(?:反差|对比度)(?:一点|一些)?$|^(?:反差|对比度)(?:再)?(?:高|大|强)一点$"#) ||
           matches(#"^(?:please )?(?:increase|raise|boost|turn up) (?:the )?(?:preview )?contrast(?: a little| slightly)?$|^more contrast$"#) {
            return .contrast(0.17)
        }
        if matches(#"^(?:请|帮我)?(?:调低|降低|减少|减小)(?:一点)?(?:反差|对比度)(?:一点|一些)?$|^(?:反差|对比度)(?:再)?(?:低|小|弱)一点$"#) ||
           matches(#"^(?:please )?(?:decrease|lower|reduce|turn down) (?:the )?(?:preview )?contrast(?: a little| slightly)?$|^less contrast$"#) {
            return .contrast(-0.17)
        }
        return nil
    }

    func applied(to current: MyLookValues) -> MyLookValues {
        var next = current
        if next.strength == 0 && next.detail == nil && next.muteBackground == 0 {
            next = MyLookValues(warmth: 0, colour: 0, muteBackground: 0, strength: 1)
        }
        switch self {
        case .brightness(let delta): next.brightness = min(1, max(-1, next.brightness + delta))
        case .contrast(let delta): next.contrast = min(0.6, max(-0.6, next.contrast + delta))
        }
        return next
    }
}

enum MyLookVoice: Equatable {
    case muted, moreColour, enable, disable, remember, original, rememberOriginal
    case freshBright
    case globalTone(PreviewTone)
    case adjust([LiveLookAdjustment])
    static func parse(_ words: String) -> Self? {
        let style = words.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let zh = #"^(?:(?:露娜|路纳|luna)[，,\s]*)?(?:请)?(?:帮我)?(?:把|让)?(?:这个|当前|整张|整个)?(?:画面|取景|滤镜)?(?:调得|调成|调|变得|看起来)?(?:更|再|稍微)?(?:清新[、，\s]*(?:又|和)?(?:更)?明亮|明亮[、，\s]*(?:又|和)?(?:更)?清新)(?:一点儿?|一些|些)?(?:吧)?(?:[，,\s]*(?:就)?(?:不要|别)(?:这么|那么)?压抑)?$"#
        let en = #"^(?:(?:hey )?luna[,\s]+)?(?:(?:could you |can you )?(?:please )?)?(?:make (?:the (?:image|preview|scene|picture)|this|it) (?:look )?|give it )?(?:a (?:little|bit) )?(?:fresh(?:er)? and bright(?:er)?|bright(?:er)? and fresh(?:er)?)(?: look)?$"#
        if style.range(of: zh, options: .regularExpression) != nil ||
            style.range(of: en, options: .regularExpression) != nil { return .freshBright }
        if let tone = PreviewTone.parse(words) { return .globalTone(tone) }
        if let edits = LiveLookAdjustment.interpret(words) { return .adjust(edits) }
        let t = words.lowercased().filter { $0.isLetter || $0.isNumber }
        let muted = ["背景再淡一点","背景淡一点","背景再淡一些","背景颜色再淡一点","把背景颜色调淡一点","降低背景饱和度","mute the background","make the background more muted","make the background a little more muted","make the background less saturated","tone down the background","desaturate the background"]
        let vivid = ["背景再鲜艳一点","背景颜色恢复一点","more colour in the background","more color in the background"]
        func match(_ terms: [String]) -> Bool {
            terms.contains { s in
                let v = s.replacingOccurrences(of:" ",with:"")
                return t == v || ["请","请把","帮我","帮我把","把","please","luna","heyluna","can you ".replacingOccurrences(of:" ",with:"")].contains { t == $0 + v }
            }
        }
        if match(["这张保留原图","这张不改","保留原图","keep the original","keep this one original","original for this shot"]) { return .original }
        if match(["这类都保留原图","记住这类用原图","remember original for these shots","keep these shots original"]) { return .rememberOriginal }
        if match(muted) { return .muted }
        if match(vivid) { return .moreColour }
        if match(["记住这个偏好","记住这个风格","以后这种照片都这样","remember this look","remember this look for these shots","remember this preference"]) { return .remember }
        if match(["开启我的滤镜","打开我的滤镜","enable my look","turn on my look"]) { return .enable }
        if match(["关闭我的滤镜","turn off my look","disable my look"]) { return .disable }
        return nil
    }
}

struct LookScopeDetector {
    private var candidate: LookScope?
    private var hits = 0
    // Tolerate brief changes near a boundary. A person at a landmark can always be
    // classified explicitly by the photographer, regardless of their size.
    mutating func observe(_ scope: LookScope) -> LookScope? {
        if candidate == scope { hits += 1 } else { candidate = scope; hits = 1 }
        return hits >= 3 ? scope : nil
    }
    static func estimate(faces: [CGRect], bodies: [CGRect] = []) -> LookScope {
        guard let face = faces.max(by: { $0.height < $1.height }) else {
            guard let person = bodies.max(by: { $0.height < $1.height }) else { return .initial }
            if person.height >= 0.78 { return .init(scene:.portrait,scale:.medium) }
            return .init(scene:.combined,scale:person.height < 0.40 ? .wide : .medium)
        }
        if face.height >= 0.34 { return .init(scene: .portrait, scale: .close) }
        if face.height >= 0.17 { return .init(scene: .portrait, scale: .medium) }
        return .init(scene: .combined, scale: face.height < 0.085 ? .wide : .medium)
    }
}
