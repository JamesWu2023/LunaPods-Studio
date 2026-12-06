import SwiftUI

struct TravelPhotoControls: View {
    @ObservedObject var studio: TravelStudio
    let wide: Bool
    let settings: () -> Void
    let useReference: () -> Void
    let keepInLibrary: () -> Void
    @State private var asking = false
    @State private var editWords = ""
    var body: some View {
        ViewThatFits(in: .vertical) {
            if studio.rawEditing {
                rawPanel
                ScrollView { rawPanel }
            } else {
                panel
                ScrollView { panel }
            }
        }
        .sheet(isPresented: $studio.opensReferenceLook) { LookEditor(studio: studio) }
        .frame(maxWidth: wide ? 580 : .infinity)
        .padding(.horizontal, 12).padding(.vertical, 5)
        .background(.black.opacity(0.80), in: RoundedRectangle(cornerRadius: 18))
    }
    private var rawPanel: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 12) {
                Button { studio.backToLive() } label: {
                    Label(LP.text("取景", "Live view"), systemImage: "chevron.backward")
                }
                Spacer(minLength: 0)
                Button { studio.rawCompare.toggle() } label: {
                    Label(studio.rawCompare ? LP.text("成片", "Edited") : LP.text("原图", "Original"),
                          systemImage: "circle.lefthalf.filled")
                }.accessibilityAddTraits(studio.rawCompare ? .isSelected : [])
                Button { studio.save() } label: {
                    Label(LP.text("另存", "Save copy"), systemImage: "square.and.arrow.down")
                }.disabled(studio.busy)
            }.font(.subheadline.weight(.semibold)).frame(minHeight: 44)
            HStack {
                TextField(LP.text("例如：背景再淡一点", "e.g. Tone down the background"), text: $editWords)
                    .submitLabel(.done).onSubmit(applyRawDirection)
                Button(action: applyRawDirection) {
                    Image(systemName: "arrow.up.circle.fill").font(.title2)
                }.accessibilityLabel(LP.text("应用调整", "Apply edit"))
                    .disabled(studio.busy || editWords.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            HStack(spacing: 12) {
                Text(LP.text("反差", "Contrast")).font(.caption.weight(.semibold))
                Button { studio.changeRawContrast(-0.20) } label: { Image(systemName: "minus.circle") }
                    .accessibilityLabel(LP.text("减小反差", "Less contrast"))
                Button { studio.changeRawContrast(0.20) } label: { Image(systemName: "plus.circle") }
                    .accessibilityLabel(LP.text("增大反差", "More contrast"))
            }.font(.title3).disabled(studio.busy)
            HStack(alignment: .firstTextBaseline) {
                if studio.busy { ProgressView().controlSize(.small) }
                Text(studio.message).font(.caption).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button(action: studio.undoRawPhoto) {
                    Image(systemName: "arrow.uturn.backward")
                }.accessibilityLabel(LP.text("撤销", "Undo"))
                    .disabled(studio.busy || !studio.canUndoRawPhoto)
            }
            if studio.rawNeedsSubject {
                Button(LP.text("跳过局部调整", "Skip local edits"), action: studio.skipRawSubject)
                    .font(.caption).disabled(studio.busy)
            }
        }.padding(.bottom, 5)
    }

    private func applyRawDirection() {
        let words = editWords.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, !studio.busy else { return }
        studio.reviseRawPhoto(words)
        editWords = ""
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button { studio.backToLive() } label: { Label(LP.text("取景", "Live view"), systemImage: "chevron.backward") }
                Spacer()
                if studio.busy {
                    ProgressView().controlSize(.small)
                    Button(LP.text("取消", "Cancel")) { studio.cancelWork(); studio.message = LP.text("已取消", "Cancelled") }
                }
                Menu {
                    Button("Save to Photos") { studio.save() }
                    Button("Keep in Library", action: keepInLibrary)
                } label: { Label("Save", systemImage: "square.and.arrow.down") }.disabled(studio.busy)
            }.frame(minHeight: 40)
            Picker("Photo tools", selection: $asking) {
                Text("Look").tag(false)
                Text("Ask").tag(true)
            }.pickerStyle(.segmented)
            if !asking {
            Picker(LP.text("照片色调", "Photo look"), selection: Binding(get: { studio.look }, set: { studio.apply($0) })) {
                ForEach(TravelLook.allCases, id: \.self) { Text($0.label).tag($0) }
            }.pickerStyle(.segmented)
            HStack(spacing: 16) {
                Button { studio.opensReferenceLook = true } label: { Label("Edit look", systemImage: "slider.horizontal.3") }
                Button(action: useReference) { Label("Use reference", systemImage: "photo.on.rectangle") }
            }.disabled(studio.busy)
            } else {
            HStack {
                ForEach(TravelQuestion.allCases, id: \.self) { kind in
                    Button(kind.label) { studio.ask(kind) }.frame(maxWidth: .infinity, minHeight: 44)
                }
            }.font(.subheadline.weight(.semibold))
            }
            if !studio.answer.isEmpty {
                Text(studio.answer).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                Button(LP.text("再听一次", "Play again")) { studio.speak(studio.answer, in: studio.answerLanguage) }.disabled(!studio.readAloud)
            } else {
                Text(studio.message).font(.caption).fixedSize(horizontal: false, vertical: true)
                if asking && !studio.creativeReady {
                    Button(LP.text("设置 AI 服务", "Set up AI service"), action: settings)
                        .font(.caption).accessibilityIdentifier("travel.configureAI")
                }
            }
        }
    }
}

struct TravelSettingsView: View {
    @ObservedObject var studio: TravelStudio
    @AppStorage(LP.conversationModeKey) private var inputLanguage = "auto"
    @ObservedObject var location: TravelLocation
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Spoken commands", selection: $inputLanguage) {
                        Text("Automatic · English and Mandarin").tag("auto")
                        Text("English").tag("en-US")
                        Text("Mandarin").tag("zh-CN")
                    }
                    CreativeServicePicker(studio: studio)
                    Toggle(LP.text("在线理解电影风格与连续调色指令", "Conversational camera control and online looks"), isOn: $studio.onlineLooks)
                    Toggle(LP.text("朗读回答", "Read answers aloud"), isOn: $studio.readAloud)
                    if let seconds = studio.lastReplyLatency {
                        LabeledContent("Last voice reply · speech end to speech start", value: String(format: "%.2f s", seconds))
                            .font(.footnote)
                    }
                } header: { Text(LP.text("随拍导览", "Travel assistant")) } footer: {
                    Text(LP.text("只有你点按问景按钮或说出问景指令时，才会发送当前这一张照片到所选的 DeepSeek 服务或已配对的 Codex 工作站。头追识别也只在你明确开启跟拍后发送首帧，后续跟踪在手机本地完成。在线调色发送描述、最近四轮意图和调色参数；参考图在手机分析。", "Conversational control sends the transcript, recent turns and camera status to your selected service. The current photo is sent to the selected DeepSeek service or paired Codex workstation only when you tap a question or speak a travel question. Follow identification sends one frame only after you explicitly start following; subsequent tracking stays on the phone. Online look design sends its description, the last four instructions and grading parameters. Reference images are analysed on the phone."))
                }
                LocalVisionSettings(studio: studio)
                QwenVoiceSettings(studio: studio)
                Section {
                    TextField(LP.text("城市或地点，例如伦敦格林威治", "City or place, e.g. Greenwich, London"), text: $studio.city)
                    Toggle(LP.text("附上拍摄时的大致位置", "Include approximate capture location"), isOn: $studio.shareLocation)
                    if studio.shareLocation { Text(location.status).font(.footnote) }
                } header: { Text(LP.text("识别相似地标", "Identify similar landmarks")) } footer: {
                    Text(LP.text("手机定位仅用于现场拍摄，按约一公里取整。相册照片只采用你填写的地点。", "Location is used only for new captures and rounded to about 1 km. Imported photos use only the place you enter."))
                }
                Section {
                    Text(LP.text("点取景页的麦克风后，可连续说“开启头追”“确认回中”“关闭头追”“拍照”“这是哪里”“推荐机位”“换成胶片”“保存照片”或“返回取景”。", "Tap the microphone on the viewfinder to use commands such as ‘Start head tracking’, ‘Confirm recenter’, ‘Stop head tracking’, ‘Take photo’, ‘What is this place?’, ‘Suggest a camera angle’, ‘Film look’, ‘Save photo’ or ‘Return to live view’."))
                    Text(LP.text("说“跟随左边的红色巴士”可按描述选定主体。可继续说“开始录像”“停止录像”或“停止跟拍”。跟拍框出现后，点框外会停止跟拍。", "Say ‘Follow the red bus on the left’ to select a subject by description. You can also say ‘Start recording’, ‘Stop recording’ or ‘Stop tracking’. With a visible outline, tap outside it to stop following."))
                    Text(LP.text("拍照在 Luna SD 卡保留 DNG 和机内 JPG。用 My Look 精修时另存成片。单独保存取景截图可说“保存取景帧”。", "The shutter keeps the DNG and camera JPG on Luna. My Look exports an edited copy. To take a screenshot of the view, say ‘Save a preview frame’."))
                } header: { Text(LP.text("免手持操作", "Hands-free controls")) }
                Section {
                    Text(LP.text("连接相机并打开取景后，说“记起点”，转头带动云台到终点后说“记终点”，再说“五秒走一遍”播放这段运镜。说“取消运镜”立即停止。", "Connect the camera and open the viewfinder. Say ‘Mark start’, turn the camera to the end position and say ‘Mark end’, then say ‘Replay in five seconds’. Say ‘Cancel move’ to stop."))
                    Text(LP.text("只有相机确认开始或停止录像后，AirPods 才会播报状态。", "AirPods announce recording only after the camera confirms its state."))
                } header: { Text(LP.text("运镜与录像", "Camera movement and recording")) }
            }
            .navigationTitle(LP.text("旅行设置", "Travel settings")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(LP.text("完成", "Done")) { dismiss() } } }
        }.preferredColorScheme(.dark)
    }
}
