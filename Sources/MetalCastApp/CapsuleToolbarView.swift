import AppKit

public enum DockToolbarPosition: Sendable {
    case right
    case bottom
}

public protocol DockToolbarDelegate: AnyObject {
    func toolbarDidClickBack()
    func toolbarDidClickHome()
    func toolbarDidToggleTaskSwitcher()
    func toolbarDidClickRecents()
    func toolbarDidToggleGameKeyMap()
    func toolbarDidToggleAutoClicker()
    func toolbarDidToggleScreenPower(_ isOff: Bool)
    func toolbarDidClickRotate()
    func toolbarDidClickNotificationPanel()
    func toolbarDidToggleAudioMute(_ isMuted: Bool)
    func toolbarDidClickScreenshot()
    func toolbarDidClickVolumeUp()
    func toolbarDidClickVolumeDown()
    func toolbarDidClickPower()
    func toolbarDidTogglePosition()
    func toolbarDidClickHide()
}

public final class DockToolbarView: NSVisualEffectView {
    public weak var delegate: DockToolbarDelegate?
    public private(set) var position: DockToolbarPosition = .right

    private var isScreenOff = false
    private var isAudioMuted = false
    private var isAudioEnabled = true
    private var isGameModeActive = false
    private var isReadOnly = false
    private var isTaskSwitcherActive = false
    private var runningTaskCount = 0
    var onTogglePin: (() -> Void)?
    var onOpenFiles: (() -> Void)?
    var onShowMoreControlCenter: ((NSView) -> Void)?
    private var pinned = false
    private weak var pinButton: ToolBarButton?
    private weak var tasksButton: ToolBarButton?
    private weak var moreButton: ToolBarButton?
    private var separatorViews: [NSBox] = []

    func setTaskSwitcherActive(_ active: Bool) {
        isTaskSwitcherActive = active
        tasksButton?.activeTone = active ? .accent : .none
        tasksButton?.toolTip = active ? "收起多任务抽屉 (⌘S)" : "打开多任务抽屉 (⌘S)"
    }

    func setRunningTaskCount(_ count: Int) {
        runningTaskCount = max(0, count)
        tasksButton?.badgeCount = runningTaskCount
    }

    func setPinned(_ value: Bool) {
        pinned = value
        pinButton?.activeTone = value ? .amber : .none
        pinButton?.toolTip = value ? "取消窗口置顶" : "窗口置顶"
    }
    private var moonButton: ToolBarButton?
    private var audioMuteButton: ToolBarButton?
    private var gameButton: ToolBarButton?
    private var autoClickButton: ToolBarButton?
    private var autoClickTone = DockActiveTone.none
    func setAutoClickState(running: Bool, recording: Bool) {
        autoClickTone = recording ? .danger : running ? .amber : .none
        if autoClickButton?.activeTone != autoClickTone { autoClickButton?.activeTone = autoClickTone }
    }
    private var controlButtons: [ToolBarButton] = []
    private var stackView: NSStackView!
    private var scrollView: NSScrollView!
    private var documentContainer: FlippedToolbarDocumentView!
    private var borderLine: NSBox!
    private var layoutConstraints: [NSLayoutConstraint] = []

    public func setGameModeActive(_ isActive: Bool) {
        self.isGameModeActive = isActive
        self.gameButton?.activeTone = isActive ? .green : .none
    }

    public func setReadOnlyMode(_ readOnly: Bool) {
        self.isReadOnly = readOnly
        applyReadOnlyState()
    }

    private func applyReadOnlyState() {
        for btn in controlButtons {
            btn.isEnabled = !isReadOnly
            btn.alphaValue = isReadOnly ? 0.35 : 1.0
        }
    }

    func setAudioMuted(_ muted: Bool) {
        isAudioMuted = muted
        audioMuteButton?.image = symbolImage(named: muted ? "speaker.slash.fill" : "speaker.wave.2.fill", tooltip: "音频静音")
        audioMuteButton?.activeTone = muted ? .danger : .none
        setAudioEnabled(isAudioEnabled)
    }

    public func setAudioEnabled(_ enabled: Bool) {
        self.isAudioEnabled = enabled
        self.audioMuteButton?.isEnabled = enabled
        self.audioMuteButton?.alphaValue = enabled ? 1.0 : 0.45
        self.audioMuteButton?.toolTip = enabled
            ? (isAudioMuted ? "取消静音 (Mac 音频播放)" : "静音 (关闭 Mac 音频播放)")
            : "当前投屏会话未开启音频转发"
    }

    public func setScreenOff(_ isOff: Bool) {
        self.isScreenOff = isOff
        self.moonButton?.activeTone = isOff ? .accent : .none
        self.moonButton?.image = symbolImage(named: isOff ? "sun.max.fill" : "moon.fill", tooltip: "屏幕电源")
        self.moonButton?.toolTip = isOff ? "点亮手机物理屏幕 (⌘⇧P)" : "熄灭手机物理屏幕 (省电降温 · ⌘⇧P)"
    }

    public func toggleScreenPower() {
        let nextState = !isScreenOff
        setScreenOff(nextState)
        delegate?.toolbarDidToggleScreenPower(nextState)
    }

    public init(position: DockToolbarPosition = .right) {
        self.position = position
        super.init(frame: .zero)
        setupUI()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupUI()
    }

    public func setPosition(_ newPosition: DockToolbarPosition) {
        guard position != newPosition else { return }
        self.position = newPosition
        rebuildUI()
    }

    private func setupUI() {
        material = .sidebar
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true

        borderLine = NSBox()
        borderLine.boxType = .custom
        borderLine.fillColor = MCTheme.nsDockBorder
        borderLine.borderWidth = 0
        borderLine.translatesAutoresizingMaskIntoConstraints = false
        addSubview(borderLine)

        scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.backgroundColor = .clear
        scrollView.contentView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)

        documentContainer = FlippedToolbarDocumentView()
        documentContainer.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = documentContainer

        stackView = NSStackView()
        stackView.alignment = .centerX
        stackView.spacing = 5
        stackView.translatesAutoresizingMaskIntoConstraints = false
        documentContainer.addSubview(stackView)

        buildButtons()
        applyConstraints()
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            borderLine?.fillColor = MCTheme.nsDockBorder
            for sep in separatorViews {
                sep.fillColor = MCTheme.nsDockSeparator
            }
        }
    }

    private func rebuildUI() {
        stackView.subviews.forEach { $0.removeFromSuperview() }
        separatorViews.removeAll()
        NSLayoutConstraint.deactivate(layoutConstraints)
        layoutConstraints.removeAll()

        buildButtons()
        applyConstraints()
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func applyConstraints() {
        let clipView = scrollView.contentView

        switch position {
        case .right:
            scrollView.hasHorizontalScroller = false
            stackView.orientation = .vertical
            stackView.alignment = .centerX
            stackView.edgeInsets = NSEdgeInsets(top: 10, left: 6, bottom: 10, right: 6)

            let fitHeight = documentContainer.heightAnchor.constraint(equalTo: clipView.heightAnchor)
            fitHeight.priority = .defaultLow

            layoutConstraints = [
                borderLine.leadingAnchor.constraint(equalTo: leadingAnchor),
                borderLine.topAnchor.constraint(equalTo: topAnchor),
                borderLine.bottomAnchor.constraint(equalTo: bottomAnchor),
                borderLine.widthAnchor.constraint(equalToConstant: 1),

                scrollView.leadingAnchor.constraint(equalTo: borderLine.trailingAnchor),
                scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
                scrollView.topAnchor.constraint(equalTo: topAnchor),
                scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

                documentContainer.leadingAnchor.constraint(equalTo: clipView.leadingAnchor),
                documentContainer.topAnchor.constraint(equalTo: clipView.topAnchor),
                documentContainer.widthAnchor.constraint(equalTo: clipView.widthAnchor),
                documentContainer.heightAnchor.constraint(greaterThanOrEqualTo: clipView.heightAnchor),
                fitHeight,

                stackView.leadingAnchor.constraint(equalTo: documentContainer.leadingAnchor),
                stackView.trailingAnchor.constraint(equalTo: documentContainer.trailingAnchor),
                stackView.topAnchor.constraint(equalTo: documentContainer.topAnchor),
                stackView.bottomAnchor.constraint(lessThanOrEqualTo: documentContainer.bottomAnchor)
            ]

        case .bottom:
            scrollView.hasHorizontalScroller = true
            stackView.orientation = .horizontal
            stackView.alignment = .centerY
            stackView.edgeInsets = NSEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)

            let fitWidth = documentContainer.widthAnchor.constraint(equalTo: clipView.widthAnchor)
            fitWidth.priority = .defaultLow

            layoutConstraints = [
                borderLine.leadingAnchor.constraint(equalTo: leadingAnchor),
                borderLine.trailingAnchor.constraint(equalTo: trailingAnchor),
                borderLine.topAnchor.constraint(equalTo: topAnchor),
                borderLine.heightAnchor.constraint(equalToConstant: 1),

                scrollView.topAnchor.constraint(equalTo: borderLine.bottomAnchor),
                scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
                scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
                scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),

                documentContainer.leadingAnchor.constraint(equalTo: clipView.leadingAnchor),
                documentContainer.topAnchor.constraint(equalTo: clipView.topAnchor),
                documentContainer.heightAnchor.constraint(equalTo: clipView.heightAnchor),
                documentContainer.widthAnchor.constraint(greaterThanOrEqualTo: clipView.widthAnchor),
                fitWidth,

                stackView.topAnchor.constraint(equalTo: documentContainer.topAnchor),
                stackView.bottomAnchor.constraint(equalTo: documentContainer.bottomAnchor),
                stackView.centerXAnchor.constraint(equalTo: documentContainer.centerXAnchor),
                stackView.leadingAnchor.constraint(greaterThanOrEqualTo: documentContainer.leadingAnchor),
                stackView.trailingAnchor.constraint(lessThanOrEqualTo: documentContainer.trailingAnchor)
            ]
        }

        NSLayoutConstraint.activate(layoutConstraints)
    }

    private func buildButtons() {
        controlButtons.removeAll()

        // 1. High-frequency navigation group
        let backBtn = createButton(systemName: "chevron.backward", fallbackText: "‹", tooltip: "返回 (Back · ⌘B / Esc)") { [weak self] in
            self?.delegate?.toolbarDidClickBack()
        }
        let homeBtn = createButton(systemName: "circle", fallbackText: "○", tooltip: "主屏幕 (Home · ⌘H)") { [weak self] in
            self?.delegate?.toolbarDidClickHome()
        }
        let tasksBtn = createButton(
            systemName: "rectangle.stack",
            fallbackText: "□",
            tooltip: isTaskSwitcherActive ? "收起多任务抽屉 (⌘S)" : "打开多任务抽屉 (⌘S)"
        ) { [weak self] in
            self?.delegate?.toolbarDidToggleTaskSwitcher()
        }
        tasksBtn.activeTone = isTaskSwitcherActive ? .accent : .none
        tasksBtn.badgeCount = runningTaskCount
        tasksButton = tasksBtn

        let sep1 = createSeparator()

        // 2. High-frequency tool group
        let gameBtn = createButton(systemName: "gamecontroller.fill", fallbackText: "⌖", tooltip: "手游键鼠映射模式 (按 ~ 锁定/释放视角)") { [weak self] in
            self?.delegate?.toolbarDidToggleGameKeyMap()
        }
        gameBtn.activeTone = isGameModeActive ? .green : .none
        self.gameButton = gameBtn

        let autoBtn = createButton(systemName: "hand.tap.fill", fallbackText: "◎", tooltip: "连点器与宏录制 (⌘⇧A 运行/停止 · ⌘⇧R 录制)") { [weak self] in
            self?.delegate?.toolbarDidToggleAutoClicker()
        }
        autoBtn.activeTone = autoClickTone
        self.autoClickButton = autoBtn

        let screenBtn = createButton(
            systemName: isScreenOff ? "sun.max.fill" : "moon.fill",
            fallbackText: "◐",
            tooltip: isScreenOff ? "点亮手机物理屏幕 (⌘⇧P)" : "熄灭手机物理屏幕 (省电降温 · ⌘⇧P)"
        ) { [weak self] in
            self?.toggleScreenPower()
        }
        screenBtn.activeTone = isScreenOff ? .accent : .none
        self.moonButton = screenBtn

        let snapBtn = createButton(systemName: "camera.fill", fallbackText: "⊞", tooltip: "截图并写入剪贴板 (⌘⇧S)") { [weak self] in
            self?.delegate?.toolbarDidClickScreenshot()
        }

        let pinBtn = createButton(systemName: "pin.fill", fallbackText: "钉", tooltip: "窗口置顶") { [weak self] in
            self?.onTogglePin?()
        }
        pinButton = pinBtn
        setPinned(pinned)

        let filesBtn = createButton(systemName: "folder.fill", fallbackText: "夹", tooltip: "打开手机文件管理") { [weak self] in
            self?.onOpenFiles?()
        }

        // 3. Overflow menu for low-frequency controls
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: position == .right ? .vertical : .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: position == .right ? .vertical : .horizontal)

        let sep2 = createSeparator()

        let moreBtn = createButton(systemName: "ellipsis", fallbackText: "···", tooltip: "更多控制（旋转 / 通知 / 音量 / 电源 / 布局）") { [weak self] in
            self?.showMoreMenu()
        }
        moreButton = moreBtn

        // Keep references cleared for overflow-only buttons so state updates remain safe.
        audioMuteButton = nil

        controlButtons = [backBtn, homeBtn, gameBtn, autoBtn, screenBtn]
        applyReadOnlyState()

        let items: [NSView] = [
            backBtn, homeBtn, tasksBtn,
            sep1,
            gameBtn, autoBtn, screenBtn, snapBtn, pinBtn, filesBtn,
            spacer,
            sep2,
            moreBtn
        ]

        items.forEach { stackView.addArrangedSubview($0) }
    }

    private func showMoreMenu() {
        guard let anchor = moreButton else { return }
        if let onShowMoreControlCenter {
            onShowMoreControlCenter(anchor)
            return
        }
        let menu = NSMenu(title: "更多控制")
        menu.autoenablesItems = false

        func add(_ title: String, key: String = "", enabled: Bool = true, state: NSControl.StateValue = .off, action: @escaping () -> Void) {
            let item = MenuActionItem(title: title, keyEquivalent: key, actionHandler: action)
            item.isEnabled = enabled
            item.state = state
            if !key.isEmpty { item.keyEquivalentModifierMask = .command }
            menu.addItem(item)
        }

        add("切换横竖屏", key: "r", enabled: !isReadOnly) { [weak self] in
            self?.delegate?.toolbarDidClickRotate()
        }
        add("展开通知栏", key: "n", enabled: !isReadOnly) { [weak self] in
            self?.delegate?.toolbarDidClickNotificationPanel()
        }
        add("系统原生多任务", enabled: !isReadOnly) { [weak self] in
            self?.delegate?.toolbarDidClickRecents()
        }
        menu.addItem(.separator())
        add("音量 +", enabled: !isReadOnly) { [weak self] in
            self?.delegate?.toolbarDidClickVolumeUp()
        }
        add("音量 −", enabled: !isReadOnly) { [weak self] in
            self?.delegate?.toolbarDidClickVolumeDown()
        }
        add(isAudioMuted ? "取消静音（Mac 音频）" : "静音（Mac 音频）", enabled: isAudioEnabled, state: isAudioMuted ? .on : .off) { [weak self] in
            guard let self else { return }
            self.setAudioMuted(!self.isAudioMuted)
            self.delegate?.toolbarDidToggleAudioMute(self.isAudioMuted)
        }
        menu.addItem(.separator())
        add("电源 / 锁屏键", enabled: !isReadOnly) { [weak self] in
            self?.delegate?.toolbarDidClickPower()
        }
        menu.addItem(.separator())
        add(position == .right ? "切换到底部停靠" : "切换到右侧停靠") { [weak self] in
            self?.delegate?.toolbarDidTogglePosition()
        }
        add("收起工具栏", key: "t") { [weak self] in
            self?.delegate?.toolbarDidClickHide()
        }

        let point = position == .right
            ? NSPoint(x: 0, y: anchor.bounds.maxY)
            : NSPoint(x: anchor.bounds.minX, y: anchor.bounds.minY)
        menu.popUp(positioning: nil, at: point, in: anchor)
    }

    private func createSeparator() -> NSView {
        let box = NSBox()
        box.boxType = .custom
        box.fillColor = MCTheme.nsDockSeparator
        box.borderWidth = 0
        box.translatesAutoresizingMaskIntoConstraints = false
        separatorViews.append(box)

        if position == .right {
            box.widthAnchor.constraint(equalToConstant: 22).isActive = true
            box.heightAnchor.constraint(equalToConstant: 1).isActive = true
        } else {
            box.widthAnchor.constraint(equalToConstant: 1).isActive = true
            box.heightAnchor.constraint(equalToConstant: 20).isActive = true
        }
        return box
    }

    private func symbolImage(named systemName: String, tooltip: String) -> NSImage? {
        guard let img = NSImage(systemSymbolName: systemName, accessibilityDescription: tooltip) else { return nil }
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        return img.withSymbolConfiguration(config)
    }

    private func createButton(systemName: String, fallbackText: String, tooltip: String, action: @escaping () -> Void) -> ToolBarButton {
        let btn = ToolBarButton(action: action)
        btn.toolTip = tooltip
        btn.bezelStyle = .regularSquare
        btn.isBordered = false

        if let img = symbolImage(named: systemName, tooltip: tooltip) {
            btn.image = img
            btn.imagePosition = .imageOnly
        } else {
            btn.title = fallbackText
            btn.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        }

        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.widthAnchor.constraint(equalToConstant: 30).isActive = true
        btn.heightAnchor.constraint(equalToConstant: 30).isActive = true
        return btn
    }
}

// Backward compatibility alias
public typealias CapsuleToolbarView = DockToolbarView
public typealias CapsuleToolbarDelegate = DockToolbarDelegate

private final class FlippedToolbarDocumentView: NSView {
    override var isFlipped: Bool { true }
}

private enum DockActiveTone {
    case none
    case accent
    case green
    case amber
    case danger
}

private final class ToolBarButton: NSButton {
    private let actionClosure: () -> Void
    private var trackingArea: NSTrackingArea?
    private var isHovered = false

    var badgeCount: Int = 0 {
        didSet {
            updateBadge()
        }
    }

    private lazy var badgeLabel: NSTextField = {
        let label = NSTextField(labelWithString: "")
        label.font = NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .bold)
        label.textColor = .white
        label.alignment = .center
        label.wantsLayer = true
        label.layer?.backgroundColor = NSColor.systemBlue.cgColor
        label.layer?.cornerRadius = 6
        label.layer?.masksToBounds = true
        label.isHidden = true
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -1),
            label.heightAnchor.constraint(equalToConstant: 12),
            label.widthAnchor.constraint(greaterThanOrEqualToConstant: 12)
        ])
        return label
    }()

    private func updateBadge() {
        if badgeCount > 0 {
            badgeLabel.stringValue = badgeCount > 99 ? "99+" : " \(badgeCount) "
            badgeLabel.isHidden = false
        } else {
            badgeLabel.isHidden = true
        }
    }

    var activeTone: DockActiveTone = .none {
        didSet {
            updateVisualAppearance()
        }
    }

    override var isEnabled: Bool {
        didSet {
            if !isEnabled {
                isHovered = false
            }
            updateVisualAppearance()
        }
    }

    init(action: @escaping () -> Void) {
        self.actionClosure = action
        super.init(frame: .zero)
        self.target = self
        self.action = #selector(handleClick)
        self.wantsLayer = true
        self.layer?.cornerRadius = 7
        self.layer?.cornerCurve = .continuous
        self.layer?.masksToBounds = true
        updateVisualAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateVisualAppearance()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        self.trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled else { return }
        isHovered = true
        updateVisualAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateVisualAppearance()
    }

    private func updateVisualAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            switch activeTone {
            case .accent:
                contentTintColor = MCTheme.nsDockActiveAccentTint
                layer?.backgroundColor = MCTheme.nsDockActiveAccentBg.cgColor
                layer?.borderColor = MCTheme.nsDockActiveAccentBorder.cgColor
                layer?.borderWidth = 1
            case .green:
                contentTintColor = MCTheme.nsDockActiveGreenTint
                layer?.backgroundColor = MCTheme.nsDockActiveGreenBg.cgColor
                layer?.borderColor = MCTheme.nsDockActiveGreenBorder.cgColor
                layer?.borderWidth = 1
            case .amber:
                contentTintColor = MCTheme.nsDockActiveAmberTint
                layer?.backgroundColor = MCTheme.nsDockActiveAmberBg.cgColor
                layer?.borderColor = MCTheme.nsDockActiveAmberBorder.cgColor
                layer?.borderWidth = 1
            case .danger:
                contentTintColor = MCTheme.nsDockActiveDangerTint
                layer?.backgroundColor = MCTheme.nsDockActiveDangerBg.cgColor
                layer?.borderColor = MCTheme.nsDockActiveDangerBorder.cgColor
                layer?.borderWidth = 1
            case .none:
                let hovered = isHovered && isEnabled
                contentTintColor = hovered ? .labelColor : MCTheme.nsDockIcon
                layer?.backgroundColor = hovered ? MCTheme.nsDockHover.cgColor : NSColor.clear.cgColor
                layer?.borderColor = NSColor.clear.cgColor
                layer?.borderWidth = 0
            }
        }
    }

    @objc private func handleClick() {
        actionClosure()
    }
}

private final class MenuActionItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, keyEquivalent: String = "", actionHandler: @escaping () -> Void) {
        self.handler = actionHandler
        super.init(title: title, action: #selector(invoke), keyEquivalent: keyEquivalent)
        self.target = self
    }

    required init(coder: NSCoder) {
        fatalError()
    }

    @objc private func invoke() {
        handler()
    }
}
