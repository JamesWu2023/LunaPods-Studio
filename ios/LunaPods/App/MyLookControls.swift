import AVFoundation
import SwiftUI

enum MyLookCompareMode: String, CaseIterable, Hashable {
    case hold, split
    var label: String {
        self == .hold ? LP.text("按住看原画", "Hold for original") : LP.text("拖动分屏", "Drag to compare")
    }
}

struct MyLookCompareButton: View {
    @ObservedObject var look: MyLookPreview
    @GestureState private var pressed = false

    var body: some View {
        Group {
            if look.compareMode == .split {
                Button { look.toggleSplit() } label: { icon }
                    .buttonStyle(.plain)
            } else {
                icon
                    .gesture(DragGesture(minimumDistance: 0).updating($pressed) { _, state, _ in state = true })
                    .onChange(of: pressed) { look.compare($0) }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { look.compare(!look.bypass) }
            }
        }
        .accessibilityIdentifier("myLook.compare")
        .accessibilityLabel(look.compareMode.label)
        .accessibilityAddTraits(look.bypass || look.splitPosition != nil ? .isSelected : [])
        .onDisappear { look.endCompare() }
    }

    private var icon: some View {
        Image(systemName: look.compareMode == .hold ? "square.on.square" : "rectangle.split.2x1")
            .font(.system(size: 17, weight: .medium))
            .frame(width: 44, height: 44)
            .background(.black.opacity(0.5), in: Circle())
            .contentShape(Rectangle())
    }
}

struct MyLookSplitHandle: View {
    @ObservedObject var look: MyLookPreview
    let aspect: CGFloat
    let fill: Bool

    var body: some View {
        GeometryReader { geo in
            if let position = look.splitPosition {
                let canvas = CGRect(origin: .zero, size: geo.size)
                let area = fill ? canvas : AVMakeRect(aspectRatio: CGSize(width: max(aspect, 0.01), height: 1), insideRect: canvas)
                let x = geo.size.width * position
                Rectangle().fill(.white.opacity(0.9)).frame(width: 1, height: area.height)
                    .position(x: x, y: area.midY).allowsHitTesting(false)
                Image(systemName: "chevron.left.chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 36, height: 32)
                    .background(.black.opacity(0.72), in: Capsule())
                    .overlay { Capsule().strokeBorder(.white.opacity(0.35)) }
                    .frame(width: 48, height: 48).contentShape(Rectangle())
                    .position(x: x, y: area.midY)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("look.split")).onChanged { drag in
                        look.setSplit(drag.location.x / max(1, geo.size.width))
                    })
                    .accessibilityLabel(LP.text("原画对比分界", "Original comparison divider"))
                    .accessibilityValue(Text("\(Int(position * 100))%"))
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: look.setSplit(position + 0.10)
                        case .decrement: look.setSplit(position - 0.10)
                        @unknown default: break
                        }
                    }
                HStack {
                    Text(LP.text("原画", "Original"))
                    Spacer()
                    Text("My Look")
                }.font(.caption2.weight(.medium)).padding(.horizontal, 18)
                 .frame(width: max(1, area.width), alignment: .center)
                 .position(x: area.midX, y: min(area.maxY - 12, geo.size.height - 86))
                 .shadow(color: .black, radius: 3).allowsHitTesting(false).accessibilityHidden(true)
            }
        }.coordinateSpace(name: "look.split")
    }
}

struct ViewfinderWaitDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: reduceMotion)) { context in
            HStack(spacing: 4) {
                ForEach(0..<3) { index in
                    Circle().fill(.white.opacity(0.9)).frame(width: 4, height: 4)
                        .offset(y: reduceMotion ? 0 : CGFloat(2.2 * sin(context.date.timeIntervalSinceReferenceDate * 8 - Double(index) * 1.05)))
                }
            }.frame(width: 28, height: 19)
        }
        .accessibilityLabel(LP.text("正在处理", "Processing request"))
    }
}

struct MyLookControls: View {
    @ObservedObject var look: MyLookPreview
    let takePhoto: () -> Void
    @State private var expanded = false
    @State private var fineTune = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Button {
                    if !look.enabled { look.enable(true); expanded = true }
                    else { expanded.toggle() }
                } label: {
                    Label(look.draftID != nil && !look.remembered ? "My Look Draft" : "My Look",
                          systemImage: "camera.filters")
                        .font(.caption.weight(.semibold))
                }
                .accessibilityIdentifier("myLook.open")

            }
            if expanded && look.enabled {
                control("Strength", \.strength, range: 0...1, readout: percent)
                DisclosureGroup("Fine tune", isExpanded: $fineTune) {
                    VStack(spacing: 6) {
                        control("Brightness", \.brightness, range: -1...1) { String(format: "%+.2f EV", $0) }
                        control("Contrast", \.contrast, range: -0.6...0.6) { String(format: "%+d%%", Int(($0 * 100).rounded())) }
                        control("Fade", \.fade, range: 0...1, readout: percent)
                        control("Background mute", \.muteBackground, range: 0...1, readout: percent)
                    }
                    .padding(.top, 5)
                }
                .font(.caption)
                options
                if !look.hint.isEmpty { Text(look.hint).font(.caption2) }
                if !look.lastLatency.isEmpty { Text(look.lastLatency).font(.caption2).monospacedDigit() }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: expanded && look.enabled ? 308 : nil, alignment: .leading)
        .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 14))
        .foregroundStyle(.white)
        .onChange(of: look.draftID) { id in
            if id != nil { expanded = true }
        }
    }

    private var options: some View {
        HStack {
            Menu {
                Button("Automatic scene & framing") { look.setAuto(true) }
                Section("Scene") {
                    ForEach(LookScene.allCases, id: \.self) { scene in
                        Button(scene.rawValue) { look.choose(.init(scene: scene, scale: look.scope.scale)) }
                    }
                }
                Section("Framing") {
                    ForEach(LookScale.allCases, id: \.self) { scale in
                        Button(scale.rawValue) { look.choose(.init(scene: look.scope.scene, scale: scale)) }
                    }
                }
            } label: {
                Label((look.automatic && look.draftID == nil ? "Auto · " : "") +
                      look.scope.scene.rawValue + " · " + look.scope.scale.rawValue, systemImage: "chevron.down")
            }
            Spacer()
            Button(look.remembered ? "Remembered" : "Remember look") { look.remember() }
                .disabled(look.remembered)
            Menu {
                Section(LP.text("原画对比", "Compare original")) {
                    Picker(LP.text("对比方式", "Comparison mode"), selection: Binding(
                        get: { look.compareMode }, set: { look.setCompareMode($0) }
                    )) {
                        ForEach(MyLookCompareMode.allCases, id: \.self) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                }
                Button("Warmer") { var p = look.values; p.warmth = min(1, p.warmth + 0.25); look.update(p) }
                Button("Cooler") { var p = look.values; p.warmth = max(-1, p.warmth - 0.25); look.update(p) }
                Button("More vivid") { var p = look.values; p.colour = min(1, p.colour + 0.25); look.update(p) }
                Button("Less vivid") { var p = look.values; p.colour = max(-1, p.colour - 0.25); look.update(p) }
                if !look.namedLooks.isEmpty {
                    Section(LP.text("已保存的滤镜", "Saved looks")) {
                        ForEach(look.namedLooks) { choice in
                            Button(choice.name) { look.useNamedLook(choice) }
                        }
                    }
                }
                if !look.learnedLooks.isEmpty {
                    Section(LP.text("学到的滤镜", "Learned looks")) {
                        ForEach(Array(look.learnedLooks.enumerated()), id: \.element.id) { index, choice in
                            Button(LP.text("我的滤镜 \(index + 1)", "My Look \(index + 1)")) { look.useLearnedLook(choice) }
                        }
                    }
                }
                Button("Edit from original") { look.startFromOriginal() }
                Button("Teach Auto from this shot") { look.teachAuto() }
                Button("Keep original for this shot") { look.useOriginal() }
                Button("Remember original for these shots") { look.useOriginal(); look.remember() }
                Button("Forget this preference") { look.forget() }
                Button("Take photo with this look", action: takePhoto)
                Button("Turn My Look off") { look.enable(false); expanded = false }
            } label: {
                Image(systemName: "ellipsis.circle").font(.title3)
            }
            .accessibilityLabel("My Look options")
        }
        .font(.caption)
    }

    private func percent(_ value: Double) -> String {
        "\(Int((value * 100).rounded()))%"
    }

    private func control(_ label: String, _ path: WritableKeyPath<MyLookValues, Double>,
                         range: ClosedRange<Double>, readout: (Double) -> String) -> some View {
        let current = readout(look.values[keyPath: path])
        return HStack {
            Text(label).font(.caption).frame(width: 94, alignment: .leading)
            Slider(value: Binding(get: { look.values[keyPath: path] }, set: { value in
                var next = look.values
                next[keyPath: path] = value
                look.update(next)
            }), in: range, step: 0.01)
            .accessibilityLabel(label)
            .accessibilityValue(Text(current))
            Text(current).monospacedDigit().font(.caption2).frame(width: 59, alignment: .trailing)
        }
    }
}
