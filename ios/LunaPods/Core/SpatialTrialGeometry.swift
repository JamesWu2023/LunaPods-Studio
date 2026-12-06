import Foundation
import simd

/// Headphone axes are +X right, +Y forward and +Z up. AVAudio uses -Z forward and +Y up.
enum SpatialTrialGeometry {
    static func direction(azimuth: Double, elevation: Double) -> SIMD3<Double> {
        let a = azimuth * .pi / 180, e = elevation * .pi / 180
        return SIMD3(sin(a) * cos(e), cos(a) * cos(e), sin(e))
    }

    static func headRelative(target: SIMD3<Double>, reference: simd_quatd, current: simd_quatd) -> SIMD3<Double> {
        // Both attitudes map headset axes to the same Core Motion reference frame.
        current.inverse.act(reference.act(target))
    }

    static func errorDegrees(_ relative: SIMD3<Double>) -> Double {
        acos(min(1, max(-1, simd_normalize(relative).y))) * 180 / .pi
    }

    static func heading(reference: simd_quatd, current: simd_quatd) -> TrialBearing {
        let nose = reference.inverse.act(current.act(SIMD3(0, 1, 0)))
        return TrialBearing(azimuth: atan2(nose.x, nose.y) * 180 / .pi,
                            elevation: atan2(nose.z, hypot(nose.x, nose.y)) * 180 / .pi)
    }
}

struct TrialBearing: Codable, Equatable {
    let azimuth: Double
    let elevation: Double

    var direction: SIMD3<Double> {
        SpatialTrialGeometry.direction(azimuth: azimuth, elevation: elevation)
    }
}

enum TrialField: String, CaseIterable, Codable {
    case front, surround, horizontal, vertical

    var title: String {
        switch self {
        case .front: return LP.text("前方立体", "Front 3D")
        case .surround: return LP.text("全周立体（含身后）", "Full surround (including behind)")
        case .horizontal: return LP.text("只测水平（前方）", "Horizontal only (front)")
        case .vertical: return LP.text("只测高低（前方）", "Elevation only (front)")
        }
    }

    func sample() -> TrialBearing {
        let azimuth = self == .vertical ? 0 : Double.random(in: self == .surround ? -180...180 : -70...70)
        return TrialBearing(azimuth: azimuth, elevation: self == .horizontal ? 0 : Double.random(in: -35...35))
    }
}

struct TrialReading: Codable, Identifiable {
    var id = UUID()
    var time = Date()
    let field: TrialField
    let target: TrialBearing
    let aim: TrialBearing

    var angle: Double {
        acos(min(1, max(-1, simd_dot(target.direction, aim.direction)))) * 180 / .pi
    }

    var frontAngle: Double { SpatialTrialGeometry.errorDegrees(target.direction) }
    var horizontalOffset: Double {
        (aim.azimuth - target.azimuth + 540).truncatingRemainder(dividingBy: 360) - 180
    }
    var verticalOffset: Double { aim.elevation - target.elevation }
}

struct TrialSummary {
    let samples: [TrialReading]
    init?(history: [TrialReading], field: TrialField) {
        samples = history.filter { $0.field == field }
        if samples.isEmpty { return nil }
    }
    var mean: Double { samples.map(\.angle).reduce(0, +) / Double(samples.count) }
    var frontMean: Double { samples.map(\.frontAngle).reduce(0, +) / Double(samples.count) }
    var median: Double {
        let values = samples.map(\.angle).sorted()
        return (values[(values.count - 1) / 2] + values[values.count / 2]) / 2
    }

    var csv: String {
        let timeFormat = ISO8601DateFormatter()
        var lines = ["time,mode,target_az_deg,target_el_deg,aim_az_deg,aim_el_deg,az_offset_deg,el_offset_deg,error_3d_deg,always_front_deg"]
        for row in samples {
            let angles = [row.target.azimuth, row.target.elevation, row.aim.azimuth, row.aim.elevation,
                          row.horizontalOffset, row.verticalOffset, row.angle, row.frontAngle]
            let values = angles.map { String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), $0) }
            lines.append(([timeFormat.string(from: row.time), row.field.rawValue] + values).joined(separator: ","))
        }
        return lines.joined(separator: "\n")
    }
}
