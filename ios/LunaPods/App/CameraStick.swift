import SwiftUI
import UIKit

struct CameraStick: UIViewRepresentable {
    let enabled: Bool
    let move: (UUID, GimbalCommand, Bool) -> Void
    let release: (UUID) -> Void

    func makeUIView(context: Context) -> Pad { Pad() }
    func updateUIView(_ pad: Pad, context: Context) {
        pad.move = move
        pad.release = release
        if !enabled { pad.endHold() }
        pad.isEnabled = enabled
        pad.alpha = enabled ? 1 : 0.42
    }
    static func dismantleUIView(_ pad: Pad, coordinator: ()) { pad.endHold() }

    final class Pad: UIControl {
        var move: ((UUID, GimbalCommand, Bool) -> Void)?
        var release: ((UUID) -> Void)?
        private var hold: UUID?
        private var offset = CGPoint.zero
        private var timer: Timer?
        private var radius: CGFloat { min(bounds.width, bounds.height) / 2 - 3 }

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            isOpaque = false
            isExclusiveTouch = false
            isAccessibilityElement = true
            accessibilityLabel = LP.text("云台摇杆", "Gimbal joystick")
            accessibilityIdentifier = "camera-stick"
            accessibilityHint = LP.text("拖动转动，松手停止。也可使用上下左右微调操作。", "Drag to move and release to stop. You can also nudge up, down, left, or right.")
            accessibilityCustomActions = [(LP.text("向左微调", "Nudge left"),-1,0),(LP.text("向右微调", "Nudge right"),1,0),(LP.text("向上微调", "Nudge up"),0,-1),(LP.text("向下微调", "Nudge down"),0,1)].map { name, x, y in
                UIAccessibilityCustomAction(name: name) { [weak self] _ in
                    guard let self, self.isEnabled else { return false }
                    self.endHold()
                    let id = UUID()
                    self.hold = id
                    self.offset = CGPoint(x: Double(x) * 0.5, y: Double(y) * 0.5)
                    self.emit(began: true)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.13) { [weak self] in
                        if self?.hold == id { self?.endHold() }
                    }
                    return true
                }
            }
        }
        required init?(coder: NSCoder) { fatalError() }

        override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
            guard isEnabled, hold == nil else { return false }
            hold = UUID()
            read(touch)
            emit(began: true)
            let next = Timer(timeInterval: 0.07, repeats: true) { [weak self] _ in self?.emit(began: false) }
            RunLoop.main.add(next, forMode: .common)
            timer = next
            return true
        }
        override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
            guard hold != nil else { return false }
            read(touch)
            emit(began: false)
            return true
        }
        override func endTracking(_ touch: UITouch?, with event: UIEvent?) { endHold() }
        override func cancelTracking(with event: UIEvent?) { endHold() }
        override func didMoveToWindow() { super.didMoveToWindow(); if window == nil { endHold() } }

        func endHold() {
            guard let id = hold else { return }
            hold = nil
            timer?.invalidate()
            timer = nil
            offset = .zero
            release?(id)
            setNeedsDisplay()
        }
        private func read(_ touch: UITouch) {
            let p = touch.location(in: self)
            let x = (p.x - bounds.midX) / max(1, radius * 0.7)
            let y = (p.y - bounds.midY) / max(1, radius * 0.7)
            let scale = max(1, hypot(x, y))
            offset = CGPoint(x: x / scale, y: y / scale)
        }
        private func emit(began: Bool) {
            guard let id = hold else { return }
            move?(id, ManualStick.command(x: offset.x, y: offset.y), began)
            setNeedsDisplay()
        }

        override func draw(_ rect: CGRect) {
            let center = CGPoint(x: bounds.midX, y: bounds.midY)
            let ring = UIBezierPath(arcCenter: center, radius: radius, startAngle: 0, endAngle: 2 * .pi, clockwise: true)
            UIColor(white: 0.12, alpha: 1).setFill()
            ring.fill()
            UIColor(white: 0.42, alpha: 1).setStroke()
            ring.stroke()
            for direction in [CGPoint(x: 1, y: 0), CGPoint(x: -1, y: 0),
                              CGPoint(x: 0, y: 1), CGPoint(x: 0, y: -1)] {
                let line = UIBezierPath()
                line.move(to: CGPoint(x: center.x + direction.x * (radius - 10), y: center.y + direction.y * (radius - 10)))
                line.addLine(to: CGPoint(x: center.x + direction.x * (radius - 4), y: center.y + direction.y * (radius - 4)))
                line.lineWidth = 2
                line.stroke()
            }
            let thumb = UIBezierPath(arcCenter: CGPoint(x: center.x + offset.x * radius * 0.62,
                y: center.y + offset.y * radius * 0.62), radius: radius * 0.31,
                startAngle: 0, endAngle: 2 * .pi, clockwise: true)
            (hold == nil ? UIColor(white: 0.78, alpha: 1) : UIColor.systemYellow).setFill()
            thumb.fill()
        }
    }
}

