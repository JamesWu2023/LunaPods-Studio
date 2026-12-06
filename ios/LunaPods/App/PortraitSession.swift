import Foundation

struct PortraitSession {
    let frame: PortraitFrame
    let grade: PortraitGrade
    let input: Data, output: Data
    let displayFace: CGRect
}

extension PortraitError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .choosePerson: return LP.feedback("画面中有多个人。说左边或右边；在照片里也可以点一下要保留的人脸。","Which person? Say “the left one” or “the right one”, or tap their face in the photo.")
        case .noPerson: return LP.feedback("这帧里没有看清人脸。请换一帧再试。","I couldn’t find a clear face in this frame. Try another frame.")
        case .identity: return LP.feedback("人物位置或外观变化太大，无法确认是同一个人。请重新选择。","The person moved or changed too much to verify the same subject. Please select them again.")
        case .mask: return LP.feedback("这帧无法把选中的人与背景可靠分开。","I couldn’t separate the selected person from the background in this frame.")
        case .verification: return LP.feedback("复查时没有确认预期效果，保留了上一张照片。","I couldn’t verify the requested effect on the edited image. Your previous photo is preserved.")
        case .frame: return LP.feedback("没有收到可用于复查的新画面。","A fresh frame wasn’t available for verification.")
        }
    }
}

extension PortraitEdit.Result {
    func feedback(prior: PortraitGrade, terms: Set<String>, focus: Bool?, exposure: Bool?) -> String {
        var en = [String](), zh = [String]()
        if let focus {
            en.append(focus ? "Face detail improved after focusing." : "Refocusing didn’t produce a verified improvement.")
            zh.append(focus ? "重新对焦后，脸部细节有所改善。" : "重新对焦后，未确认清晰度提升。")
        }
        if let exposure {
            en.append(exposure ? "The new frame confirms a brighter face." : "A camera exposure improvement wasn’t confirmed.")
            zh.append(exposure ? "新画面确认人脸已变亮。" : "没有确认机内曝光改善。")
        }
        if grade.inset > prior.inset { en.append("Tighter framing."); zh.append("已收紧照片构图。") }
        if grade.faceEV > prior.faceEV, after.face > before.face + 0.004 { en.append("Lifted the subject."); zh.append("已局部提亮人物。") }
        if grade.backgroundEV < prior.backgroundEV, after.background < before.background-0.005 { en.append("Darkened the background."); zh.append("背景已压暗。") }
        if grade.blur > prior.blur, after.texture < before.texture*0.98 { en.append("Softened background detail."); zh.append("背景细节已虚化。") }
        if grade.saturation < prior.saturation, after.colour < before.colour*0.96 { en.append("Reduced background colour."); zh.append("背景颜色已变淡。") }
        if terms.contains("blur") && (grade.blur == prior.blur || before.texture <= 0.015) { en.append("Background detail is already low or blur is at its limit."); zh.append("背景细节已很少，或虚化已到上限。") }
        if terms.contains("dark") && (grade.backgroundEV == prior.backgroundEV || before.background <= 0.06) { en.append("The background is already dark or at its limit."); zh.append("背景已很暗，或压暗已到上限。") }
        if terms.contains("muted") && (grade.saturation == prior.saturation || before.colour <= 0.022) { en.append("Little background colour remains."); zh.append("背景可调的颜色已经很少。") }
        if en.isEmpty { en.append("The portrait is already within this adjustment range."); zh.append("这张人像已在此次调整范围内。") }
        return LP.feedback(zh.joined(),en.joined(separator:" "))
    }
}
