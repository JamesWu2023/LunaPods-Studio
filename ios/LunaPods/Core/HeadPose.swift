import Foundation

struct RawHeadPose: Sendable {
    let attitude: MotionQuaternion
    let yawRadians: Double
    let pitchRadians: Double
    let rollRadians: Double
    let yawRateRadiansPerSecond: Double
    let pitchRateRadiansPerSecond: Double
    let sensorTimestamp: TimeInterval

    init(
        attitude: MotionQuaternion,
        yawRadians: Double,
        pitchRadians: Double,
        rollRadians: Double,
        yawRateRadiansPerSecond: Double,
        pitchRateRadiansPerSecond: Double,
        sensorTimestamp: TimeInterval
    ) {
        self.attitude = attitude.normalized
        self.yawRadians = yawRadians
        self.pitchRadians = pitchRadians
        self.rollRadians = rollRadians
        self.yawRateRadiansPerSecond = yawRateRadiansPerSecond
        self.pitchRateRadiansPerSecond = pitchRateRadiansPerSecond
        self.sensorTimestamp = sensorTimestamp
    }

    init(
        yawRadians: Double,
        pitchRadians: Double,
        rollRadians: Double = 0,
        sensorTimestamp: TimeInterval
    ) {
        let attitude = MotionQuaternion.fromEulerRadians(
            yaw: yawRadians,
            pitch: pitchRadians,
            roll: rollRadians
        )
        self.attitude = attitude
        self.yawRadians = yawRadians
        self.pitchRadians = pitchRadians
        self.rollRadians = rollRadians
        self.yawRateRadiansPerSecond = 0
        self.pitchRateRadiansPerSecond = 0
        self.sensorTimestamp = sensorTimestamp
    }
}

struct RawBodyPose: Sendable {
    let attitude: MotionQuaternion
    let sensorTimestamp: TimeInterval
}

struct HeadPose: Equatable, Sendable {
    var yawDeg: Double = 0
    var pitchDeg: Double = 0
    var rollDeg: Double = 0
    var yawRateDegPerSecond: Double = 0
    var pitchRateDegPerSecond: Double = 0
    var yawAccelerationDegPerSecondSquared: Double = 0
    var pitchAccelerationDegPerSecondSquared: Double = 0
    /// Core Motion uses seconds since boot, the same monotonic clock as
    /// ProcessInfo.systemUptime. Keeping it lets the transport predict from
    /// actual sensor age instead of only measuring queue-delivery time.
    var sensorTimestamp: TimeInterval = 0

    func forLunaMotor(screenPanReversed: Bool) -> HeadPose {
        // Headphone yaw is positive around +Z (turn left). Luna's forward
        // view uses positive horizontal motor commands for a turn right.
        guard !screenPanReversed else { return self }
        var motor = self
        motor.yawDeg = -yawDeg
        motor.yawRateDegPerSecond = -yawRateDegPerSecond
        motor.yawAccelerationDegPerSecondSquared = -yawAccelerationDegPerSecondSquared
        return motor
    }
}

struct PosePacket: Encodable, Sendable {
    let v = 1
    let type = "pose"
    let seq: UInt64
    let sentAtMs: Double
    let yawDeg: Double
    let pitchDeg: Double
    let rollDeg: Double
}

struct ControlPacket: Encodable, Sendable {
    let v = 1
    let type: String
}

struct HelloPacket: Encodable, Sendable {
    let v = 1
    let type = "hello"
    let client = "LunaPods iOS 0.8.2"
}

enum ControlTarget: String, CaseIterable, Identifiable {
    case lunaDirect
    case computerBridge

    var id: String { rawValue }

    var label: String {
        switch self {
        case .lunaDirect: "Direct to Luna"
        case .computerBridge: "Computer bridge"
        }
    }
}

enum MotionState: Equatable {
    case idle
    case waitingForAirPods
    case tracking
    case unavailable
    case denied
    case failed(String)

    var label: String {
        switch self {
        case .idle: "Motion reader off"
        case .waitingForAirPods: "Waiting for headphone motion"
        case .tracking: "Receiving head motion"
        case .unavailable: "Head motion unavailable"
        case .denied: "Motion permission denied"
        case .failed(let message): "Motion error: \(message)"
        }
    }
}

enum BridgeState: Equatable {
    case disconnected
    case connecting
    case connected
    case failed(String)

    var label: String {
        switch self {
        case .disconnected: "Disconnected"
        case .connecting: "Connecting"
        case .connected: "Bridge connected"
        case .failed(let message): "Connection failed: \(message)"
        }
    }
}

enum LunaConnectionState: Equatable {
    case disconnected
    case connecting
    case connected
    case failed(String)

    var label: String {
        switch self {
        case .disconnected: "Disconnected"
        case .connecting: "Connecting"
        case .connected: "Connected to Luna"
        case .failed(let message): "Connection failed: \(message)"
        }
    }
}

struct LunaControlMetrics: Equatable, Sendable {
    var gimbalAckTimeouts = 0
    var gimbalRecoveries = 0
    var pathChecks = 0
    var acknowledgedCommands = 0
    var limitStops = 0
    var automaticRecenters = 0
    var panLimitActive = false
    var tiltLimitActive = false
    var adaptivePanDeadbandDeg = 1.5
    var adaptiveTiltDeadbandDeg = 1.5
    var panIntentConfidence = 0.0
    var tiltIntentConfidence = 0.0
    var roundTripMilliseconds = 0.0
    var previewLink = "Wi-Fi TCP not connected"
    var previewAges = ""
    var statusReplyTimeouts = 0
    var effectiveCommandRateHz = 0.0
    var predictedLeadMilliseconds = 0.0
    var estimatedOpenLoopUncertaintyDeg = 0.0
}

enum BodyReferenceMode: String, CaseIterable, Identifiable {
    case headOnly
    case phoneRelative

    var id: String { rawValue }

    var label: String {
        switch self {
        case .headOnly: "AirPods only"
        case .phoneRelative: "Chest-mounted iPhone"
        }
    }
}

enum BodyMotionState: Equatable {
    case idle
    case tracking
    case unavailable
    case failed(String)

    var label: String {
        switch self {
        case .idle: "Off"
        case .tracking: "Receiving iPhone motion"
        case .unavailable: "iPhone motion unavailable"
        case .failed(let message): "iPhone motion error: \(message)"
        }
    }
}
