import SwiftUI

struct AcousticMapView: View {
    @ObservedObject var studio: TravelStudio
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var map = AcousticMapModel()
    @State private var voice = false
    @State private var legend = false
    @State private var hideAnswers = false
    private let clock = Timer.publish(every: 0.15, on: .main, in: .common).autoconnect()
    private let mint = Color(red: 0.55, green: 0.93, blue: 0.79)

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                content(width: geometry.size.width)
            }
            .navigationTitle(LP.text("声学地图", "Acoustic map")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(LP.text("关闭", "Close")) { map.stop(); dismiss() } }
                if map.mode != .idle {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(LP.text("停止", "Stop")) { map.stop() }.accessibilityIdentifier("map.stop")
                    }
                }
            }
            .tint(mint)
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $voice, onDismiss: { map.endVoice() }) {
            AcousticVoiceView(studio: studio, startOnAppear: true) { intent in map.endVoice(); map.command(intent) }
        }
        .onReceive(clock) { _ in map.tick() }
        .onChange(of: legend) { if $0 { map.setAutomatic(false) } }
        .onChange(of: scenePhase) { phase in
            if phase == .inactive { map.setAutomatic(false) }
            if phase == .background { voice = false; map.stop(LP.text("已暂停，回到前台后可重新开始。", "Paused. Return to the app to start again.")) }
        }
        .onDisappear { map.stop() }
    }

    private func content(width: CGFloat) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if map.mode == .idle {
                    NavigationLink {
                        SpatialTrialView()
                    } label: { largeLabel(LP.text("AirPods 声源定位", "AirPods sound localization"), "headphones") }
                    .buttonStyle(.bordered).accessibilityIdentifier("map.spatialTrial")
                    NavigationLink { AcousticRouteView() } label: { largeLabel(LP.text("绕行轨迹试听", "Obstacle route listening test"), "point.topleft.down.curvedto.point.bottomright.up") }
                        .buttonStyle(.bordered).accessibilityIdentifier("map.route")
                    Text(LP.text("用声音探查手机前方", "Explore the space ahead with sound")).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Text(LP.text("原地拿稳手机，朝向和脸保持一致。左右声像表示方位，短音越紧，表面越近。此功能用于了解周围，行走请继续使用平时的辅助工具。", "Stand still and hold the phone facing the same direction as your face. Left-right audio indicates direction; closer pulses indicate nearer surfaces. This feature helps you understand your surroundings. Use your usual mobility aid when walking."))
                    if map.supported {
                        Button { map.start() } label: { largeLabel(LP.text("开始探查", "Start exploring"), "viewfinder").foregroundStyle(.black) }
                            .buttonStyle(.borderedProminent).accessibilityIdentifier("map.start")
                    } else {
                        Label(LP.text("此设备不支持 LiDAR 深度，可使用声音练习。", "LiDAR depth is unavailable on this device. Sound practice is available."), systemImage: "info.circle")
                    }
                    Button { map.practice() } label: { largeLabel(LP.text("进入声音练习", "Start sound practice"), "headphones") }
                        .buttonStyle(.bordered).accessibilityIdentifier("map.practice")
                    if map.mode == .idle { Text(map.status) }
                } else {
                    Text(map.mode == .practice ? LP.text("声音练习", "Sound practice") : LP.text("iPhone 后置 LiDAR", "iPhone rear LiDAR"))
                        .font(.headline).foregroundStyle(mint)
                    Text(hideAnswers && map.mode == .practice ? LP.text("练习场景，答案已隐藏。", "Practice scene. Answers are hidden.") : map.status).font(.body).accessibilityIdentifier("map.status")
                    let layout = width >= 600 ? AnyLayout(HStackLayout(alignment: .top, spacing: 20)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                    layout {
                        AcousticSceneView(frame: map.frame, highlighted: map.visualTarget?.sector,
                                          playing: map.playing, hidden: hideAnswers, target: map.visualTarget)
                            .frame(maxWidth: .infinity)
                            .accessibilityElement(children: .contain).accessibilityIdentifier("map.scene")
                        soundPanel.frame(maxWidth: .infinity)
                            .accessibilityElement(children: .contain).accessibilityIdentifier("map.audioPanel")
                    }
                Toggle(LP.text("隐藏模型与答案", "Hide model and answers"), isOn: $hideAnswers).accessibilityIdentifier("map.hideAnswers")
                }
                Toggle(LP.text("单耳模式", "Single-ear mode"), isOn: $map.singleEar)
                    .accessibilityHint(LP.text("开启后，一、二、三下点击分别表示手机左侧、前方、右侧", "One, two, and three clicks indicate left, ahead, and right relative to the phone."))
                DisclosureGroup(LP.text("声音对照表", "Audio guide"), isExpanded: $legend) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(LP.text("双耳用左右声像。单耳模式先听短点击，一下是左、两下是前、三下是右。转动头部时，方向仍以手机为准。", "Stereo mode uses left-right panning. In single-ear mode, one, two, and three clicks mean left, ahead, and right. Directions stay relative to the phone as you turn your head."))
                        Text(LP.text("听音色辨认表面", "Recognize surfaces by timbre")).font(.headline)
                        ForEach(AcousticFamily.allCases, id: \.self) { family in
                            Button { map.example(family: family) } label: { entry(family.title) }
                        }
                        Text(LP.text("听双音辨认颜色", "Recognize colors by paired tones")).font(.headline)
                        Text(LP.text("平面边界试听沿手机看到的已识别平面走一圈。声音越高，边界在画面里越靠上。", "The outline cue follows the detected plane in the camera view. Higher tones correspond to points higher in the image."))
                        ForEach(AcousticColor.allCases, id: \.self) { color in
                            Button { map.example(family: .surface, color: color) } label: { entry(color.title) }
                        }
                    }.padding(.vertical, 8)
                }
            }
            .padding(20).frame(maxWidth: 1024, alignment: .leading).frame(maxWidth: .infinity)
        }
    }

    private func largeLabel(_ text: String, _ icon: String) -> some View {
        Label(text, systemImage: icon).font(.headline).frame(maxWidth: .infinity, minHeight: 42)
    }

    @ViewBuilder private var detailButtons: some View {
        Group {
            Button(LP.text("听颜色", "Color")) { map.listen(sector: map.selectedSector, color: true) }
            Button(LP.text("听平面边界", "Plane outline")) { map.listen(sector: map.selectedSector, outline: true) }
            if !hideAnswers { Button(LP.text("解释这处", "Explain this area")) { map.listen(sector: map.selectedSector, explain: true) } }
        }.buttonStyle(.bordered).controlSize(.large)
    }

    private func entry(_ text: String) -> some View {
        HStack { Image(systemName: "play.circle"); Text(text); Spacer() }.frame(minHeight: 44)
    }

    private var soundPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(map.playing ? LP.text("声音播放中", "Playing sound") : LP.text("声音", "Sound"), systemImage: "speaker.wave.2").font(.headline)
            if !hideAnswers, let target = map.visualTarget,
               let tone = AcousticMapTone(direction: target.x * 2 - 1, meters: target.meters, stereo: true, family: target.family) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(target.phrase).font(.subheadline.weight(.medium))
                    Text(LP.text("距离声码 · 两次起音相隔 \(Int((tone.secondPulse * 1000).rounded())) 毫秒", "Distance cue · \(Int((tone.secondPulse * 1000).rounded())) ms between pulses"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Button { map.listen() } label: { largeLabel(LP.text("听最近一处", "Listen to nearest"), "speaker.wave.2.fill").foregroundStyle(.black) }
                .buttonStyle(.borderedProminent).accessibilityIdentifier("map.listen")
            HStack {
                ForEach(AcousticSector.allCases, id: \.self) { sector in
                    Button { map.listen(sector: sector) } label: {
                        Text(sector.title).frame(maxWidth: .infinity, minHeight: 44)
                    }.buttonStyle(.bordered).accessibilityLabel(LP.text("听手机\(sector.title)", "Listen \(sector.title.lowercased()) of phone"))
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack { detailButtons }
                VStack(alignment: .leading) { detailButtons }
            }
            if map.mode == .live {
                Toggle(LP.text("转动时自动听变化", "Listen for changes as you turn"), isOn: Binding(get: { map.automatic }, set: map.setAutomatic))
            }
            if !hideAnswers && !map.lastCue.isEmpty { Text(map.lastCue).font(.callout).accessibilityIdentifier("map.result") }
            Button { map.beginVoice(); voice = true } label: { largeLabel(LP.text("说指令", "Speak a command"), "mic") }
                .buttonStyle(.bordered)
        }
    }
}
