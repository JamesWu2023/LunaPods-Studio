import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Vision

final class CameraTargetTracker: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    enum Event {
        case ready
        case snapshot(UUID, Data)
        case box(UUID, CGRect)
        case lost(UUID, String)
        case failed(String)
    }

    private struct IdentificationFrames {
        let id: UUID
        let capturedAt: TimeInterval
        var frames: [CGImage]
    }

    final class TrackingSequence {
        let id: UUID
        let handler = VNSequenceRequestHandler()
        let request: VNTrackObjectRequest

        init(id: UUID, bounds: CGRect) {
            self.id = id
            request = VNTrackObjectRequest(detectedObjectObservation: VNDetectedObjectObservation(boundingBox: bounds))
            request.trackingLevel = .fast
        }

        func track(_ image: CGImage) throws -> VNDetectedObjectObservation? {
            try handler.perform([request], on: image, orientation: .up)
            guard let observation = request.results?.first as? VNDetectedObjectObservation,
                  observation.confidence >= 0.45, !observation.boundingBox.isEmpty else { return nil }
            request.inputObservation = observation
            return observation
        }
    }

    let session = AVCaptureSession()
    private let worker = DispatchQueue(label: "com.example.LunaPods.camera-tracker", qos: .userInitiated)
    private let imageContext = CIContext(options: [.cacheIntermediates: false])
    private var onEvent: ((Event) -> Void)?
    private var configured = false
    private var requestedSnapshot: UUID?
    private var identification: IdentificationFrames?
    private var tracking: TrackingSequence?
    private var lastFrameAt: TimeInterval = 0

    func start(onEvent: @escaping (Event) -> Void) {
        worker.async {
            self.onEvent = onEvent
            guard self.configureIfNeeded() else {
                onEvent(.failed(LP.text("无法启动 iPhone 后摄。请在 iPhone 真机上检查相机权限。", "Could not start the iPhone rear camera. Check camera permissions on your iPhone.")))
                return
            }
            if !self.session.isRunning { self.session.startRunning() }
            onEvent(self.session.isRunning ? .ready : .failed(LP.text("相机启动失败，请重试。", "Camera failed to start. Please try again.")))
        }
    }

    func stop() {
        worker.async {
            self.onEvent = nil
            self.clearTargetLocked()
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    func requestSnapshot(id: UUID) {
        worker.async {
            self.clearTargetLocked()
            guard self.session.isRunning else {
                self.onEvent?(.lost(id, LP.text("相机已停止，请先重新打开相机。", "The camera is off. Turn it back on first.")))
                return
            }
            self.requestedSnapshot = id
            self.worker.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, self.requestedSnapshot == id else { return }
                self.requestedSnapshot = nil
                self.onEvent?(.lost(id, LP.text("相机没有返回画面，请重试。", "No camera frame received. Please try again.")))
            }
        }
    }

    func discardTarget() {
        worker.async { self.clearTargetLocked() }
    }

    func trackIdentifiedTarget(id: UUID, bounds: CGRect) {
        worker.async {
            guard let batch = self.identification, batch.id == id else { return }
            self.identification = nil
            guard ProcessInfo.processInfo.systemUptime - batch.capturedAt <= TargetVisionService.maximumWait else {
                self.onEvent?(.lost(id, LP.text("识别结果已过期，请重新拍一帧。", "The recognition result expired. Capture another frame.")))
                return
            }
            let sequence = TrackingSequence(id: id, bounds: bounds)
            do {
                var observation: VNDetectedObjectObservation?
                for frame in batch.frames {
                    guard let tracked = try sequence.track(frame) else {
                        self.onEvent?(.lost(id, LP.text("目标在等待识别时离开了画面，请重新拍一帧。", "The target left the frame while recognition was pending. Capture another frame.")))
                        return
                    }
                    observation = tracked
                }
                guard let observation else {
                    self.onEvent?(.lost(id, LP.text("无法定位目标，请重新拍一帧。", "Could not locate the target. Capture another frame.")))
                    return
                }
                self.tracking = sequence
                self.onEvent?(.box(id, observation.boundingBox))
            } catch {
                self.onEvent?(.lost(id, LP.text("本地跟踪启动失败，请重新拍一帧。", "Could not start local tracking. Capture another frame.")))
            }
        }
    }

    private func configureIfNeeded() -> Bool {
        if configured { return true }
        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: camera) else { return false }
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        guard session.canSetSessionPreset(.vga640x480), session.canAddInput(input) else { return false }
        session.sessionPreset = .vga640x480
        session.addInput(input)
        guard session.canAddOutput(output) else {
            session.removeInput(input)
            return false
        }
        session.addOutput(output)
        guard let connection = output.connection(with: .video), connection.isVideoOrientationSupported else {
            session.removeOutput(output)
            session.removeInput(input)
            return false
        }
        connection.videoOrientation = .portrait
        output.setSampleBufferDelegate(self, queue: worker)
        configured = true
        return true
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        let now = ProcessInfo.processInfo.systemUptime
        if let batch = identification, now - batch.capturedAt > TargetVisionService.maximumWait {
            identification = nil
            onEvent?(.lost(batch.id, LP.text("识别超时，请重新拍一帧。", "Recognition timed out. Capture another frame.")))
        }
        let minimumFrameInterval = identification == nil ? 0.10 : 0.14
        guard requestedSnapshot != nil || identification != nil || tracking != nil,
              now - lastFrameAt >= minimumFrameInterval,
              let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastFrameAt = now
        let image = CIImage(cvPixelBuffer: buffer)
        // Make an owned image; retaining camera buffers would exhaust the capture pool during cloud identification.
        guard let frame = imageContext.createCGImage(image, from: image.extent) else { return }
        if let id = requestedSnapshot {
            requestedSnapshot = nil
            guard let jpeg = Self.jpeg(from: frame) else {
                onEvent?(.lost(id, LP.text("当前画面无法编码，请重试。", "Could not encode the current frame. Please try again.")))
                return
            }
            identification = IdentificationFrames(id: id, capturedAt: now, frames: [frame])
            onEvent?(.snapshot(id, jpeg))
        } else if let frameCount = identification?.frames.count {
            if frameCount < 60 { identification?.frames.append(frame) }
        } else if let tracking {
            do {
                if let observation = try tracking.track(frame) {
                    onEvent?(.box(tracking.id, observation.boundingBox))
                    return
                }
            } catch {
                // Reset below so a broken sequence can be restarted with a fresh frame.
            }
            self.tracking = nil
            onEvent?(.lost(tracking.id, LP.text("目标丢失。重新对准后，再拍一帧识别。", "Target lost. Aim at it again and capture another frame.")))
        }
    }

    private func clearTargetLocked() {
        requestedSnapshot = nil
        identification = nil
        tracking = nil
        lastFrameAt = 0
    }

    static func jpeg(from frame: CGImage) -> Data? {
        guard let data = CFDataCreateMutable(nil, 0),
              let destination = CGImageDestinationCreateWithData(
                  data, UTType.jpeg.identifier as CFString, 1, nil
              ) else { return nil }
        let options = [kCGImageDestinationLossyCompressionQuality as String: 0.78] as CFDictionary
        CGImageDestinationAddImage(destination, frame, options)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
