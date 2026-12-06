import Foundation

/// Orbit a camera around a metric, phone-relative volume. x is right, y up, z forward.
struct AcousticSceneProjection {
    let size: CGSize
    private let right: SIMD3<Double>
    private let up: SIMD3<Double>
    private let towardEye: SIMD3<Double>
    private let pivot = SIMD3<Double>(0, 0, 1.8)
    private let radius = 6.2
    private let focal: Double
    struct Projected {
        let point: CGPoint
        let depth: Double
    }

    init(size: CGSize, yaw: Double, pitch: Double) {
        self.size = size
        let a = yaw * .pi / 180, b = pitch * .pi / 180
        right = .init(cos(a), 0, sin(a))
        up = .init(-sin(a)*sin(b), cos(b), cos(a)*sin(b))
        towardEye = .init(sin(a)*cos(b), sin(b), -cos(a)*cos(b))
        focal = min(Double(size.width) / 4.2, Double(size.height) / 2.8) * radius
    }

    func project(_ point: SIMD3<Float>) -> Projected? {
        guard point.x.isFinite, point.y.isFinite, point.z.isFinite,
              size.width > 0, size.height > 0 else { return nil }
        let q = SIMD3<Double>(Double(point.x), Double(point.y), Double(point.z)) - pivot
        func dot(_ basis: SIMD3<Double>) -> Double { q.x * basis.x + q.y * basis.y + q.z * basis.z }
        let depth = radius - dot(towardEye)
        guard depth.isFinite, depth > 0.15 else { return nil }
        let scale = focal / depth
        let screen = CGPoint(x: Double(size.width)*0.5 + dot(right)*scale,
                             y: Double(size.height)*0.48 - dot(up)*scale)
        return .init(point: screen, depth: depth)
    }

    static func valid(_ point: SIMD3<Float>) -> Bool {
        point.x.isFinite && point.y.isFinite && point.z.isFinite && point.z > 0
    }

    static func measurable(_ sample: AcousticSample) -> Bool {
        guard let point = sample.position, valid(point) else { return false }
        return (1...2).contains(sample.confidence) && AcousticMapFilter.allowedRange.contains(sample.meters)
            && (0..<1).contains(sample.x) && (0..<1).contains(sample.y)
    }

    static func audible(_ sample: AcousticSample, target: AcousticTarget) -> Bool {
        guard measurable(sample) else { return false }
        let cell = Int(sample.y * 12) * 18 + Int(sample.x * 18)
        return target.cells.contains(cell)
            && abs(sample.meters - target.meters) <= max(0.16, target.meters * 0.15)
            && (target.label == nil || sample.label == target.label)
    }
}

#if canImport(SwiftUI)
import SwiftUI

struct AcousticSceneView: View {
    let frame: AcousticInputFrame?
    let highlighted: AcousticSector?
    let playing: Bool
    let hidden: Bool
    var target: AcousticTarget? = nil

    @State private var yaw = 0.0
    @State private var pitch = 26.0
    @GestureState private var drag = CGSize.zero
    private let ink = Color(red: 0.53, green: 0.89, blue: 0.82)
    private let active = Color(red: 1, green: 0.76, blue: 0.37)
    private let subdued = Color(red: 0.58, green: 0.68, blue: 0.72)

    init(frame: AcousticInputFrame?, highlighted: AcousticSector?, playing: Bool, hidden: Bool,
         target: AcousticTarget? = nil) {
        self.frame = frame
        self.highlighted = highlighted
        self.playing = playing
        self.hidden = hidden
        self.target = target
    }

    private var audibleTarget: AcousticTarget? {
        guard playing, let target, highlighted == target.sector else { return nil }
        return target
    }

    private struct Scene {
        let samples: [AcousticSample]
        let outlines: [AcousticOutline]
        init(_ frame: AcousticInputFrame?) {
            samples = frame?.samples.filter(AcousticSceneProjection.measurable) ?? []
            outlines = frame?.outlines.filter {
                (3...192).contains($0.positions.count) && $0.positions.count == $0.vertices.count
                    && $0.positions.allSatisfy(AcousticSceneProjection.valid)
            } ?? []
        }
    }

    @ViewBuilder
    var body: some View {
        if !hidden {
            let scene = Scene(frame)
            VStack(alignment: .leading, spacing: 6) {
                if scene.samples.isEmpty && scene.outlines.isEmpty {
                    Label(LP.text("等待三维测量", "Waiting for 3D scan"), systemImage: "viewfinder")
                        .font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 112)
                        .accessibilityIdentifier("map.scene.empty")
                } else {
                    Canvas { context, size in
                        let camera = AcousticSceneProjection(size: size, yaw: currentYaw, pitch: currentPitch)
                        draw(scene, in: context, camera: camera)
                    }
                    .frame(minHeight: 120, idealHeight: 225, maxHeight: 280)
                    .background(Color(red: 0.035, green: 0.068, blue: 0.080))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 8).updating($drag) { value, state, _ in
                        state = value.translation
                    }.onEnded { value in
                        yaw = clampYaw(yaw + Double(value.translation.width) * 0.36)
                        pitch = clampPitch(pitch - Double(value.translation.height) * 0.26)
                    })
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(LP.text("手机相对三维模型", "3D model relative to phone"))
                    .accessibilityValue(summary(scene))
                    .accessibilityIdentifier("map.scene")

                    ViewThatFits(in: .horizontal) {
                        HStack { gridLegend; Spacer(); rotationControls }
                        VStack(alignment: .leading, spacing: 0) { gridLegend; rotationControls }
                    }
                }
            }
        }
    }

    private var gridLegend: some View {
        Text(LP.text("参考网格 · 1 米", "Reference grid · 1 m")).font(.caption).foregroundStyle(.secondary)
    }

    private var rotationControls: some View {
        HStack(spacing: 2) {
            Button { yaw = clampYaw(yaw - 20) } label: { control("rotate.left") }
                .accessibilityLabel(LP.text("向左旋转模型", "Rotate model left"))
            Button { yaw = 0; pitch = 26 } label: { control("scope") }
                .accessibilityLabel(LP.text("复位至手机后方视角", "Reset to view from behind phone")).accessibilityIdentifier("map.scene.reset")
            Button { yaw = clampYaw(yaw + 20) } label: { control("rotate.right") }
                .accessibilityLabel(LP.text("向右旋转模型", "Rotate model right"))
        }.buttonStyle(.plain)
    }

    private func control(_ icon: String) -> some View {
        Image(systemName: icon).frame(width: 44, height: 44)
    }

    private var currentYaw: Double { clampYaw(yaw + Double(drag.width) * 0.36) }
    private var currentPitch: Double { clampPitch(pitch - Double(drag.height) * 0.26) }
    private func clampYaw(_ value: Double) -> Double { min(70, max(-70, value)) }
    private func clampPitch(_ value: Double) -> Double { min(65, max(5, value)) }

    private func summary(_ scene: Scene) -> String {
        let geometry = LP.text("当前有\(scene.samples.count)个深度点，\(scene.outlines.count)个平面轮廓。", "\(scene.samples.count) depth points and \(scene.outlines.count) plane outlines.")
        if let selected = audibleTarget { return geometry + LP.text("正在播放，", " Playing: ") + selected.phrase }
        return geometry
    }

    private func draw(_ scene: Scene, in context: GraphicsContext, camera: AcousticSceneProjection) {
        func line(_ a: SIMD3<Float>, _ b: SIMD3<Float>, color: Color, width: CGFloat = 1) {
            guard let start = camera.project(a)?.point, let end = camera.project(b)?.point else { return }
            var path = Path()
            path.move(to: start)
            path.addLine(to: end)
            context.stroke(path, with: .color(color), lineWidth: width)
        }
        func mark(_ text: String, at p: SIMD3<Float>) {
            guard var at = camera.project(p)?.point else { return }
            at.y += 11
            context.draw(Text(verbatim: text).font(.caption2).foregroundColor(subdued), at: at)
        }
        // The grid is at camera height and measures metres. It does not estimate a floor.
        let grid = subdued.opacity(0.23)
        for x in -2...2 { line(.init(Float(x),0,0), .init(Float(x),0,4), color: grid) }
        for z in 0...4 { line(.init(-2,0,Float(z)), .init(2,0,Float(z)), color: grid) }

        let selected = audibleTarget
        let selectedRing = selected.flatMap { frame?.outline(for: $0) }
        for ring in scene.outlines {
            let projected = ring.positions.compactMap { camera.project($0)?.point }
            guard projected.count == ring.positions.count, let start = projected.first else { continue }
            let matches = selectedRing == ring.vertices
            var path = Path()
            path.move(to: start)
            for p in projected.dropFirst() { path.addLine(to: p) }
            path.closeSubpath()
            context.stroke(path, with: .color(matches ? active : ink.opacity(0.62)), lineWidth: matches ? 2.4 : 1.2)
        }
        let points = scene.samples.compactMap { sample -> (AcousticSceneProjection.Projected, AcousticSample)? in
            guard let p = sample.position, let projected = camera.project(p) else { return nil }
            return (projected, sample)
        }.sorted { $0.0.depth > $1.0.depth }
        for (projected, sample) in points {
            let matches = selected.map { AcousticSceneProjection.audible(sample, target: $0) } ?? false
            let radius: CGFloat = matches ? 3 : (sample.confidence == 2 ? 1.7 : 1.1)
            let at = projected.point
            let box = CGRect(x: at.x-radius, y: at.y-radius, width: 2*radius, height: 2*radius)
            context.fill(Path(ellipseIn: box), with: .color(matches ? active : ink.opacity(sample.confidence == 2 ? 0.9 : 0.5)))
        }
        line(.init(-0.13,0,0), .init(0,0,0.28), color: .white, width: 2)
        line(.init(0,0,0.28), .init(0.13,0,0), color: .white, width: 2)
        line(.init(0.13,0,0), .init(-0.13,0,0), color: .white, width: 2)
        mark(LP.text("手机", "Phone"), at: .zero)
        mark(LP.text("左", "Left"), at: .init(-1,0,0))
        mark(LP.text("右", "Right"), at: .init(1,0,0))
    }
}
#endif
