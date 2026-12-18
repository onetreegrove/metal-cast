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
    private weak var workspace: DesktopWorkspace?
    private var nextActivation: UUID?
    // Saved order is independent of the order in which stream setup finishes.
    // An explicit activation removes the pane from this background group.
    private var restoreOrder: [UUID] = []
    private var hiddenForDesktop: [UUID] = []
    private var visibilityPending = false
    var showingDesktop: Bool { !hiddenForDesktop.isEmpty }
    private var visible: [DesktopPane] { panes.filter { !$0.isHidden } }
    override var isFlipped: Bool { true }
    private var workArea: CGRect { bounds.insetBy(dx: DesktopGeometry.gap, dy: DesktopGeometry.gap) }

    init(root: MirrorSession, workspace: DesktopWorkspace?) {
        self.root = root
        self.workspace = workspace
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

    func saveSession() {
        guard let snapshot = sessionSnapshot() else { return }
        workspace?.saveSession(snapshot)
    }

    func sessionSnapshot() -> DesktopSessionSnapshot? {
        guard let workspace, let root, root.desktopHost != nil else { return nil }
        // Include both in-flight starts, even before they have attached a view.
        let manual = subviews.reversed().compactMap { ($0 as? DesktopPane)?.session }
            .filter { !restoreOrder.contains($0.id) }
        let restored = restoreOrder.compactMap { id in root.desktopChildren.first { $0.id == id } }
        let windows = (manual + restored).compactMap { session -> DesktopSessionWindow? in
            let view = pane(for: session)
            let resuming = view?.wasRestored ?? restoreOrder.contains(session.id)
            guard session.isStreaming || session.recoveringDesktop || session.replacement != nil ||
                  (resuming && session.phase == .starting),
                  let app = session.projection?.app, app.space == .personal(workspace.user) else { return nil }
            if let view { remember(view) }
            let minimized = session.isPaneMinimized && !hiddenForDesktop.contains(session.id)
            return DesktopSessionWindow(appID: app.id, minimized: minimized, name: app.name, isSystem: app.isSystem)
        }
        return DesktopSessionSnapshot(frame: window?.frame, windows: windows + workspace.pendingWindows)
    }

    func prepare(_ session: MirrorSession, restoring window: DesktopSessionWindow?) {
        if let window {
            restoreOrder.append(session.id)
            session.isPaneMinimized = window.minimized
            return
        }
        if let app = session.projection?.app { workspace?.cancelPendingOpen(app) }
        workspace?.dismiss()
        hiddenForDesktop.removeAll()
        nextActivation = session.id
        root?.desktopNotice = nil
    }

    func showFailure(_ message: String) { root?.desktopNotice = message }

    // Keep the same NSView in the stacking order until the new stream is bound.
    func transfer(from old: MirrorSession, to new: MirrorSession) {
        pane(for: old)?.session = new
        restoreOrder = restoreOrder.map { $0 == old.id ? new.id : $0 }
        hiddenForDesktop = hiddenForDesktop.map { $0 == old.id ? new.id : $0 }
        if nextActivation == old.id { nextActivation = new.id }
        if root?.selectedPaneID == old.id { root?.selectedPaneID = new.id }
        refreshTitles()
    }

    func attach(_ session: MirrorSession, video: MirrorMTKView) {
        guard session.isCurrent, session.desktopRoot === root else { return }
        if let existing = pane(for: session) {
            existing.replaceVideo(video)
            if root?.activePane === session && canFocusVideo { window?.makeFirstResponder(video) }
            refreshTitles()
            return
        }
        let rank = restoreOrder.firstIndex(of: session.id)
        let restoring = rank != nil
        let pane = DesktopPane(session: session, video: video, wasRestored: restoring)
        panes.append(pane)
        if let rank, let behind = restoreOrder.dropFirst(rank + 1).lazy.compactMap({ id in
            self.panes.first { $0.session?.id == id }
        }).first {
            addSubview(pane, positioned: .above, relativeTo: behind)
        } else if restoring, let back = subviews.first(where: { $0 is DesktopPane }) {
            addSubview(pane, positioned: .below, relativeTo: back)
        } else {
            addSubview(pane)
        }
        if session.usesPanes {
            if restoring && showingDesktop && !session.isPaneMinimized && nextActivation != session.id {
                hiddenForDesktop.insert(session.id, at: 0)
                session.isPaneMinimized = true
            }
            pane.isHidden = session.isPaneMinimized
            restorePlacement(for: pane)
            if !pane.isHidden && nextActivation == session.id {
                activate(session)
            } else if restoring && nextActivation == nil && frontPane === pane {
                select(pane)
            }
        } else { relayout() }
        refreshTitles()
    }

    private func restorePlacement(for pane: DesktopPane) {
        guard let app = pane.session?.projection?.app else { return }
        if let placement = workspace?.windowPlacement(for: app, aspect: pane.aspect) {
            pane.placement = placement
        } else {
            let others = visible.filter { $0 !== pane }.map(\.frame)
            let frame = DesktopGeometry.initialFrame(aspect: pane.aspect, in: workArea, occupied: others)
            pane.placement = DesktopWindowPlacement(frame: frame)
        }
        layout(pane)
    }

    private func layout(_ pane: DesktopPane) {
        guard workArea.width > DesktopGeometry.border, workArea.height > DesktopGeometry.header else { return }
        pane.place(pane.placement.displayedFrame(aspect: pane.aspect, in: workArea))
    }

    func remember(_ pane: DesktopPane) {
        guard let app = pane.session?.projection?.app else { return }
        workspace?.savePlacement(pane.placement, for: app, aspect: pane.aspect)
    }

    func applicationChanged(in session: MirrorSession) {
        guard let pane = pane(for: session) else { return }
        pane.sizing = DesktopPane.sizing(for: session)
        restorePlacement(for: pane)
    }

    func updateOrientation(for session: MirrorSession, requested: DesktopOrientation?) {
        guard let pane = pane(for: session) else { return }
        let old = pane.aspect
        pane.sizing.requested = requested
        if requested != nil { pane.sizing.rotatedFrame = nil }
        if old != pane.aspect { refit(pane, previousAspect: old) }
    }

    func acceptRotatedFrame(for session: MirrorSession, orientation: DesktopOrientation) {
        guard let pane = pane(for: session), pane.sizing.shape == .automatic,
              pane.sizing.requested == nil, pane.sizing.rotatedFrame == nil else { return }
        let old = pane.aspect
        pane.sizing.rotatedFrame = orientation
        if old != pane.aspect { refit(pane, previousAspect: old) }
    }

    func changeShape(_ shape: DesktopWindowShape, for session: MirrorSession) {
        guard let pane = pane(for: session) else { return }
        let old = pane.aspect
        pane.sizing.shape = shape
        pane.sizing.rotatedFrame = nil
        if old != pane.aspect { refit(pane, previousAspect: old) }
    }

    private func refit(_ pane: DesktopPane, previousAspect: CGFloat?) {
        guard let app = pane.session?.projection?.app, let workspace,
              workArea.width > 0, workArea.height > DesktopGeometry.header else { return }
        workspace.savePlacement(pane.placement, for: app, aspect: previousAspect)
        // A launcher can start in portrait and switch to a landscape activity.
        // Restore that activity's direction without disturbing any other pane.
        if let previous = workspace.windowPlacement(for: app, aspect: pane.aspect) {
            pane.placement = previous
        } else {
            pane.placement.frame = DesktopGeometry.reoriented(pane.placement.frame, aspect: pane.aspect, in: workArea)
        }
        layout(pane)
        remember(pane)
    }

    func detach(_ session: MirrorSession) {
        restoreOrder.removeAll { $0 == session.id }
        hiddenForDesktop.removeAll { $0 == session.id }
        if nextActivation == session.id { nextActivation = nil }
        guard let pane = pane(for: session) else { return }
        if session.hasReceivedFirstFrame { remember(pane) }
        pane.video.endManualInput()
        pane.removeFromSuperview()
        panes.removeAll { $0 === pane }
        guard let root, root.isCurrent else { return }
        if root.selectedPaneID == session.id { focusNext() } else { updateVisibility() }
    }

    private var frontPane: DesktopPane? {
        subviews.reversed().compactMap { $0 as? DesktopPane }.first {
            !$0.isHidden && $0.session?.isCurrent == true
        }
    }

    private func focusNext() {
        if let next = frontPane {
            select(next)
            refreshTitles()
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
        if root.selectedPaneID == session.id { focusNext() } else { updateVisibility() }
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
        pane.placement.maximized = false
        pane.placement.snappedRight = right
        layout(pane)
        remember(pane)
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
        restoreOrder.removeAll { $0 == session.id }
        // A click in the front window does not change stacking or occlusion.
        // In particular, don't restyle every pane (including its tracking areas).
        if !pane.isHidden, subviews.last === pane, root.activePane === session {
            select(pane)
            root.recordDesktopInteraction()
            return
        }
        if pane.isHidden {
            pane.isHidden = false
            layout(pane)
            pane.video.needsDisplay = true
        }
        if subviews.last !== pane { addSubview(pane, positioned: .above, relativeTo: nil) }
        select(pane)
        refreshTitles()
        root.recordDesktopInteraction()
    }

    private func select(_ pane: DesktopPane) {
        guard let root, let session = pane.session else { return }
        if root.activePane !== session { root.activePane?.mirrorWindowController?.mtkView.endManualInput() }
        if root.selectedPaneID != session.id { root.selectedPaneID = session.id }
        if let window, window.firstResponder !== pane.video, canFocusVideo { window.makeFirstResponder(pane.video) }
    }

    // Geometry changes arrive in bursts (tiling, live resize and dragging).
    // Focus and visibility changes are applied synchronously.
    fileprivate func geometryChanged() {
        guard root?.desktopHost != nil, !visibilityPending else { return }
        visibilityPending = true
        DispatchQueue.main.async { [weak self] in
            self?.visibilityPending = false
            self?.updateVisibility()
        }
    }

    func updateVisibility() {
        guard let root, root.desktopHost != nil, root.isCurrent else { return }
        let host = root.presentWindow ? window : nil
        let minimized = host?.isMiniaturized == true
        let hidden = host.map { !$0.occlusionState.contains(.visible) } ?? false
        let selected = root.activePane
        var above = [CGRect]()
        var woke = false
        for case let pane as DesktopPane in subviews.reversed() {
            guard let session = pane.session, session.isCurrent else { continue }
            let state: DesktopVisibility
            if minimized || pane.isHidden {
                state = .minimized
            } else if hidden || DesktopVisibility.covered(pane.convert(pane.video.frame, to: self), by: above) {
                state = .occluded
            } else {
                state = session === selected && host?.isKeyWindow != false ? .foreground : .background
            }
            if !pane.isHidden { above.append(pane.frame) }
            if session.desktopVisibility.suspended && !state.suspended { woke = true }
            session.setDesktopVisibility(state)
        }
        if woke { root.recordDesktopInteraction() }
    }

    func refreshTitles() {
        updateVisibility()
        for pane in panes { pane.refresh(active: root?.activePane === pane.session) }
        if let root, let controller = root.mirrorWindowController, controller.deviceName != root.title {
            controller.updateDeviceName(root.title)
        }
    }

    /// Tiling is a single user action. A later launch or dismissal is local to one window.
    func tile() {
        guard root?.usesPanes == true else { return }
        let shown = visible
        let frames = DesktopGeometry.arrange(shown.map(\.aspect), in: workArea)
        for (pane, frame) in zip(shown, frames) {
            pane.placement = DesktopWindowPlacement(frame: frame)
            pane.place(frame)
            remember(pane)
        }
    }

    func zoom(_ session: MirrorSession) {
        guard session.isCurrent, let pane = pane(for: session), session.usesPanes else { return }
        activate(session)
        pane.placement.maximized.toggle()
        layout(pane)
        remember(pane)
    }

    func move(_ pane: DesktopPane, to proposed: CGRect, resizingFrom original: CGRect?) {
        guard panes.contains(where: { $0 === pane }) else { return }
        let frame: CGRect
        if let original {
            let delta = CGSize(width: proposed.width - original.width, height: proposed.height - original.height)
            frame = DesktopGeometry.resized(original, delta: delta, aspect: pane.aspect, in: workArea)
        } else {
            frame = DesktopGeometry.positioned(proposed, aspect: pane.aspect, in: workArea)
        }
        pane.placement = DesktopWindowPlacement(frame: frame)
        pane.place(frame)
        root?.recordDesktopInteraction()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = frame.size != newSize
        super.setFrameSize(newSize)
        if changed { relayout() }
    }

    private func relayout() {
        guard bounds.width > 20, bounds.height > 50 else { return }
        for pane in visible {
            if root?.usesPanes == true { layout(pane) }
            else { pane.place(bounds) }
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()
        menu.addItem(withTitle: "打开或切换应用…", action: #selector(openApps), keyEquivalent: "").target = self
        if root?.usesPanes == true {
            menu.addItem(withTitle: "平铺可见窗口", action: #selector(tileAll), keyEquivalent: "").target = self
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
    let wasRestored: Bool
    private(set) var video: MirrorMTKView
    var sizing: DesktopPaneSizing
    var aspect: CGFloat? { sizing.aspect }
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
    var placement = DesktopWindowPlacement(frame: .zero) {
        didSet {
            let maximized = placement.maximized
            guard maximized != oldValue.maximized else { return }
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

    init(session: MirrorSession, video: MirrorMTKView, wasRestored: Bool) {
        self.session = session
        self.wasRestored = wasRestored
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

    func replaceVideo(_ view: MirrorMTKView) {
        view.translatesAutoresizingMaskIntoConstraints = true
        view.autoresizingMask = []
        view.frame = video.frame
        replaceSubview(video, with: view)
        video = view
    }

    func refresh(active: Bool) {
        guard let session, session.usesPanes else { return }
        let name = session.foregroundApp?.name ?? session.projection?.app.name ?? "应用"
        let detail = session.replacement?.message ?? (session.recoveringDesktop ? session.desktopRetry.message : session.phase.rawValue)
        caption.stringValue = session.isStreaming
            ? (session.decoderMode == .software ? "\(name) · 软件解码" : name)
            : "\(name) · \(detail)"
        caption.toolTip = "\(name) · \(session.decoderLabel)"
        self.active = active
        refreshLights()
        caption.textColor = .white.withAlphaComponent(active ? 0.94 : 0.56)
        layer?.backgroundColor = NSColor(srgbRed: 0.16, green: 0.17, blue: 0.21, alpha: 1).cgColor
        layer?.borderColor = NSColor.white.withAlphaComponent(active ? 0.54 : 0.18).cgColor
    }

    func place(_ rect: CGRect) {
        guard rect.width > 0, rect.height > 0 else { return }
        let resized = frame.size != rect.size
        if frame != rect { canvas?.geometryChanged() }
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
            if placement.maximized || frame.width >= canvas.bounds.width - 2 * DesktopGeometry.gap {
                let pointerRatio = (gesture.point.x - frame.minX) / frame.width
                frame.size = placement.maximized ? placement.frame.size : CGSize(width: frame.width * 0.76, height: frame.height * 0.76)
                frame.origin.x = gesture.point.x - frame.width * pointerRatio
                self.gesture = (gesture.point, frame, false)
            }
            frame.origin.x += dx
            frame.origin.y += dy
        }
        canvas.move(self, to: frame, resizingFrom: gesture.resize ? gesture.frame : nil)
    }

    override func mouseUp(with event: NSEvent) {
        if let gesture, gesture.frame != frame { canvas?.remember(self) }
        gesture = nil
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let session else { return }
        canvas?.activate(session)
        let menu = NSMenu()
        for (title, action) in [("最小化", #selector(minimize)), (placement.maximized ? "还原" : "最大化", #selector(toggleZoom)),
                                ("平铺可见窗口", #selector(tile)), ("返回", #selector(back))] {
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
            menu.addItem(withTitle: session.decoderLabel, action: nil, keyEquivalent: "")
            menu.addItem(withTitle: session.userStopTitle, action: #selector(closePane), keyEquivalent: "").target = self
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
