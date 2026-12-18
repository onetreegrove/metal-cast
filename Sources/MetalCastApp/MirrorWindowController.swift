import AppKit
import MetalKit
import SwiftUI
import MetalCastCore
import MetalCastMedia

public final class MirrorWindowController: NSWindowController, NSWindowDelegate, DockToolbarDelegate {
    private typealias PrefKey = MirrorLayoutKey

    private weak var mirror: MirrorSession?
    private let isAppWindow: Bool
    nonisolated private let desktop: DesktopConfiguration?
    // Accessed under rendererLock on the decode callback.
    nonisolated(unsafe) private var lastDecodedSize = CGSize.zero
    nonisolated(unsafe) private var waitingForDesktopFrame = false
    private var previewLayer: CALayer?
    private var resizeTask: Task<Void, Never>?
    private var lastResize: DisplaySize?
    private var desktopSheet: NSWindow?
    private(set) var desktopCanvas: DesktopCanvas?
    private(set) var desktopWorkspace: DesktopWorkspace?
    private var desktopLayers: [NSView] = []
    private var desktopLights: TrafficLightGroupView?
    private var desktopPanel: NSView?
    private var focusedVideo: MirrorMTKView? { mirror?.activePane?.mirrorWindowController?.mtkView ?? mtkView }

    func applyAppInput(_ allowed: Bool) {
        mtkView.inputController.projection?.allowClipboardPaste = allowed
    }

    public let serial: String
    private let geometryKey: String
    public private(set) var deviceName: String
    public let isReadOnly: Bool
    public private(set) var isAudioEnabled: Bool
    var rendererReady: Bool { renderer != nil }
    var lastPresentation: ContinuousClock.Instant? { renderer?.lastPresentation }

    private var desktopRefresh = 60

    private func refreshDesktopRate() {
        guard let mirror, mirror.isDesktop else { return }
        let maximum = Int(mirror.options.selectedFps)
        let refresh = mtkView.window?.screen?.maximumFramesPerSecond ?? 60
        desktopRefresh = maximum > 0 ? min(maximum, refresh) : refresh
    }

    func expectInputResponse() {
        renderer?.expectInputResponse(fps: desktopRefresh)
    }

    func setDesktopFrameRate(for visibility: DesktopVisibility, limited: Bool) {
        switch visibility {
        case .foreground:
            refreshDesktopRate()
            // Network and software caps are already enforced by the encoder.
            // Keep ordinary on-demand drawing, with no interaction burst.
            renderer?.setFrameRate(limited ? .unlimited : .desktop)
        case .background: renderer?.setFrameRate(.background)
        case .occluded, .minimized: renderer?.setFrameRate(.suspended)
        }
    }

    func setAudioUnavailable() {
        isAudioEnabled = false
        toolbarView?.setAudioEnabled(false)
        mtkView.showFeedback("设备音频不可用，视频投屏继续")
    }
    private var initialWidth: CGFloat
    private var initialHeight: CGFloat

    private var containerView: NSView!
    public private(set) var mtkView: MirrorMTKView!
    private let rendererLock = NSLock()
    nonisolated(unsafe) private var _renderer: MetalRenderer?
    #if DEBUG
    nonisolated(unsafe) private var testPresentationProbe: (@Sendable (CVPixelBuffer, Int64) -> Void)?
    func observeTestPresentations(_ callback: (@Sendable (CVPixelBuffer, Int64) -> Void)?) {
        rendererLock.withLock { testPresentationProbe = callback }
    }
    private struct TestFrame: @unchecked Sendable { let image: CVPixelBuffer }
    #endif
    private var renderer: MetalRenderer? {
        get {
            rendererLock.lock()
            defer { rendererLock.unlock() }
            return _renderer
        }
        set {
            rendererLock.lock()
            _renderer = newValue
            rendererLock.unlock()
        }
    }
    private var toolbarView: DockToolbarView!
    private var autoClick: AutoClickModel?
    private var autoPanel: AutoClickPanelController?
    private var autoOverlay: AutoClickOverlay?
    var onAutoClickActivity: ((Bool) -> Void)?
    private var windowControls: MirrorWindowControls!

    private var initialContentWidth: CGFloat?
    private var toolbarPosition: DockToolbarPosition = .right
    private var isToolbarHidden = false
    public private(set) var isAlwaysOnTop = false
    private var activeConstraints: [NSLayoutConstraint] = []
    private var keyMonitor: Any?
    private var appResignObserver: Any?
    private var isTornDown = false
    private var isRotatingDevice = false
    private var lastRequestedRotation: Int?
    private var isApplyingProgrammaticFrame = false
    private var isCorrectingWindowFrame = false
    private var liveResizeUsesWidth: Bool?

    private let rightToolbarWidth: CGFloat = 44
    private let bottomToolbarHeight: CGFloat = 40
    private let windowCornerRadius: CGFloat = 10
    private static let sharedCIContext = CIContext()

    public var onClose: (() -> Void)?

    init(
        serial: String,
        deviceName: String,
        projection: AppProjection? = nil,
        desktopHost: DesktopConfiguration? = nil,
        width: Int = 720,
        height: Int = 1600,
        isReadOnly: Bool = false,
        isAudioEnabled: Bool = true,
        layout: WindowDefaults = .init(),
        embedded: Bool = false
    ) {
        self.serial = serial
        self.desktop = desktopHost ?? projection?.desktop
        let geometryKey = projection.map {
            $0.desktop == nil ? serial + ".app." + $0.app.id : serial + ".desktop.\($0.app.space.user)"
        } ?? serial
        self.geometryKey = desktopHost == nil ? geometryKey : serial + ".desktop.windows"
        self.deviceName = deviceName
        self.isAppWindow = projection != nil || desktopHost != nil
        self.isReadOnly = isReadOnly
        self.isAudioEnabled = isAudioEnabled
        self.initialWidth = CGFloat(width)
        self.initialHeight = CGFloat(height)

        if embedded {
            // A pane owns its decoder and input, but never creates another Mac window or key monitor.
            super.init(window: nil)
            setupVideo(projection)
            return
        }

        let defaults = UserDefaults.standard
        func stored(_ key: String) -> Any? {
            defaults.object(forKey: key + "." + geometryKey) ?? defaults.object(forKey: key)
        }
        let bottom = layout.dock == .remembered ? stored(PrefKey.toolbarPosition) as? String == "bottom" : layout.dock == .bottom
        let initialToolbarPosition: DockToolbarPosition = bottom ? .bottom : .right
        let initialToolbarHidden = layout.toolbar == .remembered ? (stored(PrefKey.toolbarHidden) as? Bool ?? false) : layout.toolbar == .hidden
        self.toolbarPosition = initialToolbarPosition
        self.isToolbarHidden = initialToolbarHidden

        let extraW: CGFloat = (initialToolbarPosition == .right && !initialToolbarHidden) ? rightToolbarWidth : 0
        let extraH: CGFloat = desktop.map { DesktopCanvas.extraHeight(for: $0.mode) } ??
            ((initialToolbarPosition == .bottom && !initialToolbarHidden) ? bottomToolbarHeight : 0)
        let rawVideoHeight: CGFloat
        switch layout.size {
        case .remembered: rawVideoHeight = CGFloat(stored(PrefKey.videoHeight) as? Double ?? 780)
        case .adaptive: rawVideoHeight = (NSScreen.main?.visibleFrame.height ?? 960) * 0.8
        case .width(let points):
            initialContentWidth = CGFloat(points)
            rawVideoHeight = CGFloat(points) * CGFloat(height) / CGFloat(width)
        }
        let savedOrigin: NSPoint?
        if layout.position == .remembered, let x = stored(PrefKey.originX) as? Double, let y = stored(PrefKey.originY) as? Double {
            savedOrigin = NSPoint(x: x, y: y)
        } else {
            savedOrigin = nil
        }

        let candidateScreen: NSScreen? = {
            if let savedOrigin,
               let matched = NSScreen.screens.first(where: {
                   $0.visibleFrame.intersects(NSRect(origin: savedOrigin, size: NSSize(width: 240, height: 240)))
               }) {
                return matched
            }
            return NSScreen.main ?? NSScreen.screens.first
        }()

        var targetVideoHeight = max(240, rawVideoHeight)
        var targetVideoWidth = round(targetVideoHeight * (CGFloat(width) / CGFloat(height)))
        if let visible = candidateScreen?.visibleFrame {
            let maxW = max(240, floor(visible.width * 0.90) - extraW)
            let maxH = max(240, floor(visible.height * 0.90) - extraH)
            if targetVideoWidth > maxW || targetVideoHeight > maxH {
                let scale = min(maxW / max(1, targetVideoWidth), maxH / max(1, targetVideoHeight))
                targetVideoWidth = floor(targetVideoWidth * scale)
                targetVideoHeight = floor(targetVideoHeight * scale)
            }
        }

        let initialWindowWidth = targetVideoWidth + extraW
        let initialWindowHeight = targetVideoHeight + extraH

        var initialOrigin = NSPoint(x: 120, y: 120)
        if let savedOrigin,
           let matchedScreen = NSScreen.screens.first(where: {
               $0.visibleFrame.intersects(NSRect(origin: savedOrigin, size: NSSize(width: initialWindowWidth, height: initialWindowHeight)))
           }) {
            let visible = matchedScreen.visibleFrame
            initialOrigin.x = max(visible.minX, min(savedOrigin.x, visible.maxX - initialWindowWidth))
            initialOrigin.y = max(visible.minY, min(savedOrigin.y, visible.maxY - initialWindowHeight))
        } else if let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            if layout.position == .center {
                initialOrigin = NSPoint(x: visible.midX - initialWindowWidth / 2, y: visible.midY - initialWindowHeight / 2)
            }
            initialOrigin.x = max(visible.minX, min(initialOrigin.x, visible.maxX - initialWindowWidth))
            initialOrigin.y = max(visible.minY, min(initialOrigin.y, visible.maxY - initialWindowHeight))
        }

        let window = MirrorWindow(
            contentRect: NSRect(x: initialOrigin.x, y: initialOrigin.y, width: initialWindowWidth, height: initialWindowHeight),
            styleMask: [.closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )

        if desktop != nil { window.minSize = NSSize(width: 560, height: 400) }
        window.title = "\(deviceName) - MetalCast"
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.isOpaque = false
        window.hasShadow = true
        window.isReleasedWhenClosed = false
        window.backgroundColor = .clear

        super.init(window: window)
        window.delegate = self

        setupContent(videoWidth: targetVideoWidth, videoHeight: targetVideoHeight, projection: projection)
        setupKeyMonitor()
    }

    public required init?(coder: NSCoder) {
        fatalError()
    }

    deinit {
        let mtk = mtkView
        DispatchQueue.main.async {
            mtk?.gameInputController.deactivateGameMode()
        }
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let obs = appResignObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    private func setupVideo(_ projection: AppProjection?) {
        mtkView = MirrorMTKView(frame: .zero)
        mtkView.isReadOnly = isReadOnly
        mtkView.inputController.projection = projection
        mtkView.inputController.deviceSize = CGSize(width: initialWidth, height: initialHeight)
        renderer = MetalRenderer(metalView: mtkView)
    }

    private func setupDock(_ projection: AppProjection?) {
        toolbarView = DockToolbarView(position: toolbarPosition, appDisplay: projection != nil,
                                      muMu: projection?.screen == .muMuNative || projection?.screen == .muMuVirtual)
        toolbarView.appMenu = { [weak self] in self?.appSwitchMenu() }
        toolbarView.onReopenApp = { [weak self] in
            self?.mirror?.openProjectedApp(restart: false)
        }
        toolbarView.onRestartApp = { [weak self] in self?.mirror?.openProjectedApp(restart: true) }
        toolbarView.onTogglePin = { [weak self] in
            guard let self else { return }
            self.setAlwaysOnTop(!self.isAlwaysOnTop)
            self.mirror?.objectWillChange.send()
            self.mtkView.showFeedback(self.isAlwaysOnTop ? "窗口已置顶" : "已取消窗口置顶", symbolName: "pin.fill")
        }
        toolbarView.onOpenFiles = { [weak self] in
            guard let device = self?.mirror?.device, device.state == .device, device.transportId != nil else {
                self?.mtkView.showFeedback("当前设备连接缺少 transport_id，暂无法打开文件管理")
                return
            }
            FilePanelCoordinator.shared.openOrFocus(device: device)
        }
        toolbarView.delegate = self
        toolbarView.setAudioEnabled(self.isAudioEnabled)
        toolbarView.setReadOnlyMode(self.isReadOnly)
        toolbarView.translatesAutoresizingMaskIntoConstraints = false
        containerView.addSubview(toolbarView)
    }

    private func setupContent(videoWidth: CGFloat, videoHeight: CGFloat, projection: AppProjection?) {
        guard let window = self.window else { return }

        containerView = NSView(frame: window.contentView?.bounds ?? .zero)
        containerView.wantsLayer = true
        containerView.layer?.backgroundColor = NSColor(red: 0.08, green: 0.08, blue: 0.1, alpha: 1.0).cgColor
        containerView.layer?.cornerRadius = windowCornerRadius
        containerView.layer?.cornerCurve = .continuous
        containerView.layer?.masksToBounds = true
        window.contentView = containerView

        if projection != nil || desktop == nil {
            setupVideo(projection)
            window.initialFirstResponder = mtkView
        }
        if desktop == nil {
            mtkView.translatesAutoresizingMaskIntoConstraints = false
            containerView.addSubview(mtkView)
            setupDock(projection)
        }

        // The freeform menu bar owns the host window controls.
        if desktop?.mode == .windows { return }
        windowControls = MirrorWindowControls(window: window, title: deviceName, deviceKey: geometryKey) { [weak self] in
            guard let game = self?.mtkView?.gameInputController else { return false }
            return game.isGameModeActive && !game.isCursorTemporarilyReleased
        }
        windowControls.setWindowActive(window.isKeyWindow)
        windowControls.translatesAutoresizingMaskIntoConstraints = false
        containerView.addSubview(windowControls)
        let headerAnchor: NSView = desktop == nil ? mtkView : containerView
        NSLayoutConstraint.activate([
            windowControls.leadingAnchor.constraint(equalTo: headerAnchor.leadingAnchor),
            windowControls.trailingAnchor.constraint(equalTo: headerAnchor.trailingAnchor),
            windowControls.topAnchor.constraint(equalTo: headerAnchor.topAnchor),
            windowControls.heightAnchor.constraint(equalToConstant: 42)
        ])

        mtkView?.gameInputController.onGameModeStateChanged = { [weak self] isActive in
            self?.toolbarView?.setGameModeActive(isActive)
            self?.windowControls?.refreshState()
        }
        mtkView?.gameInputController.onPointerLockStateChanged = { [weak self] _ in
            self?.windowControls?.refreshState()
        }

        applyLayoutConstraints()
    }

    func setAppSwitchAvailable(_ available: Bool) {
        toolbarView?.appSwitchAvailable = available
    }

    func appSwitchMenu() -> NSMenu {
        let menu = NSMenu(title: "切换应用")
        menu.autoenablesItems = false
        guard let mirror, let original = mirror.projection?.app else { return menu }
        for target in mirror.muMuApps?.targets ?? [] {
            let app = mirror.windowApp(target.app)
            var label = app.id == original.id ? "\(mirror.appTitle ?? app.title)（原投屏应用）" : app.title
            if target.display != mirror.displayID {
                label += target.display == 0 ? " · 主屏" : " · 屏幕 #\(target.display)"
            }
            let item = menu.addItem(withTitle: label, action: #selector(switchApp(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = target
            item.toolTip = target.display == mirror.displayID ? app.packageName : "切换到此任务 · \(app.packageName)"
            item.state = app.id == mirror.foregroundApp?.id ? .on : .off
            item.isEnabled = item.state == .off && mirror.canControl && mirror.muMuApps?.canSwitch == true
        }
        if menu.items.count < 2 {
            menu.addItem(withTitle: "暂无可切换的应用", action: nil, keyEquivalent: "").isEnabled = false
        }
        return menu
    }

    @objc private func switchApp(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? MuMuAppStack.Target else { return }
        mirror?.switchMuMuApp(to: target)
    }

    private func applyLayoutConstraints() {
        guard desktop == nil else { return }
        NSLayoutConstraint.deactivate(activeConstraints)
        activeConstraints.removeAll()

        toolbarView.isHidden = isToolbarHidden

        if isToolbarHidden {
            // MTKView fills the entire window
            activeConstraints = [
                mtkView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
                mtkView.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
                mtkView.topAnchor.constraint(equalTo: containerView.topAnchor),
                mtkView.bottomAnchor.constraint(equalTo: containerView.bottomAnchor)
            ]
        } else {
            switch toolbarPosition {
            case .right:
                activeConstraints = [
                    mtkView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
                    mtkView.topAnchor.constraint(equalTo: containerView.topAnchor),
                    mtkView.bottomAnchor.constraint(equalTo: containerView.bottomAnchor),
                    mtkView.trailingAnchor.constraint(equalTo: toolbarView.leadingAnchor),

                    toolbarView.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
                    toolbarView.topAnchor.constraint(equalTo: containerView.topAnchor),
                    toolbarView.bottomAnchor.constraint(equalTo: containerView.bottomAnchor),
                    toolbarView.widthAnchor.constraint(equalToConstant: rightToolbarWidth)
                ]

            case .bottom:
                activeConstraints = [
                    mtkView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
                    mtkView.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
                    mtkView.topAnchor.constraint(equalTo: containerView.topAnchor),
                    mtkView.bottomAnchor.constraint(equalTo: toolbarView.topAnchor),

                    toolbarView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
                    toolbarView.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
                    toolbarView.bottomAnchor.constraint(equalTo: containerView.bottomAnchor),
                    toolbarView.heightAnchor.constraint(equalToConstant: bottomToolbarHeight)
                ]
            }
        }

        NSLayoutConstraint.activate(activeConstraints)
    }

    private func setupKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self, let window = self.window, window.isKeyWindow, window.attachedSheet == nil else {
                return event
            }

            self.mirror?.recordDesktopInteraction()
            // Arrow events can include .numericPad and .function even on a laptop keyboard.
            let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if self.isAppWindow {
                let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
                if flags == .command, key == "k", self.desktop != nil {
                    if !event.isARepeat { self.showDesktopApps() }
                    return nil
                }
                if let workspace = self.desktopWorkspace {
                    if workspace.panel != nil {
                        if event.keyCode == 53 || (flags == .command && key == "w") {
                            if !event.isARepeat { workspace.dismiss() }
                            return nil
                        }
                        // In particular, keep launcher typing and paste out of Android.
                        return event
                    }
                    if flags == .command && key == "`" {
                        self.desktopCanvas?.cycle()
                        return nil
                    }
                    if flags == [.command, .shift], key == "d" {
                        if !event.isARepeat { self.desktopCanvas?.toggleDesktop() }
                        return nil
                    }
                }
                if flags == .command, self.mirror?.desktopHost != nil, key == "m" || key == "w" {
                    guard !event.isARepeat, let pane = self.mirror?.activePane else { return nil }
                    if key == "m" { self.desktopCanvas?.minimize(pane) }
                    else { pane.requestUserStop() }
                    return nil
                }
                if flags == .command, key == "w", NSApp.modalWindow == nil {
                    window.performClose(nil)
                    return nil
                }
                if flags == .command && !["v", "b", "t"].contains(key) { return event }
                if flags == [.command, .shift] && key != "s" { return event }
            }

            // Cmd + shortcuts
            if flags == .command {
                if !self.isReadOnly {
                    switch event.keyCode {
                    case 126:
                        self.toolbarDidClickVolumeUp()
                        return nil
                    case 125:
                        self.toolbarDidClickVolumeDown()
                        return nil
                    default: break
                    }
                }
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "v":
                    guard let video = self.focusedVideo, !video.isReadOnly, window.firstResponder === video else { return event }
                    video.pasteText(NSPasteboard.general.string(forType: .string), fromClipboard: true)
                    return nil
                case "b":
                    guard !self.isReadOnly else { return event }
                    self.toolbarDidClickBack()
                    return nil
                case "h":
                    guard !self.isReadOnly else { return event }
                    self.toolbarDidClickHome()
                    return nil
                case "s":
                    guard !self.isReadOnly else { return event }
                    self.toolbarDidClickRecents()
                    return nil
                case "r":
                    guard !self.isReadOnly else { return event }
                    self.toolbarDidClickRotate()
                    return nil
                case "n":
                    guard !self.isReadOnly else { return event }
                    self.toolbarDidClickNotificationPanel()
                    return nil
                case "t":
                    self.toggleToolbarVisibility()
                    return nil
                default:
                    break
                }
            } else if flags == [.command, .shift] {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "a", "r":
                    guard let model = self.autoClick else { return event }
                    if !event.isARepeat {
                        if event.charactersIgnoringModifiers?.lowercased() == "a" { model.toggleRun() } else { model.toggleRecording() }
                    }
                    return nil
                case "p":
                    guard !self.isReadOnly else { return event }
                    self.toolbarView.toggleScreenPower()
                    return nil
                case "s":
                    self.toolbarDidClickScreenshot()
                    return nil
                case "n":
                    guard !self.isReadOnly else { return event }
                    self.mtkView.inputController.expandSettingsPanel()
                    return nil
                case "c":
                    guard !self.isReadOnly else { return event }
                    self.mtkView.inputController.collapsePanels()
                    return nil
                default:
                    break
                }
            }

            return event
        }

        appResignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.mtkView?.gameInputController.isGameModeActive == true else { return }
                self.mtkView.gameInputController.deactivateGameMode()
                self.toolbarView?.setGameModeActive(false)
            }
        }
    }

    public func toggleToolbarVisibility() {
        guard desktop == nil, let window = self.window else { return }

        isToolbarHidden.toggle()
        applyLayoutConstraints()
        scheduleDesktopResize()

        if !window.styleMask.contains(.fullScreen) {
            var frame = window.frame
            if toolbarPosition == .right {
                let delta = isToolbarHidden ? -rightToolbarWidth : rightToolbarWidth
                frame.size.width += delta
                frame.origin.x -= delta / 2
            } else {
                let delta = isToolbarHidden ? -bottomToolbarHeight : bottomToolbarHeight
                frame.size.height += delta
                frame.origin.y -= delta / 2
            }
            applyWindowFrame(frame, animate: true)
        }
        saveWindowGeometry()
    }

    func updateDeviceName(_ name: String) {
        deviceName = name
        if let parent = mirror?.desktopParent { parent.canvas?.refreshTitles(); return }
        window?.title = "\(name) - MetalCast"
        windowControls?.updateTitle(name)
        windowControls?.toolTip = "\(name) · \(serial)"
    }

    func bind(to session: MirrorSession) {
        mirror = session
        mtkView?.mirror = session
        if let parent = session.desktopParent {
            parent.canvas?.attach(session, video: mtkView)
            return
        }
        if let desktop, let owner = session.desktopOwner {
            let bar: NSView
            if desktop.mode == .windows, let user = session.desktopUser, let window {
                let workspace = DesktopWorkspace(root: session, owner: owner, user: user)
                desktopWorkspace = workspace
                workspace.restoreDesktopFrame(in: window)
                installDesktopMenu(workspace, in: window)
                bar = NSHostingView(rootView: DesktopDock(workspace: workspace))
            } else {
                bar = NSHostingView(rootView: DesktopTaskbar(root: session, owner: owner))
            }
            let canvas = DesktopCanvas(root: session, workspace: desktopWorkspace)
            desktopCanvas = canvas
            desktopLayers.append(bar)
            for view in [canvas as NSView, bar] {
                view.translatesAutoresizingMaskIntoConstraints = false
                if let windowControls { containerView.addSubview(view, positioned: .below, relativeTo: windowControls) }
                else { containerView.addSubview(view) }
            }
            NSLayoutConstraint.activate([
                canvas.topAnchor.constraint(equalTo: containerView.topAnchor, constant: desktop.mode == .windows ? DesktopCanvas.menuHeight : 0),
                canvas.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
                canvas.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
                canvas.bottomAnchor.constraint(equalTo: bar.topAnchor),
                bar.bottomAnchor.constraint(equalTo: containerView.bottomAnchor),
                bar.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
                bar.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
                bar.heightAnchor.constraint(equalToConstant: desktop.mode == .windows ? DesktopCanvas.dockHeight : DesktopCanvas.barHeight)
            ])
            containerView.layoutSubtreeIfNeeded()
            if let mtkView { canvas.attach(session, video: mtkView) }
        }
        toolbarView?.setAudioMuted(session.initiallyMuted)
        windowControls?.toolTip = "\(deviceName) · \(serial)"
    }

    func avoidOverlap(with frames: [CGRect]) {
        guard let window, let screen = window.screen ?? NSScreen.main, !frames.isEmpty else { return }
        let bounds = screen.visibleFrame
        let frame = window.frame
        func overlaps(_ candidate: CGRect) -> Bool {
            frames.contains { abs($0.minX - candidate.minX) < 24 && abs($0.maxY - candidate.maxY) < 24 }
        }
        guard overlaps(frame) else { return }
        var offsets: [CGFloat] = [frame.width + 12, -frame.width - 12]
        for index in 1...frames.count {
            let step = CGFloat(index * 32)
            offsets.append(contentsOf: [step, -step])
        }
        for dx in offsets {
            let candidate = frame.offsetBy(dx: dx, dy: 0)
            if bounds.contains(candidate), !overlaps(candidate) {
                window.setFrameOrigin(candidate.origin)
                return
            }
        }
    }

    public func attachConnection(_ connection: ScrcpyConnection) {
        guard !isReadOnly else { return }
        mtkView.inputController.setConnection(connection)
        guard !isAppWindow else { return }
        let model = AutoClickModel(input: mtkView.inputController, device: deviceName)
        autoClick = model; autoOverlay = AutoClickOverlay(model: model, in: mtkView)
        model.changed = { [weak self, weak model] in
            guard let self, let model else { return }; self.autoOverlay?.refresh()
            self.toolbarView.setAutoClickState(running: model.running, recording: model.recording)
            self.onAutoClickActivity?(model.busy)
        }
        model.ripple = { [weak self] in self?.autoOverlay?.flash($0) }
        model.showPanel = { [weak self] in self?.showAutoClickPanel() }
    }

    private func showAutoClickPanel() {
        guard let window, let autoClick, !isTornDown else { return }
        if autoPanel == nil { autoPanel = AutoClickPanelController(model: autoClick) }
        autoPanel?.present(nextTo: window)
    }
    public func toolbarDidToggleAutoClicker() {
        if autoPanel?.window?.isVisible == true { autoPanel?.close() } else { showAutoClickPanel() }
    }
    func stopAutoClick() { autoClick?.stop() }
    func endAutoClickSession() { autoClick?.teardown() }

    public func setKeyMapProfile(_ profile: KeyMapProfile?, name: String) {
        guard !isReadOnly else { return }
        mtkView.gameInputController.setProfile(profile, name: name)
        toolbarView?.setGameModeActive(mtkView.gameInputController.isGameModeActive)
    }

    public func setScreenPowerVisual(isOff: Bool) {
        toolbarView?.setScreenOff(isOff)
        mirror?.updateScreenOffState(isOff)
    }

    public func syncAudioMutedUI(_ muted: Bool) {
        toolbarView?.setAudioMuted(muted)
    }

    public func applyLiveInputPreferences(rightClickAction: MirrorRightClickAction, invertScroll: Bool) {
        mtkView.rightClickAction = rightClickAction
        mtkView.inputController.invertScroll = invertScroll
    }

    public func setAlwaysOnTop(_ enabled: Bool) {
        isAlwaysOnTop = enabled
        toolbarView?.setPinned(enabled)
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        window.level = enabled ? .floating : .normal
    }

    private func installDesktopMenu(_ workspace: DesktopWorkspace, in window: NSWindow) {
        let background = NSHostingView(rootView: DesktopWallpaper(workspace: workspace))
        let menu = NSHostingView(rootView: DesktopMenuBar(workspace: workspace))
        let lights = TrafficLightGroupView(window: window)
        lights.closeButton.setSymbol("xmark", label: "关闭远程桌面")
        lights.isWindowActive = window.isKeyWindow
        desktopLights = lights
        desktopLayers = [background, menu, lights]
        for view in desktopLayers {
            view.translatesAutoresizingMaskIntoConstraints = false
            containerView.addSubview(view)
        }
        NSLayoutConstraint.activate([
            background.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            background.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
            background.topAnchor.constraint(equalTo: containerView.topAnchor),
            background.bottomAnchor.constraint(equalTo: containerView.bottomAnchor),
            menu.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            menu.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
            menu.topAnchor.constraint(equalTo: containerView.topAnchor),
            menu.heightAnchor.constraint(equalToConstant: DesktopCanvas.menuHeight),
            lights.leadingAnchor.constraint(equalTo: menu.leadingAnchor, constant: 13),
            lights.centerYAnchor.constraint(equalTo: menu.centerYAnchor)
        ])
    }

    func displayPanel(_ panel: DesktopPanel?, workspace: DesktopWorkspace) {
        guard !isTornDown, let canvas = desktopCanvas, desktopWorkspace === workspace else { return }
        desktopPanel?.removeFromSuperview()
        desktopPanel = nil
        guard let panel else {
            window?.makeFirstResponder(focusedVideo)
            return
        }
        focusedVideo?.endManualInput()
        window?.makeFirstResponder(nil)
        let overlay = NSHostingView(rootView: DesktopOverlay(workspace: workspace, panel: panel))
        overlay.translatesAutoresizingMaskIntoConstraints = false
        desktopPanel = overlay
        containerView.addSubview(overlay)
        NSLayoutConstraint.activate([
            overlay.leadingAnchor.constraint(equalTo: canvas.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: canvas.trailingAnchor),
            overlay.topAnchor.constraint(equalTo: canvas.topAnchor),
            overlay.bottomAnchor.constraint(equalTo: canvas.bottomAnchor)
        ])
    }

    func showDesktopApps() {
        if let desktopWorkspace { desktopWorkspace.toggle(.launcher); return }
        guard let mirror, mirror.isDesktop, mirror.isCurrent, mirror.isStreaming,
              let window, window.attachedSheet == nil, let model = mirror.desktopModel else { return }
        focusedVideo?.endManualInput()
        let picker = DesktopAppPicker(model: model, desktop: mirror) { [weak self] in
            guard let self, let sheet = self.desktopSheet else { return }
            self.window?.endSheet(sheet)
        }
        let sheet = NSWindow(contentViewController: NSHostingController(rootView: picker))
        sheet.title = "桌面应用"
        desktopSheet = sheet
        window.beginSheet(sheet) { [weak self] _ in
            self?.desktopSheet = nil
            self?.window?.makeFirstResponder(self?.focusedVideo)
        }
    }

    func desktopResolution(initial: Bool = false) -> DisplaySize? {
        guard let desktop, !isTornDown, let mtkView, let window = mtkView.window,
              initial || !window.isMiniaturized else { return nil }
        window.contentView?.layoutSubtreeIfNeeded()
        let aspect = (mtkView.superview as? DesktopPane)?.aspect
        return desktop.resolution(for: mtkView.convertToBacking(mtkView.bounds).size, paneAspect: aspect)
    }

    func initialDesktopResolution() -> DisplaySize? {
        lastResize = desktopResolution(initial: true)
        return lastResize
    }

    func scheduleDesktopResize() {
        guard desktop != nil, mtkView != nil, !isTornDown, mirror?.isStreaming == true else { return }
        resizeTask?.cancel()
        // A hidden pane will apply its final geometry once it is visible again.
        guard mirror?.desktopVisibility.suspended != true else { return }
        resizeTask = Task { @MainActor [weak self] in
            // Coalesce AppKit layout, live resize, full screen and backing scale notifications.
            do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
            guard let self, let mirror, mirror.isCurrent, mirror.isStreaming, !mirror.desktopVisibility.suspended,
                  let connection = mirror.connection, let size = desktopResolution(), size != lastResize else { return }
            mtkView.endManualInput()
            lastResize = size
            let target = ControlMessage.Size(width: UInt16(size.width), height: UInt16(size.height))
            connection.sendControlMessage(.resizeDisplay(target)) { [weak self] sent in
                guard !sent else { return }
                Task { @MainActor [weak self] in
                    guard let self, !self.isTornDown, self.lastResize == size else { return }
                    self.lastResize = nil
                    self.mtkView.showFeedback("调整桌面分辨率失败，请重新调整窗口")
                }
            }
        }
    }

    public func windowDidChangeBackingProperties(_ notification: Notification) { desktopCanvas?.resizeStreams() }
    public func windowDidChangeScreen(_ notification: Notification) {
        guard let mirror, mirror.isDesktop else { return }
        for pane in mirror.desktopPanes { pane.mirrorWindowController?.refreshDesktopRate() }
    }
    public func windowDidDeminiaturize(_ notification: Notification) {
        desktopCanvas?.updateVisibility()
        desktopCanvas?.resizeStreams()
    }

    public func windowDidChangeOcclusionState(_ notification: Notification) {
        desktopCanvas?.updateVisibility()
    }

    public func updateResolution(width: Int, height: Int) {
        guard width > 0, height > 0 else { return }

        // Window geometry drives resolution. A transposed frame is a rotation
        // hint only when it matches the last request on both axes.
        if desktop != nil {
            guard !isTornDown else { return }
            let size = CGSize(width: width, height: height)
            if mtkView.inputController.deviceSize != size {
                mtkView.endManualInput()
                mtkView.inputController.deviceSize = size
                if let pane = mirror, pane.desktopParent != nil, pane.isStreaming,
                   let target = lastResize, abs(target.width - target.height) > 16,
                   abs(target.width - height) <= 8, abs(target.height - width) <= 8,
                   target == desktopResolution() {
                    pane.canvas?.acceptRotatedFrame(for: pane, orientation: width > height ? .landscape : .portrait)
                }
            }
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isTornDown else { return }
            if (self.initialWidth > self.initialHeight) != (width > height) {
                self.mtkView.endManualInput()
                self.autoClick?.directionWillChange(to: .init(width: UInt16(clamping: width), height: UInt16(clamping: height)))
                self.lastRequestedRotation = nil
            }
            self.initialWidth = CGFloat(width)
            self.initialHeight = CGFloat(height)
            self.mtkView.inputController.deviceSize = CGSize(width: width, height: height)

            guard let window = self.window, !window.styleMask.contains(.fullScreen) else { return }
            let extraW = (self.toolbarPosition == .right && !self.isToolbarHidden) ? self.rightToolbarWidth : 0
            let extraH = (self.toolbarPosition == .bottom && !self.isToolbarHidden) ? self.bottomToolbarHeight : 0
            let curWidth = self.currentVideoWidth(windowWidth: window.frame.width)
            let curHeight = self.currentVideoHeight(windowHeight: window.frame.height)
            let longEdge = max(240, max(curWidth, curHeight))

            var targetVideoWidth: CGFloat
            var targetVideoHeight: CGFloat
            if let points = self.initialContentWidth {
                targetVideoWidth = points
                targetVideoHeight = round(points * CGFloat(height) / CGFloat(width))
                self.initialContentWidth = nil
            } else if width >= height {
                targetVideoWidth = longEdge
                targetVideoHeight = round(longEdge * (CGFloat(height) / CGFloat(width)))
            } else {
                targetVideoHeight = longEdge
                targetVideoWidth = round(longEdge * (CGFloat(width) / CGFloat(height)))
            }

            var frame = window.frame
            let oldCenterX = frame.midX
            let oldCenterY = frame.midY

            if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
                let maxW = max(240, floor(visible.width * 0.90) - extraW)
                let maxH = max(240, floor(visible.height * 0.90) - extraH)
                if targetVideoWidth > maxW || targetVideoHeight > maxH {
                    let scale = min(maxW / max(1, targetVideoWidth), maxH / max(1, targetVideoHeight))
                    targetVideoWidth = floor(targetVideoWidth * scale)
                    targetVideoHeight = floor(targetVideoHeight * scale)
                }
                frame.size.width = targetVideoWidth + extraW
                frame.size.height = targetVideoHeight + extraH
                frame.origin.x = round(oldCenterX - frame.size.width / 2)
                frame.origin.y = round(oldCenterY - frame.size.height / 2)
                frame.origin.x = max(visible.minX, min(frame.origin.x, visible.maxX - frame.size.width))
                frame.origin.y = max(visible.minY, min(frame.origin.y, visible.maxY - frame.size.height))
            } else {
                frame.size.width = targetVideoWidth + extraW
                frame.size.height = targetVideoHeight + extraH
                frame.origin.x = round(oldCenterX - frame.size.width / 2)
                frame.origin.y = round(oldCenterY - frame.size.height / 2)
            }
            self.applyWindowFrame(frame, animate: true)
        }
    }

    private func applyWindowFrame(_ frame: NSRect, animate: Bool) {
        guard let window else { return }
        isApplyingProgrammaticFrame = true
        defer { isApplyingProgrammaticFrame = false }
        window.setFrame(frame, display: true, animate: animate)
        window.invalidateShadow()
    }

    nonisolated public func renderFrame(_ pixelBuffer: CVPixelBuffer) {
        renderFrame(pixelBuffer, timing: nil)
    }

    nonisolated func renderFrame(_ pixelBuffer: CVPixelBuffer, timing: DesktopTiming.Picture?) {
        rendererLock.lock()
        let activeRenderer = _renderer
        #if DEBUG
        let probe = testPresentationProbe
        #endif
        let removePreview = waitingForDesktopFrame
        waitingForDesktopFrame = false
        // Android can align a resize request to the encoder's constraints.
        // Change touch mapping only once the first frame at the new size arrives.
        var changed: CGSize?
        if desktop != nil {
            let size = CGSize(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
            if size != lastDecodedSize {
                changed = size
                lastDecodedSize = size
            }
        }
        rendererLock.unlock()
        var presented: (@Sendable (Int64) -> Void)?
        if let timing { presented = { timing.presented(at: $0) } }
        #if DEBUG
        if let probe {
            let frame = TestFrame(image: pixelBuffer)
            presented = { time in
                timing?.presented(at: time)
                probe(frame.image, time)
            }
        }
        #endif
        activeRenderer?.enqueueFrame(pixelBuffer, onPresented: presented)
        if removePreview {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.renderer?.latestFrame() != nil else { return }
                self.removeDesktopPreview()
            }
        }
        if let changed {
            DispatchQueue.main.async { [weak self] in
                self?.updateResolution(width: Int(changed.width), height: Int(changed.height))
            }
        }
    }

    private func currentVideoWidth(windowWidth: CGFloat) -> CGFloat {
        if toolbarPosition == .right && !isToolbarHidden {
            return max(100, windowWidth - rightToolbarWidth)
        }
        return windowWidth
    }

    private func currentVideoHeight(windowHeight: CGFloat) -> CGFloat {
        if toolbarPosition == .bottom && !isToolbarHidden {
            return max(100, windowHeight - bottomToolbarHeight)
        }
        return windowHeight
    }

    // MARK: - Window Delegate (Aspect Ratio Maintenance & Tiling Clamping)

    private func constrainedWindowSize(for proposedSize: NSSize, in window: NSWindow, isLiveResize: Bool) -> NSSize {
        guard desktop == nil, initialWidth > 0, initialHeight > 0 else { return proposedSize }

        let extraW: CGFloat = (toolbarPosition == .right && !isToolbarHidden) ? rightToolbarWidth : 0
        let extraH: CGFloat = (toolbarPosition == .bottom && !isToolbarHidden) ? bottomToolbarHeight : 0
        let aspect = initialWidth / initialHeight
        let minVideoEdge: CGFloat = 120

        let visible = (window.screen ?? NSScreen.main)?.visibleFrame
        let maxVideoW = visible.map { max(minVideoEdge, floor($0.width) - extraW) } ?? .greatestFiniteMagnitude
        let maxVideoH = visible.map { max(minVideoEdge, floor($0.height) - extraH) } ?? .greatestFiniteMagnitude

        var targetVideoW: CGFloat
        var targetVideoH: CGFloat

        if !isLiveResize {
            let boxW = min(max(minVideoEdge, proposedSize.width - extraW), maxVideoW)
            let boxH = min(max(minVideoEdge, proposedSize.height - extraH), maxVideoH)

            if boxW / max(1, boxH) > aspect {
                targetVideoH = floor(boxH)
                targetVideoW = max(minVideoEdge, round(targetVideoH * aspect))
            } else {
                targetVideoW = floor(boxW)
                targetVideoH = max(minVideoEdge, round(targetVideoW / aspect))
            }

            if targetVideoW > boxW || targetVideoH > boxH {
                let scale = min(boxW / max(1, targetVideoW), boxH / max(1, targetVideoH))
                targetVideoW = max(minVideoEdge, floor(targetVideoW * scale))
                targetVideoH = max(minVideoEdge, floor(targetVideoH * scale))
            }
        } else {
            let dw = abs(proposedSize.width - window.frame.width)
            let dh = abs(proposedSize.height - window.frame.height)
            // Keep the driving axis stable as AppKit feeds the constrained size back.
            if liveResizeUsesWidth == nil && (dw > 0 || dh > 0) {
                liveResizeUsesWidth = dw > dh
            }
            if liveResizeUsesWidth == true {
                targetVideoW = max(minVideoEdge, proposedSize.width - extraW)
                targetVideoH = max(minVideoEdge, round(targetVideoW / aspect))
            } else {
                targetVideoH = max(minVideoEdge, proposedSize.height - extraH)
                targetVideoW = max(minVideoEdge, round(targetVideoH * aspect))
            }

            if targetVideoW > maxVideoW || targetVideoH > maxVideoH {
                let scale = min(maxVideoW / max(1, targetVideoW), maxVideoH / max(1, targetVideoH))
                targetVideoW = max(minVideoEdge, floor(targetVideoW * scale))
                targetVideoH = max(minVideoEdge, floor(targetVideoH * scale))
            }
        }

        return NSSize(width: targetVideoW + extraW, height: targetVideoH + extraH)
    }

    public func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        guard !sender.styleMask.contains(.fullScreen) else { return frameSize }
        return constrainedWindowSize(for: frameSize, in: sender, isLiveResize: sender.inLiveResize)
    }

    public func windowWillUseStandardFrame(_ window: NSWindow, defaultFrame newFrame: NSRect) -> NSRect {
        guard !window.styleMask.contains(.fullScreen) else { return newFrame }
        let size = constrainedWindowSize(for: newFrame.size, in: window, isLiveResize: false)
        var x = round(newFrame.midX - size.width / 2)
        var y = round(newFrame.midY - size.height / 2)
        x = max(newFrame.minX, min(x, newFrame.maxX - size.width))
        y = max(newFrame.minY, min(y, newFrame.maxY - size.height))
        return NSRect(origin: NSPoint(x: x, y: y), size: size)
    }

    public func teardown() {
        guard !isTornDown else { return }
        isTornDown = true
        removeDesktopPreview()
        resizeTask?.cancel()
        if let desktopSheet { window?.endSheet(desktopSheet) }
        desktopPanel?.removeFromSuperview()
        desktopPanel = nil
        desktopLayers.forEach { $0.removeFromSuperview() }
        desktopLayers.removeAll()
        desktopLights = nil
        desktopWorkspace = nil
        desktopCanvas?.removeFromSuperview()
        desktopCanvas = nil
        endAutoClickSession(); autoPanel?.close(); autoPanel = nil
        onClose = nil
        mtkView?.isReadOnly = true
        mtkView?.endManualInput()
        mtkView?.mirror = nil
        mirror?.desktopOwner?.desktopResources.retired(renderer, kind: "Metal 渲染器")
        mirror = nil
        mtkView?.isPaused = true
        mtkView?.delegate = nil
        mtkView?.gameInputController.deactivateGameMode()
        rendererLock.lock()
        let activeRenderer = _renderer
        _renderer = nil
        rendererLock.unlock()
        activeRenderer?.clear()
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        if let obs = appResignObserver {
            NotificationCenter.default.removeObserver(obs)
            appResignObserver = nil
        }
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let mirror, !mirror.isFullDevice, !isTornDown else { return true }
        // Decide before AppKit destroys the window, so Cancel preserves the stream.
        // The session closes the window itself after detaching the delegate callbacks.
        mirror.requestUserStop()
        return false
    }

    public func windowWillClose(_ notification: Notification) {
        // A direct AppKit close can tear down the canvas before the session stops.
        desktopCanvas?.saveSession()
        saveWindowGeometry()
        let closeHandler = onClose
        teardown()
        closeHandler?()
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        windowControls?.setWindowActive(true)
        desktopLights?.isWindowActive = true
        mirror?.focusChanged(isKey: true)
        desktopCanvas?.updateVisibility()
        mirror?.recordDesktopInteraction()
    }

    public func windowDidResignKey(_ notification: Notification) {
        desktopCanvas?.updateVisibility()
        windowControls?.setWindowActive(false)
        desktopLights?.isWindowActive = false
        mirror?.focusChanged(isKey: false)
        focusedVideo?.endManualInput()
        if mtkView?.gameInputController.isGameModeActive == true {
            mtkView.gameInputController.deactivateGameMode()
            toolbarView?.setGameModeActive(false)
        }
    }

    public func windowDidMiniaturize(_ notification: Notification) {
        desktopCanvas?.updateVisibility()
        mirror?.focusChanged(isKey: false)
        focusedVideo?.endManualInput()
        if mtkView?.gameInputController.isGameModeActive == true {
            mtkView.gameInputController.deactivateGameMode()
            toolbarView?.setGameModeActive(false)
        }
    }

    public func windowWillEnterFullScreen(_ notification: Notification) {
        window?.level = .normal
        containerView?.layer?.cornerRadius = 0
        desktopLights?.isFullScreen = true
        windowControls?.setFullScreen(true)
    }

    public func windowDidEnterFullScreen(_ notification: Notification) {
        scheduleDesktopResize()
        windowControls?.setFullScreen(true)
    }

    public func windowWillExitFullScreen(_ notification: Notification) {
        containerView?.layer?.cornerRadius = windowCornerRadius
    }

    public func windowDidExitFullScreen(_ notification: Notification) {
        scheduleDesktopResize()
        window?.level = isAlwaysOnTop ? .floating : .normal
        desktopLights?.isFullScreen = false
        windowControls?.setFullScreen(false)
        window?.invalidateShadow()
    }

    public func windowDidMove(_ notification: Notification) {
        saveWindowGeometry()
    }

    public func windowDidResize(_ notification: Notification) {
        if desktop != nil { scheduleDesktopResize(); return }
        if let window, autoPanel?.window?.isVisible == true { autoPanel?.align(to: window) }
        if window?.inLiveResize == false { window?.invalidateShadow() }
        guard let window,
              !window.styleMask.contains(.fullScreen),
              !window.inLiveResize,
              !isApplyingProgrammaticFrame,
              !isCorrectingWindowFrame,
              initialWidth > 0,
              initialHeight > 0,
              let visible = (window.screen ?? NSScreen.main)?.visibleFrame else {
            return
        }

        let frame = window.frame
        let extraW: CGFloat = (toolbarPosition == .right && !isToolbarHidden) ? rightToolbarWidth : 0
        let extraH: CGFloat = (toolbarPosition == .bottom && !isToolbarHidden) ? bottomToolbarHeight : 0
        let videoW = max(1, frame.width - extraW)
        let videoH = max(1, frame.height - extraH)
        let currentAspect = videoW / videoH
        let targetAspect = initialWidth / initialHeight
        let aspectDrift = abs(currentAspect - targetAspect) / max(0.01, targetAspect)
        let exceedsBounds = frame.width > visible.width + 2 || frame.height > visible.height + 2

        guard exceedsBounds || aspectDrift > 0.03 else { return }

        isCorrectingWindowFrame = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            defer { self.isCorrectingWindowFrame = false }
            guard let win = self.window,
                  !win.styleMask.contains(.fullScreen),
                  !win.inLiveResize,
                  !self.isApplyingProgrammaticFrame else { return }

            let currentFrame = win.frame
            let vis = (win.screen ?? NSScreen.main)?.visibleFrame ?? visible
            let targetSize = self.constrainedWindowSize(for: currentFrame.size, in: win, isLiveResize: false)

            var x = round(currentFrame.midX - targetSize.width / 2)
            var y = (currentFrame.maxY >= vis.maxY - 8)
                ? round(vis.maxY - targetSize.height)
                : round(currentFrame.midY - targetSize.height / 2)
            x = max(vis.minX, min(x, vis.maxX - targetSize.width))
            y = max(vis.minY, min(y, vis.maxY - targetSize.height))

            self.applyWindowFrame(NSRect(origin: NSPoint(x: x, y: y), size: targetSize), animate: false)
            self.saveWindowGeometry()
        }
    }

    public func windowDidEndLiveResize(_ notification: Notification) {
        liveResizeUsesWidth = nil
        scheduleDesktopResize()
        window?.invalidateShadow()
        saveWindowGeometry()
    }

    private func saveWindowGeometry() {
        let defaults = UserDefaults.standard
        defaults.set(toolbarPosition == .bottom ? "bottom" : "right", forKey: PrefKey.toolbarPosition + "." + geometryKey)
        defaults.set(isToolbarHidden, forKey: PrefKey.toolbarHidden + "." + geometryKey)
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        let extraH: CGFloat = (toolbarPosition == .bottom && !isToolbarHidden) ? bottomToolbarHeight : 0
        let maxVideoH: CGFloat = ((window.screen ?? NSScreen.main)?.visibleFrame.height).map { max(240, floor($0) - extraH) } ?? .greatestFiniteMagnitude
        let videoHeight = min(max(240, currentVideoHeight(windowHeight: window.frame.height)), maxVideoH)
        defaults.set(Double(window.frame.origin.x), forKey: PrefKey.originX + "." + geometryKey)
        defaults.set(Double(window.frame.origin.y), forKey: PrefKey.originY + "." + geometryKey)
        defaults.set(Double(videoHeight), forKey: PrefKey.videoHeight + "." + geometryKey)
    }

    // MARK: - DockToolbarDelegate

    public func toolbarDidToggleGameKeyMap() {
        guard !isReadOnly, window?.isKeyWindow == true else { return }
        mtkView.gameInputController.toggleGameMode()
        toolbarView?.setGameModeActive(mtkView.gameInputController.isGameModeActive)
    }

    public func toolbarDidClickBack() {
        guard let video = focusedVideo, !video.isReadOnly else { return }
        video.inputController.sendBack()
    }

    public func toolbarDidClickHome() {
        guard !isReadOnly else { return }
        mtkView.inputController.sendHome()
    }

    public func toolbarDidClickRecents() {
        guard !isReadOnly else { return }
        mtkView.inputController.sendAppSwitch()
    }

    public func toolbarDidToggleScreenPower(_ isOff: Bool) {
        guard !isReadOnly else { return }
        print("🌙 [ScreenPower] 手机屏幕物理电源: \(isOff ? "熄灭 (投屏保持)" : "点亮")")
        mtkView.inputController.setScreenPower(on: !isOff)
        mirror?.updateScreenOffState(isOff)
        mtkView.showFeedback(isOff ? "物理息屏已开启 · 省电降温中" : "物理屏幕已点亮", symbolName: isOff ? "moon.fill" : "sun.max.fill")
    }

    public func toolbarDidClickRotate() {
        guard !isAppWindow, !isReadOnly, !isRotatingDevice else { return }
        guard let mirror, mirror.canControl else { return }
        let target = mirror.device
        let targetRotation = ADBManager.nextLockedRotation(
            isCurrentlyLandscape: initialWidth > initialHeight,
            lastRequestedRotation: lastRequestedRotation
        )
        isRotatingDevice = true
        lastRequestedRotation = targetRotation

        Task { @MainActor [weak self] in
            defer { self?.isRotatingDevice = false }
            guard mirror.canControl else { return }
            do {
                try await ADBManager.shared.setLockedDeviceRotation(serial: target.serial, transportId: target.transportId, rotation: targetRotation)
            } catch {
                print("⚠️ [Rotate] 锁定旋转失败，回退 scrcpy 控制消息: \(error.localizedDescription)")
                if mirror.canControl { self?.mtkView.inputController.rotateDevice() }
            }
        }
    }

    public func toolbarDidClickNotificationPanel() {
        guard !isReadOnly else { return }
        mtkView.inputController.expandNotificationPanel()
    }

    public func toolbarDidToggleAudioMute(_ isMuted: Bool) {
        print("🔇 [AudioMute] 音频静音状态切换: \(isMuted ? "静音" : "开启声音")")
        mirror?.setAudioMuted(isMuted)
    }

    public func toolbarDidClickVolumeUp() {
        guard !isReadOnly else { return }
        mtkView.inputController.sendVolumeUp()
    }

    public func toolbarDidClickVolumeDown() {
        guard !isReadOnly else { return }
        mtkView.inputController.sendVolumeDown()
    }

    public func toolbarDidClickPower() {
        guard !isReadOnly else { return }
        mtkView.inputController.sendPower()
    }

    func desktopThumbnail() async -> CGImage? {
        guard let mirror, let host = mirror.desktopParent, !isTornDown, host.desktopPressure != .critical else { return nil }
        let cache = mirror.desktopSnapshot
        guard let source = renderer?.previewSource() else { return cache.image }
        return await cache.preview(of: source.buffer, frame: source.id)
    }

    var hasDesktopFrame: Bool { renderer?.latestFrame() != nil }

    #if DEBUG
    var latestTestFrame: CVPixelBuffer? { renderer?.latestFrame() }
    var testFrameID: UInt64 { renderer?.previewSource()?.id ?? 0 }
    #endif

    func releaseDesktopFrames() {
        guard !isTornDown, mirror?.desktopParent != nil else { return }
        removeDesktopPreview()
        renderer?.clear()
        // Keep the view (and therefore responder/gesture state), not its
        // full-size backing textures. Android layout follows the view bounds.
        mtkView.autoResizeDrawable = false
        mtkView.drawableSize = CGSize(width: 1, height: 1)
        mtkView.releaseDrawables()
    }

    func restoreDesktopFrames() {
        guard let mirror, mirror.desktopParent != nil, !isTornDown else { return }
        mtkView.autoResizeDrawable = true
        let size = mtkView.convertToBacking(mtkView.bounds).size
        if size.width > 0 && size.height > 0 { mtkView.drawableSize = size }
        guard let image = mirror.desktopSnapshot.image else { return }
        let layer = CALayer()
        layer.contents = image
        layer.contentsGravity = .resizeAspect
        layer.backgroundColor = NSColor.black.cgColor
        layer.frame = mtkView.bounds
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        mtkView.layer?.addSublayer(layer)
        previewLayer = layer
        rendererLock.withLock { waitingForDesktopFrame = true }
    }

    func removeDesktopPreview() {
        rendererLock.withLock { waitingForDesktopFrame = false }
        previewLayer?.removeFromSuperlayer()
        previewLayer = nil
    }

    public func toolbarDidClickScreenshot() {
        if mirror?.desktopHost != nil {
            mirror?.activePane?.mirrorWindowController?.toolbarDidClickScreenshot()
            return
        }
        let copyOnly = SessionManager.shared.screenshotCopyOnly
        let targetDir = SessionManager.shared.resolvedScreenshotDirectoryURL
        let pixelBuffer = renderer?.latestFrame()
        var fallbackImage: CGImage?

        if pixelBuffer == nil, let window = self.window {
            let videoRect = window.convertToScreen(mtkView.convert(mtkView.bounds, to: nil))
            let primaryScreenHeight = NSScreen.screens.first?.frame.height ?? window.screen?.frame.height ?? 0
            if primaryScreenHeight > 0 {
                let cgRect = CGRect(
                    x: videoRect.origin.x,
                    y: primaryScreenHeight - (videoRect.origin.y + videoRect.height),
                    width: videoRect.width,
                    height: videoRect.height
                )
                fallbackImage = CGWindowListCreateImage(cgRect, .optionIncludingWindow, CGWindowID(window.windowNumber), [.boundsIgnoreFraming, .bestResolution])
            }
        }

        guard pixelBuffer != nil || fallbackImage != nil else {
            mtkView.showFeedback("当前没有可截图的画面")
            return
        }

        DispatchQueue.global(qos: .userInitiated).async {
            let capturedCGImage: CGImage?
            if let pixelBuffer {
                let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
                capturedCGImage = Self.sharedCIContext.createCGImage(ciImage, from: ciImage.extent)
            } else {
                capturedCGImage = fallbackImage
            }

            guard let cgImage = capturedCGImage else {
                DispatchQueue.main.async { [weak self] in self?.mtkView.showFeedback("截图转换失败") }
                return
            }
            let diskResult: String
            if copyOnly {
                diskResult = ""
            } else {
                do {
                    let bitmap = NSBitmapImageRep(cgImage: cgImage)
                    guard let data = bitmap.representation(using: .png, properties: [:]) else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                    let url = try ScreenshotStore.write(data, to: targetDir)
                    diskResult = " · 已保存 \(url.lastPathComponent)"
                } catch {
                    diskResult = " · 保存失败 \(error.localizedDescription)"
                }
            }

            DispatchQueue.main.async { [weak self] in
                let imageSize = NSSize(width: cgImage.width, height: cgImage.height)
                let nsImage = NSImage(cgImage: cgImage, size: imageSize)
                NSPasteboard.general.clearContents()
                let copied = NSPasteboard.general.writeObjects([nsImage])
                let result = (copied ? "截图已复制" : "截图复制失败") + diskResult
                self?.mtkView.showFeedback(result)
                print("[Screenshot] \(result)")
            }
        }
    }

    public func toolbarDidTogglePosition() {
        guard let window = self.window else { return }

        let newPosition: DockToolbarPosition = (toolbarPosition == .right) ? .bottom : .right
        self.toolbarPosition = newPosition
        // Update outer dock constraints before rebuilding toolbar internals so opposing axis limits never collide.
        applyLayoutConstraints()
        toolbarView.setPosition(newPosition)
        scheduleDesktopResize()

        if !window.styleMask.contains(.fullScreen) {
            // Adjust window dimensions smoothly
            var frame = window.frame
            if newPosition == .bottom {
                // Switched from right to bottom: remove right width, add bottom height
                frame.size.width -= rightToolbarWidth
                frame.size.height += bottomToolbarHeight
            } else {
                // Switched from bottom to right: remove bottom height, add right width
                frame.size.height -= bottomToolbarHeight
                frame.size.width += rightToolbarWidth
            }

            applyWindowFrame(frame, animate: true)
        }
        saveWindowGeometry()
    }

    public func toolbarDidClickHide() {
        toggleToolbarVisibility()
    }
}
