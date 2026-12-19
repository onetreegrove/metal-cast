import AppKit
import Combine
import MetalKit
import MetalCastCore
import MetalCastMedia
import SwiftUI

extension Notification.Name {
    static let metalCastQuickSwitch = Notification.Name("MetalCast.QuickSwitch")
}

public final class MirrorWindowController: NSWindowController, NSWindowDelegate, DockToolbarDelegate, NSPopoverDelegate {
    private typealias PrefKey = MirrorLayoutKey

    private weak var mirror: MirrorSession?

    public let serial: String
    public private(set) var deviceName: String
    public let isReadOnly: Bool
    public private(set) var isAudioEnabled: Bool
    var rendererReady: Bool { renderer != nil }
    var lastPresentation: ContinuousClock.Instant? { renderer?.lastPresentation }

    func setAudioUnavailable() {
        isAudioEnabled = false
        toolbarView.setAudioEnabled(false)
        mtkView.showFeedback("设备音频不可用，视频投屏继续")
    }
    private var initialWidth: CGFloat
    private var initialHeight: CGFloat

    private var containerView: NSView!
    public private(set) var mtkView: MirrorMTKView!
    private let rendererLock = NSLock()
    nonisolated(unsafe) private var _renderer: MetalRenderer?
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
    private var taskDrawerView: NSView?
    private var taskDrawerHosting: NSHostingController<TaskSwitcherView>?
    private var taskPopover: NSPopover?
    private var controlCenterPopover: NSPopover?
    private var taskModel: TaskSwitcherModel?
    private var taskCountCancellable: AnyCancellable?
    private var autoClick: AutoClickModel?
    private var autoPanel: AutoClickPanelController?
    private var autoOverlay: AutoClickOverlay?
    var onAutoClickActivity: ((Bool) -> Void)?
    private var windowControls: MirrorWindowControls!

    private var initialContentWidth: CGFloat?
    private var toolbarPosition: DockToolbarPosition = .right
    private var isToolbarHidden = false
    private var isTaskDrawerOpen = false
    public private(set) var isAlwaysOnTop = false
    private var activeConstraints: [NSLayoutConstraint] = []
    private var keyMonitor: Any?
    private var appResignObserver: Any?
    private var quickSwitchObserver: Any?
    private var isTornDown = false
    private var isRotatingDevice = false
    private var lastRequestedRotation: Int?
    private var isApplyingProgrammaticFrame = false
    private var isCorrectingWindowFrame = false
    private var liveResizeUsesWidth: Bool?

    private let rightToolbarWidth: CGFloat = 44
    private var taskDrawerWidth: CGFloat = 258
    private var taskDrawerWidthConstraint: NSLayoutConstraint?
    private let minTaskDrawerWidth: CGFloat = 210
    private let maxTaskDrawerWidth: CGFloat = 340
    private let bottomToolbarHeight: CGFloat = 40
    private let windowCornerRadius: CGFloat = 10
    private static let sharedCIContext = CIContext()

    private var isTaskDrawerDocked: Bool {
        isTaskDrawerOpen && !isToolbarHidden && toolbarPosition == .right
    }

    private var rightChromeWidth: CGFloat {
        guard !isToolbarHidden, toolbarPosition == .right else { return 0 }
        return rightToolbarWidth + (isTaskDrawerOpen ? taskDrawerWidth : 0)
    }

    private var bottomChromeHeight: CGFloat {
        guard !isToolbarHidden, toolbarPosition == .bottom else { return 0 }
        return bottomToolbarHeight
    }

    public var onClose: (() -> Void)?

    init(
        serial: String,
        deviceName: String,
        width: Int = 720,
        height: Int = 1600,
        isReadOnly: Bool = false,
        isAudioEnabled: Bool = true,
        layout: WindowDefaults = .init()
    ) {
        self.serial = serial
        self.deviceName = deviceName
        self.isReadOnly = isReadOnly
        self.isAudioEnabled = isAudioEnabled
        self.initialWidth = CGFloat(width)
        self.initialHeight = CGFloat(height)

        let defaults = UserDefaults.standard
        func stored(_ key: String) -> Any? {
            defaults.object(forKey: key + "." + serial) ?? defaults.object(forKey: key)
        }
        let bottom = layout.dock == .remembered ? stored(PrefKey.toolbarPosition) as? String == "bottom" : layout.dock == .bottom
        let initialToolbarPosition: DockToolbarPosition = bottom ? .bottom : .right
        let initialToolbarHidden = layout.toolbar == .remembered ? (stored(PrefKey.toolbarHidden) as? Bool ?? false) : layout.toolbar == .hidden
        let initialDrawerOpen = (stored(PrefKey.taskDrawerOpen) as? Bool ?? false) && initialToolbarPosition == .right && !initialToolbarHidden
        let savedDrawerWidth = (stored(PrefKey.taskDrawerWidth) as? NSNumber)?.doubleValue ?? 258
        self.taskDrawerWidth = min(max(CGFloat(savedDrawerWidth), 210), 340)
        self.toolbarPosition = initialToolbarPosition
        self.isToolbarHidden = initialToolbarHidden
        self.isTaskDrawerOpen = initialDrawerOpen

        let extraW: CGFloat = (initialToolbarPosition == .right && !initialToolbarHidden)
            ? (rightToolbarWidth + (initialDrawerOpen ? self.taskDrawerWidth : 0))
            : 0
        let extraH: CGFloat = (initialToolbarPosition == .bottom && !initialToolbarHidden) ? bottomToolbarHeight : 0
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

        window.title = "\(deviceName) - MetalCast"
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.isOpaque = false
        window.hasShadow = true
        window.isReleasedWhenClosed = false
        window.backgroundColor = .clear

        super.init(window: window)
        window.delegate = self

        setupContent(videoWidth: targetVideoWidth, videoHeight: targetVideoHeight)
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

    private func setupContent(videoWidth: CGFloat, videoHeight: CGFloat) {
        guard let window = self.window else { return }

        containerView = NSView(frame: window.contentView?.bounds ?? .zero)
        containerView.wantsLayer = true
        containerView.layer?.backgroundColor = NSColor(red: 0.08, green: 0.08, blue: 0.1, alpha: 1.0).cgColor
        containerView.layer?.cornerRadius = windowCornerRadius
        containerView.layer?.cornerCurve = .continuous
        containerView.layer?.masksToBounds = true
        window.contentView = containerView

        // 1. Mirror MTKView - Pure Phone Video Surface
        mtkView = MirrorMTKView(frame: .zero)
        mtkView.isReadOnly = self.isReadOnly
        window.initialFirstResponder = mtkView
        mtkView.inputController.deviceSize = CGSize(width: initialWidth, height: initialHeight)
        mtkView.translatesAutoresizingMaskIntoConstraints = false
        containerView.addSubview(mtkView)

        if let r = MetalRenderer(metalView: mtkView) {
            self.renderer = r
            print("✅ [MirrorWindow] MetalRenderer 初始化就绪")
        } else {
            print("❌ [MirrorWindow] MetalRenderer 初始化失败！")
        }

        // 2. Dock Toolbar View - Completely Outside MTKView
        toolbarView = DockToolbarView(position: toolbarPosition)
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
        toolbarView.onShowMoreControlCenter = { [weak self] anchor in
            self?.toggleControlCenterPopover(anchor: anchor)
        }
        toolbarView.delegate = self
        toolbarView.setAudioEnabled(self.isAudioEnabled)
        toolbarView.setReadOnlyMode(self.isReadOnly)
        toolbarView.setTaskSwitcherActive(self.isTaskDrawerDocked)
        toolbarView.translatesAutoresizingMaskIntoConstraints = false
        containerView.addSubview(toolbarView)

        let drawerHost = NSView()
        drawerHost.translatesAutoresizingMaskIntoConstraints = false
        drawerHost.isHidden = !isTaskDrawerDocked
        containerView.addSubview(drawerHost)
        taskDrawerView = drawerHost

        windowControls = MirrorWindowControls(window: window, title: deviceName, deviceKey: serial) { [weak self] in
            guard let self else { return false }
            let game = self.mtkView.gameInputController
            return game.isGameModeActive && !game.isCursorTemporarilyReleased
        }
        windowControls.setWindowActive(window.isKeyWindow)
        windowControls.translatesAutoresizingMaskIntoConstraints = false
        containerView.addSubview(windowControls)
        NSLayoutConstraint.activate([
            windowControls.leadingAnchor.constraint(equalTo: mtkView.leadingAnchor),
            windowControls.trailingAnchor.constraint(equalTo: mtkView.trailingAnchor),
            windowControls.topAnchor.constraint(equalTo: mtkView.topAnchor),
            windowControls.heightAnchor.constraint(equalToConstant: 42)
        ])

        mtkView.gameInputController.onGameModeStateChanged = { [weak self] isActive in
            self?.toolbarView.setGameModeActive(isActive)
            self?.windowControls?.refreshState()
        }
        mtkView.gameInputController.onPointerLockStateChanged = { [weak self] _ in
            self?.windowControls?.refreshState()
        }

        applyLayoutConstraints()
    }

    private func applyLayoutConstraints() {
        NSLayoutConstraint.deactivate(activeConstraints)
        activeConstraints.removeAll()

        toolbarView.isHidden = isToolbarHidden
        taskDrawerView?.isHidden = !isTaskDrawerDocked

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
                if isTaskDrawerOpen, let drawer = taskDrawerView {
                    activeConstraints = [
                        mtkView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
                        mtkView.topAnchor.constraint(equalTo: containerView.topAnchor),
                        mtkView.bottomAnchor.constraint(equalTo: containerView.bottomAnchor),
                        mtkView.trailingAnchor.constraint(equalTo: toolbarView.leadingAnchor),

                        toolbarView.topAnchor.constraint(equalTo: containerView.topAnchor),
                        toolbarView.bottomAnchor.constraint(equalTo: containerView.bottomAnchor),
                        toolbarView.widthAnchor.constraint(equalToConstant: rightToolbarWidth),
                        toolbarView.trailingAnchor.constraint(equalTo: drawer.leadingAnchor),

                        drawer.topAnchor.constraint(equalTo: containerView.topAnchor),
                        drawer.bottomAnchor.constraint(equalTo: containerView.bottomAnchor),
                        drawer.trailingAnchor.constraint(equalTo: containerView.trailingAnchor)
                    ]
                    let widthConstraint = drawer.widthAnchor.constraint(equalToConstant: taskDrawerWidth)
                    taskDrawerWidthConstraint = widthConstraint
                    activeConstraints.append(widthConstraint)
                } else {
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
                }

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
            guard let self = self, let window = self.window else {
                return event
            }
            let popWindow = self.taskPopover?.isShown == true ? self.taskPopover?.contentViewController?.view.window : nil
            let mirrorIsKey = window.isKeyWindow
            let popIsKey = popWindow?.isKeyWindow == true
            guard mirrorIsKey || popIsKey else {
                return event
            }

            // Arrow events can include .numericPad and .function even on a laptop keyboard.
            let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])

            let taskPanelOpen = self.isTaskDrawerDocked || self.taskPopover?.isShown == true
            if taskPanelOpen, let taskModel = self.taskModel {
                let activeWindow = popIsKey ? popWindow : window
                // Let active IME composition (e.g. Pinyin candidates) handle arrows/Return/Esc first.
                if let textView = activeWindow?.firstResponder as? NSTextView, textView.hasMarkedText() {
                    return event
                }
                let responderInTaskPanel: Bool = {
                    if popIsKey { return true }
                    guard let responder = window.firstResponder as? NSView,
                          let drawer = self.taskDrawerView else { return false }
                    return responder.isDescendant(of: drawer)
                }()

                if event.keyCode == 53, flags.isEmpty { // Esc closes task panel first
                    self.closeTaskSwitcher()
                    return nil
                }
                if responderInTaskPanel {
                    if flags.isEmpty && event.keyCode == 126 { taskModel.moveSelection(by: -1); return nil }
                    if flags.isEmpty && event.keyCode == 125 { taskModel.moveSelection(by: 1); return nil }
                    if flags.isEmpty && (event.keyCode == 36 || event.keyCode == 76) { taskModel.activateSelected(); return nil }
                    if flags == .command && event.keyCode == 51 { taskModel.stopSelected(); return nil }
                }
                if flags == .command, let chars = event.charactersIgnoringModifiers,
                   let digit = Int(chars), (1...9).contains(digit) {
                    taskModel.activatePinned(at: digit - 1)
                    return nil
                }
            }

            // When focus is inside the detached popover, only allow Cmd+S / Cmd+K to toggle it closed.
            if !mirrorIsKey {
                if flags == .command, let key = event.charactersIgnoringModifiers?.lowercased(), key == "s" || key == "k" {
                    if key == "k" { self.toggleQuickSwitcher() } else { self.toolbarDidToggleTaskSwitcher() }
                    return nil
                }
                return event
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
                    guard !self.isReadOnly, window.firstResponder === self.mtkView else { return event }
                    self.mtkView.pasteText(NSPasteboard.general.string(forType: .string))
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
                    self.toolbarDidToggleTaskSwitcher()
                    return nil
                case "k":
                    self.toggleQuickSwitcher()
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
                case "e":
                    self.mirror?.toggleVideoRecording()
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
                guard let self = self, self.mtkView.gameInputController.isGameModeActive else { return }
                self.mtkView.gameInputController.deactivateGameMode()
                self.toolbarView.setGameModeActive(false)
            }
        }
        quickSwitchObserver = NotificationCenter.default.addObserver(
            forName: .metalCastQuickSwitch,
            object: nil,
            queue: .main
        ) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self, let id = note.object as? UUID, self.mirror?.id == id else { return }
                self.toggleQuickSwitcher()
            }
        }
    }

    public func toggleToolbarVisibility() {
        guard let window = self.window else { return }

        let oldRight = rightChromeWidth
        let oldBottom = bottomChromeHeight
        isToolbarHidden.toggle()
        if isToolbarHidden {
            taskPopover?.performClose(nil)
            controlCenterPopover?.performClose(nil)
            taskModel?.setVisible(false)
            toolbarView.setTaskSwitcherActive(false)
        } else if isTaskDrawerDocked {
            taskModel?.setVisible(true)
            toolbarView.setTaskSwitcherActive(true)
        }
        applyLayoutConstraints()

        if !window.styleMask.contains(.fullScreen) {
            var frame = window.frame
            if toolbarPosition == .right {
                let delta = rightChromeWidth - oldRight
                frame.size.width += delta
                frame.origin.x -= delta / 2
            } else {
                let delta = bottomChromeHeight - oldBottom
                frame.size.height += delta
                frame.origin.y -= delta / 2
            }
            applyWindowFrame(frame, animate: true)
        }
        saveWindowGeometry()
    }

    func updateTelemetrySummary(_ summary: String) {
        windowControls?.updateTelemetrySummary(summary)
    }

    func updateDeviceName(_ name: String) {
        deviceName = name
        window?.title = "\(name) - MetalCast"
        windowControls.updateTitle(name)
        windowControls.toolTip = "\(name) · \(serial)"
    }

    func bind(to session: MirrorSession) {
        mirror = session
        mtkView.mirror = session
        toolbarView.setAudioMuted(session.initiallyMuted)
        windowControls.toolTip = "\(deviceName) · \(serial)"

        let model = TaskSwitcherModel(
            device: session.device,
            isReadOnly: isReadOnly,
            session: session.owner ?? SessionManager.shared
        )
        model.captureCurrentFrame = { [weak self] in self?.renderer?.latestFrame() }
        model.onFeedback = { [weak self] message, symbol in
            self?.mtkView.showFeedback(message, symbolName: symbol)
        }
        model.onRequestClosePanel = { [weak self] in self?.closeTaskSwitcher() }
        model.onSendSystemRecents = { [weak self] in self?.toolbarDidClickRecents() }
        model.onRevealInAppManager = { [weak self] item in
            guard let device = self?.mirror?.device else { return }
            AppManagerWindowCoordinator.shared.openOrFocus(device)
            self?.mtkView.showFeedback("已在应用管理中打开（\(item.name)）")
        }
        model.onDidCleanBackground = { [weak self] in
            guard let mirror = self?.mirror else { return }
            mirror.owner?.broadcastGroupAction(.cleanBackground, from: mirror)
        }
        taskModel = model

        if let drawerHost = taskDrawerView {
            let hosting = NSHostingController(rootView: TaskSwitcherView(model: model))
            hosting.view.translatesAutoresizingMaskIntoConstraints = false
            drawerHost.subviews.forEach { $0.removeFromSuperview() }
            drawerHost.addSubview(hosting.view)
            let border = NSBox()
            border.boxType = .custom
            border.fillColor = MCTheme.nsDockBorder
            border.borderWidth = 0
            border.translatesAutoresizingMaskIntoConstraints = false
            drawerHost.addSubview(border)
            let resizeHandle = DrawerResizeHandleView { [weak self] deltaX in
                self?.resizeTaskDrawer(by: deltaX)
            } onEnd: { [weak self] in
                self?.saveWindowGeometry()
            }
            resizeHandle.translatesAutoresizingMaskIntoConstraints = false
            drawerHost.addSubview(resizeHandle)
            NSLayoutConstraint.activate([
                border.leadingAnchor.constraint(equalTo: drawerHost.leadingAnchor),
                border.topAnchor.constraint(equalTo: drawerHost.topAnchor),
                border.bottomAnchor.constraint(equalTo: drawerHost.bottomAnchor),
                border.widthAnchor.constraint(equalToConstant: 1),

                hosting.view.leadingAnchor.constraint(equalTo: border.trailingAnchor),
                hosting.view.trailingAnchor.constraint(equalTo: drawerHost.trailingAnchor),
                hosting.view.topAnchor.constraint(equalTo: drawerHost.topAnchor),
                hosting.view.bottomAnchor.constraint(equalTo: drawerHost.bottomAnchor),

                resizeHandle.leadingAnchor.constraint(equalTo: drawerHost.leadingAnchor, constant: -2),
                resizeHandle.topAnchor.constraint(equalTo: drawerHost.topAnchor),
                resizeHandle.bottomAnchor.constraint(equalTo: drawerHost.bottomAnchor),
                resizeHandle.widthAnchor.constraint(equalToConstant: 6)
            ])
            taskDrawerHosting = hosting
        }

        taskCountCancellable = model.$tasks
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak model] _ in
                guard let self, let model else { return }
                self.toolbarView.setRunningTaskCount(model.runningCount)
            }

        if isTaskDrawerDocked {
            toolbarView.setTaskSwitcherActive(true)
            model.setVisible(true)
        }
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
        toolbarView.setGameModeActive(mtkView.gameInputController.isGameModeActive)
    }

    public func setScreenPowerVisual(isOff: Bool) {
        toolbarView.setScreenOff(isOff)
        mirror?.updateScreenOffState(isOff)
    }

    public func syncAudioMutedUI(_ muted: Bool) {
        toolbarView.setAudioMuted(muted)
    }

    public func applyLiveInputPreferences(rightClickAction: MirrorRightClickAction, invertScroll: Bool) {
        mtkView.rightClickAction = rightClickAction
        mtkView.inputController.invertScroll = invertScroll
    }

    public func setAlwaysOnTop(_ enabled: Bool) {
        isAlwaysOnTop = enabled
        toolbarView.setPinned(enabled)
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        window.level = enabled ? .floating : .normal
    }

    public func updateResolution(width: Int, height: Int) {
        guard width > 0, height > 0 else { return }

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
            let extraW = self.rightChromeWidth
            let extraH = self.bottomChromeHeight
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
        rendererLock.lock()
        let activeRenderer = _renderer
        rendererLock.unlock()
        activeRenderer?.enqueueFrame(pixelBuffer)
    }

    private func currentVideoWidth(windowWidth: CGFloat) -> CGFloat {
        max(100, windowWidth - rightChromeWidth)
    }

    private func currentVideoHeight(windowHeight: CGFloat) -> CGFloat {
        max(100, windowHeight - bottomChromeHeight)
    }

    // MARK: - Window Delegate (Aspect Ratio Maintenance & Tiling Clamping)

    private func constrainedWindowSize(for proposedSize: NSSize, in window: NSWindow, isLiveResize: Bool) -> NSSize {
        guard initialWidth > 0, initialHeight > 0 else { return proposedSize }

        let extraW: CGFloat = rightChromeWidth
        let extraH: CGFloat = bottomChromeHeight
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
        taskCountCancellable?.cancel()
        taskCountCancellable = nil
        taskPopover?.close()
        taskPopover = nil
        controlCenterPopover?.close()
        controlCenterPopover = nil
        taskModel?.teardown()
        taskModel = nil
        endAutoClickSession(); autoPanel?.close(); autoPanel = nil
        onClose = nil
        mtkView?.isReadOnly = true
        mtkView?.endManualInput()
        mtkView?.mirror = nil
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
        if let obs = quickSwitchObserver {
            NotificationCenter.default.removeObserver(obs)
            quickSwitchObserver = nil
        }
    }

    public func windowWillClose(_ notification: Notification) {
        saveWindowGeometry()
        let closeHandler = onClose
        teardown()
        closeHandler?()
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        windowControls?.setWindowActive(true)
        mirror?.focusChanged(isKey: true)
    }

    public func windowDidResignKey(_ notification: Notification) {
        windowControls?.setWindowActive(false)
        mirror?.focusChanged(isKey: false)
        mtkView.endManualInput()
        if mtkView.gameInputController.isGameModeActive {
            mtkView.gameInputController.deactivateGameMode()
            toolbarView.setGameModeActive(false)
        }
    }

    public func windowDidMiniaturize(_ notification: Notification) {
        mirror?.focusChanged(isKey: false)
        mtkView.endManualInput()
        if mtkView.gameInputController.isGameModeActive {
            mtkView.gameInputController.deactivateGameMode()
            toolbarView.setGameModeActive(false)
        }
    }

    public func windowWillEnterFullScreen(_ notification: Notification) {
        window?.level = .normal
        containerView?.layer?.cornerRadius = 0
        windowControls?.setFullScreen(true)
    }

    public func windowDidEnterFullScreen(_ notification: Notification) {
        windowControls?.setFullScreen(true)
    }

    public func windowWillExitFullScreen(_ notification: Notification) {
        containerView?.layer?.cornerRadius = windowCornerRadius
    }

    public func windowDidExitFullScreen(_ notification: Notification) {
        window?.level = isAlwaysOnTop ? .floating : .normal
        windowControls?.setFullScreen(false)
        window?.invalidateShadow()
    }

    public func windowDidMove(_ notification: Notification) {
        saveWindowGeometry()
    }

    public func windowDidResize(_ notification: Notification) {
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
        let extraW: CGFloat = rightChromeWidth
        let extraH: CGFloat = bottomChromeHeight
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
        window?.invalidateShadow()
        saveWindowGeometry()
    }

    private func saveWindowGeometry() {
        let defaults = UserDefaults.standard
        defaults.set(toolbarPosition == .bottom ? "bottom" : "right", forKey: PrefKey.toolbarPosition + "." + serial)
        defaults.set(isToolbarHidden, forKey: PrefKey.toolbarHidden + "." + serial)
        defaults.set(isTaskDrawerOpen, forKey: PrefKey.taskDrawerOpen + "." + serial)
        defaults.set(Double(taskDrawerWidth), forKey: PrefKey.taskDrawerWidth + "." + serial)
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        let extraH: CGFloat = bottomChromeHeight
        let maxVideoH: CGFloat = ((window.screen ?? NSScreen.main)?.visibleFrame.height).map { max(240, floor($0) - extraH) } ?? .greatestFiniteMagnitude
        let videoHeight = min(max(240, currentVideoHeight(windowHeight: window.frame.height)), maxVideoH)
        defaults.set(Double(window.frame.origin.x), forKey: PrefKey.originX + "." + serial)
        defaults.set(Double(window.frame.origin.y), forKey: PrefKey.originY + "." + serial)
        defaults.set(Double(videoHeight), forKey: PrefKey.videoHeight + "." + serial)
    }

    // MARK: - DockToolbarDelegate

    public func toolbarDidToggleGameKeyMap() {
        guard !isReadOnly, window?.isKeyWindow == true else { return }
        mtkView.gameInputController.toggleGameMode()
        toolbarView.setGameModeActive(mtkView.gameInputController.isGameModeActive)
    }

    func triggerCleanBackgroundFromGroup() {
        taskModel?.cleanBackground(broadcast: false)
    }

    public func toolbarDidClickBack() {
        guard !isReadOnly else { return }
        mtkView.inputController.sendBack()
        if let mirror { mirror.owner?.broadcastGroupAction(.back, from: mirror) }
    }

    public func toolbarDidClickHome() {
        guard !isReadOnly else { return }
        taskModel?.captureForegroundThumbnailIfPossible()
        mtkView.inputController.sendHome()
        if let mirror { mirror.owner?.broadcastGroupAction(.home, from: mirror) }
    }

    public func toolbarDidToggleTaskSwitcher() {
        guard let window, let taskModel else { return }
        if toolbarPosition == .bottom || isToolbarHidden {
            toggleTaskPopover()
            return
        }
        if isTaskDrawerOpen {
            closeTaskSwitcher()
            return
        }
        // Fallback to popover when expanding the drawer would exceed screen width.
        if !window.styleMask.contains(.fullScreen),
           let visible = (window.screen ?? NSScreen.main)?.visibleFrame,
           window.frame.width + taskDrawerWidth > visible.width + 2 {
            toggleTaskPopover()
            return
        }
        taskPopover?.performClose(nil)
        isTaskDrawerOpen = true
        toolbarView.setTaskSwitcherActive(true)
        applyLayoutConstraints()
        taskModel.setVisible(true)

        if !window.styleMask.contains(.fullScreen) {
            var frame = window.frame
            frame.size.width += taskDrawerWidth
            if let visible = (window.screen ?? NSScreen.main)?.visibleFrame,
               frame.maxX > visible.maxX {
                frame.origin.x = max(visible.minX, visible.maxX - frame.width)
            }
            applyWindowFrame(frame, animate: true)
        }
        saveWindowGeometry()
    }

    private func resizeTaskDrawer(by deltaX: CGFloat) {
        guard isTaskDrawerDocked, let window else { return }
        // Dragging the left border rightward narrows the drawer; leftward widens it.
        var proposed = min(max(taskDrawerWidth - deltaX, minTaskDrawerWidth), maxTaskDrawerWidth)
        if !window.styleMask.contains(.fullScreen),
           let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
            let maxAllowed = max(minTaskDrawerWidth, taskDrawerWidth + (visible.width - window.frame.width))
            proposed = min(proposed, maxAllowed)
        }
        let appliedDelta = proposed - taskDrawerWidth
        guard abs(appliedDelta) >= 0.5 else { return }
        taskDrawerWidth = proposed
        taskDrawerWidthConstraint?.constant = proposed
        if !window.styleMask.contains(.fullScreen) {
            var frame = window.frame
            frame.size.width += appliedDelta
            if let visible = (window.screen ?? NSScreen.main)?.visibleFrame, frame.maxX > visible.maxX {
                frame.origin.x = max(visible.minX, visible.maxX - frame.width)
            }
            applyWindowFrame(frame, animate: false)
        }
    }

    private func closeTaskSwitcher() {
        if taskPopover?.isShown == true {
            taskPopover?.performClose(nil)
            taskModel?.setVisible(isTaskDrawerDocked)
            toolbarView.setTaskSwitcherActive(isTaskDrawerDocked)
            window?.makeFirstResponder(mtkView)
            return
        }
        guard isTaskDrawerOpen else { return }
        isTaskDrawerOpen = false
        toolbarView.setTaskSwitcherActive(false)
        taskModel?.setVisible(false)
        applyLayoutConstraints()
        if let window, !window.styleMask.contains(.fullScreen) {
            var frame = window.frame
            frame.size.width = max(160, frame.size.width - taskDrawerWidth)
            applyWindowFrame(frame, animate: true)
        }
        window?.makeFirstResponder(mtkView)
        saveWindowGeometry()
    }

    private func toggleControlCenterPopover(anchor: NSView) {
        guard let mirror else { return }
        if let pop = controlCenterPopover, pop.isShown {
            pop.performClose(nil)
            return
        }
        let view = ControlCenterPopoverView(
            mirror: mirror,
            isReadOnly: isReadOnly,
            isAudioEnabled: isAudioEnabled,
            toolbarPosition: toolbarPosition,
            onToggleScreenPower: { [weak self] in self?.toolbarView.toggleScreenPower() },
            onToggleMute: { [weak self] in
                guard let self else { return }
                let next = !mirror.isAudioMuted
                self.toolbarView.setAudioMuted(next)
                self.toolbarDidToggleAudioMute(next)
            },
            onRotate: { [weak self] in self?.toolbarDidClickRotate() },
            onNotifications: { [weak self] in self?.toolbarDidClickNotificationPanel() },
            onSystemRecents: { [weak self] in self?.toolbarDidClickRecents() },
            onPower: { [weak self] in self?.toolbarDidClickPower() },
            onToggleRecording: { [weak self] in self?.mirror?.toggleVideoRecording() },
            onVolumeUp: { [weak self] in self?.toolbarDidClickVolumeUp() },
            onVolumeDown: { [weak self] in self?.toolbarDidClickVolumeDown() },
            onTogglePosition: { [weak self] in self?.toolbarDidTogglePosition() },
            onHideToolbar: { [weak self] in self?.toolbarDidClickHide() },
            onSwitchProfile: { [weak self, weak mirror] profileID in
                guard let self, let mirror, let session = mirror.owner else { return }
                session.preferences.saveLink(.init(profileID: profileID), serial: mirror.device.serial)
                session.refreshProjectionSettings()
                session.reconnectSingleSession(mirror)
                self.mtkView.showFeedback("正在切换方案并重连…", symbolName: "arrow.triangle.2.circlepath")
            },
            onClose: { [weak self] in self?.controlCenterPopover?.performClose(nil) }
        )
        let pop = NSPopover()
        pop.behavior = .transient
        pop.contentViewController = NSHostingController(rootView: view)
        controlCenterPopover = pop
        let edge: NSRectEdge = toolbarPosition == .bottom ? .maxY : .minX
        pop.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: edge)
    }

    private func toggleQuickSwitcher() {
        guard let taskModel else { return }
        if let pop = taskPopover, pop.isShown {
            pop.performClose(nil)
            taskModel.setVisible(isTaskDrawerDocked)
            toolbarView.setTaskSwitcherActive(isTaskDrawerDocked)
            window?.makeFirstResponder(mtkView)
            return
        }
        let pop = taskPopover ?? {
            let p = NSPopover()
            p.behavior = .semitransient
            p.contentViewController = NSHostingController(rootView: TaskSwitcherView(model: taskModel, isPopover: true))
            p.delegate = self
            taskPopover = p
            return p
        }()
        let anchorRect = NSRect(x: containerView.bounds.midX - 1, y: containerView.bounds.maxY - 46, width: 2, height: 2)
        pop.show(relativeTo: anchorRect, of: containerView, preferredEdge: .minY)
        toolbarView.setTaskSwitcherActive(true)
        taskModel.setVisible(true)
        taskModel.requestSearchFocus()
    }

    private func toggleTaskPopover() {
        guard let taskModel else { return }
        if let pop = taskPopover, pop.isShown {
            pop.performClose(nil)
            taskModel.setVisible(isTaskDrawerDocked)
            toolbarView.setTaskSwitcherActive(isTaskDrawerDocked)
            return
        }
        let pop = taskPopover ?? {
            let p = NSPopover()
            p.behavior = .semitransient
            p.contentViewController = NSHostingController(rootView: TaskSwitcherView(model: taskModel, isPopover: true))
            p.delegate = self
            taskPopover = p
            return p
        }()
        let anchor: NSView = isToolbarHidden ? containerView : toolbarView
        let edge: NSRectEdge = toolbarPosition == .bottom ? .maxY : .minX
        pop.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: edge)
        toolbarView.setTaskSwitcherActive(true)
        taskModel.setVisible(true)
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
        if let mirror { mirror.owner?.broadcastGroupAction(.screenPower(off: isOff), from: mirror) }
        mtkView.showFeedback(isOff ? "物理息屏已开启 · 省电降温中" : "物理屏幕已点亮", symbolName: isOff ? "moon.fill" : "sun.max.fill")
    }

    public func toolbarDidClickRotate() {
        guard !isReadOnly, !isRotatingDevice else { return }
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
        if let mirror { mirror.owner?.broadcastGroupAction(.volumeUp, from: mirror) }
    }

    public func toolbarDidClickVolumeDown() {
        guard !isReadOnly else { return }
        mtkView.inputController.sendVolumeDown()
        if let mirror { mirror.owner?.broadcastGroupAction(.volumeDown, from: mirror) }
    }

    public func toolbarDidClickPower() {
        guard !isReadOnly else { return }
        mtkView.inputController.sendPower()
    }

    public func toolbarDidClickScreenshot() {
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

        let oldRight = rightChromeWidth
        let oldBottom = bottomChromeHeight
        taskPopover?.performClose(nil)
        controlCenterPopover?.performClose(nil)

        let newPosition: DockToolbarPosition = (toolbarPosition == .right) ? .bottom : .right
        self.toolbarPosition = newPosition
        if newPosition == .bottom && isTaskDrawerOpen {
            isTaskDrawerOpen = false
            taskModel?.setVisible(false)
            toolbarView.setTaskSwitcherActive(false)
        }
        // Update outer dock constraints before rebuilding toolbar internals so opposing axis limits never collide.
        applyLayoutConstraints()
        toolbarView.setPosition(newPosition)

        if !window.styleMask.contains(.fullScreen) {
            var frame = window.frame
            frame.size.width += (rightChromeWidth - oldRight)
            frame.size.height += (bottomChromeHeight - oldBottom)
            applyWindowFrame(frame, animate: true)
        }
        saveWindowGeometry()
    }

    public func toolbarDidClickHide() {
        toggleToolbarVisibility()
    }

    // MARK: - NSPopoverDelegate

    public func popoverDidClose(_ notification: Notification) {
        guard let pop = notification.object as? NSPopover, pop === taskPopover else { return }
        taskModel?.setVisible(isTaskDrawerDocked)
        toolbarView.setTaskSwitcherActive(isTaskDrawerDocked)
        window?.makeFirstResponder(mtkView)
    }
}

private final class DrawerResizeHandleView: NSView {
    private let onDrag: (CGFloat) -> Void
    private let onEnd: () -> Void
    private var lastX: CGFloat?

    init(onDrag: @escaping (CGFloat) -> Void, onEnd: @escaping () -> Void) {
        self.onDrag = onDrag
        self.onEnd = onEnd
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func mouseDown(with event: NSEvent) {
        lastX = NSEvent.mouseLocation.x
    }

    override func mouseDragged(with event: NSEvent) {
        let current = NSEvent.mouseLocation.x
        guard let prev = lastX else { lastX = current; return }
        lastX = current
        onDrag(current - prev)
    }

    override func mouseUp(with event: NSEvent) {
        lastX = nil
        onEnd()
    }
}
