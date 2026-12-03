import AppKit
import MetalKit
import MetalCastCore
import MetalCastMedia

public final class MirrorWindowController: NSWindowController, NSWindowDelegate, DockToolbarDelegate {
    public let serial: String
    public let deviceName: String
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
    private var windowControls: MirrorWindowControls!

    private var toolbarPosition: DockToolbarPosition = .right
    private var isToolbarHidden = false
    private var isAlwaysOnTop = false
    private var activeConstraints: [NSLayoutConstraint] = []
    private var keyMonitor: Any?
    private var appResignObserver: Any?
    private var isTornDown = false

    private let rightToolbarWidth: CGFloat = 44
    private let bottomToolbarHeight: CGFloat = 40
    private let windowCornerRadius: CGFloat = 10
    private static let sharedCIContext = CIContext()

    public var onClose: (() -> Void)?

    public init(serial: String, deviceName: String, width: Int = 720, height: Int = 1600) {
        self.serial = serial
        self.deviceName = deviceName
        self.initialWidth = CGFloat(width)
        self.initialHeight = CGFloat(height)

        let targetVideoHeight: CGFloat = 780
        let targetVideoWidth = targetVideoHeight * (CGFloat(width) / CGFloat(height))
        let initialWindowWidth = targetVideoWidth + rightToolbarWidth
        let initialWindowHeight = targetVideoHeight

        let window = MirrorWindow(
            contentRect: NSRect(x: 120, y: 120, width: initialWindowWidth, height: initialWindowHeight),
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
        mtkView.serial = self.serial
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
        toolbarView.delegate = self
        toolbarView.setAudioEnabled(SessionManager.shared.isAudioEnabled)
        toolbarView.translatesAutoresizingMaskIntoConstraints = false
        containerView.addSubview(toolbarView)

        windowControls = MirrorWindowControls(window: window, title: deviceName) { [weak self] in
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

        // 3. Configure Active Game KeyMap Profile
        if let activeProf = KeyMapManager.shared.activeProfile, let preset = KeyMapManager.shared.activePreset {
            mtkView.gameInputController.setProfile(activeProf, name: preset.displayName)
            print("🎮 [MirrorWindow] 已挂载按键映射预设: \(preset.displayName)")
        }

        applyLayoutConstraints()
    }

    private func applyLayoutConstraints() {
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
            guard let self = self, let window = self.window, window.isKeyWindow else {
                return event
            }

            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

            // Cmd + shortcuts
            if flags == .command {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "b":
                    self.toolbarDidClickBack()
                    return nil
                case "h":
                    self.toolbarDidClickHome()
                    return nil
                case "s":
                    self.toolbarDidClickRecents()
                    return nil
                case "t":
                    self.toggleToolbarVisibility()
                    return nil
                default:
                    break
                }
            } else if flags == [.command, .shift] {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "p":
                    self.toolbarView.toggleScreenPower()
                    return nil
                case "s":
                    self.toolbarDidClickScreenshot()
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
    }

    public func toggleToolbarVisibility() {
        guard let window = self.window else { return }

        isToolbarHidden.toggle()
        applyLayoutConstraints()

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
        window.setFrame(frame, display: true, animate: true)
        window.invalidateShadow()
    }

    public func attachConnection(_ connection: ScrcpyConnection) {
        mtkView.inputController.setConnection(connection)
    }

    public func setKeyMapProfile(_ profile: KeyMapProfile?, name: String) {
        mtkView.gameInputController.setProfile(profile, name: name)
        toolbarView.setGameModeActive(mtkView.gameInputController.isGameModeActive)
    }

    public func setScreenPowerVisual(isOff: Bool) {
        toolbarView.setScreenOff(isOff)
    }

    public func setAlwaysOnTop(_ enabled: Bool) {
        isAlwaysOnTop = enabled
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        window.level = enabled ? .floating : .normal
    }

    public func updateResolution(width: Int, height: Int) {
        guard width > 0, height > 0 else { return }

        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.initialWidth = CGFloat(width)
            self.initialHeight = CGFloat(height)
            self.mtkView.inputController.deviceSize = CGSize(width: width, height: height)

            guard let window = self.window, !window.styleMask.contains(.fullScreen) else { return }
            let extraW = (self.toolbarPosition == .right && !self.isToolbarHidden) ? self.rightToolbarWidth : 0
            let extraH = (self.toolbarPosition == .bottom && !self.isToolbarHidden) ? self.bottomToolbarHeight : 0
            let curHeight = self.currentVideoHeight(windowHeight: window.frame.height)
            var targetVideoHeight = curHeight
            var targetVideoWidth = round(targetVideoHeight * (CGFloat(width) / CGFloat(height)))

            var frame = window.frame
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
                frame.origin.x = max(visible.minX, min(frame.origin.x, visible.maxX - frame.size.width))
                frame.origin.y = max(visible.minY, min(frame.origin.y, visible.maxY - frame.size.height))
            } else {
                frame.size.width = targetVideoWidth + extraW
                frame.size.height = targetVideoHeight + extraH
            }
            window.setFrame(frame, display: true, animate: true)
            window.invalidateShadow()
        }
    }

    nonisolated public func renderFrame(_ pixelBuffer: CVPixelBuffer) {
        rendererLock.lock()
        let activeRenderer = _renderer
        rendererLock.unlock()
        activeRenderer?.enqueueFrame(pixelBuffer)
    }

    private func currentVideoHeight(windowHeight: CGFloat) -> CGFloat {
        if toolbarPosition == .bottom && !isToolbarHidden {
            return max(100, windowHeight - bottomToolbarHeight)
        }
        return windowHeight
    }

    // MARK: - Window Delegate (Aspect Ratio Maintenance)

    public func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        guard initialWidth > 0 && initialHeight > 0 else { return frameSize }

        let extraW: CGFloat = (toolbarPosition == .right && !isToolbarHidden) ? rightToolbarWidth : 0
        let extraH: CGFloat = (toolbarPosition == .bottom && !isToolbarHidden) ? bottomToolbarHeight : 0
        let aspect = initialWidth / initialHeight

        let dw = abs(frameSize.width - sender.frame.width)
        let dh = abs(frameSize.height - sender.frame.height)

        let targetVideoWidth: CGFloat
        let targetVideoHeight: CGFloat
        if dw > dh {
            targetVideoWidth = max(100, frameSize.width - extraW)
            targetVideoHeight = max(100, round(targetVideoWidth / aspect))
        } else {
            targetVideoHeight = max(100, frameSize.height - extraH)
            targetVideoWidth = max(100, round(targetVideoHeight * aspect))
        }

        return NSSize(width: targetVideoWidth + extraW, height: targetVideoHeight + extraH)
    }

    public func teardown() {
        guard !isTornDown else { return }
        isTornDown = true
        onClose = nil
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

    public func windowWillClose(_ notification: Notification) {
        let closeHandler = onClose
        teardown()
        closeHandler?()
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        windowControls?.setWindowActive(true)
    }

    public func windowDidResignKey(_ notification: Notification) {
        windowControls?.setWindowActive(false)
        if mtkView.gameInputController.isGameModeActive {
            mtkView.gameInputController.deactivateGameMode()
            toolbarView.setGameModeActive(false)
        }
    }

    public func windowDidMiniaturize(_ notification: Notification) {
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

    public func windowDidResize(_ notification: Notification) {
        window?.invalidateShadow()
    }

    // MARK: - DockToolbarDelegate

    public func toolbarDidToggleGameKeyMap() {
        mtkView.gameInputController.toggleGameMode()
        toolbarView.setGameModeActive(mtkView.gameInputController.isGameModeActive)
    }

    public func toolbarDidClickBack() {
        mtkView.inputController.sendBack()
    }

    public func toolbarDidClickHome() {
        mtkView.inputController.sendHome()
    }

    public func toolbarDidClickRecents() {
        mtkView.inputController.sendAppSwitch()
    }

    public func toolbarDidToggleScreenPower(_ isOff: Bool) {
        print("🌙 [ScreenPower] 手机屏幕物理电源: \(isOff ? "熄灭 (投屏保持)" : "点亮")")
        mtkView.inputController.setScreenPower(on: !isOff)
    }

    public func toolbarDidToggleAudioMute(_ isMuted: Bool) {
        print("🔇 [AudioMute] 音频静音状态切换: \(isMuted ? "静音" : "开启声音")")
        SessionManager.shared.setAudioMuted(isMuted)
    }

    public func toolbarDidClickVolumeUp() {
        mtkView.inputController.sendVolumeUp()
    }

    public func toolbarDidClickVolumeDown() {
        mtkView.inputController.sendVolumeDown()
    }

    public func toolbarDidClickPower() {
        mtkView.inputController.sendPower()
    }

    public func toolbarDidClickScreenshot() {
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

        guard pixelBuffer != nil || fallbackImage != nil else { return }

        DispatchQueue.global(qos: .userInitiated).async {
            let capturedCGImage: CGImage?
            if let pixelBuffer {
                let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
                capturedCGImage = Self.sharedCIContext.createCGImage(ciImage, from: ciImage.extent)
            } else {
                capturedCGImage = fallbackImage
            }

            guard let cgImage = capturedCGImage else { return }
            let bitmap = NSBitmapImageRep(cgImage: cgImage)
            let pngData = bitmap.representation(using: .png, properties: [:])

            if let pngData {
                let formatter = DateFormatter()
                formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
                let dateStr = formatter.string(from: Date())
                let desktopUrl = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop/MetalCast_\(dateStr).png")
                try? pngData.write(to: desktopUrl)
                print("📸 [Screenshot] 手机原画级无损截图已保存至桌面: \(desktopUrl.path) (\(cgImage.width)x\(cgImage.height))")
            }

            DispatchQueue.main.async {
                let imageSize = NSSize(width: cgImage.width, height: cgImage.height)
                let nsImage = NSImage(cgImage: cgImage, size: imageSize)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([nsImage])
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

        window.setFrame(frame, display: true, animate: true)
        window.invalidateShadow()
    }

    public func toolbarDidClickHide() {
        toggleToolbarVisibility()
    }
}
