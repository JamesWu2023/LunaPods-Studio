import CoreMotion
import Foundation

/// Optional second IMU. When the iPhone is kept fixed to the torso, its stable
/// world-vertical yaw delta lets the processor remove body turns from AirPods
/// motion. Full cross-device quaternion composition is intentionally avoided.
final class DeviceMotionService {
    var onPose: ((RawBodyPose) -> Void)?
    var onState: ((BodyMotionState) -> Void)?

    private let manager = CMMotionManager()
    private let motionQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.example.LunaPods.body-motion"
        queue.qualityOfService = .userInteractive
        queue.maxConcurrentOperationCount = 1
        return queue
    }()
    private var started = false
    private var reportedTracking = false

    func start() {
        guard !started else { return }
        guard manager.isDeviceMotionAvailable else {
            onState?(.unavailable)
            return
        }
        started = true
        manager.deviceMotionUpdateInterval = 1.0 / 60.0
        manager.startDeviceMotionUpdates(
            using: .xArbitraryCorrectedZVertical,
            to: motionQueue
        ) { [weak self] motion, error in
            guard let self else { return }
            if let error {
                self.started = false
                self.reportedTracking = false
                self.onState?(.failed(error.localizedDescription))
                return
            }
            guard let motion else { return }
            if !self.reportedTracking {
                self.reportedTracking = true
                self.onState?(.tracking)
            }
            self.onPose?(
                RawBodyPose(
                    attitude: MotionQuaternion(
                        w: motion.attitude.quaternion.w,
                        x: motion.attitude.quaternion.x,
                        y: motion.attitude.quaternion.y,
                        z: motion.attitude.quaternion.z
                    ),
                    sensorTimestamp: motion.timestamp
                )
            )
        }
    }

    func stop() {
        guard started else { return }
        manager.stopDeviceMotionUpdates()
        started = false
        reportedTracking = false
        onState?(.idle)
    }
}
