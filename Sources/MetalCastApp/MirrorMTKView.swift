import AppKit
import MetalKit
import MetalCastCore
import MetalCastMedia

public final class MirrorMTKView: MTKView, NSTextInputClient {
    public let inputController = InputController()
    public let gameInputController = GameInputController()
    public let hudView = GameKeyMapHUDView()

    weak var mirror: MirrorSession?

    func endManualInput() {
        inputController.releaseManualTouch()
        markedTextStorage = ""
        inputContext?.discardMarkedText()
    }
    public var isReadOnly: Bool = false
    public var rightClickAction: MirrorRightClickAction = .back
    private var markedTextStorage: String = ""
    private var trackingArea: NSTrackingArea?

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }

    public override init(frame frameRect: CGRect, device: MTLDevice?) {
        super.init(frame: frameRect, device: device)
        commonInit()
    }

    public required init(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        self.wantsLayer = true
        self.clearColor = MTLClearColor(red: 0.05, green: 0.05, blue: 0.07, alpha: 1.0)
        setupDragAndDrop()

        gameInputController.inputController = inputController

        // Setup Floating Keymap HUD Overlay
        hudView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hudView)

        NSLayoutConstraint.activate([
            hudView.topAnchor.constraint(equalTo: topAnchor, constant: 44),
            hudView.centerXAnchor.constraint(equalTo: centerXAnchor),
            hudView.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 12),
            hudView.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12)
        ])

        gameInputController.onHUDMessage = { [weak self] message in
            guard let self = self else { return }
            let isActive = self.gameInputController.isGameModeActive
            let isTempReleased = self.gameInputController.isCursorTemporarilyReleased
            let autoHide: TimeInterval? = isActive ? (isTempReleased ? nil : 4.0) : 2.5
            self.hudView.show(
                message: message,
                isActive: isActive,
                isTemporaryReleased: isTempReleased,
                autoHideDelay: autoHide
            )
        }
    }

    public override func viewWillStartLiveResize() {
        super.viewWillStartLiveResize()
        // Let Core Animation scale the current surface while frames keep arriving.
        autoResizeDrawable = false
    }

    public override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        autoResizeDrawable = true
        let backingSize = convertToBacking(bounds).size
        if backingSize.width > 0 && backingSize.height > 0 {
            drawableSize = backingSize
        }
        needsDisplay = true
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        self.trackingArea = area
        window?.acceptsMouseMovedEvents = true
    }

    func showFeedback(_ text: String, symbolName: String? = nil) {
        let inferredSymbol: String = {
            if let symbolName { return symbolName }
            if text.contains("截图") { return "camera.fill" }
            if text.contains("息屏") { return "moon.fill" }
            if text.contains("点亮") { return "sun.max.fill" }
            if text.contains("音频") || text.contains("静音") { return "speaker.slash.fill" }
            if text.contains("剪贴板") || text.contains("粘贴") { return "doc.on.clipboard" }
            if text.contains("安装") || text.contains("上传") { return "arrow.down.doc.fill" }
            if text.contains("置顶") { return "pin.fill" }
            return "info.circle.fill"
        }()
        hudView.show(message: text, isActive: false, isTemporaryReleased: false, autoHideDelay: 3.5, symbolName: inferredSymbol)
    }

    private func setupDragAndDrop() {
        registerForDraggedTypes([.fileURL])
    }

    // MARK: - Mouse Events

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard !isReadOnly else { return }
        if gameInputController.handleMouseDown(button: 0) {
            return
        }
        let location = convert(event.locationInWindow, from: nil)
        mirror?.activateDesktopPane()
        mirror?.recordMuMuInput()
        inputController.handleMouseDown(at: location, in: bounds.size)
    }

    public override func mouseUp(with event: NSEvent) {
        guard !isReadOnly else { return }
        if gameInputController.handleMouseUp(button: 0) {
            return
        }
        let location = convert(event.locationInWindow, from: nil)
        inputController.handleMouseUp(at: location, in: bounds.size)
    }

    public override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard !isReadOnly else { return }
        if gameInputController.handleMouseDown(button: 1) {
            return
        }
        if mirror?.isDesktop == true {
            mirror?.activateDesktopPane()
            inputController.desktopMouse(.secondaryDown, at: convert(event.locationInWindow, from: nil), in: bounds.size)
            return
        }
        switch rightClickAction {
        case .back:
            inputController.sendBack()
        case .home:
            inputController.sendHome()
        case .ignore:
            break
        }
    }

    public override func rightMouseUp(with event: NSEvent) {
        guard !isReadOnly else { return }
        if mirror?.isDesktop == true {
            inputController.desktopMouse(.secondaryUp, at: convert(event.locationInWindow, from: nil), in: bounds.size)
            return
        }
        if gameInputController.handleMouseUp(button: 1) {
            return
        }
    }

    public override func otherMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard !isReadOnly else { return }
        if gameInputController.handleMouseDown(button: event.buttonNumber) {
            return
        }
    }

    public override func otherMouseUp(with event: NSEvent) {
        guard !isReadOnly else { return }
        if gameInputController.handleMouseUp(button: event.buttonNumber) {
            return
        }
    }

    public override func mouseMoved(with event: NSEvent) {
        guard !isReadOnly else { return }
        if mirror?.isDesktop == true {
            // Multiple tracking areas can overlap. Only forward moves to the visible pane.
            guard let window, window.isKeyWindow, event.window === window, let content = window.contentView,
                  content.hitTest(content.convert(event.locationInWindow, from: nil)) === self else { return }
            inputController.desktopMouse(.hover, at: convert(event.locationInWindow, from: nil), in: bounds.size)
            return
        }
        if gameInputController.handleMouseMove(deltaX: event.deltaX, deltaY: event.deltaY) {
            return
        }
    }

    public override func mouseDragged(with event: NSEvent) {
        guard !isReadOnly else { return }
        if gameInputController.isGameModeActive && !gameInputController.isCursorTemporarilyReleased {
            _ = gameInputController.handleMouseMove(deltaX: event.deltaX, deltaY: event.deltaY)
            return
        }
        let location = convert(event.locationInWindow, from: nil)
        inputController.handleMouseDragged(to: location, in: bounds.size)
    }

    public override func rightMouseDragged(with event: NSEvent) {
        guard !isReadOnly else { return }
        if mirror?.isDesktop == true {
            inputController.desktopMouse(.secondaryDrag, at: convert(event.locationInWindow, from: nil), in: bounds.size)
            return
        }
        if gameInputController.isGameModeActive && !gameInputController.isCursorTemporarilyReleased {
            if gameInputController.handleMouseMove(deltaX: event.deltaX, deltaY: event.deltaY) {
                return
            }
        }
    }

    public override func otherMouseDragged(with event: NSEvent) {
        guard !isReadOnly else { return }
        if gameInputController.isGameModeActive && !gameInputController.isCursorTemporarilyReleased {
            if gameInputController.handleMouseMove(deltaX: event.deltaX, deltaY: event.deltaY) {
                return
            }
        }
    }

    public override func scrollWheel(with event: NSEvent) {
        guard !isReadOnly else { return }
        mirror?.recordDesktopInteraction()
        if gameInputController.isGameModeActive && !gameInputController.isCursorTemporarilyReleased {
            return
        }
        let location = convert(event.locationInWindow, from: nil)
        inputController.handleScroll(
            at: location,
            in: bounds.size,
            deltaX: event.scrollingDeltaX,
            deltaY: event.scrollingDeltaY,
            hasPreciseDeltas: event.hasPreciseScrollingDeltas
        )
    }

    // MARK: - Keyboard & Text Events

    public override func keyDown(with event: NSEvent) {
        // 1. Preserve Command shortcuts (Cmd+C, Cmd+V, Cmd+T, Cmd+B, etc.)
        if event.modifierFlags.contains(.command) {
            super.keyDown(with: event)
            return
        }

        guard !isReadOnly else {
            super.keyDown(with: event)
            return
        }

        // 2. Intercept keys in Game Mode (WASD, hotkeys, switchKey ~)
        if gameInputController.handleKeyDown(with: event) {
            return
        }

        // 3. If IME is composing, let Cocoa IME handle all keys (including Space, Enter, Backspace)
        if hasMarkedText() {
            interpretKeyEvents([event])
            return
        }

        // 4. Hardware / navigation keys when NOT composing in IME
        switch event.keyCode {
        case 36: // Enter / Return
            mirror?.recordMuMuInput()
            inputController.sendKeycode(66) // AKEYCODE_ENTER
        case 51: // Delete / Backspace
            inputController.sendKeycode(67) // AKEYCODE_DEL
        case 53: // Escape
            inputController.sendBack()       // AKEYCODE_BACK (4)
        case 48: // Tab
            inputController.sendKeycode(61) // AKEYCODE_TAB
        case 123: // Left Arrow
            inputController.sendKeycode(21) // AKEYCODE_DPAD_LEFT
        case 124: // Right Arrow
            inputController.sendKeycode(22) // AKEYCODE_DPAD_RIGHT
        case 125: // Down Arrow
            inputController.sendKeycode(20) // AKEYCODE_DPAD_DOWN
        case 126: // Up Arrow
            inputController.sendKeycode(19) // AKEYCODE_DPAD_UP
        default:
            // 5. Forward to Cocoa Text Input Manager (handles letters, digits, punctuation, and IME activation)
            interpretKeyEvents([event])
        }
    }

    public override func keyUp(with event: NSEvent) {
        guard !isReadOnly else {
            super.keyUp(with: event)
            return
        }
        if gameInputController.handleKeyUp(with: event) {
            return
        }
        super.keyUp(with: event)
    }

    public override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        guard !isReadOnly else { return }
        let flags = event.modifierFlags

        switch event.keyCode {
        case 58, 61: // Option / Alt (e.g. SmallEyes free look)
            let isPressed = flags.contains(.option)
            if isPressed {
                _ = gameInputController.handleKeyDown(with: event)
            } else {
                _ = gameInputController.handleKeyUp(with: event)
            }
        case 56, 60: // Shift
            let isPressed = flags.contains(.shift)
            if isPressed {
                _ = gameInputController.handleKeyDown(with: event)
            } else {
                _ = gameInputController.handleKeyUp(with: event)
            }
        case 59, 62: // Control
            let isPressed = flags.contains(.control)
            if isPressed {
                _ = gameInputController.handleKeyDown(with: event)
            } else {
                _ = gameInputController.handleKeyUp(with: event)
            }
        default:
            break
        }
    }

    // MARK: - NSTextInputClient (macOS IME & Typed Text Forwarding)

    public func insertText(_ string: Any, replacementRange: NSRange) {
        markedTextStorage = ""
        guard !isReadOnly else { return }
        let text: String
        if let str = string as? String {
            text = str
        } else if let attrStr = string as? NSAttributedString {
            text = attrStr.string
        } else {
            return
        }

        guard !text.isEmpty else { return }
        if text.allSatisfy(\.isASCII) {
            inputController.sendText(text)
        } else {
            pasteText(text)
        }
    }

    // Check permission before reading the Mac pasteboard.
    func pasteText(_ text: @autoclosure @escaping () -> String?, fromClipboard: Bool = false) {
        guard !isReadOnly, mirror?.canControl != false else { return }
        if let mirror, mirror.needsDesktopPasteCheck {
            let change = fromClipboard ? NSPasteboard.general.changeCount : nil
            Task { @MainActor [weak self, weak mirror] in
                guard let mirror else { return }
                let verified = await mirror.verifyDesktopPaste()
                guard let self, self.window?.isKeyWindow == true, self.window?.firstResponder === self,
                      self.mirror === mirror else { return }
                guard verified, change == nil || change == NSPasteboard.general.changeCount else {
                    self.showFeedback("未能确认前台应用或剪贴板已变化，请重新输入")
                    return
                }
                self.sendPaste(text)
            }
            return
        }
        sendPaste(text)
    }

    private func sendPaste(_ text: () -> String?) {
        guard !isReadOnly, mirror?.canControl != false else { return }
        guard inputController.projection?.allowClipboardPaste != false else {
            showFeedback("请在「应用投屏设置」开启中文输入与 ⌘V 粘贴")
            return
        }
        guard let value = text(), !value.isEmpty else { return }
        inputController.sendUnicodeText(value)
    }

    public func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if let str = string as? String {
            markedTextStorage = str
        } else if let attrStr = string as? NSAttributedString {
            markedTextStorage = attrStr.string
        }
    }

    public func unmarkText() {
        markedTextStorage = ""
    }

    public func selectedRange() -> NSRange {
        return NSRange(location: NSNotFound, length: 0)
    }

    public func markedRange() -> NSRange {
        return markedTextStorage.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: 0, length: (markedTextStorage as NSString).length)
    }

    public func hasMarkedText() -> Bool {
        return !markedTextStorage.isEmpty
    }

    public func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        return nil
    }

    public func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        return []
    }

    public func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let window = self.window else { return .zero }
        let centerPoint = NSPoint(x: bounds.midX, y: bounds.midY)
        let windowPoint = convert(centerPoint, to: nil)
        let screenPoint = window.convertToScreen(NSRect(origin: windowPoint, size: .zero)).origin
        return NSRect(origin: screenPoint, size: CGSize(width: 1, height: 20))
    }

    public func characterIndex(for point: NSPoint) -> Int {
        return 0
    }

    // MARK: - Drag and Drop (File push & APK silent install)

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !isReadOnly, mirror?.canControl == true, mirror?.projection == nil else { return [] }
        let pboard = sender.draggingPasteboard
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        if pboard.canReadObject(forClasses: [NSURL.self], options: options) {
            return .copy
        }
        return []
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let rawItems = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] else {
            return false
        }
        let items = rawItems.filter(\.isFileURL)
        guard !isReadOnly, !items.isEmpty, let mirror, mirror.canControl, mirror.projection == nil else { return false }
        let device = mirror.device
        let files = items.filter { $0.pathExtension.lowercased() != "apk" }
        let packages = items.filter { $0.pathExtension.lowercased() == "apk" }
        if !files.isEmpty && device.transportId == nil {
            showFeedback("设备缺少 transport_id，无法安全上传")
            return false
        }
        let canContinue = { [weak self, weak mirror] in
            guard let self, let mirror else { return false }
            return !self.isReadOnly && self.mirror === mirror && mirror.canControl
        }
        Task { @MainActor [weak self] in
            var installUser: Int?
            if !packages.isEmpty {
                do {
                    let user = try await ADBManager.shared.activeAppUser(on: device)
                    guard canContinue(), AppManagerModel.confirmInstall(packages, on: device, user: user) else { return }
                    installUser = user
                } catch {
                    self?.showFeedback(error.localizedDescription)
                    return
                }
            }
            for package in packages {
                guard let installUser else { return }
                guard canContinue() else { return }
                self?.showFeedback("正在安装 \(package.lastPathComponent)")
                do {
                    try await SessionManager.shared.installDroppedAPK(package, on: device, user: installUser)
                    self?.showFeedback("已安装 \(package.lastPathComponent)")
                } catch {
                    if case ADBError.appUserChanged = error {
                        SessionManager.shared.appUserChanged(on: device)
                        self?.showFeedback(error.localizedDescription)
                        return
                    }
                    self?.showFeedback("安装失败 · \(error.localizedDescription)")
                }
            }
            if !files.isEmpty, canContinue() {
                await FilePanelCoordinator.shared.uploadDroppedFiles(files, to: device, canContinue: canContinue)
            }
        }
        return true
    }
}
