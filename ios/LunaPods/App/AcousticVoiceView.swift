import SwiftUI

@MainActor
struct AcousticVoiceView: View {
    @ObservedObject var studio: TravelStudio
    let startOnAppear: Bool
    let onIntent: (AcousticIntent) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var model = AcousticMapVoice()
    @State private var online = false
    @State private var handledEntry = false
    @FocusState private var focused: Bool

    init(studio: TravelStudio, startOnAppear: Bool = false, onIntent: @escaping (AcousticIntent) -> Void) {
        self.studio = studio
        self.startOnAppear = startOnAppear
        self.onIntent = onIntent
    }

    private var idle: Bool { model.phase == .idle }
    private var canSubmit: Bool {
        idle && !model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && model.text.count <= 160
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button {
                        focused = false
                        if model.phase == .listening { model.finish() } else { model.start() }
                    } label: {
                        Label(model.phase == .listening ? LP.text("说完了", "Done speaking") : LP.text("开始说话", "Start speaking"),
                              systemImage: model.phase == .listening ? "stop.circle.fill" : "mic.fill")
                    }
                    .disabled(!idle && model.phase != .listening)
                    .accessibilityIdentifier("acoustic-voice-record")
                    if model.phase == .listening {
                        Text(LP.text("使用麦克风：\(model.inputName)", "Microphone: \(model.inputName)"))
                    }
                    if !idle {
                        Button(LP.text("取消本次指令", "Cancel command")) { clearInput() }
                    }
                    Text(model.status)
                        .font(.subheadline)
                        .accessibilityIdentifier("acoustic-voice-status")
                } header: {
                    Text(LP.text("语音指令", "Voice command"))
                }

                Section {
                    TextField(LP.text("或输入指令", "Or type a command"), text: $model.text)
                        .focused($focused)
                        .disabled(!idle)
                        .submitLabel(.go)
                        .accessibilityLabel(LP.text("指令文字", "Command text"))
                        .accessibilityIdentifier("acoustic-voice-text")
                        .onSubmit { if canSubmit { model.performLocal() } }
                    Button(LP.text("执行本地指令", "Run local command")) {
                        focused = false
                        model.performLocal()
                    }.disabled(!canSubmit)
                } footer: {
                    Text(LP.text("支持听附近、左边、前面、右边、颜色、轮廓、解释和停止。", "Try: nearby, left, ahead, right, color, outline, explain, or stop."))
                }

                Section {
                    Toggle(LP.text("使用在线服务理解其他说法", "Use an online service for other phrasing"), isOn: $online)
                        .disabled(!idle && model.phase != .online)
                    if online {
                        CreativeServicePicker(studio: studio)
                        Toggle(LP.text("下一句未匹配时自动发送转写", "Send the next unrecognized transcript automatically"), isOn: Binding(
                            get: { model.autoSendArmed },
                            set: { model.armNextTranscript(provider: studio.creativeProvider, key: $0 ? studio.creativeKey : nil) }
                        ))
                        .disabled(!idle || !studio.creativeReady)
                        Button(LP.text("发送这条文字指令", "Send this text command")) {
                            focused = false
                            model.performOnline(provider: studio.creativeProvider, key: studio.creativeKey)
                        }.disabled(!canSubmit || !studio.creativeReady)
                    }
                } footer: {
                    if online { Text(LP.text("所选 DeepSeek 或已配对的 Codex 仅接收你点发送的文字指令；自动发送只对下一句未匹配转写生效。本地已识别指令在设备上直接执行。", "The selected DeepSeek service or paired Codex workstation receives text only when you submit it; auto-send applies to one unrecognized transcript. Locally recognized commands run on-device.")) }
                }
            }
            .navigationTitle(LP.text("与地图对话", "Talk to the map"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(LP.text("关闭", "Close")) { clearInput(); dismiss() }
                }
            }
        }
        .onAppear {
            model.onIntent = { intent in
                model.suspend()
                dismiss()
                onIntent(intent)
            }
            if !handledEntry {
                handledEntry = true
                if startOnAppear && scenePhase == .active { model.start() }
            }
        }
        .onDisappear {
            model.onIntent = nil
            clearInput()
        }
        .onChange(of: online) { enabled in
            if !enabled {
                model.armNextTranscript(provider: studio.creativeProvider, key: nil)
                if model.phase == .online { model.cancel() }
            }
        }
        .onChange(of: studio.deepSeekKey) { _ in model.armNextTranscript(provider: studio.creativeProvider, key: nil) }
        .onChange(of: studio.creativeProvider) { _ in model.armNextTranscript(provider: studio.creativeProvider, key: nil) }
        .onChange(of: scenePhase) { phase in
            if phase == .background || (phase == .inactive && model.phase != .requesting) {
                clearInput()
            }
        }
    }

    private func clearInput() {
        model.suspend()
        online = false
    }
}
