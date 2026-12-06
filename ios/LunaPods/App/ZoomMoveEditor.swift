import SwiftUI

struct ZoomMoveEditor: View {
    @Binding var frames: [ClipKeyframe]
    @State private var enabled = false
    @State private var startZoom = 1.0
    @State private var endZoom = 3.0
    @State private var easing: ZoomEasing = .linear

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(LP.text("加入机内变焦", "Include in-camera zoom"), isOn: Binding(
                get: { enabled }, set: {
                    if !$0 && isZoomOnly { return }
                    enabled = $0; apply()
                }))
            if enabled {
                HStack {
                    Text(LP.text("起点", "Start"))
                    Slider(value: Binding(get: { startZoom }, set: { startZoom = $0; clampEndpoints(changedStart: true); apply() }), in: 1...15, step: 0.1)
                    Text(String(format: "%.1fx", startZoom)).monospacedDigit().frame(width: 45, alignment: .trailing)
                }
                HStack {
                    Text(LP.text("终点", "End"))
                    Slider(value: Binding(get: { endZoom }, set: { endZoom = $0; clampEndpoints(changedStart: false); apply() }), in: 1...15, step: 0.1)
                    Text(String(format: "%.1fx", endZoom)).monospacedDigit().frame(width: 45, alignment: .trailing)
                }
                Picker(LP.text("变焦节奏", "Zoom easing"), selection: Binding(
                    get: { easing }, set: { easing = $0; apply() })) {
                    ForEach(ZoomEasing.allCases) { value in Text(value.label).tag(value) }
                }
                .pickerStyle(.menu)
                Text(LP.text("相机使用原生变焦缓动；每段最多 6 倍/秒。", "The camera applies its native zoom ramp; the timeline is limited to 6x per second."))
                    .font(.caption).foregroundStyle(.secondary)
                if isZoomOnly {
                    Text(LP.text("纯变焦预演需要保留变焦通道。", "This pure-zoom move needs its zoom channel."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .onAppear {
            syncFromFrames()
        }
        .onChange(of: frames) { _ in
            syncFromFrames()
        }
    }

    private func syncFromFrames() {
        guard let first = frames.first, let last = frames.last else { return }
        if let a = first.zoom, let b = last.zoom {
            enabled = true; startZoom = a; endZoom = b; easing = first.zoomEasing ?? .linear
        } else {
            enabled = false; startZoom = 1; endZoom = 3; easing = .linear
        }
    }

    private func apply() {
        guard frames.count >= 2 else { return }
        guard enabled else {
            frames = frames.map { ClipKeyframe(time: $0.time, yaw: $0.yaw, pitch: $0.pitch) }
            return
        }
        let duration = frames.last!.time
        guard duration > 0 else { return }
        frames = frames.enumerated().map { index, frame in
            let progress = min(1, max(0, frame.time / duration))
            let zoom = startZoom + (endZoom - startZoom) * easing.value(at: progress)
            return ClipKeyframe(time: frame.time, yaw: frame.yaw, pitch: frame.pitch,
                                zoom: zoom, zoomEasing: index == 0 ? easing : nil)
        }
    }

    private func clampEndpoints(changedStart: Bool) {
        let maxDelta = min(14, max(1, frames.last?.time ?? 1) * 6)
        if changedStart {
            endZoom = min(15, max(max(1, startZoom - maxDelta), min(15, min(startZoom + maxDelta, endZoom))))
            if abs(endZoom - startZoom) < 0.05 { endZoom = startZoom < 15 ? min(15, startZoom + 0.1) : max(1, startZoom - 0.1) }
        } else {
            startZoom = min(15, max(max(1, endZoom - maxDelta), min(15, min(endZoom + maxDelta, startZoom))))
            if abs(endZoom - startZoom) < 0.05 { startZoom = endZoom > 1 ? max(1, endZoom - 0.1) : min(15, endZoom + 0.1) }
        }
    }

    private var isZoomOnly: Bool {
        guard frames.contains(where: { $0.zoom != nil }) else { return false }
        return !zip(frames, frames.dropFirst()).contains {
            abs($0.1.yaw - $0.0.yaw) > 0.05 || abs($0.1.pitch - $0.0.pitch) > 0.05
        }
    }
}
