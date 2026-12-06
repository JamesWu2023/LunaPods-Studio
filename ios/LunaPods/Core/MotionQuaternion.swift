import Foundation

/// Small, framework-independent quaternion used at the Core Motion boundary.
/// Keeping the math here makes relative-pose behavior deterministic and unit-testable.
struct MotionQuaternion: Equatable, Sendable {
    var w: Double
    var x: Double
    var y: Double
    var z: Double

    static let identity = MotionQuaternion(w: 1, x: 0, y: 0, z: 0)

    var normalized: MotionQuaternion {
        let magnitude = sqrt(w * w + x * x + y * y + z * z)
        guard magnitude > 1e-12 else { return .identity }
        return MotionQuaternion(
            w: w / magnitude,
            x: x / magnitude,
            y: y / magnitude,
            z: z / magnitude
        )
    }

    var inverse: MotionQuaternion {
        let squaredMagnitude = w * w + x * x + y * y + z * z
        guard squaredMagnitude > 1e-12 else { return .identity }
        return MotionQuaternion(
            w: w / squaredMagnitude,
            x: -x / squaredMagnitude,
            y: -y / squaredMagnitude,
            z: -z / squaredMagnitude
        )
    }

    static func * (lhs: MotionQuaternion, rhs: MotionQuaternion) -> MotionQuaternion {
        MotionQuaternion(
            w: lhs.w * rhs.w - lhs.x * rhs.x - lhs.y * rhs.y - lhs.z * rhs.z,
            x: lhs.w * rhs.x + lhs.x * rhs.w + lhs.y * rhs.z - lhs.z * rhs.y,
            y: lhs.w * rhs.y - lhs.x * rhs.z + lhs.y * rhs.w + lhs.z * rhs.x,
            z: lhs.w * rhs.z + lhs.x * rhs.y - lhs.y * rhs.x + lhs.z * rhs.w
        ).normalized
    }

    /// Rotation from this calibrated orientation to `current`, matching
    /// CMAttitude.multiply(byInverseOf:) semantics: current * reference^-1.
    func relativeRotation(to current: MotionQuaternion) -> MotionQuaternion {
        current * inverse
    }

    var eulerRadians: (yaw: Double, pitch: Double, roll: Double) {
        let q = normalized
        let roll = atan2(
            2 * (q.w * q.x + q.y * q.z),
            1 - 2 * (q.x * q.x + q.y * q.y)
        )
        let pitchTerm = min(1.0, max(-1.0, 2 * (q.w * q.y - q.z * q.x)))
        let pitch = asin(pitchTerm)
        let yaw = atan2(
            2 * (q.w * q.z + q.x * q.y),
            1 - 2 * (q.y * q.y + q.z * q.z)
        )
        return (yaw, pitch, roll)
    }

    static func fromEulerRadians(yaw: Double, pitch: Double, roll: Double) -> MotionQuaternion {
        let cy = cos(yaw * 0.5)
        let sy = sin(yaw * 0.5)
        let cp = cos(pitch * 0.5)
        let sp = sin(pitch * 0.5)
        let cr = cos(roll * 0.5)
        let sr = sin(roll * 0.5)
        return MotionQuaternion(
            w: cr * cp * cy + sr * sp * sy,
            x: sr * cp * cy - cr * sp * sy,
            y: cr * sp * cy + sr * cp * sy,
            z: cr * cp * sy - sr * sp * cy
        ).normalized
    }
}
