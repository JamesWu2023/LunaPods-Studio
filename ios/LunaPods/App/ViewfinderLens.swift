import Foundation
import UIKit

@MainActor
final class ViewfinderLens: ObservableObject {
    @Published private(set) var feedback = ""
    @Published private(set) var busy = false
    private(set) var zoomRatio: Double?
    private var generation = UUID()
    private var scale = 1.0
    private var ended = false
    private var job: Task<Void, Never>?
    private var clear: Task<Void, Never>?

    func reset() {
        generation = UUID()
        job?.cancel(); clear?.cancel()
        busy = false; feedback = ""
    }

    private func show(_ text: String, for token: UUID) {
        feedback = text
        clear?.cancel()
        clear = Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if !Task.isCancelled, self.generation == token, !self.busy { self.feedback = "" }
        }
    }

    func pinch(_ state: UIGestureRecognizer.State, scale value: CGFloat, camera: TrackingViewModel, stream: UUID) {
        guard value.isFinite, value > 0 else { return }
        if state == .cancelled || state == .failed { reset(); return }
        if state != .began {
            guard busy, !ended else { return }
            scale = Double(value)
            ended = state == .ended
            return
        }
        guard !busy, camera.preview.id == stream else { return }
        let token = UUID()
        generation = token; scale = Double(value); ended = false; zoomRatio = nil; busy = true; feedback = "Reading zoom…"
        job = Task {
            @MainActor func check() throws {
                try Task.checkCancellation()
                guard self.generation == token, camera.preview.live, camera.preview.id == stream,
                      camera.lunaState == .connected, !camera.shot.running, camera.pendingPlayback == nil else { throw CancellationError() }
            }
            defer { if self.generation == token { self.busy = false } }
            do {
                try check()
                let modes = try await camera.cardRequest(8, LunaZoomProtocol.modeRequest())
                try check()
                guard let bank = LunaFilterProtocol.functionMode(from: modes) else { throw URLError(.unsupportedURL) }
                let get = LunaZoomProtocol.getRequest(functionMode: bank)
                let raw = try await camera.cardRequest(10, get)
                guard let start = LunaZoomProtocol.zoom(from: raw) else { throw URLError(.cannotParseResponse) }
                self.zoomRatio = 1
                var sent = start
                while true {
                    try check()
                    let final = self.ended
                    let target = (min(15, max(1, start * self.scale)) * 20).rounded() / 20
                    if abs(target - sent) >= 0.045, let body = LunaZoomProtocol.setRequest(target, functionMode: bank) {
                        let reply = try await camera.cardRequest(9, body)
                        try check()
                        guard LunaZoomProtocol.optionTypes(from: reply).contains(53) else { throw URLError(.badServerResponse) }
                        sent = target
                        self.zoomRatio = sent / start
                    }
                    self.feedback = String(format: "%.2g×", sent)
                    if final { break }
                    try await Task.sleep(nanoseconds: 130_000_000)
                }
                let actual = try await camera.cardRequest(10, get)
                try check()
                guard let zoom = LunaZoomProtocol.zoom(from: actual) else { throw URLError(.badServerResponse) }
                self.zoomRatio = zoom / start
                self.show(String(format: "%.2f×", zoom), for: token)
            } catch is CancellationError {
                if self.generation == token { self.feedback = "" }
            } catch {
                if self.generation == token { self.show("Camera zoom unavailable", for: token) }
            }
        }
    }
}
