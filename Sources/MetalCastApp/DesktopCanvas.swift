import AppKit
import MetalCastCore
import SwiftUI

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
            pane.place(defaultFrame(for: pane))
            if tiled { relayout() }
            if !pane.isHidden && nextActivation == session.id { activate(session) }
        } else { relayout() }
        refreshTitles()
    }

    private func defaultFrame(for pane: DesktopPane) -> CGRect {
        let offset = CGFloat((max(1, visible.count) - 1) % 5) * 18
        let slot = workArea.insetBy(dx: floor(workArea.width * 0.08), dy: floor(workArea.height * 0.05))
        let frame = DesktopGeometry.contained(pane.aspect, in: slot).offsetBy(dx: offset, dy: offset)
        return DesktopGeometry.positioned(frame, aspect: pane.aspect, in: workArea)
    }

    func applicationChanged(in session: MirrorSession) {
        guard let pane = pane(for: session) else { return }
        pane.sizing = DesktopPane.sizing(for: session)
        refit(pane)
    }

    func updateOrientation(for session: MirrorSession, requested: DesktopOrientation?) {
        guard let pane = pane(for: session) else { return }
        let old = pane.aspect
        pane.sizing.requested = requested
        if requested != nil { pane.sizing.rotatedFrame = nil }
        if old != pane.aspect { refit(pane) }
    }

    func acceptRotatedFrame(for session: MirrorSession, orientation: DesktopOrientation) {
        guard let pane = pane(for: session), pane.sizing.shape == .automatic,
              pane.sizing.requested == nil, pane.sizing.rotatedFrame == nil else { return }
        let old = pane.aspect
        pane.sizing.rotatedFrame = orientation
        if old != pane.aspect { refit(pane) }
    }

    func changeShape(_ shape: DesktopWindowShape, for session: MirrorSession) {
        guard let pane = pane(for: session) else { return }
        pane.sizing.shape = shape
        pane.sizing.rotatedFrame = nil
        refit(pane)
    }

    private func refit(_ pane: DesktopPane) {
        guard workArea.width > 0, workArea.height > DesktopGeometry.header else { return }
        if let old = pane.restoreFrame {
            pane.restoreFrame = DesktopGeometry.reoriented(old, aspect: pane.aspect, in: workArea)
        }
        if !tiled && pane.restoreFrame == nil && pane.snappedRight == nil {
            pane.place(DesktopGeometry.reoriented(pane.frame, aspect: pane.aspect, in: workArea))
        } else { relayout() }
    }

    private func manualFrame(for pane: DesktopPane) -> CGRect {
        if pane.restoreFrame != nil { return DesktopGeometry.contained(pane.aspect, in: workArea) }
        if let right = pane.snappedRight {
            let half = DesktopGeometry.tile(right ? 1 : 0, count: 2, in: workArea)
            return DesktopGeometry.contained(pane.aspect, in: half)
        }
        return DesktopGeometry.positioned(pane.frame, aspect: pane.aspect, in: workArea)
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
        tiled = false
        pane.restoreFrame = nil
        pane.snappedRight = right
        pane.place(manualFrame(for: pane))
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
            else { pane.place(manualFrame(for: pane)) }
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
        for pane in panes { pane.restoreFrame = nil; pane.snappedRight = nil }
        relayout()
    }

    func zoom(_ session: MirrorSession) {
        guard session.isCurrent, let pane = pane(for: session), session.usesPanes else { return }
        activate(session)
        tiled = false
        if let old = pane.restoreFrame {
            pane.restoreFrame = nil
            pane.place(DesktopGeometry.positioned(old, aspect: pane.aspect, in: workArea))
        } else {
            pane.restoreFrame = pane.frame
            pane.place(manualFrame(for: pane))
        }
    }

    func move(_ pane: DesktopPane, to proposed: CGRect, resizingFrom original: CGRect?) {
        guard panes.contains(where: { $0 === pane }) else { return }
        tiled = false
        pane.restoreFrame = nil
        pane.snappedRight = nil
        if let original {
            let delta = CGSize(width: proposed.width - original.width, height: proposed.height - original.height)
            pane.place(DesktopGeometry.resized(original, delta: delta, aspect: pane.aspect, in: workArea))
        } else {
            pane.place(DesktopGeometry.positioned(proposed, aspect: pane.aspect, in: workArea))
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        relayout()
    }

    private func relayout() {
        guard bounds.width > 20, bounds.height > 50 else { return }
        let shown = visible
        if root?.usesPanes != true {
            for pane in shown { pane.place(bounds) }
        } else if !tiled {
            for pane in shown { pane.place(manualFrame(for: pane)) }
        } else if shown.count == 1 {
            shown[0].place(defaultFrame(for: shown[0]))
        } else {
            let frames = DesktopGeometry.arrange(shown.map(\.aspect), in: workArea)
            for (pane, frame) in zip(shown, frames) { pane.place(frame) }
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
    var sizing: DesktopPaneSizing
    var aspect: CGFloat? { sizing.aspect }
    var snappedRight: Bool?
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

    static func sizing(for session: MirrorSession) -> DesktopPaneSizing {
        guard let app = session.projection?.app, let workspace = session.desktopParent?.mirrorWindowController?.desktopWorkspace else {
            return DesktopPaneSizing(display: .init(), launch: nil, shape: .free)
        }
        let settings = workspace.owner.appOptions(for: session.device, app: app).displaySettings
        return DesktopPaneSizing(display: settings, launch: session.desktopLaunchOrientation, shape: workspace.windowShape(for: app))
    }

    init(session: MirrorSession, video: MirrorMTKView) {
        self.session = session
        self.video = video
        sizing = Self.sizing(for: session)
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
            let narrow = bounds.width < 205
            caption.alignment = narrow ? .left : .center
            caption.frame = CGRect(x: 68, y: 6, width: max(1, bounds.width - (narrow ? 74 : 136)), height: 18)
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
            if restoreFrame != nil || frame.width >= canvas.bounds.width - 2 * DesktopGeometry.gap {
                let pointerRatio = (gesture.point.x - frame.minX) / frame.width
                frame.size = restoreFrame?.size ?? CGSize(width: frame.width * 0.76, height: frame.height * 0.76)
                frame.origin.x = gesture.point.x - frame.width * pointerRatio
                self.gesture = (gesture.point, frame, false)
            }
            frame.origin.x += dx
            frame.origin.y += dy
        }
        canvas.move(self, to: frame, resizingFrom: gesture.resize ? gesture.frame : nil)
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
        if let workspace = session.desktopParent?.mirrorWindowController?.desktopWorkspace,
           let app = session.projection?.app {
            let submenu = NSMenu()
            for shape in DesktopWindowShape.allCases {
                let item = submenu.addItem(withTitle: shape.title, action: #selector(setWindowShape(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = shape.rawValue
                item.state = workspace.windowShape(for: app) == shape ? .on : .off
            }
            menu.addItem(withTitle: "窗口比例", action: nil, keyEquivalent: "").submenu = submenu
            menu.addItem(.separator())
            menu.addItem(withTitle: "关闭此窗口", action: #selector(closePane), keyEquivalent: "").target = self
        }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func setWindowShape(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let shape = DesktopWindowShape(rawValue: raw),
              let session, let app = session.projection?.app else { return }
        session.desktopParent?.mirrorWindowController?.desktopWorkspace?.setWindowShape(shape, for: app)
    }

    @objc private func tile() { canvas?.tile() }
    @objc private func back() { if session?.canControl == true { video.inputController.sendBack() } }
    @objc private func closePane() { session?.requestUserStop() }
}
