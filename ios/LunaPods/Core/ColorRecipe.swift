import CoreImage
import Foundation
import ImageIO
import UIKit

struct ColorRecipe: Codable, Equatable {
    var warmth = 0.0
    var contrast = 0.0
    var saturation = 0.0
    var shadows = 0.0       // positive adds teal to shadows
    var highlights = 0.0   // positive adds warmth to highlights
    var strength = 1.0
    var exposure: Double?   // EV, absent in saved looks from earlier releases
    var tint: Double?
    var fade: Double?
    var reference: ReferenceGrade?

    var valid: Bool {
        [warmth, contrast, saturation, shadows, highlights, tint ?? 0, exposure ?? 0].allSatisfy { $0.isFinite && (-1...1).contains($0) }
        && (0...1).contains(fade ?? 0) && (reference?.valid ?? true) && strength.isFinite && (0...1).contains(strength)
    }

    func graded(_ source: CIImage) -> CIImage {
        guard strength > 0 else { return source }
        var input = source
        if let ref = reference, ref.valid {
            func coefficients(_ channel: Int) -> CIVector {
                let d = ref.dark[channel], m = ref.mid[channel], h = ref.light[channel]
                return CIVector(x: CGFloat(d), y: CGFloat(1 + 4*m - 3*d - h), z: CGFloat(2*d + 2*h - 4*m), w: 0)
            }
            let balanced = source.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: ref.chromaScale ?? 1])
            let matched = balanced.applyingFilter("CIColorPolynomial", parameters: [
                "inputRedCoefficients": coefficients(0), "inputGreenCoefficients": coefficients(1), "inputBlueCoefficients": coefficients(2)
            ])
            if let band = ref.band, band != .all {
                let shadow = band == .shadows
                let gain: CGFloat = shadow ? -2 : 2
                let bias: CGFloat = shadow ? 1 : -1
                let weights = CIVector(x: gain * 0.2126, y: gain * 0.7152, z: gain * 0.0722, w: 0)
                let mask = source.applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": weights, "inputGVector": weights, "inputBVector": weights,
                    "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 0)
                ]).applyingFilter("CIColorClamp")
                input = matched.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: source, kCIInputMaskImageKey: mask])
            } else {
                input = matched
            }
        }
        if let exposure, exposure != 0 {
            input = input.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: exposure])
        }
        let chroma = input.applyingFilter("CIColorControls", parameters: [
            kCIInputContrastKey: 1 + contrast * 0.6, kCIInputSaturationKey: 1 + saturation
        ])
        // Smooth split-tone curves. Shadow influence falls as (1-x)^2, highlights rise as x^2.
        func curve(_ global: Double, _ dark: Double, _ light: Double) -> CIVector {
            CIVector(x: CGFloat(global + dark), y: CGFloat(1 - 2 * dark), z: CGFloat(dark + light), w: 0)
        }
        let result = chroma.applyingFilter("CIColorPolynomial", parameters: [
            "inputRedCoefficients": curve(warmth * 0.08, shadows * -0.08, highlights * 0.06),
            "inputGreenCoefficients": curve(0, shadows * 0.06, highlights * 0.012),
            "inputBlueCoefficients": curve(warmth * -0.08, shadows * 0.09, highlights * -0.10)
        ])
        let cast = (tint ?? 0) * 0.05
        let toe = (fade ?? 0) * 0.15
        func finish(_ offset: Double) -> CIVector {
            CIVector(x: CGFloat(toe + offset), y: CGFloat(1 - toe), z: 0, w: 0)
        }
        let finishGrade = result.applyingFilter("CIColorPolynomial", parameters: [
            "inputRedCoefficients": finish(cast / 2), "inputGreenCoefficients": finish(-cast),
            "inputBlueCoefficients": finish(cast / 2)
        ])
        return source.applyingFilter("CIDissolveTransition", parameters: [
            kCIInputTargetImageKey: finishGrade, kCIInputTimeKey: strength
        ]).cropped(to: source.extent)
    }
}

struct SavedLook: Codable, Identifiable, Equatable {
    var id = UUID()
    let name: String
    let recipe: ColorRecipe
}

enum RecipeIntent: Equatable {
    case describe(String), strength(Double), save(String), use(String), undo

    static func parse(_ spoken: String) -> Self? {
        let text = spoken.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let lower = text.lowercased()
        func tail(_ prefixes: [String]) -> String? {
            for p in prefixes where lower.hasPrefix(p) {
                let name = String(text.dropFirst(p.count)).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
                if !name.isEmpty { return String(name.prefix(240)) }
            }
            return nil
        }
        if ["撤销上一步","撤销调色","回到上一版","undo look","undo last change","go back one version"].contains(lower) { return .undo }
        if ["跟随","跟拍","跟踪","follow ","track "].contains(where: { lower.hasPrefix($0) }) { return nil }
        if let name = tail(["保存滤镜为","保存配方为","把滤镜存为","save look as ","save filter as ","save recipe as "]) { return .save(name) }
        if let name = tail(["应用滤镜","套用滤镜","应用配方","apply look ","apply filter ","use look "]) { return .use(name) }
        if lower.range(of: #"^(?:(?:滤镜)?强度|(?:set (?:the )?)?(?:filter )?strength)"#, options: .regularExpression) != nil {
            var number = lower.replacingOccurrences(of: "百分之", with: "").replacingOccurrences(of: "percent", with: "")
            for (word, value) in [("one hundred",100),("一百",100),("九十",90),("八十",80),("七十",70),("六十",60),("五十",50),("四十",40),("三十",30),("二十",20),("十",10),("ninety",90),("eighty",80),("seventy",70),("sixty",60),("fifty",50),("forty",40),("thirty",30),("twenty",20),("ten",10),("zero",0),("零",0)] {
                number = number.replacingOccurrences(of: word, with: String(value))
            }
            if let range = number.range(of: #"[0-9]{1,3}(?:\.[0-9]+)?"#, options: .regularExpression),
               let p = Double(number[range]), (0...100).contains(p) { return .strength(p / 100) }
            return nil
        }
        let starters = ["design a filter", "design a look", "create a filter", "create a look", "设计一个滤镜", "设计滤镜", "帮我设计一个滤镜", "帮我design一个滤镜", "design一个滤镜"]
        var request = lower
        for prefix in ["could you ", "can you ", "please ", "帮我", "请"] where request.hasPrefix(prefix) {
            request = String(request.dropFirst(prefix.count))
        }
        for start in starters where request == start || request.hasPrefix(start + " ") || (start.contains("滤镜") && request.hasPrefix(start)) {
            return .describe(String(request.dropFirst(start.count)).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)))
        }
        if let words = tail(["调个滤镜","设计滤镜","设计一个滤镜","创建滤镜","调色为","调整滤镜","create a look ","design a filter ","grade this ","adjust the look "]) {
            return .describe(words)
        }
        if ["电影感","电影风格","模仿","类似","那种色调","那种质感","像《","我想要","照这个","再淡","淡一点","淡一些","别这么浓","浓一点","像电影","look like","give me a","inspired by","in the style of","a little less","less intense","dial it back","keep the","保留","再暖","再冷"].contains(where: { lower.contains($0) }) { return .describe(text) }
        if LookBaseline.resolve(text, base: .init()) != nil || adjust(text, base: .init()) != nil { return .describe(text) }
        return nil
    }

    static func adjust(_ words: String, base: ColorRecipe) -> ColorRecipe? {
        let t = words.lowercased()
        var recipe = base
        var hit = false
        func contains(_ terms: [String]) -> Bool { terms.contains(where: { t.contains($0) }) }
        func change(_ key: WritableKeyPath<ColorRecipe, Double>, _ by: Double) {
            recipe[keyPath: key] = min(1, max(-1, recipe[keyPath: key] + by)); hit = true
        }
        if contains(["黑色电影","film noir","黑白侦探"]) { recipe.saturation = -1; recipe.contrast = 0.45; hit = true }
        if contains(["褪色胶片","faded film","柔和复古"]) { recipe.saturation = -0.30; recipe.contrast = -0.28; recipe.highlights = 0.18; hit = true }
        if contains(["青橙","teal and orange","teal-orange"]) { recipe.shadows = 0.52; recipe.highlights = 0.48; recipe.contrast = 0.12; hit = true }
        if contains(["暗部偏青","阴影偏青","冷色暗部","青色阴影","teal shadows","cool shadows","蓝色阴影"]) { change(\.shadows, 0.35) }
        if contains(["高光暖","暖色高光","高光偏暖","warm highlights","warmer highlights"]) { change(\.highlights, 0.35) }
        if contains(["整体暖","暖一点","暖一些","make it warmer","warm overall","再暖","a little warmer","warmer overall"]) { change(\.warmth, 0.25) }
        if contains(["冷一点","整体冷","make it cooler","cool overall","再冷","a little cooler"]) { change(\.warmth, -0.25) }
        if contains(["低饱和","减少饱和","降低饱和","less saturated","lower saturation","desaturate"]) { change(\.saturation, -0.25) }
        if contains(["高饱和","增加饱和","更鲜艳","more vivid","more saturated","boost saturation"]) { change(\.saturation, 0.25) }
        if contains(["低对比","降低对比","柔和一点","less contrast","softer contrast"]) { change(\.contrast, -0.25) }
        if contains(["高对比","提高对比","增加对比","more contrast","higher contrast"]) { change(\.contrast, 0.25) }
        if contains(["淡一点","淡一些","再淡","别这么浓","less intense","dial it back","a little less intense"]) { recipe.strength = max(0, recipe.strength - 0.20); hit = true }
        if contains(["浓一点","more intense"]) { recipe.strength = min(1, recipe.strength + 0.20); hit = true }
        return hit ? recipe : nil
    }
}

enum OnlineRecipe {
    static func interpret(_ words: String, base: ColorRecipe, history: [String], key: String, provider: CreativeProvider = .deepseek) async throws -> ColorRecipe {
        let values: [String: Double] = ["warmth": base.warmth, "contrast": base.contrast, "saturation": base.saturation,
                      "shadows": base.shadows, "highlights": base.highlights, "strength": base.strength,
                      "exposure": base.exposure ?? 0, "tint": base.tint ?? 0, "fade": base.fade ?? 0]
        let context: [String: Any] = ["current": values, "matchedReference": base.reference != nil,
                                      "lastDirections": Array(history.suffix(4)), "direction": String(words.prefix(240))]
        let id = try CreativeBaseline.signature(task: "photo_grade_patch_v3", provider: provider, context: context)
        if var saved = CreativeBaseline.saved(ColorRecipe.self, id: id), saved.valid {
            saved.reference = base.reference
            return saved
        }
        let current = String(decoding: try JSONSerialization.data(withJSONObject: context, options: [.sortedKeys]), as: UTF8.self)
        guard let url = Bundle.main.url(forResource: "PhotoGradeContract", withExtension: "json"),
              let contract = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
              let instruction = contract["instruction"] as? String, let schema = contract["schema"] as? [String: Any] else { throw GradeIssue.invalid }
        let data = try await CreativeAPI.generate(provider: provider, key: key, instruction: instruction, text: current,
                                                  name: "photo_grade", schema: schema)
        var recipe = try GradeReply.apply(data, to: base)
        recipe.reference = nil
        CreativeBaseline.remember(recipe, id: id)
        recipe.reference = base.reference
        return recipe
    }
}

