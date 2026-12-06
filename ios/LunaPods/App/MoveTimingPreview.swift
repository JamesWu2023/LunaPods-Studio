import SwiftUI

struct MoveTimingPreview: View {
    let frames: [ClipKeyframe]
    @State private var began: Date?
    @State private var scrub = 0.0
    private var duration: Double { frames.last?.time ?? 1 }

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.10, paused: began == nil)) { clock in
            let time = began.map { min(duration, max(0, clock.date.timeIntervalSince($0))) } ?? scrub
            let point = pose(at: time)
            let zoom = zoom(at: time)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Button {
                        if began == nil || time >= duration { scrub = 0; began = Date() }
                        else { scrub = time; began = nil }
                    } label: {
                        Label(began == nil || time >= duration ? LP.text("预演节奏", "Preview timing") : LP.text("暂停", "Pause"),
                              systemImage: began == nil || time >= duration ? "play.fill" : "pause.fill")
                    }.buttonStyle(.borderless)
                    Spacer()
                    Text(String(format: "%.1f / %.1f s", time, duration)).monospacedDigit()
                }
                Slider(value: Binding(get: { time }, set: { began = nil; scrub = $0 }), in: 0...max(0.01, duration))
                Text(String(format: LP.text("水平 %+.1f°　俯仰 %+.1f°", "Pan %+.1f°    Tilt %+.1f°"), point.yaw, point.pitch))
                    .font(.caption.monospacedDigit())
                if let zoom {
                    zoomChart(at: time)
                    Text(String(format: LP.text("变焦 %.1f×", "Zoom %.1fx"), zoom)).font(.caption.monospacedDigit())
                }
            }
            .onChange(of: time >= duration) { atEnd in
                if atEnd && began != nil { scrub = duration; began = nil }
            }
        }
        .onChange(of: frames) { _ in began = nil; scrub = 0 }
    }

    private func zoomChart(at time: Double) -> some View {
        Canvas { context, size in
            let ratios = (0...72).compactMap { zoom(at: duration * Double($0) / 72) }
            guard ratios.count == 73, let minRatio = ratios.min(), let maxRatio = ratios.max(), duration > 0 else { return }
            let inset = 4.0
            let width = max(0, size.width - 2 * inset)
            let height = max(0, size.height - 2 * inset)
            func point(_ fraction: Double, _ ratio: Double) -> CGPoint {
                CGPoint(x: inset + width * fraction, y: inset + height * (1 - (ratio - minRatio) / max(0.1, maxRatio - minRatio)))
            }
            var path = Path()
            path.move(to: point(0, ratios[0]))
            for i in 1..<ratios.count { path.addLine(to: point(Double(i)/72, ratios[i])) }
            context.stroke(path, with: .color(.accentColor), lineWidth: 2)
            let progress = min(1, max(0, time / duration))
            let current = point(progress, zoom(at: time) ?? ratios[0])
            context.fill(Path(ellipseIn: CGRect(x: current.x - 4, y: current.y - 4, width: 8, height: 8)), with: .color(.primary))
        }
        .frame(height: 54)
        .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
        .accessibilityHidden(true)
    }

    private func pose(at t: Double) -> (yaw: Double, pitch: Double) {
        guard let last = frames.last else { return (0, 0) }
        for (a,b) in zip(frames, frames.dropFirst()) where t >= a.time && t < b.time {
            let u = (t-a.time)/(b.time-a.time)
            return (a.yaw + u*(b.yaw-a.yaw), a.pitch + u*(b.pitch-a.pitch))
        }
        return (last.yaw, last.pitch)
    }

    private func zoom(at t: Double) -> Double? {
        guard let first = frames.first, let start = first.zoom, let last = frames.last, let end = last.zoom else { return nil }
        if let easing = first.zoomEasing {
            let lastDifferent = frames.lastIndex { $0.zoom.map { abs($0 - end) >= 0.05 } ?? false }
            let rampEnd = lastDifferent.flatMap { $0 + 1 < frames.count ? frames[$0 + 1].time : nil } ?? duration
            if t >= rampEnd { return end }
            return start + (end - start) * easing.value(at: t / rampEnd)
        }
        for (a,b) in zip(frames, frames.dropFirst()) where t >= a.time && t < b.time {
            guard let start = a.zoom, let end = b.zoom else { return nil }
            let u = (t-a.time)/(b.time-a.time)
            return start + (end-start) * (b.zoomEasing?.value(at: u) ?? u)
        }
        return end
    }
}

