import AppKit
import SwiftUI

/// Geometry in the Mac canvas is independent of both backing scale and Android density.
enum DesktopGeometry {
    static let gap: CGFloat = 6
    static let title: CGFloat = 30

    static func fit(_ proposed: CGRect, in area: CGRect) -> CGRect {
        let w = min(area.width, max(210, proposed.width))
        let h = min(area.height, max(142, proposed.height))
        let x = max(area.minX, min(proposed.minX, area.maxX - w))
        let y = max(area.minY, min(proposed.minY, area.maxY - h))
        return CGRect(x: x, y: y, width: w, height: h).integral
    }

    static func tile(_ index: Int, count: Int, in area: CGRect) -> CGRect {
        guard count > 0, index >= 0, index < count else { return .zero }
        let cols = Int(ceil(sqrt(Double(count))))
        let rows = (count + cols - 1) / cols
        let row = index / cols, column = index % cols
        let inRow = min(cols, count - row * cols)
        let w = floor((area.width + gap) / CGFloat(inRow))
        let h = floor((area.height + gap) / CGFloat(rows))
        return fit(CGRect(x: area.minX + CGFloat(column) * w, y: area.minY + CGFloat(row) * h,
                          width: w - gap, height: h - gap), in: area)
    }
}

final class DesktopCanvas: NSView {
    static let barHeight: CGFloat = 48
    static let menuHeight: CGFloat = 34
    static let dockHeight: CGFloat = 82
    static func extraHeight(for mode: DesktopConfiguration.Mode) -> CGFloat {
        mode == .windows ? menuHeight + dockHeight + DesktopGeometry.title + 2 * DesktopGeometry.gap + 2 : barHeight
    }
    private weak var root: MirrorSession?
    private var panes: [DesktopPane] = []
    private var tiled = true
    private var nextActivation: UUID?
    private var hiddenForDesktop: [UUID] = []
    var showingDesktop: Bool { !hiddenForDesktop.isEmpty }
    private var visible: [DesktopPane] { panes.filter { !$0.isHidden } }
    override var isFlipped: Bool { true }
    private var workArea: CGRect { bounds.insetBy(dx: DesktopGeometry.gap, dy: DesktopGeometry.gap) }

    init(root: MirrorSession, workspace: DesktopWorkspace?) {
        self.root = root
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        if let workspace {
            let home = NSHostingView(rootView: DesktopHome(workspace: workspace))
            home.frame = bounds
            home.autoresizingMask = [.width, .height]
            addSubview(home)
        } else {
            layer?.backgroundColor = NSColor(srgbRed: 0.075, green: 0.09, blue: 0.124, alpha: 1).cgColor
        }
    }
    required init?(coder: NSCoder) { nil }

    func prepare(_ session: MirrorSession) {
        root?.mirrorWindowController?.desktopWorkspace?.dismiss()
        hiddenForDesktop.removeAll()
        nextActivation = session.id
        root?.desktopNotice = nil
    }

    func showFailure(_ message: String) { root?.desktopNotice = message }

    func attach(_ session: MirrorSession, video: MirrorMTKView) {
        guard session.isCurrent, session.desktopRoot === root else { return }
        let pane = DesktopPane(session: session, video: video)
        panes.append(pane)
        addSubview(pane)
        if session.usesPanes {
            pane.isHidden = session.isPaneMinimized
            pane.place(defaultFrame)
            if tiled { relayout() }
            if !pane.isHidden && nextActivation == session.id { activate(session) }
        } else { relayout() }
        refreshTitles()
    }

    private var defaultFrame: CGRect {
        let offset = CGFloat((max(1, visible.count) - 1) % 5) * 18
        let proposed = workArea.insetBy(dx: workArea.width * 0.13, dy: workArea.height * 0.1)
        return DesktopGeometry.fit(proposed.offsetBy(dx: offset, dy: offset), in: workArea)
    }

    func detach(_ session: MirrorSession) {
        hiddenForDesktop.removeAll { $0 == session.id }
        if nextActivation == session.id { nextActivation = nil }
        guard let pane = pane(for: session) else { return }
        pane.video.endManualInput()
        pane.removeFromSuperview()
        panes.removeAll { $0 === pane }
        guard let root, root.isCurrent else { return }
        if panes.isEmpty { tiled = true }
        if root.selectedPaneID == session.id { focusNext() }
        relayout()
    }

    private func focusNext() {
        if let next = subviews.reversed().compactMap({ $0 as? DesktopPane }).first(where: {
            !$0.isHidden && $0.session?.isCurrent == true
        })?.session {
            activate(next)
        } else {
            root?.selectedPaneID = nil
            if canFocusVideo { window?.makeFirstResponder(nil) }
            refreshTitles()
        }
    }

    func pane(for session: MirrorSession) -> DesktopPane? { panes.first { $0.session === session } }

    func minimize(_ session: MirrorSession) {
        guard let root, session.desktopParent === root, session.isCurrent, !session.isPaneMinimized else { return }
        if nextActivation == session.id { nextActivation = nil }
        if let pane = pane(for: session) {
            pane.video.endManualInput()
            pane.isHidden = true
        }
        session.isPaneMinimized = true
        if tiled { relayout() }
        if root.selectedPaneID == session.id { focusNext() }
        root.objectWillChange.send()
    }

    private var canFocusVideo: Bool {
        window?.attachedSheet == nil && root?.mirrorWindowController?.desktopWorkspace?.panel == nil
    }

    func cycle() {
        guard let root else { return }
        let choices = root.desktopPanes.filter { !$0.isPaneMinimized }
        guard !choices.isEmpty else { return }
        let current = choices.firstIndex { $0 === root.activePane } ?? -1
        activate(choices[(current + 1) % choices.count])
    }

    /// Record only windows visible now, in z-order. Pre-minimized panes stay minimized.
    func toggleDesktop() {
        guard let root, root.desktopHost != nil else { return }
        if showingDesktop {
            let restore = hiddenForDesktop
            hiddenForDesktop.removeAll()
            for id in restore {
                if let pane = root.desktopPanes.first(where: { $0.id == id }) { activate(pane) }
            }
            return
        }
        let ordered = subviews.compactMap { ($0 as? DesktopPane)?.session }.filter { !$0.isPaneMinimized && $0.isCurrent }
        let starting = root.desktopPanes.filter { !$0.isPaneMinimized && pane(for: $0) == nil }
        hiddenForDesktop = (starting + ordered).map(\.id)
        nextActivation = nil
        for session in starting + ordered {
            let view = pane(for: session)
            view?.video.endManualInput()
            view?.isHidden = true
            session.isPaneMinimized = true
        }
        focusNext()
        root.objectWillChange.send()
    }

    func snap(_ session: MirrorSession, right: Bool) {
        guard let pane = pane(for: session), session.usesPanes else { return }
        activate(session)
        move(pane, to: DesktopGeometry.tile(right ? 1 : 0, count: 2, in: workArea), resizing: false)
    }

    func activate(_ session: MirrorSession) {
        guard let root, root.isCurrent, session.isCurrent, session.desktopRoot === root else { return }
        hiddenForDesktop.removeAll()
        if session.isPaneMinimized { session.isPaneMinimized = false; root.objectWillChange.send() }
        guard let pane = pane(for: session) else {
            nextActivation = session.id
            root.objectWillChange.send()
            return
        }
        nextActivation = nil
        if pane.isHidden {
            pane.isHidden = false
            if tiled { relayout() }
            else { pane.place(pane.restoreFrame != nil ? workArea : DesktopGeometry.fit(pane.frame, in: workArea)) }
            pane.video.needsDisplay = true
            session.mirrorWindowController?.scheduleDesktopResize()
        }
        if root.activePane !== session { root.activePane?.mirrorWindowController?.mtkView.endManualInput() }
        if root.selectedPaneID != session.id { root.selectedPaneID = session.id }
        if subviews.last !== pane { addSubview(pane, positioned: .above, relativeTo: nil) }
        if canFocusVideo { window?.makeFirstResponder(pane.video) }
        refreshTitles()
    }

    func refreshTitles() {
        for pane in panes { pane.refresh(active: root?.activePane === pane.session) }
        if let root, let controller = root.mirrorWindowController, controller.deviceName != root.title {
            controller.updateDeviceName(root.title)
        }
    }

    func tile() {
        tiled = true
        for pane in visible { pane.restoreFrame = nil }
        relayout()
    }

    func zoom(_ session: MirrorSession) {
        guard session.isCurrent, let pane = pane(for: session), session.usesPanes else { return }
        activate(session)
        tiled = false
        if let old = pane.restoreFrame {
            pane.restoreFrame = nil
            pane.place(DesktopGeometry.fit(old, in: workArea))
        } else {
            pane.restoreFrame = pane.frame
            pane.place(workArea)
        }
    }

    func move(_ pane: DesktopPane, to proposed: CGRect, resizing: Bool) {
        guard panes.contains(where: { $0 === pane }) else { return }
        tiled = false
        pane.restoreFrame = nil
        var rect = proposed
        if resizing {
            rect.size.width = min(workArea.maxX - rect.minX, max(210, rect.size.width))
            rect.size.height = min(workArea.maxY - rect.minY, max(142, rect.size.height))
        }
        pane.place(DesktopGeometry.fit(rect, in: workArea))
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        relayout()
    }

    private func relayout() {
        guard bounds.width > 20, bounds.height > 50 else { return }
        let shown = visible
        for (index, pane) in shown.enumerated() {
            let rect: CGRect
            if root?.usesPanes != true { rect = bounds }
            else if pane.restoreFrame != nil { rect = workArea }
            else if tiled && shown.count == 1 { rect = defaultFrame }
            else if tiled { rect = DesktopGeometry.tile(index, count: shown.count, in: workArea) }
            else { rect = DesktopGeometry.fit(pane.frame, in: workArea) }
            pane.place(rect)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()
        menu.addItem(withTitle: "打开或切换应用…", action: #selector(openApps), keyEquivalent: "").target = self
        if root?.usesPanes == true {
            menu.addItem(withTitle: "平铺所有窗口", action: #selector(tileAll), keyEquivalent: "").target = self
        }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func openApps() { root?.mirrorWindowController?.showDesktopApps() }
    @objc private func tileAll() { tile() }

    func resizeStreams() {
        for pane in visible { pane.session?.mirrorWindowController?.scheduleDesktopResize() }
    }
}

final class DesktopPane: NSView {
    weak var session: MirrorSession?
    let video: MirrorMTKView
    private let caption = NSTextField(labelWithString: "")
    private lazy var minimizeButton = TrafficLightButton.minimize(target: self, action: #selector(minimize))
    private lazy var zoomButton = TrafficLightButton.fullScreen(target: self, action: #selector(toggleZoom))
    private lazy var closeButton = TrafficLightButton.close(target: self, action: #selector(closePane))
    private var lights: [TrafficLightButton] { [closeButton, minimizeButton, zoomButton] }
    private var hoveringLights = false
    private var active = false
    private let grip = NSImageView()
    private var gesture: (point: CGPoint, frame: CGRect, resize: Bool)?
    private var canvas: DesktopCanvas? { superview as? DesktopCanvas }
    private var resizeZone: CGRect { CGRect(x: bounds.width - 21, y: bounds.height - 21, width: 21, height: 21) }
    override var isFlipped: Bool { true }
    var restoreFrame: CGRect? {
        didSet {
            let maximized = restoreFrame != nil
            guard maximized != (oldValue != nil) else { return }
            session?.isPaneMaximized = maximized
            session?.desktopParent?.objectWillChange.send()
            zoomButton.setSymbol(maximized ? "arrow.down.right.and.arrow.up.left" : "plus", label: maximized ? "还原" : "最大化")
        }
    }

    init(session: MirrorSession, video: MirrorMTKView) {
        self.session = session
        self.video = video
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        video.translatesAutoresizingMaskIntoConstraints = true
        video.autoresizingMask = []
        addSubview(video)
        guard session.usesPanes else { return }
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        caption.font = .systemFont(ofSize: 12, weight: .medium)
        caption.textColor = .white
        caption.lineBreakMode = .byTruncatingTail
        caption.maximumNumberOfLines = 1
        addSubview(caption)
        caption.alignment = .center
        minimizeButton.setSymbol("minus", label: "最小化 (⌘M)")
        zoomButton.setSymbol("plus", label: "最大化")
        closeButton.setSymbol("xmark", label: "关闭此窗口 (⌘W)")
        for button in lights { addSubview(button) }
        addTrackingArea(NSTrackingArea(rect: CGRect(x: 5, y: 4, width: 63, height: 22),
                                       options: [.activeInKeyWindow, .mouseEnteredAndExited], owner: self))
        grip.image = NSImage(systemSymbolName: "arrow.down.right", accessibilityDescription: "拖动调整窗口大小")
        grip.wantsLayer = true
        grip.layer?.cornerRadius = 4
        grip.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.58).cgColor
        grip.contentTintColor = .white
        grip.toolTip = "拖动右下角调整窗口大小"
        addSubview(grip)
    }
    required init?(coder: NSCoder) { nil }

    private func refreshLights() {
        for button in lights { button.updateVisualState(isWindowActive: active, isGroupHovered: hoveringLights) }
    }

    override func mouseEntered(with event: NSEvent) { hoveringLights = true; refreshLights() }
    override func mouseExited(with event: NSEvent) { hoveringLights = false; refreshLights() }

    func refresh(active: Bool) {
        guard let session, session.usesPanes else { return }
        let name = session.foregroundApp?.name ?? session.projection?.app.name ?? "应用"
        caption.stringValue = session.isStreaming ? name : "\(name) · \(session.phase.rawValue)"
        self.active = active
        refreshLights()
        caption.textColor = .white.withAlphaComponent(active ? 0.94 : 0.56)
        layer?.backgroundColor = NSColor(srgbRed: 0.16, green: 0.17, blue: 0.21, alpha: 1).cgColor
        layer?.borderColor = NSColor.white.withAlphaComponent(active ? 0.54 : 0.18).cgColor
    }

    func place(_ rect: CGRect) {
        guard rect.width > 0, rect.height > 0 else { return }
        let resized = frame.size != rect.size
        frame = rect
        guard resized else { return }
        let h = DesktopGeometry.title
        if session?.usesPanes == true {
            caption.frame = CGRect(x: 68, y: 6, width: max(1, bounds.width - 136), height: 18)
            for (index, button) in lights.enumerated() {
                button.frame = CGRect(x: 11 + CGFloat(index * 19), y: 9, width: 12, height: 12)
            }
            grip.frame = resizeZone.insetBy(dx: 2, dy: 2)
            video.frame = CGRect(x: 1, y: h, width: max(1, rect.width - 2), height: max(1, rect.height - h - 2))
        } else { video.frame = bounds }
        session?.mirrorWindowController?.scheduleDesktopResize()
    }

    @objc private func minimize() { if let session { canvas?.minimize(session) } }
    @objc private func toggleZoom() { if let session { canvas?.zoom(session) } }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard session?.usesPanes == true else { return }
        addCursorRect(CGRect(x: 68, y: 0, width: max(1, bounds.width - 68), height: DesktopGeometry.title), cursor: .openHand)
        addCursorRect(resizeZone, cursor: .crosshair)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        if session?.usesPanes == true, bounds.contains(p) {
            for button in lights where button.frame.insetBy(dx: -3, dy: -4).contains(p) { return button }
            if p.y < DesktopGeometry.title || resizeZone.contains(p) { return self }
        }
        return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {
        guard let session, session.usesPanes, let canvas else { return }
        let p = convert(event.locationInWindow, from: nil)
        canvas.activate(session)
        if event.clickCount == 2 { toggleZoom(); return }
        gesture = (canvas.convert(event.locationInWindow, from: nil), frame, resizeZone.contains(p))
    }

    override func mouseDragged(with event: NSEvent) {
        guard let gesture, let canvas else { return }
        let p = canvas.convert(event.locationInWindow, from: nil)
        var frame = gesture.frame
        let dx = p.x - gesture.point.x, dy = p.y - gesture.point.y
        if gesture.resize {
            frame.size.width += dx
            frame.size.height += dy
        } else {
            if frame.width >= canvas.bounds.width - 2 * DesktopGeometry.gap {
                let pointerRatio = (gesture.point.x - frame.minX) / frame.width
                frame.size = restoreFrame?.size ?? CGSize(width: frame.width * 0.76, height: frame.height * 0.76)
                frame.origin.x = gesture.point.x - frame.width * pointerRatio
                self.gesture = (gesture.point, frame, false)
            }
            frame.origin.x += dx
            frame.origin.y += dy
        }
        canvas.move(self, to: frame, resizing: gesture.resize)
    }

    override func mouseUp(with event: NSEvent) { gesture = nil }

    override func rightMouseDown(with event: NSEvent) {
        guard let session else { return }
        canvas?.activate(session)
        let menu = NSMenu()
        for (title, action) in [("最小化", #selector(minimize)), (restoreFrame == nil ? "最大化" : "还原", #selector(toggleZoom)),
                                ("平铺所有窗口", #selector(tile)), ("返回", #selector(back))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        if session.desktopParent != nil {
            menu.addItem(.separator())
            menu.addItem(withTitle: "关闭此窗口", action: #selector(closePane), keyEquivalent: "").target = self
        }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func tile() { canvas?.tile() }
    @objc private func back() { if session?.canControl == true { video.inputController.sendBack() } }
    @objc private func closePane() { session?.requestUserStop() }
}
