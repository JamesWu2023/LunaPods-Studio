import Foundation

/// Coarse spatial colour layout from a resized subject crop. Angular alignment
/// handles in-plane roll; novel sides of a 3-D object require other stored views.
struct SubjectSignature {
    static let side = 32
    private static let sectors = 16
    private static let rings = 4
    let patches: SubjectPatches
    let values: [UInt8]
    private let coreColours: [UInt8]

    init?(rgba: [UInt8]) {
        let size = Self.side, n = Self.sectors * Self.rings
        guard rgba.count == size*size*4 else { return nil }
        patches = SubjectPatches(rgba: rgba)
        // Interior colour quantiles tolerate pose and cloth folds without relying on the background.
        var quantiles: [UInt8] = []
        for channel in 0..<3 {
            var samples: [UInt8] = []
            for y in 6..<26 { for x in 7..<25 { samples.append(rgba[(y*size+x)*4+channel]) } }
            samples.sort()
            for tenth in [1,3,5,7,9] { quantiles.append(samples[(samples.count-1)*tenth/10]) }
        }
        coreColours = quantiles
        var counts = [Int](repeating: 0,count:n), sums = [Int](repeating: 0,count:n*3)
        for (pixel, cell) in Self.cells.enumerated() where cell >= 0 {
            let i = pixel*4, r = Int(rgba[i]), g = Int(rgba[i+1]), b = Int(rgba[i+2])
            counts[cell] += 1
            sums[cell*3] += (r*77+g*150+b*29)>>8
            sums[cell*3+1] += (r-g+255)/2
            sums[cell*3+2] += (b-g+255)/2
        }
        values = sums.enumerated().map { UInt8($0.element / max(1,counts[$0.offset/3])) }
    }

    private static let cells: [Int] = (0..<(side*side)).map { i in
        let x = (Double(i % side)+0.5)*2/Double(side)-1, y = (Double(i / side)+0.5)*2/Double(side)-1
        let radius = hypot(x,y)
        guard radius < 1 else { return -1 }
        let sector = Int((atan2(y,x)+Double.pi)*Double(sectors)/(2*Double.pi)) % sectors
        return Int(radius*Double(rings))*sectors + sector
    }

    func coreColourChange(from other: Self) -> Double {
        let total = zip(coreColours,other.coreColours).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        return Double(total)/Double(coreColours.count*255)
    }

    func distance(to other: Self) -> Double {
        var best = Int.max
        for turn in 0..<Self.sectors {
            var cost = 0
            for cell in 0..<(Self.sectors*Self.rings) {
                let j = (cell/Self.sectors*Self.sectors + (cell+turn)%Self.sectors)*3
                let i = cell*3
                cost += 2*abs(Int(values[i])-Int(other.values[j]))
                cost += abs(Int(values[i+1])-Int(other.values[j+1])) + abs(Int(values[i+2])-Int(other.values[j+2]))
            }
            best = min(best,cost)
        }
        return Double(best)/Double(Self.rings*Self.sectors*4*255)
    }
}
