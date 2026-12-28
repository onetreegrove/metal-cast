import AppKit
import SwiftUI

// MARK: - Alert Specification (Scheme A · Precision Card)

enum MCAlertTone: Equatable {
    case accent
    case warning
    case danger
    case neutral

    var foreground: Color {
        switch self {
        case .accent: return MCTheme.accent
        case .warning: return MCTheme.warning
        case .danger: return MCTheme.danger
        case .neutral: return MCTheme.textSecondary
        }
    }

    var softBackground: Color {
        switch self {
        case .accent: return MCTheme.accentSoft
        case .warning: return MCTheme.warningSoft
        case .danger: return MCTheme.dangerSoft
        case .neutral: return MCTheme.controlWell
        }
    }

    var softBorder: Color {
        switch self {
        case .accent: return MCTheme.accentBorder
        case .warning: return MCTheme.warning.opacity(0.28)
        case .danger: return MCTheme.danger.opacity(0.30)
        case .neutral: return MCTheme.border
        }
    }

    var calloutText: Color {
        switch self {
        case .accent: return MCTheme.textPrimary
        case .warning: return MCTheme.warning
        case .danger: return MCTheme.danger
        case .neutral: return MCTheme.textSecondary
        }
    }

    var defaultSymbol: String {
        switch self {
        case .accent: return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .danger: return "exclamationmark.octagon.fill"
        case .neutral: return "questionmark.circle.fill"
        }
    }
}

struct MCAlertDetailRow: Identifiable, Equatable {
    let id: String
    let label: String
    let value: String
    let tag: String?
    let monospaced: Bool

    init(
        label: String,
        value: String,
        tag: String? = nil,
        monospaced: Bool = false
    ) {
        self.id = "\(label)|\(value)|\(tag ?? "")"
        self.label = label
        self.value = value
        self.tag = tag
        self.monospaced = monospaced
    }
}

struct MCAlertCallout: Equatable {
    let tone: MCAlertTone
    let text: String
    let symbol: String?

    init(tone: MCAlertTone, text: String, symbol: String? = nil) {
        self.tone = tone
        self.text = text
        self.symbol = symbol
    }

    var resolvedSymbol: String {
        if let symbol { return symbol }
        switch tone {
        case .warning: return "exclamationmark.triangle.fill"
        case .danger: return "exclamationmark.circle.fill"
        case .accent: return "info.circle.fill"
        case .neutral: return "info.circle"
        }
    }
}

struct MCAlertInput: Equatable {
    let label: String?
    let initialValue: String
    let placeholder: String
    let maxLength: Int?

    init(
        label: String? = nil,
        initialValue: String = "",
        placeholder: String = "",
        maxLength: Int? = nil
    ) {
        self.label = label
        self.initialValue = initialValue
        self.placeholder = placeholder
        self.maxLength = maxLength
    }
}

struct MCAlertAction: Identifiable, Equatable {
    enum Role: Equatable {
        case primary
        case secondary
        case destructive
        case destructiveOutline
        case cancel
    }

    enum Placement: Equatable {
        case trailing
        case leading
    }

    let id: Int
    let title: String
    let role: Role
    let isDefault: Bool
    let isCancel: Bool
    let placement: Placement

    init(
        id: Int,
        title: String,
        role: Role,
        isDefault: Bool = false,
        isCancel: Bool = false,
        placement: Placement = .trailing
    ) {
        self.id = id
        self.title = title
        self.role = role
        // Safety rule: destructive actions never accept accidental Return.
        self.isDefault = (role == .destructive || role == .destructiveOutline) ? false : isDefault
        self.isCancel = isCancel
        self.placement = placement
    }

    var buttonVariant: MCButtonStyle.Variant {
        switch role {
        case .primary: return .primary
        case .secondary, .cancel: return .secondary
        case .destructive: return .destructive
        case .destructiveOutline: return .destructiveOutline
        }
    }
}

struct MCAlertSpec {
    static let defaultWidth: CGFloat = 420
    static let expandedWidth: CGFloat = 460

    let title: String
    let subtitle: String?
    let subtitleMonospaced: Bool
    let symbol: String
    let tone: MCAlertTone
    let details: [MCAlertDetailRow]
    let detailLines: [String]
    let message: String?
    let callout: MCAlertCallout?
    let input: MCAlertInput?
    let accessoryView: NSView?
    let actions: [MCAlertAction]
    let width: CGFloat

    init(
        title: String,
        subtitle: String? = nil,
        subtitleMonospaced: Bool = false,
        symbol: String? = nil,
        tone: MCAlertTone = .accent,
        details: [MCAlertDetailRow] = [],
        detailLines: [String] = [],
        message: String? = nil,
        callout: MCAlertCallout? = nil,
        input: MCAlertInput? = nil,
        accessoryView: NSView? = nil,
        actions: [MCAlertAction],
        width: CGFloat? = nil
    ) {
        self.title = title
        self.subtitle = subtitle
        self.subtitleMonospaced = subtitleMonospaced
        self.symbol = symbol ?? tone.defaultSymbol
        self.tone = tone
        self.details = details
        self.detailLines = detailLines
        self.message = message
        self.callout = callout
        self.input = input
        self.accessoryView = accessoryView
        self.actions = actions
        self.width = width ?? (detailLines.isEmpty && accessoryView == nil ? Self.defaultWidth : Self.expandedWidth)
    }

    var defaultAction: MCAlertAction? {
        actions.first(where: \.isDefault)
    }

    var cancelAction: MCAlertAction? {
        actions.first(where: \.isCancel) ?? (actions.count == 1 ? actions.first : nil)
    }

    var leadingActions: [MCAlertAction] {
        actions.filter { $0.placement == .leading }
    }

    var trailingActions: [MCAlertAction] {
        actions.filter { $0.placement == .trailing }
    }

    var shortcutHint: String? {
        guard leadingActions.isEmpty else { return nil }
        let hasCancel = cancelAction != nil && actions.count > 1
        let hasDefault = defaultAction != nil
        switch (hasCancel, hasDefault) {
        case (true, true): return "Esc 取消 · ↵ 确认"
        case (true, false): return "Esc 取消"
        case (false, true): return "↵ 确认"
        case (false, false): return nil
        }
    }
}

// MARK: - Precision Card Dialog View

@MainActor
final class MCAlertInputState: ObservableObject {
    @Published var text: String

    init(_ initial: String) {
        self.text = initial
    }
}

struct MCAlertDialogView: View {
    let spec: MCAlertSpec
    @ObservedObject var inputState: MCAlertInputState
    let onSelect: (Int) -> Void

    private var canDismissViaCloseButton: Bool {
        spec.cancelAction != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if hasBodyContent {
                bodySection
            }
            footer
        }
        .frame(width: spec.width)
        .foregroundStyle(MCTheme.textPrimary)
        .background(MCTheme.windowBackground)
        .clipShape(RoundedRectangle(cornerRadius: MCRadius.dialog, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: MCRadius.dialog, style: .continuous)
                .strokeBorder(MCTheme.borderStrong, lineWidth: 1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MCRadius.dialog, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.08), Color.clear],
                        startPoint: .top,
                        endPoint: .center
                    ),
                    lineWidth: 1
                )
                .allowsHitTesting(false)
        )
    }

    private var hasBodyContent: Bool {
        !spec.details.isEmpty
            || !spec.detailLines.isEmpty
            || spec.input != nil
            || spec.accessoryView != nil
            || (spec.message?.isEmpty == false)
            || spec.callout != nil
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(spec.tone.softBackground)
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(spec.tone.softBorder, lineWidth: 1)
                Image(systemName: spec.symbol)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(spec.tone.foreground)
            }
            .frame(width: 36, height: 36)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(spec.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(MCTheme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)

                if let subtitle = spec.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(
                            spec.subtitleMonospaced
                                ? .system(size: 12, weight: .regular, design: .monospaced)
                                : .system(size: 12)
                        )
                        .foregroundStyle(MCTheme.textSecondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(subtitle)
                }
            }
            .padding(.top, 1)
            .frame(maxWidth: .infinity, alignment: .leading)

            if canDismissViaCloseButton, let cancel = spec.cancelAction {
                Button {
                    onSelect(cancel.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(MCButtonStyle(.ghost, iconOnly: true))
                .accessibilityLabel("关闭")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, hasBodyContent ? 12 : 16)
    }

    private var bodySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !spec.details.isEmpty {
                detailsWell
            }

            if !spec.detailLines.isEmpty {
                detailLinesBox
            }

            if let input = spec.input {
                inputField(input)
            }

            if let accessory = spec.accessoryView {
                MCAlertAccessoryWrapper(view: accessory)
                    .frame(
                        maxWidth: .infinity,
                        minHeight: max(24, accessory.frame.height),
                        maxHeight: min(260, max(24, accessory.frame.height))
                    )
            }

            if let message = spec.message, !message.isEmpty {
                Text(message)
                    .font(.system(size: 12.5))
                    .foregroundStyle(MCTheme.textSecondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            if let callout = spec.callout {
                calloutBanner(callout)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
    }

    private var detailsWell: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(spec.details) { row in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(row.label)
                        .font(.system(size: 12))
                        .foregroundStyle(MCTheme.textTertiary)
                        .fixedSize(horizontal: true, vertical: false)

                    Spacer(minLength: 8)

                    HStack(spacing: 6) {
                        Text(row.value)
                            .font(
                                row.monospaced
                                    ? .system(size: 12, weight: .regular, design: .monospaced)
                                    : .system(size: 12, weight: .medium)
                            )
                            .foregroundStyle(row.monospaced ? MCTheme.textSecondary : MCTheme.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(row.value)

                        if let tag = row.tag, !tag.isEmpty {
                            Text(tag)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(MCTheme.textSecondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(MCTheme.cardSurface)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .strokeBorder(MCTheme.border, lineWidth: 1)
                                )
                                .fixedSize()
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(MCTheme.controlWell)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(MCTheme.borderSubtle, lineWidth: 1)
        )
    }

    private var detailLinesBox: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(spec.detailLines.enumerated()), id: \.offset) { idx, entry in
                    if idx > 0 {
                        Rectangle().fill(MCTheme.borderSubtle).frame(height: 1)
                    }
                    Text(entry)
                        .font(.system(size: 12))
                        .foregroundStyle(MCTheme.textSecondary)
                        .lineSpacing(2.5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(11)
        }
        .frame(maxWidth: .infinity)
        .frame(height: min(210, CGFloat(max(1, spec.detailLines.count)) * 56 + 16))
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(MCTheme.controlWell)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(MCTheme.borderSubtle, lineWidth: 1)
        )
    }

    private func inputField(_ config: MCAlertInput) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let label = config.label, !label.isEmpty {
                Text(label)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(MCTheme.textSecondary)
            }
            MCAlertTextField(
                text: $inputState.text,
                placeholder: config.placeholder,
                maxLength: config.maxLength,
                onSubmit: {
                    if let primary = spec.defaultAction {
                        onSelect(primary.id)
                    }
                },
                onCancel: {
                    if let cancel = spec.cancelAction {
                        onSelect(cancel.id)
                    }
                }
            )
            .frame(height: 32)
            .padding(.horizontal, 10)
            .background(
                RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                    .fill(MCTheme.cardSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                    .strokeBorder(MCTheme.accentBorder, lineWidth: 1)
            )
            .shadow(color: MCTheme.accentSoft.opacity(0.65), radius: 3, x: 0, y: 0)
        }
    }

    private func calloutBanner(_ callout: MCAlertCallout) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: callout.resolvedSymbol)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(callout.tone.foreground)
                .padding(.top, 1.5)
                .accessibilityHidden(true)

            Text(callout.text)
                .font(.system(size: 12))
                .foregroundStyle(callout.tone.calloutText)
                .lineSpacing(2.5)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                .fill(callout.tone.softBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                .strokeBorder(callout.tone.softBorder, lineWidth: 1)
        )
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Rectangle().fill(MCTheme.border).frame(height: 1)
            HStack(spacing: 8) {
                if !spec.leadingActions.isEmpty {
                    ForEach(spec.leadingActions) { action in
                        actionButton(action)
                    }
                } else if let hint = spec.shortcutHint {
                    Text(hint)
                        .font(.system(size: 11.5))
                        .foregroundStyle(MCTheme.textTertiary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                HStack(spacing: 8) {
                    ForEach(spec.trailingActions) { action in
                        actionButton(action)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .background(MCTheme.cardSubtle)
        }
    }

    private func actionButton(_ action: MCAlertAction) -> some View {
        Button {
            onSelect(action.id)
        } label: {
            Text(action.title)
                .frame(minWidth: action.role == .primary || action.role == .destructive ? 52 : 44)
        }
        .buttonStyle(MCButtonStyle(action.buttonVariant))
    }
}

// MARK: - AppKit Text Field & Accessory Bridges

private struct MCAlertTextField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let maxLength: Int?
    let onSubmit: () -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 12.5)
        field.textColor = NSColor(MCTheme.textPrimary)
        field.placeholderString = placeholder
        field.stringValue = text
        field.lineBreakMode = .byTruncatingTail
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = context.coordinator
        context.coordinator.textField = field
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        nsView.placeholderString = placeholder
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: MCAlertTextField
        weak var textField: NSTextField?

        init(_ parent: MCAlertTextField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            var value = field.stringValue
            if let limit = parent.maxLength, value.count > limit {
                value = String(value.prefix(limit))
                field.stringValue = value
            }
            parent.text = value
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if textView.hasMarkedText() {
                return false
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                parent.onSubmit()
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                parent.onCancel()
                return true
            }
            return false
        }
    }
}

private struct MCAlertAccessoryWrapper: NSViewRepresentable {
    let view: NSView

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        view.removeFromSuperview()
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            view.topAnchor.constraint(equalTo: container.topAnchor),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

// MARK: - Modal Panel & Presenter

final class MCAlertPanel: NSPanel {
    let spec: MCAlertSpec
    let inputState: MCAlertInputState
    private let onSelectAction: (Int) -> Void

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(spec: MCAlertSpec, onSelect: @escaping (Int) -> Void) {
        self.spec = spec
        self.inputState = MCAlertInputState(spec.input?.initialValue ?? "")
        self.onSelectAction = onSelect
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: spec.width, height: 180),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isRestorable = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        acceptsMouseMovedEvents = true
        isMovableByWindowBackground = true
        level = .modalPanel
        appearance = AppAppearanceManager.shared.mode.nsAppearance

        let root = MCAlertDialogView(spec: spec, inputState: inputState, onSelect: onSelect)
        let host = NSHostingView(rootView: root)
        contentView = host
        host.layoutSubtreeIfNeeded()
        let fitted = host.fittingSize
        let maxHeight = (NSScreen.main?.visibleFrame.height ?? 800) - 96
        setContentSize(NSSize(width: spec.width, height: min(max(fitted.height, 120), maxHeight)))
    }

    func focusInputIfNeeded() {
        guard spec.input != nil, let root = contentView else { return }
        if let field = Self.findTextField(in: root) {
            makeFirstResponder(field)
            field.currentEditor()?.selectAll(nil)
        }
    }

    private static func findTextField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable {
            return field
        }
        for subview in view.subviews {
            if let found = findTextField(in: subview) {
                return found
            }
        }
        return nil
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            let hasMarkedText = (firstResponder as? NSTextView)?.hasMarkedText() == true
            if !hasMarkedText {
                let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                if event.keyCode == 53, modifiers.isEmpty, let cancel = spec.cancelAction {
                    onSelectAction(cancel.id)
                    return
                }
                if (event.keyCode == 36 || event.keyCode == 76), modifiers.isEmpty {
                    if let primary = spec.defaultAction {
                        onSelectAction(primary.id)
                        return
                    }
                    // Consume Return on destructive dialogs so nothing triggers accidentally.
                    return
                }
            }
        }
        super.sendEvent(event)
    }

    func position(relativeTo parent: NSWindow?) {
        let screenFrame = (parent?.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        var origin: NSPoint
        if let parent, parent.isVisible {
            origin = NSPoint(
                x: parent.frame.midX - frame.width / 2,
                y: parent.frame.midY - frame.height / 2 + 12
            )
        } else {
            origin = NSPoint(
                x: screenFrame.midX - frame.width / 2,
                y: screenFrame.midY - frame.height / 2 + 24
            )
        }
        origin.x = min(max(origin.x, screenFrame.minX + 16), max(screenFrame.minX + 16, screenFrame.maxX - frame.width - 16))
        origin.y = min(max(origin.y, screenFrame.minY + 16), max(screenFrame.minY + 16, screenFrame.maxY - frame.height - 16))
        setFrameOrigin(origin)
    }
}

private final class MCAlertScrimView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        autoresizingMask = [.width, .height]
        updateScrimColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateScrimColor()
    }

    private func updateScrimColor() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.backgroundColor = isDark
            ? NSColor(srgbRed: 9.0 / 255.0, green: 11.0 / 255.0, blue: 16.0 / 255.0, alpha: 0.50).cgColor
            : NSColor(srgbRed: 15.0 / 255.0, green: 23.0 / 255.0, blue: 42.0 / 255.0, alpha: 0.22).cgColor
    }
}

@MainActor
enum MCAlertPresenter {
    static func run(_ spec: MCAlertSpec) -> (actionID: Int, inputText: String) {
        let fallbackCancel = spec.cancelAction?.id ?? spec.actions.last?.id ?? 0
        var chosenID = fallbackCancel
        var resolved = false

        let panel = MCAlertPanel(spec: spec) { actionID in
            guard !resolved else { return }
            resolved = true
            chosenID = actionID
            NSApp.stopModal()
        }

        let parent = preferredParentWindow()
        if AppAppearanceManager.shared.mode == .system, let parent {
            panel.appearance = parent.effectiveAppearance
        }
        panel.position(relativeTo: parent)

        let scrim = attachScrim(to: parent, panelSize: panel.frame.size)
        defer {
            removeScrim(scrim)
            panel.orderOut(nil)
            if let parent, parent.isVisible {
                parent.makeKey()
            }
        }

        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }

        DispatchQueue.main.async {
            panel.focusInputIfNeeded()
        }

        NSApp.runModal(for: panel)
        return (chosenID, panel.inputState.text)
    }

    private static func preferredParentWindow() -> NSWindow? {
        let candidates = [NSApp.keyWindow, NSApp.mainWindow].compactMap { $0 }
        return candidates.first { window in
            window.isVisible && !window.isMiniaturized && window.frame.width >= 300 && window.frame.height >= 200
        }
    }

    private static func attachScrim(to parent: NSWindow?, panelSize: NSSize) -> NSView? {
        guard let parent,
              let contentView = parent.contentView,
              parent.frame.width >= panelSize.width + 24,
              parent.frame.height >= panelSize.height + 24 else {
            return nil
        }
        let scrim = MCAlertScrimView(frame: contentView.bounds)
        scrim.alphaValue = 0
        contentView.addSubview(scrim, positioned: .above, relativeTo: nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            scrim.animator().alphaValue = 1
        }
        return scrim
    }

    private static func removeScrim(_ scrim: NSView?) {
        scrim?.removeFromSuperview()
    }
}
