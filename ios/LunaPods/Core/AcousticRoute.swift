import Foundation
import simd

// Metres in the demonstration room. Positive x is right and positive y is forward.
typealias FloorPoint = SIMD2<Double>

struct FloorBox {
    let low: FloorPoint
    let high: FloorPoint
    let name: String

    func expanded(by distance: Double) -> FloorBox {
        FloorBox(low: low - FloorPoint(repeating: distance), high: high + FloorPoint(repeating: distance), name: name)
    }

    var corners: [FloorPoint] {
        [low, FloorPoint(low.x, high.y), high, FloorPoint(high.x, low.y)]
    }

    // A segment may touch the clearance boundary. Entering its interior is forbidden.
    func blocks(_ a: FloorPoint, _ b: FloorPoint) -> Bool {
        var enter = 0.0, leave = 1.0
        for axis in 0..<2 {
            let delta = b[axis] - a[axis]
            if abs(delta) < 1e-10 {
                if a[axis] <= low[axis] || a[axis] >= high[axis] { return false }
            } else {
                let t1 = (low[axis] - a[axis]) / delta
                let t2 = (high[axis] - a[axis]) / delta
                enter = max(enter, min(t1, t2))
                leave = min(leave, max(t1, t2))
            }
        }
        return leave - enter > 1e-9
    }
}

enum BoxLayout: String, CaseIterable {
    case left = "箱子在左"
    case right = "箱子在右"
    case blocked = "两侧堵住"
}

struct RouteRoom {
    let width = 4.8, length = 5.8, clearance = 0.40
    let start = FloorPoint(0, 0.55), goal = FloorPoint(0, 4.60)
    let objects: [FloorBox]

    init(_ layout: BoxLayout) {
        var furniture = [
            FloorBox(low: .init(-0.64, 2.1), high: .init(0.64, 3.05), name: "茶几"),
            FloorBox(low: .init(-0.40, 5.10), high: .init(0.40, 5.75), name: "洗衣机")
        ]
        if layout != .right {
            furniture.append(FloorBox(low: .init(-2.32, 2.25), high: .init(-0.83, 2.90), name: "箱子"))
        }
        if layout != .left {
            furniture.append(FloorBox(low: .init(0.83, 2.25), high: .init(2.32, 2.90), name: "箱子"))
        }
        objects = furniture
    }

    // Shortest visible segments between corners of expanded obstacles in this known rectangular room.
    func waypoints() -> [FloorPoint]? {
        let forbidden = objects.map { $0.expanded(by: clearance) }
        func possible(_ p: FloorPoint) -> Bool {
            abs(p.x) <= width / 2 - clearance && (clearance...length - clearance).contains(p.y)
                && !forbidden.contains { $0.blocks(p, p) }
        }
        guard possible(start), possible(goal) else { return nil }
        let nodes = [start, goal] + forbidden.flatMap(\.corners).filter(possible)
        var distance = Array(repeating: Double.infinity, count: nodes.count)
        var parent = Array<Int?>(repeating: nil, count: nodes.count)
        var remaining = Set(nodes.indices)
        distance[0] = 0
        while let i = remaining.min(by: { distance[$0] < distance[$1] }), distance[i].isFinite {
            remaining.remove(i)
            if i == 1 {
                var path = [nodes[i]], index = i
                while let previous = parent[index] {
                    path.append(nodes[previous])
                    index = previous
                }
                return path.reversed()
            }
            for j in remaining where !forbidden.contains(where: { $0.blocks(nodes[i], nodes[j]) }) {
                let candidate = distance[i] + simd_distance(nodes[i], nodes[j])
                if candidate < distance[j] { distance[j] = candidate; parent[j] = i }
            }
        }
        return nil
    }
}

/// A seated first-person preview. Only the virtual listener travels; the headset supplies orientation.
struct RoutePlayback {
    struct Frame {
        let listener: FloorPoint
        let beacon: FloorPoint
        let nextIndex: Int
    }

    let points: [FloorPoint]
    private let ends: [Double]
    let length: Double
    let speed = 0.48

    init?(_ points: [FloorPoint]) {
        guard points.count >= 2 else { return nil }
        var distances = [0.0]
        var total = 0.0
        for (a, b) in zip(points, points.dropFirst()) {
            let leg = simd_distance(a, b)
            guard leg.isFinite, leg > 0.001 else { return nil }
            total += leg
            distances.append(total)
        }
        self.points = points
        ends = distances
        length = total
    }

    private func sample(_ distance: Double) -> (point: FloorPoint, next: Int) {
        let next = ends.firstIndex(where: { $0 > distance }) ?? (ends.count - 1)
        let u = (distance - ends[next - 1]) / (ends[next] - ends[next - 1])
        return (points[next - 1] + (points[next] - points[next - 1]) * u, next)
    }

    func frame(at seconds: Double) -> Frame? {
        let traveled = max(0, seconds * speed)
        guard traveled < length else { return nil }
        let listener = sample(traveled)
        let beacon = sample(min(traveled + 0.8, length))
        return Frame(listener: listener.point, beacon: beacon.point, nextIndex: listener.next)
    }
}
