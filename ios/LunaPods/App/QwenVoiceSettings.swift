import SwiftUI

struct QwenVoiceSettings: View {
    @ObservedObject var studio: TravelStudio
    @State private var workspace = ""
    @State private var key = ""
    @State private var region = QwenSpeechRegion.singapore
    @State private var invalid = false
    @AppStorage(LiveVisualProtocol.cloudConsentKey) private var cloudPreviewAllowed = false

    var body: some View {
        Section {
            if studio.qwenConfigured {
                Toggle("Use Qwen voice", isOn: $studio.useQwenSpeech)
                LabeledContent("Alibaba Cloud region", value: studio.qwenRegion.label)
                if studio.useQwenSpeech {
                    Button("Preview English voice") { studio.previewQwenSpeech(.english) }
                    Button("Preview Mandarin voice") { studio.previewQwenSpeech(.mandarin) }
                    if !studio.qwenVoiceStatus.isEmpty { Text(studio.qwenVoiceStatus).font(.footnote) }
                }
                if cloudPreviewAllowed {
                    Button("Reset cloud preview permission") { cloudPreviewAllowed = false }
                }
                Button("Remove Qwen key", role: .destructive) {
                    invalid = !studio.removeQwenSpeechKey()
                    if !invalid { cloudPreviewAllowed = false }
                }
            } else {
                Picker("Alibaba Cloud region", selection: $region) {
                    ForEach(QwenSpeechRegion.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                TextField("Model Studio workspace ID", text: $workspace)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Model Studio API key", text: $key)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Enable Qwen voice") {
                    invalid = !studio.configureQwenSpeech(workspace: workspace, key: key, region: region)
                    if !invalid { key = "" }
                }
                .disabled(QwenSpeechRegion.workspace(workspace) == nil || key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if invalid { Text("Could not update the Qwen configuration. Check the key and workspace ID.").font(.footnote) }
        } header: {
            Text("Assistant voice")
        } footer: {
            Text("Your key stays in the iPhone Keychain. If you allow cloud preview analysis, Alibaba Cloud receives a frame, request text, language, advice and tracking flags, and look settings. Clarification can include the previous request.")
        }
        .onAppear { workspace = studio.qwenWorkspace; region = studio.qwenRegion }
    }
}
