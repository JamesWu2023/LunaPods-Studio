import Foundation

enum AcousticFamily: String, CaseIterable {
    case surface, furniture, enclosure, opening

    static func forLabel(_ label: String?) -> Self {
        switch label {
        case "桌面", "桌子", "桌", "座椅", "座位", "椅子", "座面", "座椅面": return .furniture
        case "墙面", "墙", "地板", "地面", "天花板", "Wall", "Floor", "Ceiling": return .enclosure
        case "门", "窗", "门面", "窗面", "窗户", "Door", "Window": return .opening
        case "Table", "Seat": return .furniture
        default: return .surface
        }
    }

    static func displayLabel(_ label: String?) -> String {
        guard let label else { return AcousticFamily.surface.title }
        let pairs = [
            ("墙面", "Wall"), ("墙", "Wall"), ("地板", "Floor"), ("地面", "Floor"), ("天花板", "Ceiling"),
            ("桌面", "Table"), ("桌子", "Table"), ("桌", "Table"), ("座椅", "Seat"), ("座位", "Seat"),
            ("椅子", "Seat"), ("座面", "Seat"), ("座椅面", "Seat"), ("门", "Door"), ("窗", "Window"),
            ("门面", "Door"), ("窗面", "Window"), ("窗户", "Window")
        ]
        guard let pair = pairs.first(where: { $0.0 == label }) else { return label }
        return LP.text(pair.0, pair.1)
    }

    var title: String {
        switch self {
        case .surface: return LP.text("未分类表面", "Unclassified surface")
        case .furniture: return LP.text("家具表面", "Furniture")
        case .enclosure: return LP.text("墙、地面或天花板", "Wall, floor, or ceiling")
        case .opening: return LP.text("门或窗的表面", "Door or window")
        }
    }
}

enum AcousticColor: String, CaseIterable {
    case red, yellow, green, blue, neutral, dark, light

    var title: String {
        switch self {
        case .red: return LP.text("红色", "Red")
        case .yellow: return LP.text("黄色", "Yellow")
        case .green: return LP.text("绿色", "Green")
        case .blue: return LP.text("蓝色", "Blue")
        case .neutral: return LP.text("中灰", "Mid gray")
        case .dark: return LP.text("暗灰", "Dark gray")
        case .light: return LP.text("浅灰", "Light gray")
        }
    }
}

struct AcousticSample {
    var x: Double
    var y: Double
    var meters: Double
    var confidence: Int
    var label: String?
    var color: AcousticColor? = nil
    /// Phone-aligned meters: right, up, forward. Absent on a two-dimensional fixture.
    var position: SIMD3<Float>? = nil
}

struct AcousticOutline {
    var label: String
    var vertices: [CGPoint]
    var positions: [SIMD3<Float>] = []
}

struct AcousticInputFrame {
    var timestamp: TimeInterval
    var samples: [AcousticSample]
    var outlines: [AcousticOutline]
}

enum AcousticSector: Int, CaseIterable {
    case left, center, right
    var title: String { [LP.text("左侧", "Left"), LP.text("前方", "Ahead"), LP.text("右侧", "Right")][rawValue] }
}

struct AcousticTarget {
    var sector: AcousticSector
    var x: Double
    var y: Double
    var meters: Double
    var label: String?
    var color: AcousticColor?
    var cells: Set<Int> = []
    var family: AcousticFamily { .forLabel(label) }
    var phrase: String {
        let distance = String(format: "%.1f", meters)
        return LP.text("手机\(sector.title)，\(AcousticFamily.displayLabel(label))，约\(distance)米", "Phone-relative \(sector.title.lowercased()), \(AcousticFamily.displayLabel(label)), about \(distance) meters")
    }
}

// Each sector reports one connected patch; isolated or duplicated depth pixels
// cannot count as independent support. All coordinates are phone-relative.
struct AcousticMapFilter {
    static let lifetime = 0.55
    static let allowedRange = 0.30...4.0
    private static let columns = 18, rows = 12
    private struct Candidate { var target: AcousticTarget; var hits: Int }
    private var previous: [AcousticSector: Candidate] = [:]
    private(set) var timestamp: TimeInterval?
    private(set) var targets: [AcousticTarget] = []

    mutating func clear() { self = Self() }

    func isFresh(at now: TimeInterval) -> Bool {
        guard let timestamp else { return false }
        return (0...Self.lifetime).contains(now - timestamp)
    }

    mutating func ingest(_ frame: AcousticInputFrame, now: TimeInterval) {
        guard frame.timestamp.isFinite, now.isFinite,
              (0...Self.lifetime).contains(now - frame.timestamp) else { clear(); return }
        if let timestamp {
            guard frame.timestamp - timestamp >= 0.055 else { return }
            if frame.timestamp - timestamp > Self.lifetime { clear() }
        }
        timestamp = frame.timestamp
        var next: [AcousticSector: Candidate] = [:]
        var nextTargets: [AcousticTarget] = []
        for patch in Self.patches(frame.samples) {
            var hits = 1
            var stable = patch
            if let old = previous[patch.sector], abs(old.target.x - patch.x) <= 0.10,
               abs(old.target.y - patch.y) <= 0.16,
               abs(old.target.meters - patch.meters) <= max(0.18, patch.meters * 0.15) {
                hits = min(3, old.hits + 1)
                // A changing classification never immediately triggers a new timbre.
                if old.target.label != patch.label { stable.label = nil }
                if old.target.color != patch.color { stable.color = nil }
            }
            next[patch.sector] = Candidate(target: patch, hits: hits)
            if hits >= 2 { nextTargets.append(stable) }
        }
        previous = next
        targets = nextTargets.sorted {
            if $0.meters == $1.meters { return $0.sector.rawValue < $1.sector.rawValue }
            return $0.meters < $1.meters
        }
    }

    private static func patches(_ samples: [AcousticSample]) -> [AcousticTarget] {
        var cells = [[AcousticSample]](repeating: [], count: columns * rows)
        for p in samples where (1...2).contains(p.confidence) && allowedRange.contains(p.meters)
            && (0..<1).contains(p.x) && (0..<1).contains(p.y) {
            cells[Int(p.y * Double(rows)) * columns + Int(p.x * Double(columns))].append(p)
        }
        let grid = cells.map { cell -> AcousticSample? in
            let byDepth = cell.sorted { $0.meters < $1.meters }
            guard !byDepth.isEmpty else { return nil }
            return byDepth[byDepth.count / 2]
        }
        var visited = Set<Int>()
        var nearest: [AcousticSector: AcousticTarget] = [:]
        for start in grid.indices {
            guard let seed = grid[start], visited.insert(start).inserted else { continue }
            let sectorIndex = (start % columns) / (columns / 3)
            guard let sector = AcousticSector(rawValue: sectorIndex) else { continue }
            var stack = [start], patch: [AcousticSample] = []
            while let index = stack.popLast() {
                guard let p = grid[index] else { continue }
                patch.append(p)
                let x = index % columns, y = index / columns
                for (nx, ny) in [(x-1,y),(x+1,y),(x,y-1),(x,y+1)] {
                    guard (0..<columns).contains(nx), (0..<rows).contains(ny),
                          nx / (columns / 3) == sectorIndex else { continue }
                    let n = ny * columns + nx
                    guard let other = grid[n], !visited.contains(n),
                          abs(other.meters - p.meters) <= max(0.12, p.meters * 0.12),
                          abs(other.meters - seed.meters) <= max(0.30, seed.meters * 0.22) else { continue }
                    visited.insert(n)
                    stack.append(n)
                }
            }
            guard patch.count >= 5, patch.filter({ $0.confidence == 2 }).count >= 2 else { continue }
            let sorted = patch.sorted { $0.meters < $1.meters }
            let d = sorted[sorted.count / 2].meters, count = Double(patch.count)
            let target = AcousticTarget(sector: sector, x: patch.reduce(0) { $0 + $1.x } / count,
                                        y: patch.reduce(0) { $0 + $1.y } / count, meters: d,
                                        label: consensus(patch.map(\.label)), color: consensus(patch.map(\.color)),
                                        cells: Set(patch.map { Int($0.y * Double(rows)) * columns + Int($0.x * Double(columns)) }))
            if d < (nearest[sector]?.meters ?? .infinity) { nearest[sector] = target }
        }
        return Array(nearest.values)
    }

    private static func consensus<T: Hashable>(_ values: [T?]) -> T? {
        var counts: [T: Int] = [:]
        for case let value? in values { counts[value, default: 0] += 1 }
        return counts.first { $0.value * 3 >= values.count * 2 }?.key
    }
}

enum AcousticPractice {
    static func frame(at time: TimeInterval) -> AcousticInputFrame {
        let objects: [(Int, Int, Double, String, AcousticColor)] =
            [(2, 5, 0.8, "桌面", .red), (8, 3, 2.4, "墙面", .neutral), (14, 6, 1.5, "门", .blue)]
        var points: [AcousticSample] = [], outlines: [AcousticOutline] = []
        for (x, y, distance, name, color) in objects {
            // Three front-facing planes in a synthetic pinhole camera. Positions,
            // radial distances and outlines are generated from the same geometry.
            let centerX = (Double(x) + 1.5) / 18, centerY = (Double(y) + 1.5) / 12
            let z = distance / sqrt(1 + pow((centerX - 0.5) * 1.12, 2) + pow((0.5 - centerY) * 1.50, 2))
            func position(_ u: Double, _ v: Double) -> SIMD3<Float> {
                SIMD3(Float((u - 0.5) * 1.12 * z), Float((0.5 - v) * 1.50 * z), Float(z))
            }
            for row in y..<(y+3) {
                for column in x..<(x+3) {
                    let u = (Double(column)+0.5)/18, v = (Double(row)+0.5)/12
                    let p = position(u,v)
                    let meters = sqrt(Double(p.x*p.x + p.y*p.y + p.z*p.z))
                    points.append(.init(x: u, y: v, meters: meters, confidence: 2,
                                        label: name, color: color, position: p))
                }
            }
            let left = CGFloat(x)/18, right = CGFloat(x+3)/18
            let top = CGFloat(y)/12, bottom = CGFloat(y+3)/12
            let vertices = [CGPoint(x:left,y:top), CGPoint(x:right,y:top),
                            CGPoint(x:right,y:bottom), CGPoint(x:left,y:bottom)]
            outlines.append(.init(label: name, vertices: vertices,
                                  positions: vertices.map { position($0.x,$0.y) }))
        }
        return .init(timestamp: time, samples: points, outlines: outlines)
    }
}
