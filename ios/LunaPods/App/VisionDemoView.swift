import AVFoundation
import Combine
import SwiftUI

@MainActor
private final class VisionDemoModel: ObservableObject {
    @Published private(set) var cameraReady = false
    @Published private(set) var startingCamera = false
    @Published private(set) var identifying = false
    @Published private(set) var status = LP.text("正在打开 iPhone 后摄…", "Opening the iPhone rear camera…")
    @Published private(set) var bounds: CGRect?
    @Published private(set) var label = ""

    let camera = CameraTargetTracker()
    private var previewID: UUID?
    private var targetID: UUID?
    private var pendingInput: (target: String, provider: CreativeProvider, key: String)?
    private var request: Task<Void, Never>?

    func startCamera() {
        guard previewID == nil else { return }
        let id = UUID()
        previewID = id
        startingCamera = true
        status = LP.text("正在打开 iPhone 后摄…", "Opening the iPhone rear camera…")
        Task { @MainActor [weak self] in
            let allowed = await AVCaptureDevice.requestAccess(for: .video)
            guard let self, self.previewID == id else { return }
            guard allowed else {
                self.stopCamera(status: LP.text("相机权限未开启。请在 iPhone 设置里允许 LunaPods 使用相机。", "Camera permission is off. Allow LunaPods to use the camera in iPhone Settings."))
                return
            }
            self.camera.start { [weak self] event in
                DispatchQueue.main.async {
                    guard let self, self.previewID == id else { return }
                    self.apply(event)
                }
            }
        }
    }

    func stopCamera(status: String = LP.text("相机已暂停", "Camera paused")) {
        previewID = nil
        cameraReady = false
        startingCamera = false
        resetTarget()
        camera.stop()
        self.status = status
    }

    func identify(target: String, provider: CreativeProvider, key: String) {
        guard cameraReady, !identifying else { return }
        let target = target.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty, provider == .codex || !key.isEmpty else { return }
        resetTarget()
        let id = UUID()
        targetID = id
        pendingInput = (String(target.prefix(200)), provider, key)
        identifying = true
        status = LP.text("正在拍一帧…", "Capturing a frame…")
        camera.requestSnapshot(id: id)
    }

    func cancelOrStopTracking() {
        resetTarget()
        status = LP.text("对准物体后，拍一帧识别。", "Aim at an object and capture a frame to identify it.")
    }

    private func resetTarget() {
        request?.cancel()
        request = nil
        identifying = false
        targetID = nil
        pendingInput = nil
        bounds = nil
        label = ""
        camera.discardTarget()
    }

    private func apply(_ event: CameraTargetTracker.Event) {
        switch event {
        case .ready:
            cameraReady = true
            startingCamera = false
            status = LP.text("对准物体后，拍一帧识别。", "Aim at an object and capture a frame to identify it.")
        case .failed(let message):
            stopCamera(status: message)
        case .snapshot(let id, let jpeg):
            guard targetID == id, let input = pendingInput else { return }
            pendingInput = nil
            status = LP.text("正在向所选服务发送这一帧…", "Sending this frame to the selected service…")
            request = Task { @MainActor [weak self] in
                do {
                    let match = try await TargetVisionService.identify(
                        image: jpeg, target: input.target, provider: input.provider, key: input.key
                    )
                    guard let self, self.targetID == id, !Task.isCancelled else { return }
                    self.request = nil
                    guard let box = match.visionBounds else {
                        self.resetTarget()
                        self.status = LP.text("这一帧没找到目标。重新对准后再拍。", "Target not found in this frame. Aim again and capture another.")
                        return
                    }
                    self.label = String(match.label.prefix(60))
                    self.status = LP.text("目标已识别，正在接续本地跟踪…", "Target identified. Starting local tracking…")
                    self.camera.trackIdentifiedTarget(id: id, bounds: box)
                } catch {
                    guard let self, self.targetID == id, !Task.isCancelled else { return }
                    self.resetTarget()
                    if error is TargetVisionService.Failure {
                        self.status = error.localizedDescription
                    } else {
                        self.status = error.localizedDescription
                    }
                }
            }
        case .box(let id, let box):
            guard targetID == id else { return }
            identifying = false
            bounds = box
            status = LP.text("正在本地跟踪 \(label)", "Tracking \(label) locally")
        case .lost(let id, let message):
            guard targetID == id else { return }
            resetTarget()
            status = message
        }
    }
}

@MainActor
struct VisionDemoView: View {
    private enum Field: Hashable { case target }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var model = VisionDemoModel()
    @StateObject private var studio = TravelStudio()
    @State private var target = ""
    @FocusState private var field: Field?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    preview
                    Text(model.status)
                        .font(.subheadline)
                        .accessibilityIdentifier("vision-status")

                    TextField(LP.text("要找的物体，例如蓝色水杯", "Object to find, e.g. blue mug"), text: $target)
                        .textFieldStyle(.roundedBorder)
                        .focused($field, equals: .target)
                        .accessibilityIdentifier("vision-target")
                    CreativeServicePicker(studio: studio)
                    Text(LP.text("只有点按识别时才会发送当前一帧到 DeepSeek 或已配对的 Codex 工作站。后续跟踪在此手机本地运行。", "One frame is sent to DeepSeek or the paired Codex workstation only when you tap Identify. Subsequent tracking runs locally on this phone."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    if model.cameraReady {
                        Button(LP.text("拍一帧并识别", "Capture and identify")) {
                            field = nil
                            model.identify(target: target, provider: studio.creativeProvider, key: studio.creativeKey)
                        }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.identifying ||
                                      target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                      !studio.creativeReady)
                            .accessibilityIdentifier("vision-identify")
                    } else if !model.startingCamera {
                        Button(LP.text("重启相机", "Restart camera")) { model.startCamera() }
                            .buttonStyle(.bordered)
                    }

                    if model.identifying || model.bounds != nil {
                        Button(model.identifying ? LP.text("取消识别", "Cancel recognition") : LP.text("停止跟踪", "Stop tracking")) { model.cancelOrStopTracking() }
                            .buttonStyle(.bordered)
                    }
                }
                .padding()
            }
            .navigationTitle(LP.text("视觉找物", "Visual object finder"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(LP.text("关闭", "Close")) { dismiss() }
                }
            }
        }
        .onAppear { if scenePhase == .active { model.startCamera() } }
        .onDisappear { model.stopCamera() }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                model.startCamera()
            } else {
                model.stopCamera()
            }
        }
        .onReceive(NotificationCenter.default.publisher(
            for: AVCaptureSession.runtimeErrorNotification, object: model.camera.session
        ).receive(on: DispatchQueue.main)) { _ in
            model.stopCamera(status: LP.text("相机运行中断，请重新启动。", "Camera was interrupted. Restart it to continue."))
        }
        .onReceive(NotificationCenter.default.publisher(
            for: AVCaptureSession.wasInterruptedNotification, object: model.camera.session
        ).receive(on: DispatchQueue.main)) { _ in
            model.stopCamera(status: LP.text("相机暂时无法使用，请重新启动。", "Camera is temporarily unavailable. Restart it to continue."))
        }
    }

    private var preview: some View {
        CameraPreview(session: model.camera.session, ready: model.cameraReady)
            .aspectRatio(3.0 / 4.0, contentMode: .fit)
            .frame(maxHeight: 380)
            .overlay {
                GeometryReader { geometry in
                    if let bounds = model.bounds {
                        let width = min(geometry.size.width, geometry.size.height * 0.75)
                        let height = width / 0.75
                        let centerX = (geometry.size.width - width) / 2 + bounds.midX * width
                        let centerY = (geometry.size.height - height) / 2 + (1 - bounds.midY) * height
                        RoundedRectangle(cornerRadius: 5)
                            .strokeBorder(.mint, lineWidth: 3)
                            .frame(width: bounds.width * width, height: bounds.height * height)
                            .position(x: centerX, y: centerY)
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .frame(maxWidth: .infinity)
    }
}

private struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let ready: Bool

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.backgroundColor = .black
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspect
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {
        if ready { view.orientPortrait() }
    }

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

        override func layoutSubviews() {
            super.layoutSubviews()
            orientPortrait()
        }

        func orientPortrait() {
            if let connection = previewLayer.connection, connection.isVideoOrientationSupported,
               connection.videoOrientation != .portrait {
                connection.videoOrientation = .portrait
            }
        }
    }
}
