import Foundation

enum LookBaseline {
    // Match complete phrases so a film title or a negation cannot be discarded
    // just because an unrelated part of the sentence mentioned warm highlights.
    static func resolve(_ words: String, base: ColorRecipe) -> ColorRecipe? {
        let text = words.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if let grade = lightAndAiry(text, base: base) { return grade }
        let pieces = text.replacingOccurrences(of: " and ", with: ",")
            .replacingOccurrences(of: "teal,orange", with: "teal-orange")
            .components(separatedBy: CharacterSet(charactersIn: ",，、;；"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !pieces.isEmpty else { return nil }
        var result = base
        for phrase in pieces {
            var preset = ColorRecipe()
            switch phrase {
            case "blade runner 2049 vegas haze", "blade runner 2049 las vegas", "银翼杀手2049拉斯维加斯", "银翼杀手2049橙色沙尘":
                preset.warmth = 0.92; preset.highlights = 0.82; preset.shadows = -0.35
                preset.contrast = -0.18; preset.fade = 0.26; preset.tint = -0.14
            case "grand budapest pastel", "mendl’s pastel", "mendl's pastel", "布达佩斯大饭店粉彩", "门德尔糕点店粉彩":
                preset.warmth = 0.18; preset.tint = 0.34; preset.saturation = -0.26
                preset.contrast = -0.25; preset.fade = 0.28
            case "silver gelatin", "silver gelatin print", "银盐黑白", "明胶银盐":
                preset.saturation = -1; preset.contrast = 0.38; preset.fade = 0.08
            case "cross processed slide", "cross-processed slide", "反转片负冲":
                preset.contrast = 0.36; preset.saturation = 0.18; preset.shadows = 0.65
                preset.highlights = 0.46; preset.tint = -0.24
            case "film noir", "黑色电影", "黑白侦探", "faded film", "褪色胶片", "柔和复古",
                 "teal-orange", "青橙":
                guard let style = RecipeIntent.adjust(phrase, base: preset) else { return nil }
                preset = style
            case "teal shadows", "cool shadows", "暗部偏青", "阴影偏青", "冷色暗部", "青色阴影", "蓝色阴影",
                 "warm highlights", "warmer highlights", "高光暖", "暖色高光", "高光偏暖",
                 "make it warmer", "warm overall", "a little warmer", "warmer overall", "整体暖", "暖一点", "暖一些", "再暖",
                 "make it cooler", "cool overall", "a little cooler", "冷一点", "整体冷", "再冷",
                 "less saturated", "lower saturation", "desaturate", "低饱和", "减少饱和", "降低饱和",
                 "more vivid", "more saturated", "boost saturation", "高饱和", "增加饱和", "更鲜艳",
                 "less contrast", "softer contrast", "低对比", "降低对比", "柔和一点",
                 "more contrast", "higher contrast", "高对比", "提高对比", "增加对比",
                 "less intense", "dial it back", "a little less intense", "淡一点", "淡一些", "再淡", "别这么浓",
                 "more intense", "浓一点":
                guard let adjusted = RecipeIntent.adjust(phrase, base: result) else { return nil }
                result = adjusted
                continue
            default: return nil
            }
            preset.strength = result.strength
            result = preset
        }
        return result.valid ? result : nil
    }
    private static func lightAndAiry(_ text: String, base: ColorRecipe) -> ColorRecipe? {
        // Keep the whole request anchored. A question, a negation or a film reference
        // that mentions brightness must not accidentally change the user's photo.
        let en = #"^(?:hey luna[, ]+|luna[, ]+)?(?:please )?(?:(?:make|give) (?:it|this|the)(?: (?:photo|filter|look|image))? (?:a |an )?)?(?:look )?(?:a (?:bit|little) )?(?:bright(?:er)?|fresh(?:er)?|airy)(?:[, ]+(?:and )?(?:a (?:bit|little) )?(?:bright(?:er)?|fresh(?:er)?|airy))?(?: (?:look|style|feel))?$"#
        let zh = #"^(?:(?:露娜|路纳|luna)[，, ]*)?(?:请)?(?:帮我)?(?:把)?(?:这个|这张|这幅|这款)?(?:滤镜|照片|相片|画面|图片)?(?:的)?(?:调得|调的|调到|调成|调为|调整为|调整成|调|改成|弄得|弄)?(?:更|再)?(?:明亮|亮|清新)(?:一点儿?|一些|点儿?)?(?:[，、, ]*(?:和|又|更|再|偏)?(?:明亮|亮|清新)(?:一点儿?|一些|点儿?)?)?(?:的)?(?:风格|感觉|效果)?(?:吧)?$"#
        guard text != "fresh" else { return nil }
        guard text.range(of: zh, options: .regularExpression) != nil ||
              text.range(of: en, options: .regularExpression) != nil else { return nil }
        var next = base
        let bright = text.contains("亮") || text.contains("bright")
        let fresh = text.contains("清新") || text.contains("fresh") || text.contains("airy")
        if bright || fresh { next.exposure = min(1, (base.exposure ?? 0) + (bright ? 0.35 : 0.15)) }
        if fresh {
            next.contrast = max(-1, base.contrast - 0.14)
            next.fade = min(1, (base.fade ?? 0) + 0.08)
        }
        return next.valid ? next : nil
    }

}
