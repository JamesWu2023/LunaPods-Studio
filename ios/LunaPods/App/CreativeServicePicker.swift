import SwiftUI

struct CreativeServicePicker: View {
    @ObservedObject var studio: TravelStudio
    @ObservedObject private var director = StationDirector.shared
    @State private var draft = ""
    @State private var saveFailed = false
    var body: some View {
        Picker(LP.text("调色与运镜模型", "Look and move model"), selection: $studio.creativeProvider) {
            ForEach(CreativeProvider.allCases, id: \.self) { service in Text(service.rawValue).tag(service) }
        }
        if studio.creativeProvider == .codex {
            Label(director.available ? LP.text("电脑上的 Codex 已连接", "Desktop Codex connected")
                  : LP.text("在拍摄工作台开启电脑联动，运行 Codex 助手", "Enable computer pairing in the studio and run the Codex worker"),
                  systemImage: director.available ? "checkmark.circle" : "desktopcomputer")
                .font(.footnote)
        } else {
            if !studio.deepSeekKey.isEmpty {
                Label("DeepSeek key saved on this iPhone", systemImage: "checkmark.circle")
                Button("Remove key", role: .destructive) { saveFailed = !studio.storeDeepSeekKey("") }
            } else {
                SecureField("Official DeepSeek API key", text: $draft)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Save key on iPhone") {
                    saveFailed = !studio.storeDeepSeekKey(draft)
                    if !saveFailed { draft = "" }
                }.disabled(draft.isEmpty)
            }
            if saveFailed { Text("Could not update the key. Check the value and try again.") }
        }
    }
}

