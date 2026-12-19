import AppKit

final class MirrorWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    // AppKit's default performClose / performMiniaturize expect title-bar buttons.
    override func performClose(_ sender: Any?) {
        if delegate?.windowShouldClose?(self) ?? true {
            close()
        }
    }

    override func performMiniaturize(_ sender: Any?) {
        miniaturize(sender)
    }
}

/// Top floating capsule for window controls, dragging, symmetrical resizing, and collapse/expand.
final class MirrorWindowControls: NSView {
    private typealias PrefKey = MirrorLayoutKey

    private enum ResizeEdge {
        case left
        case right
    }

    private enum Metrics {
        static let expandedHeight: CGFloat = 28
        static let collapsedHeight: CGFloat = 10
        static let collapsedWidth: CGFloat = 52
        static let minExpandedWidth: CGFloat = 148
        static let defaultExpandedWidth: CGFloat = 164
        static let maxExpandedWidth: CGFloat = 420
        static let titleRevealWidth: CGFloat = 200
        static let edgeZoneWidth: CGFloat = 10
    }

    private let shouldSuppress: () -> Bool
    private var titleText: String { titleLabel.stringValue }
    private let deviceKey: String

    private let capsuleHost = CapsuleHostView()
    private let glassView = NSVisualEffectView()
    private let tintOverlay = NSView()
    private let expandedContentView = NSView()
    private let collapsedHandleView = NSView()
    private let collapsedBar = NSView()

    private let leftResizeIndicator = NSView()
    private let rightResizeIndicator = NSView()
    private let trafficLightGroup: TrafficLightGroupView
    private let leftDivider = NSView()
    private let dragRegionView = NSView()
    private let dragCenterStack = NSStackView()
    private let gripDotsView = DragDotsView()
    private let titleLabel: NSTextField
    private var baseTitle: String
    private var telemetrySummary: String = ""
    private let rightDivider = NSView()
    private let collapseButton: CapsuleIconButton

    private var capsuleWidthConstraint: NSLayoutConstraint!
    private var capsuleHeightConstraint: NSLayoutConstraint!

    private var preferredExpandedWidth: CGFloat
    private var isCollapsed: Bool
    private var isFullScreen = false
    private var isWindowActive = true
    private var isCapsuleHovered = false
    private var hoveredEdge: ResizeEdge?
    private var isResizingEdge: ResizeEdge?
    private var collapseAnimationGeneration: UInt64 = 0

    init(window: NSWindow, title: String = "", deviceKey: String, shouldSuppress: @escaping () -> Bool = { false }) {
        self.deviceKey = deviceKey
        self.shouldSuppress = shouldSuppress

        func stored(_ key: String) -> Any? {
            UserDefaults.standard.object(forKey: key + "." + deviceKey) ?? UserDefaults.standard.object(forKey: key)
        }
        let savedWidth = (stored(PrefKey.width) as? NSNumber)?.doubleValue
        let initialWidth = savedWidth.map { CGFloat($0) } ?? Metrics.defaultExpandedWidth
        self.preferredExpandedWidth = min(max(initialWidth, Metrics.minExpandedWidth), Metrics.maxExpandedWidth)
        self.isCollapsed = stored(PrefKey.collapsed) as? Bool ?? false

        self.trafficLightGroup = TrafficLightGroupView(window: window)
        self.baseTitle = title
        self.titleLabel = NSTextField(labelWithString: title)
        self.collapseButton = CapsuleIconButton(
            symbolName: "chevron.up",
            pointSize: 9.5,
            weight: .semibold,
            accessibilityLabel: "收起胶囊"
        )

        super.init(frame: .zero)

        collapseButton.target = self
        collapseButton.action = #selector(handleToggleCollapse)

        setupHierarchy()
        setupCallbacks()
        applyInitialState()
    }

    required init?(coder: NSCoder) { nil }

    func updateTitle(_ title: String) {
        baseTitle = title
        applyCapsuleTitle()
    }

    func updateTelemetrySummary(_ summary: String) {
        telemetrySummary = summary
        applyCapsuleTitle()
        if !summary.isEmpty {
            toolTip = "\(baseTitle) · \(deviceKey) · \(summary)"
        }
    }

    private func applyCapsuleTitle() {
        if isCapsuleHovered && !telemetrySummary.isEmpty {
            titleLabel.stringValue = telemetrySummary
        } else {
            titleLabel.stringValue = baseTitle
        }
    }

    // MARK: - Setup

    private func setupHierarchy() {
        capsuleHost.translatesAutoresizingMaskIntoConstraints = false
        capsuleHost.wantsLayer = true
        capsuleHost.layer?.masksToBounds = false
        capsuleHost.layer?.shadowColor = NSColor.black.cgColor
        capsuleHost.layer?.shadowOpacity = 0.42
        capsuleHost.layer?.shadowRadius = 8
        capsuleHost.layer?.shadowOffset = CGSize(width: 0, height: -2)
        addSubview(capsuleHost)

        glassView.translatesAutoresizingMaskIntoConstraints = false
        glassView.material = .hudWindow
        glassView.blendingMode = .withinWindow
        glassView.state = .active
        glassView.appearance = NSAppearance(named: .darkAqua)
        glassView.wantsLayer = true
        glassView.layer?.masksToBounds = true
        glassView.layer?.cornerCurve = .continuous
        capsuleHost.addSubview(glassView)

        tintOverlay.translatesAutoresizingMaskIntoConstraints = false
        tintOverlay.wantsLayer = true
        tintOverlay.layer?.backgroundColor = NSColor(srgbRed: 14.0 / 255.0, green: 16.0 / 255.0, blue: 22.0 / 255.0, alpha: 0.46).cgColor
        tintOverlay.layer?.borderWidth = 0.5
        tintOverlay.layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor
        tintOverlay.layer?.cornerCurve = .continuous
        tintOverlay.layer?.masksToBounds = true
        glassView.addSubview(tintOverlay)

        expandedContentView.translatesAutoresizingMaskIntoConstraints = false
        glassView.addSubview(expandedContentView)

        collapsedHandleView.translatesAutoresizingMaskIntoConstraints = false
        glassView.addSubview(collapsedHandleView)

        collapsedBar.translatesAutoresizingMaskIntoConstraints = false
        collapsedBar.wantsLayer = true
        collapsedBar.layer?.cornerRadius = 1.25
        collapsedBar.layer?.cornerCurve = .continuous
        collapsedBar.toolTip = "点击展开窗口控制，拖动可移动窗口"
        collapsedHandleView.addSubview(collapsedBar)

        for indicator in [leftResizeIndicator, rightResizeIndicator] {
            indicator.translatesAutoresizingMaskIntoConstraints = false
            indicator.wantsLayer = true
            indicator.layer?.backgroundColor = NSColor.white.cgColor
            indicator.layer?.cornerRadius = 1
            indicator.alphaValue = 0
            expandedContentView.addSubview(indicator)
        }

        trafficLightGroup.translatesAutoresizingMaskIntoConstraints = false
        expandedContentView.addSubview(trafficLightGroup)

        for divider in [leftDivider, rightDivider] {
            divider.translatesAutoresizingMaskIntoConstraints = false
            divider.wantsLayer = true
            divider.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.14).cgColor
            expandedContentView.addSubview(divider)
        }

        dragRegionView.translatesAutoresizingMaskIntoConstraints = false
        dragRegionView.toolTip = "拖动窗口"
        expandedContentView.addSubview(dragRegionView)

        dragCenterStack.translatesAutoresizingMaskIntoConstraints = false
        dragCenterStack.orientation = .horizontal
        dragCenterStack.alignment = .centerY
        dragCenterStack.spacing = 6
        dragCenterStack.detachesHiddenViews = true
        dragRegionView.addSubview(dragCenterStack)

        gripDotsView.translatesAutoresizingMaskIntoConstraints = false
        dragCenterStack.addArrangedSubview(gripDotsView)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 11, weight: .medium)
        titleLabel.textColor = NSColor.white.withAlphaComponent(0.84)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        dragCenterStack.addArrangedSubview(titleLabel)

        collapseButton.translatesAutoresizingMaskIntoConstraints = false
        expandedContentView.addSubview(collapseButton)

        capsuleWidthConstraint = capsuleHost.widthAnchor.constraint(equalToConstant: Metrics.defaultExpandedWidth)
        capsuleWidthConstraint.priority = .defaultHigh
        capsuleHeightConstraint = capsuleHost.heightAnchor.constraint(equalToConstant: Metrics.expandedHeight)

        let maxWidthConstraint = capsuleHost.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -12)

        NSLayoutConstraint.activate([
            capsuleHost.centerXAnchor.constraint(equalTo: centerXAnchor),
            capsuleHost.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            capsuleWidthConstraint,
            maxWidthConstraint,
            capsuleHeightConstraint,

            glassView.leadingAnchor.constraint(equalTo: capsuleHost.leadingAnchor),
            glassView.trailingAnchor.constraint(equalTo: capsuleHost.trailingAnchor),
            glassView.topAnchor.constraint(equalTo: capsuleHost.topAnchor),
            glassView.bottomAnchor.constraint(equalTo: capsuleHost.bottomAnchor),

            tintOverlay.leadingAnchor.constraint(equalTo: glassView.leadingAnchor),
            tintOverlay.trailingAnchor.constraint(equalTo: glassView.trailingAnchor),
            tintOverlay.topAnchor.constraint(equalTo: glassView.topAnchor),
            tintOverlay.bottomAnchor.constraint(equalTo: glassView.bottomAnchor),

            expandedContentView.leadingAnchor.constraint(equalTo: glassView.leadingAnchor),
            expandedContentView.trailingAnchor.constraint(equalTo: glassView.trailingAnchor),
            expandedContentView.topAnchor.constraint(equalTo: glassView.topAnchor),
            expandedContentView.bottomAnchor.constraint(equalTo: glassView.bottomAnchor),

            collapsedHandleView.leadingAnchor.constraint(equalTo: glassView.leadingAnchor),
            collapsedHandleView.trailingAnchor.constraint(equalTo: glassView.trailingAnchor),
            collapsedHandleView.topAnchor.constraint(equalTo: glassView.topAnchor),
            collapsedHandleView.bottomAnchor.constraint(equalTo: glassView.bottomAnchor),

            collapsedBar.centerXAnchor.constraint(equalTo: collapsedHandleView.centerXAnchor),
            collapsedBar.centerYAnchor.constraint(equalTo: collapsedHandleView.centerYAnchor),
            collapsedBar.widthAnchor.constraint(equalToConstant: 22),
            collapsedBar.heightAnchor.constraint(equalToConstant: 2.5),

            leftResizeIndicator.leadingAnchor.constraint(equalTo: expandedContentView.leadingAnchor, constant: 4),
            leftResizeIndicator.centerYAnchor.constraint(equalTo: expandedContentView.centerYAnchor),
            leftResizeIndicator.widthAnchor.constraint(equalToConstant: 2),
            leftResizeIndicator.heightAnchor.constraint(equalToConstant: 10),

            rightResizeIndicator.trailingAnchor.constraint(equalTo: expandedContentView.trailingAnchor, constant: -4),
            rightResizeIndicator.centerYAnchor.constraint(equalTo: expandedContentView.centerYAnchor),
            rightResizeIndicator.widthAnchor.constraint(equalToConstant: 2),
            rightResizeIndicator.heightAnchor.constraint(equalToConstant: 10),

            trafficLightGroup.leadingAnchor.constraint(equalTo: expandedContentView.leadingAnchor, constant: 12),
            trafficLightGroup.centerYAnchor.constraint(equalTo: expandedContentView.centerYAnchor),

            leftDivider.leadingAnchor.constraint(equalTo: trafficLightGroup.trailingAnchor, constant: 9),
            leftDivider.centerYAnchor.constraint(equalTo: expandedContentView.centerYAnchor),
            leftDivider.widthAnchor.constraint(equalToConstant: 1),
            leftDivider.heightAnchor.constraint(equalToConstant: 12),

            collapseButton.trailingAnchor.constraint(equalTo: expandedContentView.trailingAnchor, constant: -12),
            collapseButton.centerYAnchor.constraint(equalTo: expandedContentView.centerYAnchor),
            collapseButton.widthAnchor.constraint(equalToConstant: 20),
            collapseButton.heightAnchor.constraint(equalToConstant: 20),

            rightDivider.trailingAnchor.constraint(equalTo: collapseButton.leadingAnchor, constant: -6),
            rightDivider.centerYAnchor.constraint(equalTo: expandedContentView.centerYAnchor),
            rightDivider.widthAnchor.constraint(equalToConstant: 1),
            rightDivider.heightAnchor.constraint(equalToConstant: 12),

            dragRegionView.leadingAnchor.constraint(equalTo: leftDivider.trailingAnchor, constant: 6),
            dragRegionView.trailingAnchor.constraint(equalTo: rightDivider.leadingAnchor, constant: -6),
            dragRegionView.topAnchor.constraint(equalTo: expandedContentView.topAnchor),
            dragRegionView.bottomAnchor.constraint(equalTo: expandedContentView.bottomAnchor),

            dragCenterStack.centerXAnchor.constraint(equalTo: dragRegionView.centerXAnchor),
            dragCenterStack.centerYAnchor.constraint(equalTo: dragRegionView.centerYAnchor),
            dragCenterStack.leadingAnchor.constraint(greaterThanOrEqualTo: dragRegionView.leadingAnchor),
            dragCenterStack.trailingAnchor.constraint(lessThanOrEqualTo: dragRegionView.trailingAnchor),

            gripDotsView.widthAnchor.constraint(equalToConstant: 14),
            gripDotsView.heightAnchor.constraint(equalToConstant: 8)
        ])
    }

    private func setupCallbacks() {
        capsuleHost.onHoverChanged = { [weak self] hovered in
            guard let self else { return }
            self.isCapsuleHovered = hovered
            if !hovered {
                self.hoveredEdge = nil
                self.trafficLightGroup.resetHover()
                self.collapseButton.resetHover()
            }
            self.updateVisualStates()
        }

        capsuleHost.onMouseMoved = { [weak self] pointInHost in
            guard let self else { return }
            let nextEdge = self.resizeEdge(atHostPoint: pointInHost)
            if self.hoveredEdge != nextEdge {
                self.hoveredEdge = nextEdge
                self.updateVisualStates()
            }
        }
    }

    private func applyInitialState() {
        setCollapsed(isCollapsed, animated: false)
        refreshState()
    }

    // MARK: - Public State API

    func setFullScreen(_ fullScreen: Bool) {
        isFullScreen = fullScreen
        trafficLightGroup.isFullScreen = fullScreen
        gripDotsView.isHidden = fullScreen
        dragRegionView.toolTip = fullScreen ? nil : "拖动窗口"
        refreshState()
    }

    func setWindowActive(_ active: Bool) {
        isWindowActive = active
        trafficLightGroup.isWindowActive = active
    }

    func refreshState() {
        let suppressed = shouldSuppress()
        capsuleHost.isHidden = suppressed
        if suppressed {
            isCapsuleHovered = false
            hoveredEdge = nil
            trafficLightGroup.resetHover()
            collapseButton.resetHover()
        } else if !isCollapsed {
            let clamped = effectiveExpandedWidth()
            applyExpandedWidth(clamped, animated: false)
        }
        syncCapsuleHover()
        updateVisualStates()
        window?.invalidateCursorRects(for: self)
    }

    // MARK: - Layout & Tracking

    override func layout() {
        super.layout()
        if !isCollapsed {
            let renderedWidth = capsuleHost.bounds.width > 0 ? capsuleHost.bounds.width : effectiveExpandedWidth()
            updateTitleVisibility(forWidth: renderedWidth)
        }
        window?.invalidateCursorRects(for: self)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        syncCapsuleHover()
        updateVisualStates()
    }

    // MARK: - Hit Testing & Mouse Handling

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !capsuleHost.isHidden, !shouldSuppress() else { return nil }
        let localPoint = convert(point, from: superview)

        if isCollapsed {
            return collapsedHitRect().contains(localPoint) ? self : nil
        }

        guard capsuleHost.frame.contains(localPoint) else { return nil }

        if resizeEdge(at: localPoint) != nil {
            return self
        }

        for button in trafficLightGroup.buttons where button.isEnabled {
            let buttonPoint = convert(localPoint, to: button)
            if button.bounds.contains(buttonPoint) {
                return button
            }
        }

        let collapsePoint = convert(localPoint, to: collapseButton)
        if collapseButton.bounds.contains(collapsePoint) {
            return collapseButton
        }

        return (isFullScreen || window?.styleMask.contains(.fullScreen) == true) ? nil : self
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let window, !capsuleHost.isHidden, !shouldSuppress() else { return }
        let localPoint = convert(event.locationInWindow, from: nil)

        if isCollapsed {
            handleCollapsedMouseDown(with: event, in: window)
            return
        }

        if let edge = resizeEdge(at: localPoint) {
            if event.clickCount == 2 {
                resetWidthToDefault()
                return
            }
            performEdgeResize(edge: edge, startEvent: event, in: window)
            return
        }

        guard !isFullScreen, !window.styleMask.contains(.fullScreen) else { return }
        NSCursor.closedHand.set()
        window.performDrag(with: event)
        refreshState()
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard !capsuleHost.isHidden, !shouldSuppress() else { return }

        if isCollapsed {
            addCursorRect(collapsedHitRect(), cursor: .pointingHand)
            return
        }

        let frame = capsuleHost.frame
        guard frame.width > Metrics.edgeZoneWidth * 2 else { return }

        let leftEdgeRect = NSRect(
            x: frame.minX,
            y: frame.minY,
            width: Metrics.edgeZoneWidth,
            height: frame.height
        )
        let rightEdgeRect = NSRect(
            x: frame.maxX - Metrics.edgeZoneWidth,
            y: frame.minY,
            width: Metrics.edgeZoneWidth,
            height: frame.height
        )
        addCursorRect(leftEdgeRect, cursor: .resizeLeftRight)
        addCursorRect(rightEdgeRect, cursor: .resizeLeftRight)

        if !isFullScreen, window?.styleMask.contains(.fullScreen) == false {
            let dragRect = convert(dragRegionView.bounds, from: dragRegionView)
            if dragRect.width > 0, dragRect.height > 0 {
                addCursorRect(dragRect, cursor: .openHand)
            }
        }

        for button in trafficLightGroup.buttons {
            addCursorRect(convert(button.bounds, from: button), cursor: .arrow)
        }
        addCursorRect(convert(collapseButton.bounds, from: collapseButton), cursor: .arrow)
    }

    // MARK: - Actions & Tracking Loops

    @objc private func handleToggleCollapse() {
        setCollapsed(true, animated: true)
    }

    private func handleCollapsedMouseDown(with startEvent: NSEvent, in window: NSWindow) {
        if isFullScreen || window.styleMask.contains(.fullScreen) {
            setCollapsed(false, animated: true)
            return
        }

        let startLoc = startEvent.locationInWindow
        var didStartDrag = false

        window.trackEvents(
            matching: [.leftMouseDragged, .leftMouseUp],
            timeout: NSEvent.foreverDuration,
            mode: .eventTracking
        ) { event, stop in
            guard let event else {
                stop.pointee = true
                return
            }
            switch event.type {
            case .leftMouseDragged:
                let dx = event.locationInWindow.x - startLoc.x
                let dy = event.locationInWindow.y - startLoc.y
                if hypot(dx, dy) >= 4 {
                    didStartDrag = true
                    stop.pointee = true
                }
            case .leftMouseUp:
                stop.pointee = true
            default:
                break
            }
        }

        if didStartDrag {
            NSCursor.closedHand.set()
            window.performDrag(with: startEvent)
            refreshState()
        } else {
            setCollapsed(false, animated: true)
        }
    }

    private func resetWidthToDefault() {
        preferredExpandedWidth = Metrics.defaultExpandedWidth
        UserDefaults.standard.set(Double(preferredExpandedWidth), forKey: PrefKey.width + "." + deviceKey)
        applyExpandedWidth(effectiveExpandedWidth(), animated: true)
    }

    private func performEdgeResize(edge: ResizeEdge, startEvent: NSEvent, in window: NSWindow) {
        let startX = convert(startEvent.locationInWindow, from: nil).x
        let startWidth = capsuleHost.bounds.width > 0 ? capsuleHost.bounds.width : effectiveExpandedWidth()
        isResizingEdge = edge
        updateVisualStates()
        NSCursor.resizeLeftRight.set()

        window.trackEvents(
            matching: [.leftMouseDragged, .leftMouseUp],
            timeout: NSEvent.foreverDuration,
            mode: .eventTracking
        ) { [weak self] event, stop in
            guard let self, let event else {
                stop.pointee = true
                return
            }
            switch event.type {
            case .leftMouseDragged:
                let currentX = self.convert(event.locationInWindow, from: nil).x
                let dx = currentX - startX
                let deltaWidth = (edge == .right) ? (dx * 2) : (-dx * 2)
                let clamped = self.clampedExpandedWidth(startWidth + deltaWidth)
                self.preferredExpandedWidth = clamped
                self.applyExpandedWidth(clamped, animated: false)
                NSCursor.resizeLeftRight.set()
            case .leftMouseUp:
                stop.pointee = true
            default:
                break
            }
        }

        UserDefaults.standard.set(Double(preferredExpandedWidth), forKey: PrefKey.width + "." + deviceKey)
        isResizingEdge = nil
        syncCapsuleHover()
        updateVisualStates()
        window.invalidateCursorRects(for: self)
    }

    // MARK: - Collapse / Expand & Width Helpers

    private func setCollapsed(_ collapsed: Bool, animated: Bool) {
        isCollapsed = collapsed
        UserDefaults.standard.set(collapsed, forKey: PrefKey.collapsed + "." + deviceKey)

        trafficLightGroup.resetHover()
        collapseButton.resetHover()
        hoveredEdge = nil

        let targetWidth = collapsed ? Metrics.collapsedWidth : effectiveExpandedWidth()
        let targetHeight = collapsed ? Metrics.collapsedHeight : Metrics.expandedHeight
        let targetRadius = targetHeight / 2

        if !collapsed {
            updateTitleVisibility(forWidth: targetWidth)
        }

        if !animated {
            capsuleWidthConstraint.constant = targetWidth
            capsuleHeightConstraint.constant = targetHeight
            glassView.layer?.cornerRadius = targetRadius
            tintOverlay.layer?.cornerRadius = targetRadius
            expandedContentView.isHidden = collapsed
            expandedContentView.alphaValue = collapsed ? 0 : 1
            collapsedHandleView.isHidden = !collapsed
            collapsedHandleView.alphaValue = collapsed ? 1 : 0
            updateVisualStates()
            window?.invalidateCursorRects(for: self)
            return
        }

        collapseAnimationGeneration &+= 1
        let gen = collapseAnimationGeneration

        expandedContentView.isHidden = false
        collapsedHandleView.isHidden = false

        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.20
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            context.allowsImplicitAnimation = true

            capsuleWidthConstraint.animator().constant = targetWidth
            capsuleHeightConstraint.animator().constant = targetHeight
            expandedContentView.animator().alphaValue = collapsed ? 0 : 1
            collapsedHandleView.animator().alphaValue = collapsed ? 1 : 0
            capsuleHost.animator().alphaValue = targetHostAlpha()
            glassView.layer?.cornerRadius = targetRadius
            tintOverlay.layer?.cornerRadius = targetRadius
            layoutSubtreeIfNeeded()
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.collapseAnimationGeneration == gen else { return }
                self.expandedContentView.isHidden = collapsed
                self.collapsedHandleView.isHidden = !collapsed
                self.syncCapsuleHover()
                self.updateVisualStates()
                self.window?.invalidateCursorRects(for: self)
            }
        })
    }

    private func applyExpandedWidth(_ width: CGFloat, animated: Bool) {
        let clamped = clampedExpandedWidth(width)
        updateTitleVisibility(forWidth: clamped)

        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                context.allowsImplicitAnimation = true
                capsuleWidthConstraint.animator().constant = clamped
                layoutSubtreeIfNeeded()
            }
        } else {
            capsuleWidthConstraint.constant = clamped
            layoutSubtreeIfNeeded()
        }
        window?.invalidateCursorRects(for: self)
    }

    private func updateTitleVisibility(forWidth width: CGFloat) {
        let shouldHide = titleText.isEmpty || width < Metrics.titleRevealWidth
        if titleLabel.isHidden != shouldHide {
            titleLabel.isHidden = shouldHide
        }
    }

    private func currentMaxExpandedWidth() -> CGFloat {
        guard bounds.width > 0 else { return Metrics.maxExpandedWidth }
        return max(Metrics.minExpandedWidth, min(Metrics.maxExpandedWidth, bounds.width - 16))
    }

    private func clampedExpandedWidth(_ width: CGFloat) -> CGFloat {
        min(max(width, Metrics.minExpandedWidth), currentMaxExpandedWidth())
    }

    private func effectiveExpandedWidth() -> CGFloat {
        clampedExpandedWidth(preferredExpandedWidth)
    }

    private func collapsedHitRect() -> NSRect {
        var hitRect = capsuleHost.frame.insetBy(dx: -4, dy: -4)
        // Non-flipped view: top edge is bounds.maxY; keep top 5pt clear for window resizing.
        let maxAllowedY = bounds.maxY - 5
        if hitRect.maxY > maxAllowedY {
            hitRect.size.height = max(0, maxAllowedY - hitRect.minY)
        }
        return hitRect
    }

    private func resizeEdge(at localPoint: NSPoint) -> ResizeEdge? {
        guard !isCollapsed, capsuleHost.frame.contains(localPoint) else { return nil }
        let frame = capsuleHost.frame
        if localPoint.x <= frame.minX + Metrics.edgeZoneWidth {
            return .left
        }
        if localPoint.x >= frame.maxX - Metrics.edgeZoneWidth {
            return .right
        }
        return nil
    }

    private func resizeEdge(atHostPoint hostPoint: NSPoint) -> ResizeEdge? {
        guard !isCollapsed, capsuleHost.bounds.contains(hostPoint) else { return nil }
        if hostPoint.x <= Metrics.edgeZoneWidth {
            return .left
        }
        if hostPoint.x >= capsuleHost.bounds.width - Metrics.edgeZoneWidth {
            return .right
        }
        return nil
    }

    private func syncCapsuleHover() {
        guard let window, !capsuleHost.isHidden, !shouldSuppress() else {
            isCapsuleHovered = false
            hoveredEdge = nil
            return
        }
        let hostPoint = capsuleHost.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        isCapsuleHovered = capsuleHost.bounds.contains(hostPoint)
        hoveredEdge = isCapsuleHovered ? resizeEdge(atHostPoint: hostPoint) : nil
    }

    private func targetHostAlpha() -> CGFloat {
        if isCapsuleHovered || isResizingEdge != nil {
            return 1.0
        }
        return isCollapsed ? 0.65 : 0.88
    }

    private func updateVisualStates() {
        capsuleHost.alphaValue = targetHostAlpha()
        applyCapsuleTitle()

        let barAlpha: CGFloat = (isCapsuleHovered || isResizingEdge != nil) ? 0.95 : 0.72
        collapsedBar.layer?.backgroundColor = NSColor.white.withAlphaComponent(barAlpha).cgColor

        gripDotsView.isHighlighted = isCapsuleHovered || isResizingEdge != nil

        let leftActive = (isResizingEdge == .left) || (isResizingEdge == nil && hoveredEdge == .left)
        let rightActive = (isResizingEdge == .right) || (isResizingEdge == nil && hoveredEdge == .right)
        let idleIndicatorAlpha: CGFloat = isCapsuleHovered ? 0.32 : 0.0

        leftResizeIndicator.alphaValue = leftActive ? 0.85 : idleIndicatorAlpha
        rightResizeIndicator.alphaValue = rightActive ? 0.85 : idleIndicatorAlpha
    }
}

// MARK: - Supporting Views

private final class CapsuleHostView: NSView {
    private var trackingArea: NSTrackingArea?
    var onHoverChanged: ((Bool) -> Void)?
    var onMouseMoved: ((NSPoint) -> Void)?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        trackingArea = area
        if let window {
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            onHoverChanged?(bounds.contains(point))
        }
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
        onMouseMoved?(convert(event.locationInWindow, from: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        onMouseMoved?(convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
    }
}

private final class DragDotsView: NSView {
    var isHighlighted = false {
        didSet {
            if oldValue != isHighlighted {
                needsDisplay = true
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let alpha: CGFloat = isHighlighted ? 0.85 : 0.48
        NSColor.white.withAlphaComponent(alpha).setFill()

        let dotSize: CGFloat = 2
        let colSpacing: CGFloat = 4
        let rowSpacing: CGFloat = 4
        let totalW: CGFloat = dotSize * 3 + (colSpacing - dotSize) * 2
        let totalH: CGFloat = dotSize * 2 + (rowSpacing - dotSize)
        let startX = (bounds.width - totalW) / 2
        let startY = (bounds.height - totalH) / 2

        for row in 0..<2 {
            for col in 0..<3 {
                let rect = NSRect(
                    x: startX + CGFloat(col) * colSpacing,
                    y: startY + CGFloat(row) * rowSpacing,
                    width: dotSize,
                    height: dotSize
                )
                NSBezierPath(ovalIn: rect).fill()
            }
        }
    }
}

private final class TrafficLightGroupView: NSStackView {
    let closeButton: TrafficLightButton
    let minimizeButton: TrafficLightButton
    let fullScreenButton: TrafficLightButton

    var buttons: [TrafficLightButton] {
        [closeButton, minimizeButton, fullScreenButton]
    }

    var isWindowActive = true {
        didSet { updateAllButtons() }
    }

    var isFullScreen = false {
        didSet {
            minimizeButton.isEnabled = !isFullScreen
            let symbol = isFullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
            let label = isFullScreen ? "退出全屏" : "切换全屏"
            fullScreenButton.setSymbol(symbol, label: label)
            updateAllButtons()
        }
    }

    private var isGroupHovered = false {
        didSet {
            if oldValue != isGroupHovered {
                updateAllButtons()
            }
        }
    }

    private var trackingArea: NSTrackingArea?

    init(window: NSWindow) {
        closeButton = TrafficLightButton(
            fillColor: NSColor(srgbRed: 255.0 / 255.0, green: 95.0 / 255.0, blue: 87.0 / 255.0, alpha: 1),
            borderColor: NSColor(srgbRed: 224.0 / 255.0, green: 68.0 / 255.0, blue: 62.0 / 255.0, alpha: 0.72),
            glyphTint: NSColor(srgbRed: 77.0 / 255.0, green: 0, blue: 0, alpha: 0.85),
            symbolName: "xmark",
            accessibilityLabel: "关闭投屏窗口",
            target: window,
            action: #selector(NSWindow.performClose(_:))
        )
        minimizeButton = TrafficLightButton(
            fillColor: NSColor(srgbRed: 254.0 / 255.0, green: 188.0 / 255.0, blue: 46.0 / 255.0, alpha: 1),
            borderColor: NSColor(srgbRed: 216.0 / 255.0, green: 152.0 / 255.0, blue: 24.0 / 255.0, alpha: 0.72),
            glyphTint: NSColor(srgbRed: 110.0 / 255.0, green: 62.0 / 255.0, blue: 0, alpha: 0.85),
            symbolName: "minus",
            accessibilityLabel: "最小化",
            target: window,
            action: #selector(NSWindow.miniaturize(_:))
        )
        fullScreenButton = TrafficLightButton(
            fillColor: NSColor(srgbRed: 40.0 / 255.0, green: 200.0 / 255.0, blue: 64.0 / 255.0, alpha: 1),
            borderColor: NSColor(srgbRed: 26.0 / 255.0, green: 168.0 / 255.0, blue: 44.0 / 255.0, alpha: 0.72),
            glyphTint: NSColor(srgbRed: 0, green: 72.0 / 255.0, blue: 12.0 / 255.0, alpha: 0.85),
            symbolName: "arrow.up.left.and.arrow.down.right",
            accessibilityLabel: "切换全屏",
            target: window,
            action: #selector(NSWindow.toggleFullScreen(_:))
        )

        super.init(frame: .zero)

        orientation = .horizontal
        alignment = .centerY
        spacing = 7

        var constraints: [NSLayoutConstraint] = []
        for button in [closeButton, minimizeButton, fullScreenButton] {
            button.translatesAutoresizingMaskIntoConstraints = false
            addArrangedSubview(button)
            constraints.append(contentsOf: [
                button.widthAnchor.constraint(equalToConstant: 12),
                button.heightAnchor.constraint(equalToConstant: 12)
            ])
        }
        NSLayoutConstraint.activate(constraints)
        updateAllButtons()
    }

    required init?(coder: NSCoder) { nil }

    func resetHover() {
        isGroupHovered = false
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        trackingArea = area
        if let window {
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            isGroupHovered = !isHiddenOrHasHiddenAncestor && bounds.contains(point)
        }
    }

    override func mouseEntered(with event: NSEvent) {
        isGroupHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isGroupHovered = false
    }

    private func updateAllButtons() {
        for button in [closeButton, minimizeButton, fullScreenButton] {
            button.updateVisualState(isWindowActive: isWindowActive, isGroupHovered: isGroupHovered)
        }
    }
}

private final class TrafficLightButton: NSButton {
    private let activeFillColor: NSColor
    private let activeBorderColor: NSColor
    private let glyphTint: NSColor
    private let glyphView = NSImageView()

    init(
        fillColor: NSColor,
        borderColor: NSColor,
        glyphTint: NSColor,
        symbolName: String,
        accessibilityLabel: String,
        target: AnyObject?,
        action: Selector
    ) {
        self.activeFillColor = fillColor
        self.activeBorderColor = borderColor
        self.glyphTint = glyphTint
        super.init(frame: .zero)

        self.target = target
        self.action = action
        title = ""
        isBordered = false
        imagePosition = .noImage
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5

        glyphView.translatesAutoresizingMaskIntoConstraints = false
        glyphView.imageScaling = .scaleProportionallyDown
        glyphView.contentTintColor = glyphTint
        addSubview(glyphView)

        NSLayoutConstraint.activate([
            glyphView.centerXAnchor.constraint(equalTo: centerXAnchor),
            glyphView.centerYAnchor.constraint(equalTo: centerYAnchor),
            glyphView.widthAnchor.constraint(equalToConstant: 8),
            glyphView.heightAnchor.constraint(equalToConstant: 8)
        ])

        setSymbol(symbolName, label: accessibilityLabel)
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setSymbol(_ symbolName: String, label: String) {
        glyphView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: 7, weight: .bold))
        glyphView.contentTintColor = glyphTint
        toolTip = label
        setAccessibilityLabel(label)
    }

    func updateVisualState(isWindowActive: Bool, isGroupHovered: Bool) {
        if !isEnabled {
            alphaValue = 0.35
            layer?.backgroundColor = NSColor.white.withAlphaComponent(0.24).cgColor
            layer?.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor
            glyphView.isHidden = true
            return
        }

        alphaValue = 1.0
        let showColor = isWindowActive || isGroupHovered
        layer?.backgroundColor = showColor
            ? activeFillColor.cgColor
            : NSColor.white.withAlphaComponent(0.24).cgColor
        layer?.borderColor = showColor
            ? activeBorderColor.cgColor
            : NSColor.white.withAlphaComponent(0.12).cgColor
        glyphView.isHidden = !isGroupHovered
    }
}

private final class CapsuleIconButton: NSButton {
    private var trackingArea: NSTrackingArea?
    private var isHovered = false

    init(
        symbolName: String,
        pointSize: CGFloat,
        weight: NSFont.Weight,
        accessibilityLabel: String
    ) {
        super.init(frame: .zero)
        isBordered = false
        imagePosition = .imageOnly
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        image = NSImage(systemSymbolName: symbolName, accessibilityDescription: accessibilityLabel)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: weight))
        toolTip = accessibilityLabel
        setAccessibilityLabel(accessibilityLabel)
        updateAppearance()
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func resetHover() {
        guard isHovered else { return }
        isHovered = false
        updateAppearance()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        trackingArea = area
        if let window {
            let local = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            isHovered = !isHiddenOrHasHiddenAncestor && bounds.contains(local)
            updateAppearance()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateAppearance()
    }

    private func updateAppearance() {
        contentTintColor = isHovered ? .white : NSColor.white.withAlphaComponent(0.72)
        layer?.backgroundColor = isHovered
            ? NSColor.white.withAlphaComponent(0.16).cgColor
            : NSColor.clear.cgColor
    }
}
