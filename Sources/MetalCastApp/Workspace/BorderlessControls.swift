import AppKit

/// A small overlay above the video. Only the visible control area intercepts device input.
final class BorderlessControls: NSView {
    private let handle = ProjectionHandle()
    private let capsule = NSVisualEffectView()
    private let closeButton = NSButton()
    private let pin = NSButton()
    private let tasks = NSButton()
    private let exit = NSButton()
    private let collapse = NSButton()
    var onClose: (() -> Void)?
    var onTogglePin: (() -> Void)?
    var onTasks: (() -> Void)?
    var onExit: (() -> Void)?

    private(set) var isExpanded = false
    override var intrinsicContentSize: NSSize {
        isExpanded ? NSSize(width: 170, height: 32) : NSSize(width: 80, height: 18)
    }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        isHidden = true

        handle.isBordered = false
        handle.title = ""
        handle.toolTip = "点击展开操作条，拖动可移动窗口"
        handle.setAccessibilityLabel("展开沉浸模式操作条")
        handle.target = self
        handle.action = #selector(toggle)
        addSubview(handle)

        capsule.isHidden = true
        capsule.appearance = NSAppearance(named: .darkAqua)
        capsule.material = .hudWindow
        capsule.blendingMode = .withinWindow
        capsule.state = .active
        capsule.wantsLayer = true
        capsule.layer?.backgroundColor = NSColor(white: 0.04, alpha: 0.46).cgColor
        capsule.layer?.cornerRadius = 16
        capsule.layer?.masksToBounds = true
        capsule.layer?.borderWidth = 0.5
        capsule.layer?.borderColor = NSColor.white.withAlphaComponent(0.24).cgColor
        addSubview(capsule)

        configure(closeButton, "xmark.circle.fill", "关闭窗口并停止投屏", #selector(closeWindow))
        closeButton.symbolConfiguration = symbolStyle([.white, .systemRed])
        configure(tasks, "rectangle.stack", "多任务管理 (⌘K)", #selector(openTasks))
        configure(pin, "pin", "窗口置顶", #selector(togglePin))
        configure(exit, "arrow.down.right.and.arrow.up.left", "退出沉浸模式 (⌘⇧F)", #selector(exitImmersiveMode))
        configure(collapse, "chevron.up", "收起操作条", #selector(toggle))
    }

    required init?(coder: NSCoder) { nil }

    private func symbolStyle(_ colors: [NSColor]) -> NSImage.SymbolConfiguration {
        NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
            .applying(.init(paletteColors: colors))
    }

    private func configure(_ button: NSButton, _ icon: String, _ label: String, _ action: Selector) {
        button.title = ""
        button.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        button.symbolConfiguration = symbolStyle([.white])
        button.imagePosition = .imageOnly
        button.bezelStyle = .accessoryBarAction
        button.showsBorderOnlyWhileMouseInside = true
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.target = self
        button.action = action
        capsule.addSubview(button)
    }

    override func layout() {
        super.layout()
        handle.frame = bounds
        guard isExpanded else { return }
        capsule.frame = bounds
        let buttons = [closeButton, tasks, pin, exit, collapse]
        let width = (bounds.width - 10) / CGFloat(buttons.count)
        for (index, button) in buttons.enumerated() {
            button.frame = NSRect(x: 5 + CGFloat(index) * width, y: 3, width: width, height: 26)
        }
    }

    func setPinned(_ pinned: Bool) {
        let label = pinned ? "取消窗口置顶" : "窗口置顶"
        pin.image = NSImage(systemSymbolName: pinned ? "pin.fill" : "pin", accessibilityDescription: nil)
        pin.symbolConfiguration = symbolStyle([pinned ? .systemYellow : .white])
        pin.toolTip = label
        pin.setAccessibilityLabel(label)
    }

    func setExpanded(_ expanded: Bool) {
        guard isExpanded != expanded else { return }
        isExpanded = expanded
        handle.isHidden = expanded
        capsule.isHidden = !expanded
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    @objc private func toggle() { setExpanded(!isExpanded) }
    @objc private func closeWindow() { onClose?() }
    @objc private func togglePin() { onTogglePin?() }
    @objc private func openTasks() { onTasks?() }
    @objc private func exitImmersiveMode() { onExit?() }
}

/// Keep the hit target taller than the line, and distinguish a click from a window drag.
private final class ProjectionHandle: NSButton {
    private var dragStart: NSEvent?

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let shadow = NSShadow()
        shadow.shadowColor = .black.withAlphaComponent(0.55)
        shadow.shadowBlurRadius = 3
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.set()
        NSColor.white.withAlphaComponent(0.9).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 8, dy: 7), xRadius: 2, yRadius: 2).fill()
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { dragStart = event }
    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart, let window, !window.styleMask.contains(.fullScreen) else { return }
        let a = start.locationInWindow, b = event.locationInWindow
        guard hypot(a.x - b.x, a.y - b.y) >= 4 else { return }
        dragStart = nil
        window.performDrag(with: start)
    }
    override func mouseUp(with event: NSEvent) {
        guard dragStart != nil else { return }
        dragStart = nil
        if bounds.contains(convert(event.locationInWindow, from: nil)) { sendAction(action, to: target) }
    }
}
