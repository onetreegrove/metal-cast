import AppKit
import CoreImage
import MetalCastCore
import MetalCastMedia
import SwiftUI

/// Integrated single-device workspace window:
/// left pure phone screen (live Metal stream or idle/last-frame placeholder) + bottom compact bar,
/// right resizable/collapsible 5-tab inspector (Control / Tasks / Apps / Files / Settings).
@MainActor
public final class DeviceWorkspaceWindowController: NSWindowController, NSWindowDelegate, NSPopoverDelegate {
    let state: DeviceWorkspaceState
    private let sessionManager: SessionManager
    private weak var coordinator: DeviceWorkspaceCoordinator?

    private weak var mirror: MirrorSession?
    public private(set) var mtkView: MirrorMTKView!
    private let rendererLock = NSLock()
    nonisolated(unsafe) private var _renderer: MetalRenderer?
    private var renderer: MetalRenderer? {
        get { rendererLock.lock(); defer { rendererLock.unlock() }; return _renderer }
        set { rendererLock.lock(); _renderer = newValue; rendererLock.unlock() }
    }
    var rendererReady: Bool { renderer != nil }
    var lastPresentation: ContinuousClock.Instant? { renderer?.lastPresentation }

    private var titlebarHosting: NSHostingView<WorkspaceTitlebarView>!
    private var phonePaneView: NSView!
    private var phoneStageView: NSView!
    private var placeholderHosting: NSHostingView<IdlePhonePlaceholderView>!
    private var bottomBarHosting: NSHostingView<WorkspaceBottomBarView>!
    private var resizerView: WorkspaceResizeHandleView!
    private var inspectorHosting: NSHostingView<DeviceInspectorView>!

    private var phonePaneWidthConstraint: NSLayoutConstraint!
    private var inspectorWidthConstraint: NSLayoutConstraint!
    private var mtkWidthConstraint: NSLayoutConstraint!
    private var mtkHeightConstraint: NSLayoutConstraint!
    private var quickPopover: NSPopover?

    private let taskModel: TaskSwitcherModel
    private var autoOverlay: AutoClickOverlay?
    private var keyMonitor: Any?
    private var appResignObserver: Any?
    private var videoWidth: CGFloat = 1080
    private var videoHeight: CGFloat = 2400
    private var inspectorWidth: CGFloat = 560
    private let minInspectorWidth: CGFloat = 460
    private let maxInspectorWidth: CGFloat = 760
    private var isForceClosing = false
    private var isTornDown = false
    private var lastRequestedRotation: Int?
    private var isRotatingDevice = false
    private static let sharedCIContext = CIContext()

    var onDidClose: ((ADBDevice.ID) -> Void)?

    private var inspectorWidthKey: String { "MetalCast.Workspace.inspectorWidth." + state.device.serial }
    private var inspectorCollapsedKey: String { "MetalCast.Workspace.inspectorCollapsed." + state.device.serial }
    private var originXKey: String { "MetalCast.Workspace.originX." + state.device.serial }
    private var originYKey: String { "MetalCast.Workspace.originY." + state.device.serial }

    init(device: ADBDevice, session: SessionManager, coordinator: DeviceWorkspaceCoordinator) {
        self.sessionManager = session
        self.coordinator = coordinator
        self.state = DeviceWorkspaceState(
            device: device,
            initialSnapshot: coordinator.lastFrameSnapshot(for: device.serial)
        )
        self.taskModel = TaskSwitcherModel(
            device: device,
            isReadOnly: session.preferences.load(for: device).readOnlyMode,
            session: session
        )

        let defaults = UserDefaults.standard
        let savedWidth = (defaults.object(forKey: "MetalCast.Workspace.inspectorWidth." + device.serial) as? NSNumber)?.doubleValue ?? 560
        self.inspectorWidth = min(max(CGFloat(savedWidth), 460), 760)
        let savedCollapsed = defaults.bool(forKey: "MetalCast.Workspace.inspectorCollapsed." + device.serial)
        self.state.isInspectorCollapsed = savedCollapsed

        let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let windowHeight = min(740, max(600, floor(visible.height * 0.86)))
        let phonePaneWidth: CGFloat = 328
        let totalWidth = savedCollapsed ? phonePaneWidth : (phonePaneWidth + self.inspectorWidth + 1)

        var origin = NSPoint(
            x: visible.midX - totalWidth / 2,
            y: visible.midY - windowHeight / 2
        )
        if let sx = defaults.object(forKey: "MetalCast.Workspace.originX." + device.serial) as? Double,
           let sy = defaults.object(forKey: "MetalCast.Workspace.originY." + device.serial) as? Double {
            let candidate = NSPoint(x: sx, y: sy)
            if NSScreen.screens.contains(where: { $0.visibleFrame.intersects(NSRect(origin: candidate, size: NSSize(width: 240, height: 240))) }) {
                origin = candidate
            }
        }
        origin.x = max(visible.minX, min(origin.x, visible.maxX - totalWidth))
        origin.y = max(visible.minY, min(origin.y, visible.maxY - windowHeight))

        let window = NSWindow(
            contentRect: NSRect(x: origin.x, y: origin.y, width: totalWidth, height: windowHeight),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        let toolbar = NSToolbar(identifier: "MetalCast.WorkspaceToolbar")
        toolbar.showsBaselineSeparator = false
        window.toolbar = toolbar
        window.toolbarStyle = .unifiedCompact
        window.title = device.mirrorTitle
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = false
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 328, height: 560)
        window.collectionBehavior.insert(.fullScreenPrimary)

        super.init(window: window)
        window.delegate = self

        setupViews()
        setupTaskModelCallbacks()
        setupKeyMonitor()
        applyCollapsedLayout(animated: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let appResignObserver { NotificationCenter.default.removeObserver(appResignObserver) }
    }

    // MARK: - View Hierarchy

    private func setupViews() {
        guard let window else { return }
        let root = NSView(frame: window.contentView?.bounds ?? .zero)
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        window.contentView = root

        // 1. Top Unified Titlebar (draggable)
        let titleView = WorkspaceTitlebarView(
            state: state,
            session: sessionManager,
            onToggleCollapse: { [weak self] in self?.toggleInspectorCollapsed() },
            onTogglePin: { [weak self] in self?.toggleAlwaysOnTop() },
            onToggleQuickSwitcher: { [weak self] in self?.toggleQuickSwitcher() }
        )
        titlebarHosting = WorkspaceDraggableHostingView(rootView: titleView)
        titlebarHosting.sizingOptions = []
        if #available(macOS 13.3, *) {
            titlebarHosting.safeAreaRegions = []
        }
        titlebarHosting.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(titlebarHosting)

        // 2. Left Phone Pane
        phonePaneView = NSView()
        phonePaneView.wantsLayer = true
        phonePaneView.layer?.backgroundColor = NSColor(srgbRed: 0.08, green: 0.09, blue: 0.12, alpha: 1.0).cgColor
        phonePaneView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(phonePaneView)

        phoneStageView = NSView()
        phoneStageView.wantsLayer = true
        phoneStageView.layer?.backgroundColor = NSColor(srgbRed: 0.06, green: 0.07, blue: 0.095, alpha: 1.0).cgColor
        phoneStageView.translatesAutoresizingMaskIntoConstraints = false
        phonePaneView.addSubview(phoneStageView)

        mtkView = MirrorMTKView(frame: .zero)
        mtkView.isReadOnly = sessionManager.preferences.load(for: state.device).readOnlyMode
        mtkView.translatesAutoresizingMaskIntoConstraints = false
        mtkView.wantsLayer = true
        mtkView.layer?.cornerRadius = 14
        mtkView.layer?.cornerCurve = .continuous
        mtkView.layer?.borderWidth = 1
        mtkView.layer?.borderColor = NSColor.white.withAlphaComponent(0.08).cgColor
        mtkView.layer?.masksToBounds = true
        phoneStageView.addSubview(mtkView)
        renderer = MetalRenderer(metalView: mtkView)
        mtkView.isHidden = true

        let placeholder = IdlePhonePlaceholderView(
            state: state,
            onStartStreaming: { [weak self] in self?.startStreaming() }
        )
        placeholderHosting = NSHostingView(rootView: placeholder)
        placeholderHosting.translatesAutoresizingMaskIntoConstraints = false
        phoneStageView.addSubview(placeholderHosting)

        let bottomBar = WorkspaceBottomBarView(
            state: state,
            onBack: { [weak self] in self?.sendBack() },
            onHome: { [weak self] in self?.sendHome() },
            onTasks: { [weak self] in
                guard let self else { return }
                if self.state.isInspectorCollapsed { self.setInspectorCollapsed(false) }
                self.state.activeTab = .tasks
            },
            onToggleScreenPower: { [weak self] in self?.toggleScreenPower() },
            onScreenshot: { [weak self] in self?.takeScreenshot() },
            onToggleRecording: { [weak self] in self?.toggleVideoRecording() },
            onStartOrStop: { [weak self] in self?.toggleStreaming() }
        )
        bottomBarHosting = NSHostingView(rootView: bottomBar)
        bottomBarHosting.translatesAutoresizingMaskIntoConstraints = false
        phonePaneView.addSubview(bottomBarHosting)

        // 3. Resizable Divider
        resizerView = WorkspaceResizeHandleView(
            onDragDelta: { [weak self] dx in self?.resizeInspector(by: dx) },
            onEnd: { [weak self] in self?.persistGeometry() }
        )
        resizerView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(resizerView)

        // 4. Right Inspector Pane
        let inspector = DeviceInspectorView(
            state: state,
            session: sessionManager,
            fileCoordinator: FilePanelCoordinator.shared,
            taskModel: taskModel,
            actions: WorkspaceControlActions(
                toggleScreenPower: { [weak self] in self?.toggleScreenPower() },
                toggleMute: { [weak self] in self?.toggleMute() },
                rotate: { [weak self] in self?.rotateDevice() },
                openNotifications: { [weak self] in self?.openNotifications() },
                toggleRecording: { [weak self] in self?.toggleVideoRecording() },
                takeScreenshot: { [weak self] in self?.takeScreenshot() },
                pressPower: { [weak self] in self?.pressPower() },
                volumeUp: { [weak self] in self?.volumeUp() },
                volumeDown: { [weak self] in self?.volumeDown() },
                toggleGameMode: { [weak self] in self?.toggleGameMode() },
                applyKeyMapPreset: { [weak self] id in self?.applyKeyMapPreset(id) },
                toggleGroupControl: { [weak self] in self?.toggleGroupControl() },
                toggleReadOnlyQuick: { [weak self] in self?.toggleReadOnlyQuick() }
            )
        )
        inspectorHosting = NSHostingView(rootView: inspector)
        inspectorHosting.sizingOptions = []
        if #available(macOS 13.3, *) {
            inspectorHosting.safeAreaRegions = []
        }
        inspectorHosting.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(inspectorHosting)

        phonePaneWidthConstraint = phonePaneView.widthAnchor.constraint(equalToConstant: 328)
        inspectorWidthConstraint = inspectorHosting.widthAnchor.constraint(equalToConstant: inspectorWidth)
        mtkWidthConstraint = mtkView.widthAnchor.constraint(equalToConstant: 288)
        mtkHeightConstraint = mtkView.heightAnchor.constraint(equalToConstant: 580)

        let titleHeight: CGFloat = 38
        NSLayoutConstraint.activate([
            titlebarHosting.topAnchor.constraint(equalTo: root.topAnchor),
            titlebarHosting.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            titlebarHosting.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            titlebarHosting.heightAnchor.constraint(equalToConstant: titleHeight),

            phonePaneView.topAnchor.constraint(equalTo: titlebarHosting.bottomAnchor),
            phonePaneView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            phonePaneView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            phonePaneWidthConstraint,

            phoneStageView.topAnchor.constraint(equalTo: phonePaneView.topAnchor),
            phoneStageView.leadingAnchor.constraint(equalTo: phonePaneView.leadingAnchor),
            phoneStageView.trailingAnchor.constraint(equalTo: phonePaneView.trailingAnchor),
            phoneStageView.bottomAnchor.constraint(equalTo: bottomBarHosting.topAnchor),

            mtkView.centerXAnchor.constraint(equalTo: phoneStageView.centerXAnchor),
            mtkView.centerYAnchor.constraint(equalTo: phoneStageView.centerYAnchor),
            mtkWidthConstraint,
            mtkHeightConstraint,

            placeholderHosting.topAnchor.constraint(equalTo: phoneStageView.topAnchor),
            placeholderHosting.leadingAnchor.constraint(equalTo: phoneStageView.leadingAnchor),
            placeholderHosting.trailingAnchor.constraint(equalTo: phoneStageView.trailingAnchor),
            placeholderHosting.bottomAnchor.constraint(equalTo: phoneStageView.bottomAnchor),

            bottomBarHosting.leadingAnchor.constraint(equalTo: phonePaneView.leadingAnchor),
            bottomBarHosting.trailingAnchor.constraint(equalTo: phonePaneView.trailingAnchor),
            bottomBarHosting.bottomAnchor.constraint(equalTo: phonePaneView.bottomAnchor),
            bottomBarHosting.heightAnchor.constraint(equalToConstant: 44),

            resizerView.topAnchor.constraint(equalTo: titlebarHosting.bottomAnchor),
            resizerView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            resizerView.leadingAnchor.constraint(equalTo: phonePaneView.trailingAnchor),
            resizerView.widthAnchor.constraint(equalToConstant: 1),

            inspectorHosting.topAnchor.constraint(equalTo: titlebarHosting.bottomAnchor),
            inspectorHosting.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            inspectorHosting.leadingAnchor.constraint(equalTo: resizerView.trailingAnchor),
            inspectorHosting.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            inspectorWidthConstraint
        ])

        // Keep phone screen fitted smoothly inside phoneStageView
        phoneStageView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: phoneStageView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.layoutPhoneScreen() }
        }
    }

    private func setupTaskModelCallbacks() {
        taskModel.captureCurrentFrame = { [weak self] in self?.renderer?.latestFrame() }
        taskModel.onFeedback = { [weak self] message, symbol in
            self?.mtkView.showFeedback(message, symbolName: symbol)
        }
        taskModel.onRequestClosePanel = { [weak self] in
            self?.quickPopover?.performClose(nil)
        }
        taskModel.onSendSystemRecents = { [weak self] in
            guard let self, self.mirror?.canControl == true else { return }
            self.mtkView.inputController.sendAppSwitch()
        }
        taskModel.onRevealInAppManager = { [weak self] _ in
            guard let self else { return }
            if self.state.isInspectorCollapsed { self.setInspectorCollapsed(false) }
            self.state.activeTab = .apps
        }
        taskModel.onDidCleanBackground = { [weak self] in
            guard let self, let mirror = self.mirror else { return }
            mirror.owner?.broadcastGroupAction(.cleanBackground, from: mirror)
        }
    }

    private func setupKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, let window = self.window, event.window === window else { return event }
            let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])

            if flags == .command {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "]":
                    self.toggleInspectorCollapsed()
                    return nil
                case "k":
                    self.toggleQuickSwitcher()
                    return nil
                case "v":
                    guard let mirror = self.mirror, mirror.canControl, window.firstResponder === self.mtkView else { return event }
                    self.mtkView.pasteText(NSPasteboard.general.string(forType: .string))
                    return nil
                case "b":
                    guard self.mirror?.canControl == true else { return event }
                    self.sendBack()
                    return nil
                case "h":
                    guard self.mirror?.canControl == true else { return event }
                    self.sendHome()
                    return nil
                case "s":
                    if self.state.isInspectorCollapsed { self.setInspectorCollapsed(false) }
                    self.state.activeTab = .tasks
                    return nil
                case "r":
                    guard self.mirror?.canControl == true else { return event }
                    self.rotateDevice()
                    return nil
                case "n":
                    guard self.mirror?.canControl == true else { return event }
                    self.openNotifications()
                    return nil
                default: break
                }
                switch event.keyCode {
                case 126:
                    guard self.mirror?.canControl == true else { return event }
                    self.volumeUp()
                    return nil
                case 125:
                    guard self.mirror?.canControl == true else { return event }
                    self.volumeDown()
                    return nil
                default: break
                }
            } else if flags == [.command, .shift] {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "a", "r":
                    guard let auto = self.state.autoClickModel, !event.isARepeat else { return event }
                    if event.charactersIgnoringModifiers?.lowercased() == "a" { auto.toggleRun() } else { auto.toggleRecording() }
                    return nil
                case "p":
                    guard self.mirror?.canControl == true else { return event }
                    self.toggleScreenPower()
                    return nil
                case "s":
                    self.takeScreenshot()
                    return nil
                case "e":
                    self.toggleVideoRecording()
                    return nil
                case "n":
                    guard self.mirror?.canControl == true else { return event }
                    self.mtkView.inputController.expandSettingsPanel()
                    return nil
                case "c":
                    guard self.mirror?.canControl == true else { return event }
                    self.mtkView.inputController.collapsePanels()
                    return nil
                default: break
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
                guard let self, self.mtkView.gameInputController.isGameModeActive else { return }
                self.mtkView.gameInputController.deactivateGameMode()
            }
        }
    }

    // MARK: - MirrorSession Integration

    func bind(session: MirrorSession) {
        self.mirror = session
        self.state.activeSession = session
        self.state.failureMessage = nil
        self.isTornDown = false
        mtkView.mirror = session
        mtkView.isReadOnly = session.options.readOnlyMode
        mtkView.isHidden = false
        placeholderHosting.isHidden = true
        if renderer == nil {
            renderer = MetalRenderer(metalView: mtkView)
        }
        window?.makeFirstResponder(mtkView)
        layoutPhoneScreen()
    }

    func unbind(session: MirrorSession, failure: String?) {
        guard self.mirror === session || self.mirror == nil else { return }
        captureLastFrameSnapshot()
        stopAutoClick()
        state.autoClickModel?.teardown()
        autoOverlay?.removeFromSuperview()
        autoOverlay = nil
        state.autoClickModel = nil
        state.showingAutoClickEditor = false
        mtkView.gameInputController.deactivateGameMode()
        mtkView.endManualInput()
        mtkView.mirror = nil
        self.mirror = nil
        self.state.activeSession = nil
        self.state.failureMessage = failure
        mtkView.isHidden = true
        placeholderHosting.isHidden = false
        isTornDown = true
    }

    func attachConnection(_ connection: ScrcpyConnection) {
        guard let mirror, !mirror.options.readOnlyMode else { return }
        mtkView.inputController.setConnection(connection)
        let model = AutoClickModel(input: mtkView.inputController, device: state.device.mirrorTitle)
        state.autoClickModel = model
        autoOverlay?.removeFromSuperview()
        autoOverlay = AutoClickOverlay(model: model, in: mtkView)
        model.changed = { [weak self, weak model] in
            guard let self, let model else { return }
            self.autoOverlay?.refresh()
            self.mirror?.setAutoClickActive(model.busy)
        }
        model.ripple = { [weak self] point in self?.autoOverlay?.flash(point) }
        model.showPanel = { [weak self] in
            guard let self else { return }
            if self.state.isInspectorCollapsed { self.setInspectorCollapsed(false) }
            self.state.activeTab = .control
            self.state.showingAutoClickEditor = true
        }
    }

    nonisolated func renderFrame(_ pixelBuffer: CVPixelBuffer) {
        rendererLock.lock()
        let currentRenderer = _renderer
        rendererLock.unlock()
        currentRenderer?.enqueueFrame(pixelBuffer)
    }

    func updateResolution(width: Int, height: Int) {
        guard width > 0, height > 0 else { return }
        videoWidth = CGFloat(width)
        videoHeight = CGFloat(height)
        mtkView.inputController.deviceSize = CGSize(width: width, height: height)
        let nowLandscape = width > height
        if state.isLandscape != nowLandscape {
            state.isLandscape = nowLandscape
            // Only adjust left phone pane width; keep right inspector completely rock-steady!
            let targetPhoneW: CGFloat = nowLandscape ? 440 : 328
            phonePaneWidthConstraint.constant = targetPhoneW
            if let window, !window.inLiveResize {
                var frame = window.frame
                let targetTotalW = state.isInspectorCollapsed ? targetPhoneW : (targetPhoneW + inspectorWidth + 1)
                frame.size.width = targetTotalW
                if let visible = window.screen?.visibleFrame {
                    if frame.maxX > visible.maxX { frame.origin.x = max(visible.minX, visible.maxX - frame.width) }
                }
                window.setFrame(frame, display: true, animate: true)
            }
        }
        if isRotatingDevice {
            isRotatingDevice = false
            lastRequestedRotation = nil
        }
        layoutPhoneScreen()
    }

    private func layoutPhoneScreen() {
        let bounds = phoneStageView.bounds
        guard bounds.width > 40, bounds.height > 40, videoWidth > 0, videoHeight > 0 else { return }
        let padX: CGFloat = 12
        let padY: CGFloat = 12
        let maxW = max(120, bounds.width - padX * 2)
        let maxH = max(160, bounds.height - padY * 2)
        let aspect = videoWidth / videoHeight
        var w = maxW
        var h = w / aspect
        if h > maxH {
            h = maxH
            w = h * aspect
        }
        mtkWidthConstraint.constant = floor(w)
        mtkHeightConstraint.constant = floor(h)
        mtkView.needsLayout = true
    }

    private func captureLastFrameSnapshot() {
        guard let pb = renderer?.latestFrame() else { return }
        let ci = CIImage(cvPixelBuffer: pb)
        guard let cg = Self.sharedCIContext.createCGImage(ci, from: ci.extent) else { return }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        state.lastFrameSnapshot = image
        coordinator?.storeLastFrameSnapshot(image, for: state.device.serial)
    }

    // MARK: - Controls & Live Options

    func applyLiveInputPreferences(rightClickAction: MirrorRightClickAction, invertScroll: Bool) {
        mtkView.rightClickAction = rightClickAction
        mtkView.inputController.invertScroll = invertScroll
    }

    func setKeyMapProfile(_ profile: KeyMapProfile?, name: String) {
        mtkView.gameInputController.setProfile(profile, name: name)
    }

    func setAudioUnavailable() {
        mtkView.showFeedback("设备音频不可用，视频投屏继续")
    }

    func syncAudioMutedUI(_ isMuted: Bool) {
        mirror?.objectWillChange.send()
    }

    func setScreenPowerVisual(isOff: Bool) {
        mirror?.updateScreenOffState(isOff)
    }

    func setScreenPower(isOff: Bool) {
        guard let mirror, mirror.canControl else { return }
        mtkView.inputController.setScreenPower(on: !isOff)
        setScreenPowerVisual(isOff: isOff)
        mtkView.showFeedback(isOff ? "已熄灭手机物理屏幕" : "已点亮手机物理屏幕")
        mirror.owner?.broadcastGroupAction(.screenPower(off: isOff), from: mirror)
    }

    func stopAutoClick() {
        state.autoClickModel?.stop()
    }

    func setAlwaysOnTop(_ enabled: Bool) {
        state.isAlwaysOnTop = enabled
        window?.level = enabled ? .floating : .normal
    }

    func toggleAlwaysOnTop() {
        setAlwaysOnTop(!state.isAlwaysOnTop)
        mtkView.showFeedback(state.isAlwaysOnTop ? "窗口已置顶" : "已取消窗口置顶")
    }

    func toggleInspectorCollapsed() {
        setInspectorCollapsed(!state.isInspectorCollapsed)
    }

    func setInspectorCollapsed(_ collapsed: Bool) {
        state.isInspectorCollapsed = collapsed
        applyCollapsedLayout(animated: true)
        UserDefaults.standard.set(collapsed, forKey: inspectorCollapsedKey)
    }

    private func applyCollapsedLayout(animated: Bool) {
        let collapsed = state.isInspectorCollapsed
        resizerView.isHidden = collapsed
        inspectorHosting.isHidden = collapsed
        let phoneW: CGFloat = state.isLandscape ? 440 : 328
        phonePaneWidthConstraint.constant = phoneW
        inspectorWidthConstraint.constant = collapsed ? 0 : inspectorWidth

        guard let window else { return }
        var frame = window.frame
        let targetWidth = collapsed ? phoneW : (phoneW + inspectorWidth + 1)
        window.minSize = NSSize(width: collapsed ? phoneW : (phoneW + minInspectorWidth + 1), height: 560)
        frame.size.width = targetWidth
        if let visible = window.screen?.visibleFrame, frame.maxX > visible.maxX {
            frame.origin.x = max(visible.minX, visible.maxX - targetWidth)
        }
        window.setFrame(frame, display: true, animate: animated)
        layoutPhoneScreen()
    }

    private func resizeInspector(by deltaX: CGFloat) {
        guard !state.isInspectorCollapsed, let window else { return }
        let proposed = min(max(inspectorWidth + deltaX, minInspectorWidth), maxInspectorWidth)
        guard proposed != inspectorWidth else { return }
        let phoneW = phonePaneWidthConstraint.constant
        let targetTotal = phoneW + proposed + 1
        if let visible = window.screen?.visibleFrame, window.frame.minX + targetTotal > visible.maxX + 2 {
            return
        }
        inspectorWidth = proposed
        inspectorWidthConstraint.constant = proposed
        var frame = window.frame
        frame.size.width = targetTotal
        window.setFrame(frame, display: false, animate: false)
    }

    // MARK: - Actions

    private func startStreaming() {
        guard state.isConnected else { return }
        state.failureMessage = nil
        sessionManager.startOrFocus(device: state.device)
    }

    private func toggleStreaming() {
        if let mirror {
            mirror.requestUserStop()
        } else {
            startStreaming()
        }
    }

    private func sendBack() {
        guard mirror?.canControl == true else { return }
        mtkView.inputController.sendBack()
        if let mirror { mirror.owner?.broadcastGroupAction(.back, from: mirror) }
    }

    private func sendHome() {
        guard mirror?.canControl == true else { return }
        mtkView.inputController.sendHome()
        if let mirror { mirror.owner?.broadcastGroupAction(.home, from: mirror) }
    }

    private func toggleScreenPower() {
        guard let mirror, mirror.canControl else { return }
        let nextOff = !mirror.isScreenOffState
        mtkView.inputController.setScreenPower(on: !nextOff)
        setScreenPowerVisual(isOff: nextOff)
        mtkView.showFeedback(nextOff ? "已熄灭手机物理屏幕" : "已点亮手机物理屏幕")
        mirror.owner?.broadcastGroupAction(.screenPower(off: nextOff), from: mirror)
    }

    func triggerCleanBackgroundFromGroup() {
        taskModel.cleanBackground(broadcast: false)
    }

    func toggleMute() {
        mirror?.toggleLocalAudioMute()
    }

    private func rotateDevice() {
        guard mirror?.canControl == true else { return }
        isRotatingDevice = true
        mtkView.inputController.rotateDevice()
    }

    private func openNotifications() {
        guard mirror?.canControl == true else { return }
        mtkView.inputController.expandNotificationPanel()
    }

    private func pressPower() {
        guard mirror?.canControl == true else { return }
        mtkView.inputController.sendPower()
    }

    private func volumeUp() {
        guard let mirror, mirror.canControl else { return }
        mtkView.inputController.sendVolumeUp()
        mirror.owner?.broadcastGroupAction(.volumeUp, from: mirror)
    }

    private func volumeDown() {
        guard let mirror, mirror.canControl else { return }
        mtkView.inputController.sendVolumeDown()
        mirror.owner?.broadcastGroupAction(.volumeDown, from: mirror)
    }

    private func toggleVideoRecording() {
        mirror?.toggleVideoRecording()
    }

    private func takeScreenshot() {
        guard let pb = renderer?.latestFrame() else {
            mtkView.showFeedback("当前暂无可截取的视频帧")
            return
        }
        let ci = CIImage(cvPixelBuffer: pb)
        guard let cg = Self.sharedCIContext.createCGImage(ci, from: ci.extent) else { return }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([image])
        if !sessionManager.screenshotCopyOnly {
            let dir = sessionManager.resolvedScreenshotDirectoryURL
            let model = (state.device.model ?? "Android")
                .replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
            if let rep = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) {
                let formatter = DateFormatter()
                formatter.dateFormat = "yyyyMMdd_HHmmss"
                let url = dir.appendingPathComponent("MetalCast_\(model)_\(formatter.string(from: Date())).png")
                try? rep.write(to: url)
            }
        }
        mtkView.showFeedback("原画截图已写入剪贴板", symbolName: "camera.fill")
    }

    private func toggleGameMode() {
        guard let mirror, !mirror.options.readOnlyMode else { return }
        sessionManager.selectedDevice = state.device
        var opts = sessionManager.preferences.load(for: state.device)
        opts.keyMapEnabled.toggle()
        sessionManager.options = opts
        mirror.applyLiveOptions(opts)
    }

    private func applyKeyMapPreset(_ presetID: String) {
        guard let mirror, !mirror.options.readOnlyMode else { return }
        sessionManager.selectedDevice = state.device
        var opts = sessionManager.preferences.load(for: state.device)
        opts.presetID = presetID
        opts.keyMapEnabled = true
        sessionManager.options = opts
        mirror.applyLiveOptions(opts)
    }

    private func toggleGroupControl() {
        guard let mirror else { return }
        sessionManager.toggleGroupControl(leader: mirror)
    }

    private func toggleReadOnlyQuick() {
        sessionManager.selectedDevice = state.device
        var opts = sessionManager.preferences.load(for: state.device)
        opts.readOnlyMode.toggle()
        _ = sessionManager.updateFullOptions(opts, for: state.device) { affected in
            let alert = NSAlert()
            alert.messageText = "切换只读模式？"
            alert.informativeText = "将停止当前 \(affected.count) 个投屏会话，重新启动投屏后生效。"
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: "确认切换")
            return alert.runModal() == .alertSecondButtonReturn
        }
    }

    private func toggleQuickSwitcher() {
        if let pop = quickPopover, pop.isShown {
            pop.performClose(nil)
            return
        }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = NSHostingController(rootView: TaskSwitcherView(model: taskModel, isPopover: true))
        taskModel.setVisible(true)
        taskModel.searchFocusRequest = UUID()
        popover.show(relativeTo: mtkView.bounds, of: phoneStageView, preferredEdge: .minY)
        quickPopover = popover
    }

    public func popoverDidClose(_ notification: Notification) {
        quickPopover = nil
        taskModel.setVisible(state.activeTab == .tasks && !state.isInspectorCollapsed)
    }

    // MARK: - Window Lifecycle & Guards

    func updateDevice(_ device: ADBDevice) {
        state.device = device
        state.isConnected = true
        window?.title = device.mirrorTitle
    }

    func markDisconnected() {
        state.isConnected = false
    }

    func showAndFocus() {
        guard let window else { return }
        showWindow(nil)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func avoidOverlap(with frames: [CGRect]) {
        guard let window, let screen = window.screen ?? NSScreen.main, !frames.isEmpty else { return }
        let bounds = screen.visibleFrame
        let frame = window.frame
        if frames.contains(where: { abs($0.minX - frame.minX) < 28 && abs($0.maxY - frame.maxY) < 28 }) {
            let candidate = frame.offsetBy(dx: 42, dy: -28)
            if bounds.contains(candidate) {
                window.setFrameOrigin(candidate.origin)
            }
        }
    }

    func forceClose() {
        isForceClosing = true
        close()
    }

    private func persistGeometry() {
        guard let window else { return }
        let defaults = UserDefaults.standard
        defaults.set(Double(window.frame.origin.x), forKey: originXKey)
        defaults.set(Double(window.frame.origin.y), forKey: originYKey)
        defaults.set(Double(inspectorWidth), forKey: inspectorWidthKey)
        defaults.set(state.isInspectorCollapsed, forKey: inspectorCollapsedKey)
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        sessionManager.selectedDevice = state.device
        mirror?.focusChanged(isKey: true)
    }

    public func windowDidResignKey(_ notification: Notification) {
        mirror?.focusChanged(isKey: false)
    }

    public func windowDidMove(_ notification: Notification) {
        persistGeometry()
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        if isForceClosing { return true }
        if sessionManager.packageOperations.contains(state.device.id) {
            let alert = NSAlert()
            alert.messageText = "正在安装或卸载应用"
            alert.informativeText = "请等待手机返回结果后再关闭此设备窗口。"
            alert.runModal()
            return false
        }
        if !state.projectionGuard.leave() {
            return false
        }
        let fileModel = FilePanelCoordinator.shared.model(for: state.device)
        if fileModel.hasActiveOrCommittingWork {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "存在进行中的文件传输"
            alert.informativeText = "关闭窗口会停止投屏，但已入队的文件传输会在后台继续执行。"
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: "关闭窗口")
            if alert.runModal() != .alertSecondButtonReturn { return false }
        }
        return true
    }

    public func windowWillClose(_ notification: Notification) {
        persistGeometry()
        quickPopover?.performClose(nil)
        taskModel.setVisible(false)
        if let mirror, mirror.isCurrent {
            captureLastFrameSnapshot()
            if mirror.options.powerOffOnClose && mirror.canControl {
                mtkView.inputController.setScreenPower(on: false)
            }
            mirror.stop()
        }
        onDidClose?(state.device.id)
    }
}

// MARK: - Helper AppKit Views

private final class WorkspaceDraggableHostingView<Content: View>: NSHostingView<Content> {
    override func mouseDown(with event: NSEvent) {
        let hit = hitTest(convert(event.locationInWindow, from: nil))
        if hit === self || hit?.subviews.isEmpty == true {
            window?.performDrag(with: event)
            return
        }
        super.mouseDown(with: event)
    }

    override var mouseDownCanMoveWindow: Bool { true }
}

private final class WorkspaceResizeHandleView: NSView {
    private let onDragDelta: (CGFloat) -> Void
    private let onEnd: () -> Void
    private var lastScreenX: CGFloat?

    init(onDragDelta: @escaping (CGFloat) -> Void, onEnd: @escaping () -> Void) {
        self.onDragDelta = onDragDelta
        self.onEnd = onEnd
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
    }

    required init?(coder: NSCoder) { fatalError() }

    override func resetCursorRects() {
        addCursorRect(bounds.insetBy(dx: -3, dy: 0), cursor: .resizeLeftRight)
    }

    override func mouseDown(with event: NSEvent) {
        lastScreenX = NSEvent.mouseLocation.x
    }

    override func mouseDragged(with event: NSEvent) {
        guard let prev = lastScreenX else { return }
        let current = NSEvent.mouseLocation.x
        lastScreenX = current
        onDragDelta(current - prev)
    }

    override func mouseUp(with event: NSEvent) {
        lastScreenX = nil
        onEnd()
    }
}
