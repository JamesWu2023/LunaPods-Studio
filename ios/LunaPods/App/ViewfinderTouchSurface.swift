import SwiftUI
import UIKit

struct ViewfinderTouchSurface: UIViewRepresentable {
    let stream: UUID?
    let aspect: CGFloat
    let fill: Bool
    let manual: Bool
    let session: UUID?
    let box: CGRect?
    let tap: (CGPoint, CGSize) -> Void
    let cameraTime: () -> UInt64?
    let select: (CGPoint, CGSize, UInt64?) -> Void
    let pinch: (UIGestureRecognizer.State, CGFloat, UUID) -> Void
    let flip: () -> Void
    let move: (UUID, GimbalCommand, Bool, UUID) -> Void
    let release: (UUID) -> Void
    let pickUp: (UUID) -> Bool
    let place: (UUID, CGPoint?) -> Void

    func makeUIView(context: Context) -> Surface { Surface() }
    func updateUIView(_ view: Surface, context: Context) { view.configure(self) }
    static func dismantleUIView(_ view: Surface, coordinator: ()) { view.reset() }

    final class Surface: UIView {
        private var config: ViewfinderTouchSurface?
        private var drag: ViewfinderDrag?
        private var contact: UITouch?
        private var lastPush = -Double.infinity
        private var driveID: UUID?
        private var picked: (id: UUID, box: CGRect)?
        private var timer: Timer?
        private var pendingTap: (point: CGPoint, time: TimeInterval, count: Int, stamp: UInt64?)?
        private var pendingAction: DispatchWorkItem?
        private var tapCount = 1
        private var blocked = false
        private var oldSize = CGSize.zero
        private var clock: TimeInterval { ProcessInfo.processInfo.systemUptime }
        private var imageArea: CGRect {
            guard let c = config, c.aspect > 0 else { return .zero }
            return SubjectFraming.overlay(CGRect(x: 0, y: 0, width: 1, height: 1), sourceAspect: c.aspect, canvas: bounds.size, fill: c.fill).intersection(bounds)
        }

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear; isOpaque = false; isMultipleTouchEnabled = true
            let zoom = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
            zoom.cancelsTouchesInView = false
            addGestureRecognizer(zoom)
            accessibilityIdentifier = "viewfinder.touch"
            accessibilityLabel = "Camera viewfinder"
            accessibilityHint = "Use Camera controls for the joystick and tracking options."
            isAccessibilityElement = true; accessibilityTraits = .image
        }
        @objc private func pinched(_ sender: UIPinchGestureRecognizer) {
            guard let config, let stream = config.stream else { return }
            if sender.state == .began {
                guard imageArea.contains(sender.location(in: self)) else { sender.isEnabled = false; sender.isEnabled = true; return }
                reset(); blocked = true
            }
            config.pinch(sender.state, sender.scale, stream)
            if sender.state == .ended || sender.state == .cancelled { blocked = false }
        }
        required init?(coder: NSCoder) { fatalError() }

        func configure(_ value: ViewfinderTouchSurface) {
            if let old = config, old.stream != value.stream || old.fill != value.fill ||
                old.aspect != value.aspect || old.session != value.session || old.manual != value.manual { reset() }
            config = value
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            if oldSize != bounds.size { reset(); oldSize = bounds.size }
        }
        override func didMoveToWindow() { super.didMoveToWindow(); if window == nil { reset() } }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard !blocked, contact == nil, touches.count == 1,
                  (event?.allTouches?.filter { $0.phase != .ended && $0.phase != .cancelled }.count ?? 1) == 1,
                  let touch = touches.first,
                  touch.type == .direct, let c = config, c.stream != nil else { reset(); blocked = true; return }
            let point = touch.location(in: self)
            guard imageArea.contains(point) else {
                reset(); blocked = true; return
            }
            if let prior = pendingTap, ViewfinderDrag.isSecondTap(prior.point, point, elapsed: clock - prior.time) {
                tapCount = prior.count + 1
                clearPendingTap()
            } else {
                dispatchPendingTap()
                tapCount = 1
            }
            let role: ViewfinderDrag.Role
            if let box = c.box, c.session != nil,
               SubjectFraming.overlay(box, sourceAspect: c.aspect, canvas: bounds.size, fill: c.fill).insetBy(dx: -12, dy: -12).contains(point) {
                role = .subject
            } else { role = c.manual ? .manual : .tapOnly }
            contact = touch
            drag = ViewfinderDrag(role, at: point, time: clock)
            setNeedsDisplay()
            let tick = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
                guard let self, let point = self.drag?.current else { return }
                self.update(at: point)
            }
            RunLoop.main.add(tick, forMode: .common); timer = tick
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let contact, touches.contains(contact) else { return }
            update(at: contact.location(in: self))
        }

        private func update(at point: CGPoint) {
            guard var gesture = drag, let c = config, let stream = c.stream else { return }
            guard imageArea.contains(point) else { reset(); blocked = true; return }
            let action = gesture.update(point, time: clock)
            drag = gesture
            switch action {
            case .turn(let command):
                guard c.manual else { reset(); return }
                let began = driveID == nil
                guard began || clock - lastPush >= 0.045 else { break }
                lastPush = clock
                let id = driveID ?? UUID()
                driveID = id
                c.move(id, command, began, stream)
            case .pickedUp:
                guard let id = c.session, let box = c.box,
                      SubjectFraming.overlay(box, sourceAspect: c.aspect, canvas: bounds.size, fill: c.fill)
                        .insetBy(dx: -12, dy: -12).contains(gesture.origin), c.pickUp(id) else { reset(); return }
                picked = (id, box)
                UISelectionFeedbackGenerator().selectionChanged()
            default: break
            }
            if gesture.phase == .turning || gesture.phase == .placing { setNeedsDisplay() }
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            defer {
                if event?.allTouches?.contains(where: { $0.view === self && ($0.phase == .began || $0.phase == .stationary || $0.phase == .moved) }) != true { blocked = false }
            }
            guard let contact, touches.contains(contact), let drag, let c = config else { return }
            let point = contact.location(in: self)
            let finish = imageArea.contains(point) ? drag.finish(at: point, time: clock) : .cancel
            let count = tapCount
            if finish == .place, let picked {
                let desired = destination(point)
                self.picked = nil
                c.place(picked.id, desired)
                if desired != nil { UISelectionFeedbackGenerator().selectionChanged() }
            }
            endContact()
            guard finish == .tap else { return }
            if count == 3 { c.flip() }
            else {
                pendingTap = (point, clock, count, c.cameraTime())
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.pendingTap != nil else { return }
                    self.dispatchPendingTap()
                }
                pendingAction = work
                DispatchQueue.main.asyncAfter(deadline: .now() + (count == 2 ? 0.20 : ViewfinderDrag.doubleTime), execute: work)
            }
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { reset(); blocked = false }

        private func destination(_ point: CGPoint) -> CGPoint? {
            guard let drag, let picked, let c = config else { return nil }
            return SubjectFraming.placement(center: CGPoint(x: picked.box.midX, y: picked.box.midY),
                drag: CGSize(width: point.x - drag.origin.x, height: point.y - drag.origin.y), box: picked.box,
                sourceAspect: c.aspect, canvas: bounds.size, fill: c.fill)
        }
        private func dispatchPendingTap() {
            guard let pendingTap, let c = config else { return }
            clearPendingTap()
            if pendingTap.count == 2 { c.select(pendingTap.point, bounds.size, pendingTap.stamp) }
            else { c.tap(pendingTap.point, bounds.size) }
        }
        private func clearPendingTap() { pendingAction?.cancel(); pendingAction = nil; pendingTap = nil }
        private func endContact() {
            timer?.invalidate(); timer = nil
            if let id = driveID { config?.release(id) }
            if let picked { config?.place(picked.id, nil) }
            drag = nil; contact = nil; picked = nil; driveID = nil; tapCount = 1
            setNeedsDisplay()
        }
        func reset() { clearPendingTap(); endContact() }

        override func draw(_ rect: CGRect) {
            guard let drag, let c = config else { return }
            if let picked, let point = destination(drag.current) {
                var box = picked.box
                box.origin = CGPoint(x: point.x - box.width / 2, y: point.y - box.height / 2)
                let path = UIBezierPath(roundedRect: SubjectFraming.overlay(box, sourceAspect: c.aspect, canvas: bounds.size, fill: c.fill), cornerRadius: 6)
                path.setLineDash([6, 4], count: 2, phase: 0); path.lineWidth = 2
                UIColor.systemYellow.setStroke(); path.stroke()
            } else if drag.role == .manual {
                let radius = ViewfinderDrag.radius
                let dx = drag.current.x - drag.origin.x, dy = drag.current.y - drag.origin.y
                let scale = min(1, radius / max(1, hypot(dx, dy)))
                let knob = CGPoint(x: drag.origin.x + dx * scale, y: drag.origin.y + dy * scale)
                let ring = UIBezierPath(ovalIn: CGRect(x: drag.origin.x - radius, y: drag.origin.y - radius, width: radius * 2, height: radius * 2))
                UIColor.black.withAlphaComponent(0.16).setFill()
                ring.fill()
                UIColor.white.withAlphaComponent(0.6).setStroke()
                ring.lineWidth = 1
                ring.stroke()
                let center = UIBezierPath(ovalIn: CGRect(x: drag.origin.x - 3, y: drag.origin.y - 3, width: 6, height: 6))
                UIColor.white.withAlphaComponent(0.7).setFill()
                center.fill()
                let thumb = UIBezierPath(ovalIn: CGRect(x: knob.x - 10, y: knob.y - 10, width: 20, height: 20))
                UIColor.white.withAlphaComponent(0.9).setFill()
                thumb.fill()
            }
        }
    }
}
