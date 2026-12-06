import CoreFoundation
import Foundation

enum GradeIssue: Error, LocalizedError {
    case askStyle, needReference, unsupported, invalid

    var errorDescription: String? {
        switch self {
        case .askStyle: return "What look would you like? Name a film, describe its colours, or choose a reference photo."
        case .needReference: return "Choose a reference from Photos or the Luna SD card to match its colours."
        case .unsupported: return "This editor grades the whole photo. Try a palette or a contrast change."
        case .invalid: return "I couldn't validate that look. Try describing one change."
        }
    }
}

enum GradeReply {
    static func apply(_ data: Data, to base: ColorRecipe) throws -> ColorRecipe {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(obj.keys) == ["status", "edits"], let status = obj["status"] as? String,
              let edits = obj["edits"] as? [[String: Any]], edits.count <= 8 else { throw GradeIssue.invalid }
        if status != "apply" {
            guard edits.isEmpty else { throw GradeIssue.invalid }
            switch status {
            case "ask_style": throw GradeIssue.askStyle
            case "need_reference": throw GradeIssue.needReference
            case "unsupported": throw GradeIssue.unsupported
            default: throw GradeIssue.invalid
            }
        }
        guard !edits.isEmpty else { throw GradeIssue.invalid }
        var seen = Set<String>()
        var next = base
        for edit in edits {
            guard Set(edit.keys) == ["control", "value"], let name = edit["control"] as? String,
                  let number = edit["value"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue.isFinite else { throw GradeIssue.invalid }
            let value = number.doubleValue
            let channel: String
            switch name {
            case "exposure": channel = name; next.exposure = value
            case "warmth": channel = name; next.warmth = value
            case "contrast": channel = name; next.contrast = value
            case "saturation": channel = name; next.saturation = value
            case "tint": channel = name; next.tint = value
            case "fade": channel = name; next.fade = value
            case "strength": channel = name; next.strength = value
            case "tealShadows", "amberShadows":
                guard (0...1).contains(value) else { throw GradeIssue.invalid }
                channel = "shadows"; next.shadows = name == "tealShadows" ? value : -value
            case "goldenHighlights", "blueHighlights":
                guard (0...1).contains(value) else { throw GradeIssue.invalid }
                channel = "highlights"; next.highlights = name == "goldenHighlights" ? value : -value
            default: throw GradeIssue.invalid
            }
            guard seen.insert(channel).inserted else { throw GradeIssue.invalid }
        }
        guard next.valid else { throw GradeIssue.invalid }
        return next
    }

    static func summary(from old: ColorRecipe, to new: ColorRecipe, chinese: Bool = false) -> String {
        var changes: [String] = []
        func compare(_ a: Double, _ b: Double, _ up: String, _ down: String) {
            if abs(a-b) >= 0.005 { changes.append(b > a ? up : down) }
        }
        compare(old.exposure ?? 0, new.exposure ?? 0, chinese ? "提亮画面" : "more exposure", chinese ? "压暗画面" : "less exposure")
        compare(old.shadows, new.shadows, chinese ? "阴影偏冷" : "cooler shadows", chinese ? "阴影偏暖" : "warmer shadows")
        compare(old.highlights, new.highlights, chinese ? "高光偏暖" : "warmer highlights", chinese ? "高光偏冷" : "cooler highlights")
        compare(old.warmth, new.warmth, chinese ? "整体色温调暖" : "more warmth", chinese ? "整体色温调冷" : "cooler colour")
        compare(old.contrast, new.contrast, chinese ? "提高对比度" : "more contrast", chinese ? "降低对比度" : "softer contrast")
        compare(old.saturation, new.saturation, chinese ? "提高饱和度" : "richer colour", chinese ? "降低饱和度" : "less saturation")
        compare(old.fade ?? 0, new.fade ?? 0, chinese ? "提亮黑位" : "lifted blacks", chinese ? "压低黑位" : "deeper blacks")
        compare(old.tint ?? 0, new.tint ?? 0, chinese ? "色调偏洋红" : "a shift toward magenta", chinese ? "色调偏绿" : "a shift toward green")
        if abs(old.strength-new.strength) >= 0.005 { changes.insert(chinese ? "强度调到百分之\(Int((new.strength*100).rounded()))" : "strength \(Int((new.strength*100).rounded())) percent", at: 0) }
        if chinese { return changes.isEmpty ? (old.reference == new.reference ? "当前设置已经符合要求。" : "已应用参考图的色调。") : "已" + changes.prefix(2).joined(separator: "，") + "。" }
        if changes.isEmpty { return old.reference == new.reference ? "The look already matches those settings." : "Reference colours applied." }
        return "Applied " + changes.prefix(2).joined(separator: " and ") + "."
    }
}
