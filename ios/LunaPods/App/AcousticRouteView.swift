import SwiftUI

struct AcousticRouteView: View {
    @StateObject private var trial = SpatialTrial(status: "")
    @State private var layout = BoxLayout.left
    @State private var blind = false
    @State private var guess: BoxLayout?
    @State private var blindLayout = BoxLayout.left

    var body: some View {
        let room = RouteRoom(blind ? blindLayout : layout)
        let points = room.waypoints() ?? []
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(LP.text("茶几后面的洗衣机", "Washing machine behind the coffee table")).font(.title2.bold())
                Text(LP.text("请坐着听。虚拟听者自动前进，一个声源在前方沿途经点连续移动。可以转头听，身体留在原地。", "Listen while seated. The virtual listener moves forward along the route as a sound source moves ahead. You can turn your head while keeping your body still."))
                Toggle(LP.text("随机盲听", "Randomized blind trial"), isOn: $blind).disabled(trial.phase != .idle)
                    .onChange(of: blind) { _ in reset() }
                if !blind {
                    Picker(LP.text("房间布置", "Room layout"), selection: $layout) {
                    ForEach(BoxLayout.allCases, id: \.self) { choice in
                        Text(choice.displayTitle).tag(choice).accessibilityIdentifier(choice.accessibilityID)
                    }
                }.pickerStyle(.segmented).accessibilityIdentifier("route.layout")
                    .onChange(of: layout) { _ in reset() }
                }
                if !blind || guess != nil {
                    RouteDiagram(room: room, points: points, frame: trial.routeFrame)
                    if points.isEmpty {
                        Text(LP.text("两侧通道都过窄，无法生成路线。", "Both side passages are too narrow to plan a route.")).accessibilityIdentifier("route.blocked")
                    } else {
                        Text(LP.text("起点 → \(points.count - 2) 个转弯点 → 洗衣机前", "Start → \(points.count - 2) turns → washing machine")).font(.subheadline)
                    }
                }
                if trial.phase == .idle {
                    if blind && trial.routeCompleted && guess == nil {
                        Text(LP.text("声音从茶几哪边绕过去？", "Which side did the sound go around the table? ")).font(.headline)
                        HStack {
                            Button(LP.text("从左边绕", "Went left")) { guess = .right }
                            Button(LP.text("从右边绕", "Went right")) { guess = .left }
                        }.buttonStyle(.bordered)
                    }
                    if let guess, blind {
                        Text(LP.text((guess == blindLayout ? "判断一致。" : "本轮方向听反了。") + (blindLayout == .left ? "轨迹从右侧绕过。" : "轨迹从左侧绕过。"), (guess == blindLayout ? "Correct. " : "That was the other way. ") + (blindLayout == .left ? "The route passed on the right." : "The route passed on the left.")))
                    }
                    Button(blind ? LP.text("播放随机轨迹", "Play random route") : LP.text("试听这条轨迹", "Play this route")) {
                        let selected: BoxLayout = blind ? (Bool.random() ? .left : .right) : layout
                        blindLayout = selected
                        guess = nil
                        if let path = RouteRoom(selected).waypoints(), let playback = RoutePlayback(path) {
                            trial.start(.route(playback))
                        }
                    }.buttonStyle(.borderedProminent).disabled(!blind && points.isEmpty)
                        .accessibilityIdentifier("route.play")
                } else {
                    Button(LP.text("停止试听", "Stop playback")) { trial.stop(LP.text("试听已停止。", "Playback stopped.")) }.buttonStyle(.bordered)
                }
                if !trial.status.isEmpty { Text(trial.status).accessibilityIdentifier("route.status") }
                Text(LP.text("示例房间只用于试听。地图使用预设家具位置，手机和相机尚未测量你所在的房间。", "This is a listening demo. The map uses preset furniture positions. Your phone and camera have not measured the room."))
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding().frame(maxWidth: 620, alignment: .leading)
        }
        .navigationTitle(LP.text("绕行轨迹试听", "Obstacle route listening test")).modifier(SpatialPlaybackLifecycle(trial: trial))
    }

    private func reset() {
        trial.stop("")
        guess = nil
    }
}

private struct RouteDiagram: View {
    let room: RouteRoom
    let points: [FloorPoint]
    let frame: RoutePlayback.Frame?

    var body: some View {
        Canvas { context, size in
            let scale = min((size.width - 16) / room.width, (size.height - 16) / room.length)
            func screen(_ p: FloorPoint) -> CGPoint {
                .init(x: size.width / 2 + p.x * scale, y: size.height - 8 - p.y * scale)
            }
            func dot(_ p: FloorPoint, _ color: Color, _ r: CGFloat) {
                let c = screen(p)
                context.fill(Path(ellipseIn: CGRect(x: c.x-r, y: c.y-r, width: r*2, height: r*2)), with: .color(color))
            }
            for item in room.objects {
                let a = screen(item.low), b = screen(item.high)
                context.fill(Path(CGRect(x: a.x, y: b.y, width: b.x-a.x, height: a.y-b.y)), with: .color(.gray.opacity(0.5)))
                context.draw(Text(AcousticRouteLabels.display(item.name)).font(.caption2), at: CGPoint(x: (a.x+b.x)/2, y: (a.y+b.y)/2))
            }
            if let start = points.first {
                var path = Path()
                path.move(to: screen(start))
                for p in points.dropFirst() { path.addLine(to: screen(p)); dot(p, .mint, 3) }
                context.stroke(path, with: .color(.mint), lineWidth: 2)
            }
            dot(frame?.listener ?? room.start, .white, 5)
            if let frame { dot(frame.beacon, .orange, 5) }
        }.frame(height: 240).background(.gray.opacity(0.10)).cornerRadius(10)
            .accessibilityLabel(LP.text("示例房间的路线图", "Route through the example room"))
            .accessibilityValue(points.count < 2 ? LP.text("没有可通行路线", "No passable route") : LP.text((points[1].x > 0 ? "从右侧绕过茶几，到达洗衣机前" : "从左侧绕过茶几，到达洗衣机前"), (points[1].x > 0 ? "Pass the table on the right to reach the washing machine" : "Pass the table on the left to reach the washing machine")))
    }
}

private enum AcousticRouteLabels {
    static func display(_ label: String) -> String {
        switch label {
        case "茶几": LP.text("茶几", "Coffee table")
        case "洗衣机": LP.text("洗衣机", "Washing machine")
        case "箱子": LP.text("箱子", "Box")
        default: label
        }
    }
}

private extension BoxLayout {
    var displayTitle: String {
        switch self {
        case .left: LP.text("箱子在左", "Box on left")
        case .right: LP.text("箱子在右", "Box on right")
        case .blocked: LP.text("两侧堵住", "Both sides blocked")
        }
    }

    var accessibilityID: String {
        switch self {
        case .left: "route.layout.left"
        case .right: "route.layout.right"
        case .blocked: "route.layout.blocked"
        }
    }
}
