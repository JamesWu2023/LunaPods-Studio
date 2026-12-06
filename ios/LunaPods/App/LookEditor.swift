import SwiftUI

struct LookEditor: View {
    @ObservedObject var studio: TravelStudio
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var name = ""
    @State private var showOriginal = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let image = showOriginal ? studio.originalPreview : studio.photo {
                        Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 245)
                    }
                    Toggle(LP.text("对比原图", "Compare original"), isOn: $showOriginal)
                    HStack {
                        Text(LP.text("强度", "Strength"))
                        Slider(value: Binding(get: { studio.recipe.strength }, set: { studio.handleRecipe(.strength($0)) }), in: 0...1)
                        Text("\(Int((studio.recipe.strength * 100).rounded()))%").monospacedDigit()
                    }
                }
                Section {
                    TextField("Describe how you want the photo to feel", text: $draft, axis: .vertical)
                    Menu("Try a look") {
                        ForEach(["Blade Runner 2049 Vegas haze", "Grand Budapest pastel", "Silver gelatin", "Cross-processed slide"], id: \.self) { name in
                            Button(name) { studio.handleRecipe(.describe(name)) }
                        }
                    }
                    HStack {
                        Button(LP.text("应用描述", "Apply direction")) {
                            studio.handleRecipe(RecipeIntent.parse(draft) ?? .describe(draft)); draft = ""
                        }.buttonStyle(.borderless).disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Spacer()
                        Button { studio.toggleVoice() } label: {
                            Label(studio.listening ? LP.text("停止聆听", "Stop listening") : LP.text("用语音说", "Speak"), systemImage: studio.listening ? "mic.fill" : "mic")
                        }.buttonStyle(.borderless)
                    }
                    if !studio.message.isEmpty { Text(studio.message).font(.footnote) }
                    if let last = studio.lookHistory.last {
                        LabeledContent(LP.text("上一步", "Last change"), value: last)
                        Button(LP.text("撤销上一步", "Undo last change")) { studio.handleRecipe(.undo) }
                    }
                } footer: {
                    Text(LP.text("试试“暗部偏青、高光偏暖”，再说“淡一点”。", "Try ‘cooler shadows and warmer highlights’, then refine the look in your own words."))
                }
                Section {
                    DisclosureGroup("Assistant settings") {
                        Toggle(LP.text("在线理解电影与自由描述", "Online film and style directions"), isOn: $studio.onlineLooks)
                        if studio.onlineLooks { CreativeServicePicker(studio: studio) }
                    }
                } footer: {
                    Text(LP.text("开启后发送描述、调色参数和最近四轮文字。片名用于估计色调，可选剧照指定某个镜头。", "New free-form directions use the assistant. Reference photos and saved looks stay on your iPhone."))
                }
                Section {
                    TextField(LP.text("滤镜名称", "Look name"), text: $name)
                    Button(LP.text("保存这个滤镜", "Save this look")) { studio.handleRecipe(.save(name)) }
                        .disabled(studio.busy || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    ForEach(studio.savedLooks) { saved in
                        Button(saved.name) { studio.handleRecipe(.use(saved.name)) }
                    }
                } header: { Text(LP.text("我的滤镜", "My looks")) }
            }
            .navigationTitle(LP.text("自制滤镜", "Custom look")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(LP.text("完成", "Done")) { dismiss() } } }
        }
        .onAppear { studio.editingRecipe = true }
        .onDisappear { studio.editingRecipe = false }
        .preferredColorScheme(.dark)
    }
}

