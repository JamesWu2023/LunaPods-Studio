import Foundation

/// Mutual patch matches on a scale-normalized crop. Two-sided matching and
/// spatial coverage keep one repeated edge from certifying the entire subject.
struct SubjectPatches {
    private struct Point {
        let x, y, luma: Int
        let census: UInt32
    }
    struct Evidence {
        let count: Int
        let quadrants: [Int]
        var full: Bool { count >= 9 && quadrants.allSatisfy { $0 >= 1 } }
        var partial: Bool { count >= 4 && quadrants.filter { $0 > 0 }.count >= 2 }
    }
    private let points: [Point]
    init(rgba: [UInt8]) {
        let n = 32
        precondition(rgba.count == n*n*4)
        var light = [Int](repeating: 0,count:n*n)
        for i in light.indices {
            let j = 4*i
            light[i] = (77*Int(rgba[j])+150*Int(rgba[j+1])+29*Int(rgba[j+2])) >> 8
        }
        var points: [Point] = []
        for y in stride(from: 4, through: 28, by: 4) {
            for x in stride(from: 4, through: 28, by: 4) {
                var bits: UInt32 = 0, low = 255, high = 0
                let center = light[y*n+x]
                for dy in -2...2 {
                    for dx in -2...2 where dx != 0 || dy != 0 {
                        let value = light[(y+dy)*n+x+dx]
                        bits = (bits << 1) | (value > center ? 1 : 0)
                        low = min(low,value); high = max(high,value)
                    }
                }
                if high-low >= 18 { points.append(Point(x:x,y:y,luma:center,census:bits)) }
            }
        }
        self.points = points
    }

    func evidence(against other: Self) -> Evidence {
        func nearest(_ a: Point, in candidates: [Point]) -> Int? {
            var best = 1000, second = 1000, winner: Int?
            for (i,b) in candidates.enumerated() where abs(a.x-b.x) <= 8 && abs(a.y-b.y) <= 8 {
                let cost = 2*(a.census ^ b.census).nonzeroBitCount + abs(a.luma-b.luma)/12
                if cost < best { second = best; best = cost; winner = i }
                else if cost < second { second = cost }
            }
            guard best <= 13, second >= best + 2 else { return nil }
            return winner
        }
        var matches: [(Point,Int,Int)] = []
        for (i,a) in points.enumerated() {
            guard let j = nearest(a,in:other.points), nearest(other.points[j],in:points) == i else { continue }
            matches.append((a,other.points[j].x-a.x,other.points[j].y-a.y))
        }
        guard !matches.isEmpty else { return Evidence(count:0,quadrants:[0,0,0,0]) }
        let dx = matches.map { $0.1 }.sorted()[matches.count/2]
        let dy = matches.map { $0.2 }.sorted()[matches.count/2]
        var bins = [0,0,0,0]
        for (a,x,y) in matches where abs(x-dx) <= 4 && abs(y-dy) <= 4 {
            // A patch straddling the occluder's boundary cannot vouch for its hidden side.
            guard abs(a.x-16) >= 4, abs(a.y-16) >= 4,
                  abs(a.x+x-16) >= 4, abs(a.y+y-16) >= 4,
                  (a.x<16) == (a.x+x<16), (a.y<16) == (a.y+y<16) else { continue }
            bins[(a.y >= 16 ? 2 : 0) + (a.x >= 16 ? 1 : 0)] += 1
        }
        return Evidence(count:bins.reduce(0,+),quadrants:bins)
    }
}
