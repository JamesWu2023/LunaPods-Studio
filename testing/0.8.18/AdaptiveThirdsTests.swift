import Foundation

@main struct AdaptiveThirdsTests {
    static func main() {
        let w = AdaptiveThirds.width, h = AdaptiveThirds.height
        var noise: UInt32 = 326
        let texture = (0..<(w*h)).map { _ -> UInt8 in
            noise = noise &* 1664525 &+ 1013904223
            return UInt8(truncatingIfNeeded: noise >> 24)
        }
        func image(_ pan: Int) -> [UInt8] {
            (0..<(w*h)).map { k in texture[(k/w)*w + ((k%w-pan)%w+w)%w] }
        }
        var policy = AdaptiveThirds(), time = 0.0
        func tick(_ x: Double, _ pan: Int) {
            time += 0.2
            _ = policy.observe(box: CGRect(x: x-0.06, y: 0.25, width: 0.12, height: 0.5), time: time, image: image(pan))
        }
        for step in 0...5 { tick(0.5, -2*step) }
        precondition(policy.rail == .right, "camera matching a moving person is still motion")
        for step in 1...5 { tick(0.5 + Double(step)/Double(w), -10+step) }
        precondition(policy.rail == .right, "short pause must hold the rail")
        for _ in 0..<9 { tick(0.5 + 5/Double(w), -5) }
        precondition(policy.rail == .right, "stationary person keeps the right third")
        for step in 1...6 { tick(0.50-0.023*Double(step), -5) }
        precondition(policy.rail == .left)
        for _ in 0..<12 { tick(0.36, -5) }
        precondition(policy.rail == .left, "no recenter after stopping at left")
        policy.interrupt()
        time += 3
        tick(0.8, 10)
        precondition(policy.rail == .left, "reacquisition cannot immediately change composition")
        let flat = [UInt8](repeating: 96, count: w*h)
        for _ in 0..<10 {
            time += 0.2
            _ = policy.observe(box: CGRect(x: 0.7, y: 0.3, width: 0.1, height: 0.2), time: time, image: flat)
        }
        precondition(policy.rail == .left, "missing background evidence cannot imply a stop")
        print("Passed right, left, matched pan, temporary stop, indefinite hold, loss and blank background.")
    }
}
