import Foundation
import SwiftUI

@MainActor
final class CompositionCoach: ObservableObject {
    struct Choice: Equatable {
        let style: FollowStyle
        let reason: String
        var chineseLabel: String {
            switch style { case .leftThird: return "左侧三分线，右侧留白"; case .rightThird: return "右侧三分线，左侧留白"; default: return "居中，两侧均衡" }
        }
        var label: String {
            switch style {
            case .leftThird: return "Left third"
            case .rightThird: return "Right third"
            default: return "Centre"
            }
        }
    }
    @Published private(set) var choices: [Choice] = []
    private(set) var subject: UUID?
    private var ticket = UUID()
    private var lookup: Task<Void, Never>?
    private var deadline: Task<Void, Never>?

    func clear() {
        ticket = UUID(); lookup?.cancel(); deadline?.cancel()
        subject = nil; choices = []
    }

    func suggest(subject id: UUID, box: CGRect, preview: LunaPreviewRenderer, studio: TravelStudio,
                 stillSelected: @escaping () -> Bool) {
        clear(); subject = id
        let request = ticket, stream = preview.id, language = studio.replyLanguage
        let left = box.midX < 0.5
        let local = [Choice(style: left ? .leftThird : .rightThird, reason: left ? "Leave space on the right." : "Leave space on the left."),
                     Choice(style: .centered, reason: "Give the subject equal space on both sides.")]
        @MainActor func present(_ result: [Choice], subjectName: String? = nil) {
            guard self.ticket == request, self.subject == id, stillSelected(), preview.live, preview.id == stream, self.choices.isEmpty else { return }
            self.choices = result
            let prefix = subjectName.map { "For the " + $0 + ". " } ?? ""
            let line = prefix + "One, \(result[0].label). \(result[0].reason) Two, \(result[1].label). \(result[1].reason)"
            studio.message = line
            if studio.listening { studio.speak(LP.feedback("第一种，" + result[0].chineseLabel + "。第二种，" + result[1].chineseLabel + "。", line), in: language) }
        }
        guard studio.creativeReady else { present(local); return }
        studio.receipt()
        deadline = Task {
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            guard !Task.isCancelled else { return }
            present(local); self.lookup?.cancel()
        }
        lookup = Task {
            do {
                let jpeg = try await preview.capture(maxDimension: 640, wholeFrame: true)
                try Task.checkCancellation()
                guard stillSelected(), preview.id == stream else { return }
                guard let url = Bundle.main.url(forResource: "CompositionContract", withExtension: "json"),
                      let contract = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
                      let instruction = contract["instruction"] as? String, let schema = contract["schema"] as? [String: Any] else { throw TravelError.empty }
                let focus = [box.midX, 1-box.midY, box.width, box.height].map { String(format:"%.3f", Double($0)) }.joined(separator:",")
                let data = try await CreativeAPI.generate(provider: studio.creativeProvider, key: studio.creativeKey,
                    instruction: instruction,
                    text: "Selected box: normalized center x,y,width,height from top left: " + focus,
                    name: "composition", schema: schema, imageJPEG: jpeg)
                try Task.checkCancellation()
                struct Result: Decodable { let subject: String; let options: [String] }
                let response = try JSONDecoder().decode(Result.self, from: data)
                let name = response.subject.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, name.count <= 44, name.split(separator: " ").count <= 4,
                      name.rangeOfCharacter(from: .punctuationCharacters.union(.newlines)) == nil,
                      response.options.count == 2, response.options[0] != response.options[1] else { throw TravelError.empty }
                let valid = try response.options.map { position -> Choice in
                    switch position {
                    case "left": return Choice(style: .leftThird, reason: "Leave space on the right.")
                    case "right": return Choice(style: .rightThird, reason: "Leave space on the left.")
                    case "center": return Choice(style: .centered, reason: "Balance the space on both sides.")
                    default: throw TravelError.empty
                    }
                }
                present(valid, subjectName: name)
            } catch { if !Task.isCancelled { present(local) } }
            if self.ticket == request { self.deadline?.cancel() }
        }
    }
}
