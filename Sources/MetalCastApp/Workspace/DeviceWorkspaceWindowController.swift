import AppKit
import CoreImage
import MetalCastCore
import MetalCastMedia
import SwiftUI

/// Borderless windows still need keyboard focus for device input and window shortcuts.
private final class WorkspaceWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    private let workspaceToolbar = NSToolbar(identifier: "MetalCast.WorkspaceToolbar")

    func configureFrame(borderless: Bool) {
        if borderless {
            toolbar = nil
            styleMask.remove([.titled, .fullSizeContentView])
        } else {
            styleMask.insert([.titled, .fullSizeContentView])
            workspaceToolbar.showsBaselineSeparator = false
            toolbar = workspaceToolbar
            toolbarStyle = .unifiedCompact
            titleVisibility = .hidden
            titlebarAppearsTransparent = true
        }
        // Clip the entire window so the opaque stage behind the video also has transparent corners.
        isOpaque = !borderless
        backgroundColor = borderless ? .clear : .windowBackgroundColor
        contentView?.layer?.cornerCurve = .continuous
        contentView?.layer?.cornerRadius = borderless ? 18 : 0
        contentView?.layer?.masksToBounds = borderless
        hasShadow = !borderless
    }
}

/// Per-device projection window with workspace, compact and immersive modes.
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
    private var resizerView: WorkspaceResizeHandleView!
    private var rightContainerView: NSView!
    private var inspectorHosting: NSHostingView<DeviceInspectorView>!
    private var compactToolbarHosting: NSHostingView<WorkspaceCompactToolbarView>!

    private var titleHeightConstraint: NSLayoutConstraint!
    private var dividerWidthConstraint: NSLayoutConstraint!
    private var phonePaneWidthConstraint: NSLayoutConstraint!
    private var rightWidthConstraint: NSLayoutConstraint!
    private var mtkWidthConstraint: NSLayoutConstraint!
    private var mtkHeightConstraint: NSLayoutConstraint!
    private var quickPopover: NSPopover?
    private let borderlessControls = BorderlessControls()

    let taskModel: TaskSwitcherModel
    private var autoOverlay: AutoClickOverlay?
    private var keyMonitor: Any?
    private var appActivityObservers: [NSObjectProtocol] = []
    private var stageFrameObserver: NSObjectProtocol?
    private var videoWidth: CGFloat = 1080
    private var videoHeight: CGFloat = 2400
    private var inspectorWidth: CGFloat = 560
    private let compactToolbarWidth: CGFloat = 46
    private var stageBottom: NSLayoutConstraint!
    private var initialPhoneWidth: CGFloat = 328
    private let defaultVideoLength: CGFloat
    private var explicitVideoWidth: CGFloat?
    private var videoLengths: [String: Double] = [:]
    private var hasVideoSize = false
    // While idle, show the normal controls without forgetting the requested mode.
    private var wantsImmersive = false
    private var resizeStart: (orientation: String, size: CGSize)?
    private var fullScreenTransition = false
    private var orientationKey: String { state.isLandscape ? "landscape" : "portrait" }
    private var lengthsKey: String { MirrorLayoutKey.videoLengths + "." + state.device.serial }
    private var showsCompactToolbar: Bool {
        state.isInspectorCollapsed && !state.toolbarHidden && !state.isBorderless
    }
    private var geometry: WorkspaceGeometry {
        let toolbar = showsCompactToolbar ? compactToolbarWidth : 0
        let available = (window?.screen ?? NSScreen.main)?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
        let usableInspectorWidth = min(inspectorWidth, max(0, available.width - 273))
        return WorkspaceGeometry(aspect: videoWidth / videoHeight,
                                 rightWidth: state.inspectorHidden ? (state.toolbarAtBottom ? 0 : toolbar) : usableInspectorWidth,
                                 bottomHeight: state.toolbarAtBottom ? toolbar : 0,
                                 collapsed: state.inspectorHidden, available: available, borderless: state.isBorderless)
    }
    private var defaults: UserDefaults { sessionManager.preferences.defaults }
    private let minInspectorWidth: CGFloat = 460
    private let maxInspectorWidth: CGFloat = 760
    private var isForceClosing = false
    private var isRotatingDevice = false
    private var screenshotPending = false
    nonisolated(unsafe) private var renderingSession: UUID?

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
            session: session,
            defaults: session.preferences.defaults
        )

        let defaults = session.preferences.defaults
        let layout = session.preferences.load(for: device).layout ?? WindowDefaults()
        let savedWidth = defaults.object(forKey: "MetalCast.Workspace.inspectorWidth." + device.serial) as? Double ?? 560
        self.inspectorWidth = min(max(CGFloat(savedWidth), 460), 760)
        let savedDock = defaults.string(forKey: MirrorLayoutKey.toolbarPosition + "." + device.serial)
        let bottom = layout.dock == .bottom || (layout.dock == .remembered && savedDock == "bottom")
        let hidden = layout.toolbar == .hidden || (layout.toolbar == .remembered &&
            defaults.bool(forKey: MirrorLayoutKey.toolbarHidden + "." + device.serial))
        self.state.toolbarAtBottom = bottom
        self.state.toolbarHidden = hidden
        let savedMode = defaults.string(forKey: MirrorLayoutKey.windowMode + "." + device.serial)
            .flatMap(InitialWindowMode.init(rawValue:))
        let mode = layout.mode == .remembered ? (savedMode ?? .remembered) : layout.mode
        wantsImmersive = mode == .immersive
        let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let windowHeight = min(740, max(600, floor(visible.height * 0.86)))
        defaultVideoLength = windowHeight - WorkspaceGeometry.titleHeight - 2 * WorkspaceGeometry.inset
        var requested: CGFloat?
        switch layout.size {
        case .width(let points): requested = min(visible.width, max(320, CGFloat(points)))
        case .adaptive: break
        case .remembered:
            // The old phoneWidth had no orientation and often contained the width of a landscape app.
            let key = MirrorLayoutKey.videoLengths + "." + device.serial
            self.videoLengths = (defaults.dictionary(forKey: key) as? [String: Double] ?? [:])
                .filter { $0.value.isFinite && $0.value > 0 }
        }
        // Keep the old narrow-window fallback for legacy layouts and for exiting
        // immersive mode. An explicit workspace selection takes priority over width.
        let collapsed: Bool
        switch mode {
        case .workspace: collapsed = false
        case .compact: collapsed = true
        case .remembered, .immersive:
            let wasCompact = defaults.bool(forKey: "MetalCast.Workspace.inspectorCollapsed." + device.serial)
            collapsed = wasCompact || (requested ?? .infinity) < self.inspectorWidth + 281
        }
        self.state.isInspectorCollapsed = collapsed
        let initialRightW: CGFloat = collapsed ? (bottom || hidden ? 0 : 46) : self.inspectorWidth
        let reserved = initialRightW + WorkspaceGeometry.divider
        let pane = requested.map { $0 - reserved } ?? initialPhoneWidth
        initialPhoneWidth = min(max(272, pane), max(272, visible.width - reserved))
        if let requested {
            explicitVideoWidth = wantsImmersive ? requested : initialPhoneWidth - 2 * WorkspaceGeometry.inset
        }
        let totalWidth = initialPhoneWidth + reserved

        var origin = NSPoint(
            x: visible.midX - totalWidth / 2,
            y: visible.midY - windowHeight / 2
        )
        if layout.position == .remembered, let sx = defaults.object(forKey: "MetalCast.Workspace.originX." + device.serial) as? Double,
           let sy = defaults.object(forKey: "MetalCast.Workspace.originY." + device.serial) as? Double {
            let candidate = NSPoint(x: sx, y: sy)
            if NSScreen.screens.contains(where: { $0.visibleFrame.intersects(NSRect(origin: candidate, size: NSSize(width: 240, height: 240))) }) {
                origin = candidate
            }
        }
        origin.x = max(visible.minX, min(origin.x, visible.maxX - totalWidth))
        origin.y = max(visible.minY, min(origin.y, visible.maxY - windowHeight))

        let window = WorkspaceWindow(
            contentRect: NSRect(x: origin.x, y: origin.y, width: totalWidth, height: windowHeight),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.configureFrame(borderless: false)
        window.title = device.mirrorTitle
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
        for observer in appActivityObservers { NotificationCenter.default.removeObserver(observer) }
        if let stageFrameObserver { NotificationCenter.default.removeObserver(stageFrameObserver) }
        let mtk = mtkView
        DispatchQueue.main.async {
            mtk?.gameInputController.deactivateGameMode()
        }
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
            onToggleBorderless: { [weak self] in self?.setBorderless(true) },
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
        mtkView.layer?.cornerCurve = .continuous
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

        borderlessControls.onClose = { [weak self] in
            // A borderless window has no standard close button for AppKit to click.
            guard let self, let window = self.window, self.windowShouldClose(window) else { return }
            window.close()
        }
        borderlessControls.onTogglePin = { [weak self] in self?.toggleAlwaysOnTop() }
        borderlessControls.onTasks = { [weak self] in self?.toggleQuickSwitcher() }
        borderlessControls.onExit = { [weak self] in self?.setBorderless(false) }
        phoneStageView.addSubview(borderlessControls)
        NSLayoutConstraint.activate([
            borderlessControls.centerXAnchor.constraint(equalTo: phoneStageView.centerXAnchor),
            borderlessControls.topAnchor.constraint(equalTo: phoneStageView.topAnchor, constant: 5),
            borderlessControls.widthAnchor.constraint(lessThanOrEqualTo: phoneStageView.widthAnchor, constant: -12)
        ])

        let actions = WorkspaceControlActions(
            back: { [weak self] in self?.sendBack() },
            home: { [weak self] in self?.sendHome() },
            openTasks: { [weak self] in
                guard let self else { return }
                if self.state.isInspectorCollapsed { self.toggleQuickSwitcher() }
                else { _ = self.switchTab(.tasks, expandIfCollapsed: false) }
            },
            startOrStop: { [weak self] in self?.toggleStreaming() },
            openAutoClick: { [weak self] in
                guard let self else { return }
                guard self.switchTab(.control, expandIfCollapsed: true) else { return }
                self.state.showingAutoClickEditor = true
            },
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

        // 3. Resizable Divider
        resizerView = WorkspaceResizeHandleView(
            onDragDelta: { [weak self] dx in self?.resizeInspector(by: dx) },
            onEnd: { [weak self] in self?.persistGeometry() }
        )
        resizerView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(resizerView)

        // 4. Right Container (holds either 5-tab Inspector OR 46pt compact toolbar)
        rightContainerView = NSView()
        rightContainerView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(rightContainerView)

        let inspector = DeviceInspectorView(
            state: state,
            session: sessionManager,
            fileCoordinator: sessionManager.filePanels,
            taskModel: taskModel,
            actions: actions
        )
        inspectorHosting = NSHostingView(rootView: inspector)
        inspectorHosting.sizingOptions = []
        if #available(macOS 13.3, *) {
            inspectorHosting.safeAreaRegions = []
        }
        inspectorHosting.translatesAutoresizingMaskIntoConstraints = false
        rightContainerView.addSubview(inspectorHosting)

        let compactToolbar = WorkspaceCompactToolbarView(state: state, actions: actions)
        compactToolbarHosting = NSHostingView(rootView: compactToolbar)
        compactToolbarHosting.sizingOptions = []
        if #available(macOS 13.3, *) {
            compactToolbarHosting.safeAreaRegions = []
        }
        compactToolbarHosting.translatesAutoresizingMaskIntoConstraints = false
        if state.toolbarAtBottom {
            phonePaneView.addSubview(compactToolbarHosting)
            NSLayoutConstraint.activate([
                compactToolbarHosting.bottomAnchor.constraint(equalTo: phonePaneView.bottomAnchor),
                compactToolbarHosting.leadingAnchor.constraint(equalTo: phonePaneView.leadingAnchor),
                compactToolbarHosting.trailingAnchor.constraint(equalTo: phonePaneView.trailingAnchor),
                compactToolbarHosting.heightAnchor.constraint(equalToConstant: compactToolbarWidth)
            ])
        } else {
            rightContainerView.addSubview(compactToolbarHosting)
            NSLayoutConstraint.activate([
                compactToolbarHosting.topAnchor.constraint(equalTo: rightContainerView.topAnchor),
                compactToolbarHosting.bottomAnchor.constraint(equalTo: rightContainerView.bottomAnchor),
                compactToolbarHosting.leadingAnchor.constraint(equalTo: rightContainerView.leadingAnchor),
                compactToolbarHosting.trailingAnchor.constraint(equalTo: rightContainerView.trailingAnchor)
            ])
        }

        phonePaneWidthConstraint = phonePaneView.widthAnchor.constraint(equalToConstant: initialPhoneWidth)
        phonePaneWidthConstraint.priority = .defaultHigh
        stageBottom = phoneStageView.bottomAnchor.constraint(equalTo: phonePaneView.bottomAnchor)
        rightWidthConstraint = rightContainerView.widthAnchor.constraint(equalToConstant: geometry.rightWidth)
        mtkWidthConstraint = mtkView.widthAnchor.constraint(equalToConstant: 288)
        mtkHeightConstraint = mtkView.heightAnchor.constraint(equalToConstant: 580)

        titleHeightConstraint = titlebarHosting.heightAnchor.constraint(equalToConstant: WorkspaceGeometry.titleHeight)
        dividerWidthConstraint = resizerView.widthAnchor.constraint(equalToConstant: WorkspaceGeometry.divider)
        NSLayoutConstraint.activate([
            titlebarHosting.topAnchor.constraint(equalTo: root.topAnchor),
            titlebarHosting.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            titlebarHosting.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            titleHeightConstraint,

            phonePaneView.topAnchor.constraint(equalTo: titlebarHosting.bottomAnchor),
            phonePaneView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            phonePaneView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            phonePaneWidthConstraint,

            phoneStageView.topAnchor.constraint(equalTo: phonePaneView.topAnchor),
            phoneStageView.leadingAnchor.constraint(equalTo: phonePaneView.leadingAnchor),
            phoneStageView.trailingAnchor.constraint(equalTo: phonePaneView.trailingAnchor),
            stageBottom,

            mtkView.centerXAnchor.constraint(equalTo: phoneStageView.centerXAnchor),
            mtkView.centerYAnchor.constraint(equalTo: phoneStageView.centerYAnchor),
            mtkWidthConstraint,
            mtkHeightConstraint,

            placeholderHosting.topAnchor.constraint(equalTo: phoneStageView.topAnchor),
            placeholderHosting.leadingAnchor.constraint(equalTo: phoneStageView.leadingAnchor),
            placeholderHosting.trailingAnchor.constraint(equalTo: phoneStageView.trailingAnchor),
            placeholderHosting.bottomAnchor.constraint(equalTo: phoneStageView.bottomAnchor),

            resizerView.topAnchor.constraint(equalTo: titlebarHosting.bottomAnchor),
            resizerView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            resizerView.leadingAnchor.constraint(equalTo: phonePaneView.trailingAnchor),
            dividerWidthConstraint,

            rightContainerView.topAnchor.constraint(equalTo: titlebarHosting.bottomAnchor),
            rightContainerView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            rightContainerView.leadingAnchor.constraint(equalTo: resizerView.trailingAnchor),
            rightContainerView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            rightWidthConstraint,

            inspectorHosting.topAnchor.constraint(equalTo: rightContainerView.topAnchor),
            inspectorHosting.bottomAnchor.constraint(equalTo: rightContainerView.bottomAnchor),
            inspectorHosting.leadingAnchor.constraint(equalTo: rightContainerView.leadingAnchor),
            inspectorHosting.trailingAnchor.constraint(equalTo: rightContainerView.trailingAnchor)
        ])

        // Keep phone screen fitted smoothly inside phoneStageView
        phoneStageView.postsFrameChangedNotifications = true
        stageFrameObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: phoneStageView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.layoutPhoneScreen() }
        }
    }

    @discardableResult
    func switchTab(_ tab: DeviceInspectorTab, expandIfCollapsed: Bool = true) -> Bool {
        if state.activeTab != tab {
            guard state.projectionGuard.leave() else { return false }
            state.activeTab = tab
        }
        if expandIfCollapsed && (state.inspectorHidden || wantsImmersive) {
            setInspectorCollapsed(false)
        }
        if tab == .settings {
            sessionManager.selectedDevice = state.device
        }
        return true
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
            _ = self?.switchTab(.apps, expandIfCollapsed: true)
        }
        taskModel.onDidCleanBackground = { [weak self] in
            guard let self, let mirror = self.mirror else { return }
            mirror.owner?.broadcastGroupAction(.cleanBackground, from: mirror)
        }
    }

    private func setupKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, let window = self.window, event.window === window else { return event }
            let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if event.type != .keyDown {
                guard self.state.isBorderless, flags == .command else { return event }
                if event.type == .rightMouseDown {
                    self.setBorderless(false)
                } else {
                    window.performDrag(with: event)
                }
                return nil
            }
            let isEditingText = window.firstResponder is NSText

            if flags == .command {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "t":
                    self.state.toolbarHidden = self.showsCompactToolbar
                    self.setInspectorCollapsed(true)
                    self.persistGeometry()
                    return nil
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
                    guard !isEditingText, self.mirror?.canControl == true else { return event }
                    self.sendBack()
                    return nil
                case "h":
                    guard !isEditingText, self.mirror?.canControl == true else { return event }
                    self.sendHome()
                    return nil
                case "s":
                    guard !isEditingText, self.state.inspectorHidden || self.state.activeTab != .settings else { return event }
                    if self.state.isBorderless { self.toggleQuickSwitcher() }
                    else { _ = self.switchTab(.tasks, expandIfCollapsed: true) }
                    return nil
                case "r":
                    guard !isEditingText,
                          self.state.inspectorHidden || (self.state.activeTab != .apps && self.state.activeTab != .files),
                          self.mirror?.canControl == true else { return event }
                    self.rotateDevice()
                    return nil
                case "n":
                    guard !isEditingText, self.mirror?.canControl == true else { return event }
                    self.openNotifications()
                    return nil
                default: break
                }
                switch event.keyCode {
                case 126:
                    guard !isEditingText, self.mirror?.canControl == true else { return event }
                    self.volumeUp()
                    return nil
                case 125:
                    guard !isEditingText, self.mirror?.canControl == true else { return event }
                    self.volumeDown()
                    return nil
                default: break
                }
            } else if flags == [.command, .shift] {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "f":
                    if !event.isARepeat { self.setBorderless(!self.state.isBorderless) }
                    return nil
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

        for name in [NSApplication.willResignActiveNotification, NSApplication.didBecomeActiveNotification] {
            let observer = NotificationCenter.default.addObserver(forName: name, object: NSApp, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.applicationActivityChanged(isActive: name == NSApplication.didBecomeActiveNotification)
                }
            }
            appActivityObservers.append(observer)
        }
    }

    func applicationActivityChanged(isActive: Bool) {
        // Invalidate the clipboard lease synchronously before pending device callbacks run.
        if !isActive {
            mirror?.focusChanged(isKey: false)
            mtkView.gameInputController.deactivateGameMode()
        } else if window?.isKeyWindow == true {
            mirror?.focusChanged(isKey: true)
        }
    }

    // MARK: - MirrorSession Integration

    func bind(session: MirrorSession) {
        guard session.isCurrent, session.device.id == state.device.id else { return }
        session.workspace = self
        if NSApp.isActive, window?.isKeyWindow == true { session.focusChanged(isKey: true) }
        self.mirror = session
        self.state.activeSession = session
        self.state.failureMessage = nil
        mtkView.mirror = session
        mtkView.inputController.onGroupInput = { [weak session] message in
            guard let session else { return }
            session.owner?.routeManualInput(message, from: session)
        }
        mtkView.isReadOnly = session.options.readOnlyMode
        taskModel.syncPermissions()
        mtkView.isHidden = false
        placeholderHosting.isHidden = true
        if renderer == nil {
            renderer = MetalRenderer(metalView: mtkView)
        }
        rendererLock.withLock { renderingSession = session.id }
        window?.makeFirstResponder(mtkView)
        if wantsImmersive && hasVideoSize && !state.isBorderless { applyCollapsedLayout(animated: false) }
        layoutPhoneScreen()
    }

    func unbind(session: MirrorSession, failure: String?) {
        guard self.mirror === session || self.mirror == nil else { return }
        rendererLock.withLock { renderingSession = nil }
        if let frame = renderer?.latestFrame() {
            coordinator?.storePreview(frame, for: state.device.serial, state: state)
        }
        renderer?.clear()
        stopAutoClick()
        state.autoClickModel?.teardown()
        autoOverlay?.removeFromSuperview()
        autoOverlay = nil
        state.autoClickModel = nil
        state.showingAutoClickEditor = false
        mtkView.gameInputController.deactivateGameMode()
        mtkView.endManualInput()
        mtkView.inputController.onGroupInput = nil
        mtkView.mirror = nil
        self.mirror = nil
        if state.isBorderless { applyCollapsedLayout(animated: false) }
        taskModel.syncPermissions()
        self.state.activeSession = nil
        self.state.failureMessage = failure
        mtkView.isHidden = true
        placeholderHosting.isHidden = false
    }

    func attachConnection(_ connection: ScrcpyConnection, store: ScriptStore = ScriptStore()) {
        guard let mirror, !mirror.options.readOnlyMode else { return }
        mtkView.inputController.setConnection(connection)
        let model = AutoClickModel(input: mtkView.inputController, device: state.device.mirrorTitle, store: store)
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
            guard self.switchTab(.control, expandIfCollapsed: true) else { return }
            self.state.showingAutoClickEditor = true
        }
    }

    nonisolated func renderFrame(_ pixelBuffer: CVPixelBuffer, sessionID: UUID) {
        rendererLock.withLock {
            guard renderingSession == sessionID else { return }
            _renderer?.enqueueFrame(pixelBuffer)
        }
    }

    func updateResolution(width: Int, height: Int) {
        guard width > 0, height > 0 else { return }
        let aspectChanged = !hasVideoSize || videoWidth * CGFloat(height) != videoHeight * CGFloat(width)
        videoWidth = CGFloat(width)
        videoHeight = CGFloat(height)
        let nowLandscape = width > height
        let previous = mtkView.inputController.deviceSize
        if previous != CGSize(width: width, height: height), let mirror {
            sessionManager.endGroupGesture(for: mirror)
        }
        if (previous.width > previous.height) != nowLandscape {
            state.autoClickModel?.directionWillChange(to: .init(width: UInt16(clamping: width), height: UInt16(clamping: height)))
        }
        mtkView.inputController.deviceSize = CGSize(width: width, height: height)
        if state.isLandscape != nowLandscape { state.isLandscape = nowLandscape }
        if !hasVideoSize, let explicitVideoWidth {
            videoLengths[orientationKey] = geometry.length(forVideoWidth: explicitVideoWidth)
            self.explicitVideoWidth = nil
        }
        hasVideoSize = true
        if aspectChanged, window?.inLiveResize != true {
            applyCollapsedLayout(animated: true)
        }
        if isRotatingDevice {
            isRotatingDevice = false
        }
        layoutPhoneScreen()
    }

    private func layoutPhoneScreen() {
        let bounds = phoneStageView.bounds
        guard bounds.width > 40, bounds.height > 40, videoWidth > 0, videoHeight > 0 else { return }
        if state.isBorderless {
            // The Metal viewport fits the video, including during a live resize or full screen.
            mtkWidthConstraint.constant = bounds.width
            mtkHeightConstraint.constant = bounds.height
            return
        }
        let maxW = bounds.width - 2 * WorkspaceGeometry.inset
        let maxH = bounds.height - 2 * WorkspaceGeometry.inset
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
        borderlessControls.setPinned(enabled)
        window?.level = enabled ? .floating : .normal
    }

    func toggleAlwaysOnTop() {
        setAlwaysOnTop(!state.isAlwaysOnTop)
        mtkView.showFeedback(state.isAlwaysOnTop ? "窗口已置顶" : "已取消窗口置顶")
    }

    func setBorderless(_ enabled: Bool) {
        guard enabled != state.isBorderless, let window else { return }
        guard !enabled || (mirror != nil && hasVideoSize && !fullScreenTransition && !window.inLiveResize) else { return }
        wantsImmersive = enabled
        applyCollapsedLayout(animated: false)
        persistWindowMode()
    }

    var tileGeometry: WorkspaceGeometry? {
        guard hasVideoSize, let window, window.attachedSheet == nil, !window.inLiveResize,
              !fullScreenTransition, !window.styleMask.contains(.fullScreen) else { return nil }
        let bar = state.toolbarHidden || state.isBorderless ? 0 : compactToolbarWidth
        return WorkspaceGeometry(aspect: videoWidth / videoHeight,
            rightWidth: state.toolbarAtBottom ? 0 : bar,
            bottomHeight: state.toolbarAtBottom ? bar : 0,
            collapsed: true, available: geometry.available, borderless: state.isBorderless)
    }

    func tile(in frame: CGRect) {
        guard let window, tileGeometry != nil else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        if !state.inspectorHidden {
            state.isInspectorCollapsed = true
            wantsImmersive = false
            applyCollapsedLayout(animated: false)
        }
        phonePaneWidthConstraint.constant = frame.width - geometry.rightWidth - geometry.dividerWidth
        window.setFrame(frame, display: true)
        window.orderFront(nil)
        layoutPhoneScreen()
    }

    func toggleInspectorCollapsed() {
        setInspectorCollapsed(!state.inspectorHidden)
    }

    func setInspectorCollapsed(_ collapsed: Bool) {
        state.isInspectorCollapsed = collapsed
        wantsImmersive = false
        applyCollapsedLayout(animated: true)
        persistWindowMode()
    }

    private func applyCollapsedLayout(animated: Bool) {
        let immersive = wantsImmersive && mirror != nil && hasVideoSize
        let modeChanged = immersive != state.isBorderless
        if modeChanged {
            quickPopover?.performClose(nil)
            state.isBorderless = immersive
            borderlessControls.setExpanded(false)
            borderlessControls.isHidden = !immersive
        }
        // Rebuilding the AppKit frame can reset the first responder.
        defer {
            if modeChanged && immersive { window?.makeFirstResponder(mtkView) }
        }
        let fit = geometry
        titlebarHosting.isHidden = immersive
        phonePaneWidthConstraint.isActive = !immersive
        titleHeightConstraint.constant = fit.titleBarHeight
        resizerView.isHidden = immersive
        dividerWidthConstraint.constant = fit.dividerWidth
        inspectorHosting.isHidden = state.inspectorHidden
        compactToolbarHosting.isHidden = !showsCompactToolbar
        mtkView.layer?.cornerRadius = immersive ? 0 : 14
        mtkView.layer?.borderWidth = immersive ? 0 : 1
        stageBottom.constant = -fit.bottomHeight
        resizerView.isDraggable = !state.inspectorHidden
        rightWidthConstraint.constant = fit.rightWidth

        guard let window = window as? WorkspaceWindow, !fullScreenTransition, !window.styleMask.contains(.fullScreen) else { return }
        var frame = window.frame
        // Keep the video anchored when removing or restoring the window decorations.
        let wasBorderless = !window.styleMask.contains(.titled)
        if wasBorderless != immersive {
            let direction: CGFloat = immersive ? 1 : -1
            frame.origin.x += direction * WorkspaceGeometry.inset
            frame.origin.y -= direction * (WorkspaceGeometry.titleHeight + WorkspaceGeometry.inset)
            window.configureFrame(borderless: immersive)
        }
        let top = frame.maxY
        let reserved = fit.rightWidth + fit.dividerWidth
        if hasVideoSize {
            let length = videoLengths[orientationKey] ?? fit.defaultLength(defaultVideoLength)
            frame.size = fit.fitted(length: length)
            window.minSize = fit.minimum
        } else {
            window.minSize = NSSize(width: max(320, 272 + reserved), height: 560)
            frame.size.width = min(fit.available.width, initialPhoneWidth + reserved)
        }
        phonePaneWidthConstraint.constant = frame.width - reserved
        frame.origin.y = top - frame.height
        if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
            frame.origin.x = max(visible.minX, min(frame.minX, visible.maxX - frame.width))
            frame.origin.y = max(visible.minY, min(frame.minY, visible.maxY - frame.height))
        }
        if frame != window.frame {
            let animate = animated && !modeChanged && window.isVisible && !window.inLiveResize &&
                !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            window.setFrame(frame, display: true, animate: animate)
        }
        layoutPhoneScreen()
    }

    private func resizeInspector(by deltaX: CGFloat) {
        guard !state.inspectorHidden, let window else { return }
        let proposed = min(max(inspectorWidth + deltaX, minInspectorWidth), maxInspectorWidth)
        guard proposed != inspectorWidth else { return }
        let phoneW = phonePaneWidthConstraint.constant
        let targetTotal = phoneW + proposed + WorkspaceGeometry.divider
        if let visible = window.screen?.visibleFrame, window.frame.minX + targetTotal > visible.maxX + 2 {
            return
        }
        inspectorWidth = proposed
        rightWidthConstraint.constant = proposed
        if window.styleMask.contains(.fullScreen) { return }
        window.minSize = hasVideoSize ? geometry.minimum : NSSize(width: 273 + proposed, height: 560)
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
        guard !screenshotPending else { return }
        guard let mirror, mirror.isCurrent, mirror.isStreaming, let frame = renderer?.latestFrame() else {
            mtkView.showFeedback("当前暂无可截取的视频帧")
            return
        }
        let directory = sessionManager.screenshotCopyOnly ? nil : sessionManager.resolvedScreenshotDirectoryURL
        screenshotPending = true
        nonisolated(unsafe) let buffer = frame
        WorkspaceImages.queue.async { [weak self, weak mirror] in
            let data = WorkspaceImages.image(buffer).flatMap(WorkspaceImages.png)
            let saved: Result<URL, Error>? = directory.flatMap { folder in
                data.map { bytes in Result { try ScreenshotStore.write(bytes, to: folder) } }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.screenshotPending = false
                guard let mirror, self.mirror === mirror, mirror.isCurrent else { return }
                guard let data else { self.mtkView.showFeedback("截图编码失败"); return }
                let clipboard = NSPasteboard.general
                clipboard.clearContents()
                let copied = clipboard.setData(data, forType: .png)
                let message: String
                switch saved {
                case .success(let url): message = "截图已保存：\(url.lastPathComponent)"
                case .failure(let error): message = "保存失败：\(error.localizedDescription)"
                case nil: message = copied ? "原画截图已写入剪贴板" : "写入剪贴板失败"
                }
                self.mtkView.showFeedback(message, symbolName: "camera.fill")
            }
        }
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
            let scope = opts.readOnlyMode
                ? ProjectionImpact.readOnlyNotice
                : "解除只读后可控制设备、安装和卸载应用、创建和删除分身。"
            return MCAlert.confirm(
                title: "切换只读模式？",
                message: "将停止当前 \(affected.count) 个投屏会话。\(scope)",
                confirmTitle: "确认切换",
                destructive: true
            )
        }
    }

    private func toggleQuickSwitcher() {
        if let pop = quickPopover, pop.isShown {
            pop.performClose(nil)
            return
        }
        guard taskModel.canQuery else { return }
        mtkView.releaseInputFocus()
        let popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = NSHostingController(rootView: TaskSwitcherView(model: taskModel, isPopover: true))
        taskModel.setVisible(true)
        taskModel.searchFocusRequest = UUID()
        if state.isBorderless {
            popover.show(relativeTo: borderlessControls.bounds, of: borderlessControls, preferredEdge: .minY)
        } else {
            let anchorRect = mtkView.isHidden ? phoneStageView.bounds : mtkView.frame
            popover.show(relativeTo: anchorRect, of: phoneStageView, preferredEdge: .minY)
        }
        quickPopover = popover
    }

    public func popoverDidClose(_ notification: Notification) {
        quickPopover = nil
        taskModel.setVisible(state.activeTab == .tasks && !state.inspectorHidden)
    }

    // MARK: - Window Lifecycle & Guards

    func updateDevice(_ device: ADBDevice) {
        state.device = device
        state.isConnected = true
        window?.title = device.mirrorTitle
    }

    func markDisconnected() {
        quickPopover?.performClose(nil)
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

    private func persistWindowMode() {
        let mode: InitialWindowMode = wantsImmersive ? .immersive : (state.isInspectorCollapsed ? .compact : .workspace)
        defaults.set(mode.rawValue, forKey: MirrorLayoutKey.windowMode + "." + state.device.serial)
        defaults.set(state.isInspectorCollapsed, forKey: inspectorCollapsedKey)
    }

    private func persistGeometry() {
        guard let window else { return }
        defaults.set(state.toolbarAtBottom ? "bottom" : "right", forKey: MirrorLayoutKey.toolbarPosition + "." + state.device.serial)
        defaults.set(state.toolbarHidden, forKey: MirrorLayoutKey.toolbarHidden + "." + state.device.serial)
        defaults.set(Double(window.frame.origin.x), forKey: originXKey)
        defaults.set(Double(window.frame.origin.y), forKey: originYKey)
        defaults.set(Double(inspectorWidth), forKey: inspectorWidthKey)
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        sessionManager.selectedDevice = state.device
        mirror?.focusChanged(isKey: true)
    }

    public func windowDidResignKey(_ notification: Notification) {
        mirror?.focusChanged(isKey: false)
        mtkView.releaseInputFocus()
    }

    public func windowWillMiniaturize(_ notification: Notification) {
        mirror?.focusChanged(isKey: false)
    }

    public func windowWillStartLiveResize(_ notification: Notification) {
        if let window, hasVideoSize { resizeStart = (orientationKey, window.frame.size) }
    }

    public func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        guard hasVideoSize, !fullScreenTransition, !sender.styleMask.contains(.fullScreen) else { return frameSize }
        // AppKit may propose the original height on each event of a horizontal drag.
        let current = sender.frame.size
        let reference = frameSize.width == current.width || frameSize.height == current.height
            ? current : (resizeStart?.size ?? current)
        return geometry.resized(from: reference, to: frameSize)
    }

    public func windowDidEndLiveResize(_ notification: Notification) {
        defer { resizeStart = nil }
        guard let window, !fullScreenTransition, !window.styleMask.contains(.fullScreen) else { return }
        if hasVideoSize {
            // A rotation mid-drag must not save the previous orientation's dimensions.
            if resizeStart?.orientation == orientationKey {
                let length = geometry.videoLength(in: window.frame.size)
                videoLengths[orientationKey] = length
                var saved = defaults.dictionary(forKey: lengthsKey) as? [String: Double] ?? [:]
                saved[orientationKey] = length
                defaults.set(saved, forKey: lengthsKey)
            }
            applyCollapsedLayout(animated: false)
        } else {
            initialPhoneWidth = max(272, window.frame.width - geometry.rightWidth - WorkspaceGeometry.divider)
            explicitVideoWidth = initialPhoneWidth - 2 * WorkspaceGeometry.inset
            phonePaneWidthConstraint.constant = initialPhoneWidth
        }
        persistGeometry()
    }

    public func windowWillEnterFullScreen(_ notification: Notification) { fullScreenTransition = true }
    public func windowDidEnterFullScreen(_ notification: Notification) { fullScreenTransition = false }
    public func windowDidFailToEnterFullScreen(_ window: NSWindow) { fullScreenTransition = false }
    public func windowDidFailToExitFullScreen(_ window: NSWindow) { fullScreenTransition = false }
    public func windowWillExitFullScreen(_ notification: Notification) { fullScreenTransition = true }
    public func windowDidExitFullScreen(_ notification: Notification) {
        fullScreenTransition = false
        applyCollapsedLayout(animated: false)
    }

    public func windowDidMove(_ notification: Notification) {
        guard !fullScreenTransition, window?.styleMask.contains(.fullScreen) == false else { return }
        persistGeometry()
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        if isForceClosing { return true }
        if sessionManager.packageOperations.contains(state.device.id) {
            MCAlert.info(
                title: "正在安装或卸载应用",
                message: "请等待手机返回结果后再关闭此设备窗口。"
            )
            return false
        }
        if !state.projectionGuard.leave() {
            return false
        }
        if sessionManager.filePanels.existingModel(for: state.device)?.hasActiveOrCommittingWork == true {
            if !MCAlert.confirm(
                title: "存在进行中的文件传输",
                message: "关闭窗口会停止投屏，但已入队的文件传输会在后台继续执行。",
                confirmTitle: "关闭窗口",
                destructive: true
            ) { return false }
        }
        return true
    }

    public func windowWillClose(_ notification: Notification) {
        sessionManager.wirelessKeepAlive.cancelWindow(state.device)
        persistWindowMode()
        persistGeometry()
        quickPopover?.performClose(nil)
        taskModel.teardown()
        state.autoClickModel?.teardown()
        mtkView.gameInputController.deactivateGameMode()
        if let mirror = mirror ?? sessionManager.session(for: state.device),
           mirror.workspace == nil || mirror.workspace === self {
            if mirror.options.powerOffOnClose && mirror.canControl {
                mtkView.inputController.setScreenPower(on: false)
            }
            mirror.stop()
        }
        sessionManager.filePanels.releaseModel(for: state.device)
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
    var isDraggable = true {
        didSet { window?.invalidateCursorRects(for: self) }
    }

    init(onDragDelta: @escaping (CGFloat) -> Void, onEnd: @escaping () -> Void) {
        self.onDragDelta = onDragDelta
        self.onEnd = onEnd
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = MCTheme.nsDockBorder.cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = MCTheme.nsDockBorder.cgColor
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func resetCursorRects() {
        if isDraggable {
            addCursorRect(bounds.insetBy(dx: -3, dy: 0), cursor: .resizeLeftRight)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isDraggable else { return }
        lastScreenX = NSEvent.mouseLocation.x
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDraggable, let prev = lastScreenX else { return }
        let current = NSEvent.mouseLocation.x
        lastScreenX = current
        onDragDelta(current - prev)
    }

    override func mouseUp(with event: NSEvent) {
        lastScreenX = nil
        if isDraggable { onEnd() }
    }
}
