import CoreMotion
import Foundation

final class HeadphoneMotionService: NSObject, CMHeadphoneMotionManagerDelegate {
    var onPose: ((RawHeadPose) -> Void)?
    var onState: ((MotionState) -> Void)?

    private let manager = CMHeadphoneMotionManager()
    private var attemptBegan = 0.0
    private let motionQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "LunaPods.HeadMotion"
        queue.qualityOfService = .userInteractive
        queue.maxConcurrentOperationCount = 1
        return queue
    }()

    var startupMessage: String {
        switch CMHeadphoneMotionManager.authorizationStatus() {
        case .denied, .restricted: return "Motion access is off. Open Settings > Privacy & Security > Motion & Fitness and allow LunaPods."
        case .notDetermined: return "Allow Motion & Fitness access on the iPhone, then tap Head track."
        default: break
        }
        if !manager.isDeviceMotionAvailable { return "iOS hasn't found motion-capable headphones. Wear your AirPods and select them as this iPhone’s audio output." }
        return "iOS sees your AirPods but has not delivered a fresh head-motion sample. Tap Head track to retry."
    }

    // Retry only during acquisition. A running motor must stop on stale input.
    func refreshAcquisition() {
        guard started else { start(); return }
        guard !reportedTracking else { return }
        guard manager.isDeviceMotionAvailable else { return }
        if receivingMotion {
            guard ProcessInfo.processInfo.systemUptime - attemptBegan >= 2.0 else { return }
            generation = UUID()
            manager.stopDeviceMotionUpdates()
            receivingMotion = false
        }
        startMotionUpdates()
    }

    private var generation = UUID()
    private var started = false
    private var receivingMotion = false
    private var reportedTracking = false

    override init() {
        super.init()
        manager.delegate = self
    }

    func start() {
        guard !started else { return }
        started = true

        switch CMHeadphoneMotionManager.authorizationStatus() {
        case .denied, .restricted:
            started = false
            onState?(.denied)
            return
        case .authorized, .notDetermined:
            break
        @unknown default:
            break
        }

        manager.startConnectionStatusUpdates()
        if manager.isDeviceMotionAvailable {
            startMotionUpdates()
        } else {
            onState?(.waitingForAirPods)
        }
    }

    func stop() {
        guard started else { return }
        generation = UUID()
        manager.stopDeviceMotionUpdates()
        manager.stopConnectionStatusUpdates()
        receivingMotion = false
        reportedTracking = false
        started = false
        onState?(.idle)
    }

    private func startMotionUpdates() {
        guard started, !receivingMotion, manager.isDeviceMotionAvailable else { return }
        attemptBegan = ProcessInfo.processInfo.systemUptime
        receivingMotion = true
        let token = UUID()
        generation = token
        manager.startDeviceMotionUpdates(to: motionQueue) { [weak self] motion, error in
            if let error {
                let message = error.localizedDescription
                DispatchQueue.main.async {
                    guard let self, self.started, self.generation == token else { return }
                    self.generation = UUID()
                    self.manager.stopDeviceMotionUpdates()
                    self.receivingMotion = false
                    self.reportedTracking = false
                    self.onState?(.failed(message))
                }
                return
            }
            guard let motion else { return }
            let q = motion.attitude.quaternion
            let pose = RawHeadPose(attitude: MotionQuaternion(w: q.w, x: q.x, y: q.y, z: q.z),
                yawRadians: motion.attitude.yaw, pitchRadians: motion.attitude.pitch, rollRadians: motion.attitude.roll,
                yawRateRadiansPerSecond: motion.rotationRate.z, pitchRateRadiansPerSecond: motion.rotationRate.y,
                sensorTimestamp: motion.timestamp)
            DispatchQueue.main.async {
                guard let self, self.started, self.generation == token,
                      PoseFreshness.accepts(pose.sensorTimestamp, at: ProcessInfo.processInfo.systemUptime, maxAge: 0.25) else { return }
                if !self.reportedTracking { self.reportedTracking = true; self.onState?(.tracking) }
                self.onPose?(pose)
            }
        }
    }

    func headphoneMotionManagerDidConnect(_ manager: CMHeadphoneMotionManager) {
        DispatchQueue.main.async { self.startMotionUpdates() }
    }

    func headphoneMotionManagerDidDisconnect(_ manager: CMHeadphoneMotionManager) {
        DispatchQueue.main.async {
            guard self.started, !self.manager.isDeviceMotionAvailable else { return }
            self.generation = UUID()
            self.manager.stopDeviceMotionUpdates()
            self.receivingMotion = false
            self.reportedTracking = false
            self.onState?(.waitingForAirPods)
        }
    }
}
