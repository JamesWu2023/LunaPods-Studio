import Foundation

extension AcousticInputFrame {
    /// Overlapping or clipped classified surfaces do not define a unique closed silhouette.
    func outline(for target: AcousticTarget) -> [CGPoint]? {
        guard let label = target.label else { return nil }
        let point = CGPoint(x: target.x, y: target.y)
        let matches = outlines.filter { outline in
            let ring = outline.vertices
            guard outline.label == label, (3...192).contains(ring.count),
                  ring.allSatisfy({ (0...1).contains($0.x) && (0...1).contains($0.y) }),
                  var end = ring.last else { return false }
            var inside = false
            for start in ring {
                if (start.y > point.y) != (end.y > point.y) {
                    let crossing = start.x + (point.y - start.y) * (end.x - start.x) / (end.y - start.y)
                    if point.x < crossing { inside.toggle() }
                }
                end = start
            }
            return inside
        }
        return matches.count == 1 ? matches[0].vertices : nil
    }
}

// Time and change gates keep ongoing exploration quiet while facing a stationary scene.
struct AcousticScanPacer {
    private var previous: AcousticTarget?
    private var lastPlay = -Double.infinity

    mutating func next(_ target: AcousticTarget?, at now: TimeInterval) -> Bool {
        guard let target else { previous = nil; return false }
        guard now.isFinite, now - lastPlay >= 1.2 else { return false }
        if let previous, previous.sector == target.sector, previous.family == target.family,
           abs(previous.meters - target.meters) < max(0.35, previous.meters * 0.25) { return false }
        previous = target
        lastPlay = now
        return true
    }
}
