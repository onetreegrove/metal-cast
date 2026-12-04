import AppKit
import MetalCastCore

/// Transparent outside point editing; the status button remains independently clickable.
final class AutoClickOverlay: NSView {
    private let model: AutoClickModel
    private let badge = NSButton(title: "", target: nil, action: nil)
    private var start: NormPoint?, began = 0.0, handle: (step: Int, point: Int)?
    override var isFlipped: Bool { true }
    init(model: AutoClickModel, in view: MirrorMTKView) {
        self.model = model
        super.init(frame: view.bounds)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        view.addSubview(self)
        badge.target = self
        badge.action = #selector(stop)
        badge.bezelStyle = .rounded
        badge.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        badge.toolTip = "停止连点或录制"
        badge.setAccessibilityLabel("停止连点或录制")
        badge.lineBreakMode = .byTruncatingMiddle
        addSubview(badge)
        refresh()
    }
    required init?(coder: NSCoder) { nil }
    @objc private func stop() { model.stop() }
    func refresh() {
        badge.title = "■  " + model.status
        badge.isHidden = !model.busy
        needsLayout = true
        needsDisplay = true
    }
    override func layout() {
        super.layout()
        let width = min(max(1, bounds.width - 12), badge.intrinsicContentSize.width)
        badge.frame = NSRect(x: (bounds.width - width) / 2, y: 72, width: width, height: 23)
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if !badge.isHidden, badge.frame.contains(local) { return badge }
        return model.pick != nil && bounds.contains(local) ? self : nil
    }
    private func location(_ p: NormPoint) -> CGPoint {
        let rect = model.input.videoRect(in: bounds.size)
        return CGPoint(x: rect.minX + p.x * rect.width, y: rect.minY + p.y * rect.height)
    }
    private func point(_ event: NSEvent, clamp: Bool) -> NormPoint? {
        let pos = convert(event.locationInWindow, from: nil)
        let size = model.input.deviceSize
        guard let mapped = model.input.mapPoint(pos, in: bounds.size, clamped: clamp) else { return nil }
        return NormPoint(x: Double(mapped.x) / size.width, y: Double(mapped.y) / size.height)
    }
    override func mouseDown(with event: NSEvent) {
        guard let p = point(event, clamp: false) else { return }
        start = p
        began = event.timestamp
        handle = nil
        if model.pick == .adjust {
            let mouse = location(p)
            var distance = CGFloat(18)
            for (i, step) in (model.draft.clickTask?.steps ?? []).enumerated() {
                for (j, pos) in step.positions.enumerated() {
                    let pt = location(pos)
                    let d = hypot(pt.x - mouse.x, pt.y - mouse.y)
                    if d < distance {
                        distance = d
                        handle = (i, j)
                    }
                }
            }
        }
    }
    override func mouseDragged(with event: NSEvent) {
        if let handle, let p = point(event, clamp: true), let steps = model.draft.clickTask?.steps,
            steps.indices.contains(handle.step)
        {
            model.draft.clickTask?.steps[handle.step] = steps[handle.step].replacing(point: handle.point, with: p)
            needsDisplay = true
        }
    }
    override func mouseUp(with event: NSEvent) {
        defer {
            start = nil
            handle = nil
            needsDisplay = true
        }
        guard model.pick != .adjust, let start, let p = point(event, clamp: true) else { return }
        let a = location(start)
        let b = location(p)
        model.addGesture(
            start, p, milliseconds: Int((event.timestamp - began) * 1000), dragged: hypot(a.x - b.x, a.y - b.y) > 5)
    }
    override func draw(_ dirtyRect: NSRect) {
        guard model.pick != nil else { return }
        func marker(_ pos: NormPoint, _ label: String, ring: Bool) {
            let p = location(pos)
            let rect = NSRect(x: p.x - 10, y: p.y - 10, width: 20, height: 20)
            let path = NSBezierPath(ovalIn: rect)
            NSColor.controlAccentColor.withAlphaComponent(0.87).setFill()
            path.fill()
            NSColor.white.setStroke()
            path.stroke()
            if ring { NSBezierPath(ovalIn: rect.insetBy(dx: -3, dy: -3)).stroke() }
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.boldSystemFont(ofSize: 10), .foregroundColor: NSColor.white,
            ]
            let s = label as NSString
            let sz = s.size(withAttributes: attrs)
            s.draw(at: NSPoint(x: p.x - sz.width / 2, y: p.y - sz.height / 2), withAttributes: attrs)
        }
        for (i, step) in (model.draft.clickTask?.steps ?? []).enumerated() {
            if case .swipe(let from, let to, _, _) = step {
                let line = NSBezierPath()
                line.move(to: location(from))
                line.line(to: location(to))
                let start = location(from)
                let end = location(to)
                let angle = atan2(end.y - start.y, end.x - start.x)
                if hypot(end.x - start.x, end.y - start.y) > 26 {
                    let tip = CGPoint(x: end.x - 11 * cos(angle), y: end.y - 11 * sin(angle))
                    for spread in [-0.55, 0.55] {
                        line.move(to: tip)
                        line.line(to: CGPoint(x: tip.x - 8 * cos(angle + spread), y: tip.y - 8 * sin(angle + spread)))
                    }
                }
                NSColor.controlAccentColor.setStroke()
                line.lineWidth = 3
                line.stroke()
            }
            let ring: Bool
            if case .longPress = step { ring = true } else { ring = false }
            for pos in step.positions { marker(pos, "\(i+1)", ring: ring) }
        }
        for (i, pos) in model.pickedPoints.enumerated() { marker(pos, "+\(i+1)", ring: false) }
    }
    func flash(_ pos: NormPoint) {
        guard let layer, !isHidden, window?.isMiniaturized == false else { return }
        let circle = CAShapeLayer()
        let p = location(pos)
        circle.frame = CGRect(x: p.x - 14, y: p.y - 14, width: 28, height: 28)
        circle.path = CGPath(ellipseIn: circle.bounds, transform: nil)
        circle.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.45).cgColor
        layer.addSublayer(circle)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = 0.22
        CATransaction.begin()
        CATransaction.setCompletionBlock { circle.removeFromSuperlayer() }
        circle.add(fade, forKey: "fade")
        CATransaction.commit()
    }
}
