import AppKit
import SwiftUI

public enum MCRadius {
    static let dialog: CGFloat = 14
    public static let card: CGFloat = 11
    public static let control: CGFloat = 8
    public static let small: CGFloat = 6
    public static let badge: CGFloat = 999
}

public enum MCTheme {
    private static func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> NSColor {
        NSColor(srgbRed: r / 255.0, green: g / 255.0, blue: b / 255.0, alpha: a)
    }

    private static func adaptive(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }

    private static func color(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: adaptive(light: light, dark: dark))
    }

    // MARK: - Surfaces

    public static let windowBackground = color(light: rgba(246, 247, 250), dark: rgba(26, 29, 37))
    public static let sidebarBackground = color(light: rgba(241, 243, 247), dark: rgba(20, 22, 29))
    public static let cardSurface = color(light: rgba(255, 255, 255), dark: rgba(34, 38, 49))
    public static let cardSubtle = color(light: rgba(245, 247, 250), dark: rgba(28, 31, 41))
    public static let controlWell = color(light: rgba(235, 239, 245), dark: rgba(21, 24, 33))
    public static let hoverFill = color(
        light: NSColor(srgbRed: 15.0 / 255.0, green: 23.0 / 255.0, blue: 42.0 / 255.0, alpha: 0.045),
        dark: NSColor(white: 1.0, alpha: 0.065)
    )

    // MARK: - Borders

    public static let border = color(
        light: rgba(220, 225, 234),
        dark: rgba(50, 56, 71)
    )
    public static let borderSubtle = color(
        light: rgba(232, 236, 243),
        dark: rgba(42, 48, 62)
    )
    public static let borderStrong = color(
        light: rgba(207, 214, 227),
        dark: rgba(62, 70, 88)
    )
    public static let accentBorder = color(
        light: rgba(194, 220, 251),
        dark: rgba(43, 90, 150)
    )

    // MARK: - Typography

    public static let textPrimary = color(light: rgba(20, 23, 31), dark: rgba(243, 245, 249))
    public static let textSecondary = color(light: rgba(82, 91, 108), dark: rgba(178, 186, 201))
    public static let textTertiary = color(light: rgba(114, 124, 143), dark: rgba(138, 148, 168))

    // MARK: - Semantic Tints

    public static let accent = color(light: rgba(0, 87, 184), dark: rgba(107, 180, 255))
    public static let accentHover = color(light: rgba(0, 83, 179), dark: rgba(26, 134, 245))
    public static let accentSoft = color(light: rgba(232, 242, 255), dark: rgba(25, 48, 80))
    public static let accentButton = color(light: rgba(0, 104, 214), dark: rgba(11, 116, 229))

    public static let success = color(light: rgba(22, 121, 64), dark: rgba(74, 222, 128))
    public static let successSoft = color(light: rgba(230, 245, 236), dark: rgba(20, 48, 32))

    public static let warning = color(light: rgba(159, 79, 0), dark: rgba(255, 179, 64))
    public static let warningSoft = color(light: rgba(255, 247, 235), dark: rgba(54, 38, 16))

    public static let danger = color(light: rgba(196, 30, 42), dark: rgba(255, 107, 99))
    public static let dangerSoft = color(light: rgba(253, 236, 238), dark: rgba(58, 25, 30))

    // MARK: - AppKit Border Token

    public static let nsDockBorder = adaptive(
        light: NSColor(srgbRed: 15.0 / 255.0, green: 23.0 / 255.0, blue: 42.0 / 255.0, alpha: 0.12),
        dark: NSColor(white: 1.0, alpha: 0.12)
    )
}

@MainActor
public final class AppAppearanceManager: ObservableObject {
    public static let shared = AppAppearanceManager()

    private let defaults: UserDefaults
    private let key = "MetalCast.Pref.appearanceMode"

    @Published public var mode: AppAppearanceMode {
        didSet {
            guard oldValue != mode else { return }
            defaults.set(mode.rawValue, forKey: key)
            applyCurrentAppearance()
        }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.string(forKey: key).flatMap(AppAppearanceMode.init(rawValue:)) ?? .system
        self.mode = stored
    }

    public func applyCurrentAppearance() {
        guard let app = NSApp else { return }
        app.appearance = mode.nsAppearance
        for window in app.windows {
            window.appearance = mode.nsAppearance
        }
    }
}

/// Obsidian Titanium dual-frame brand mark matching Resources/AppIcon.
public struct MCBrandMark: View {
    private let size: CGFloat

    public init(size: CGFloat = 30) {
        self.size = size
    }

    public var body: some View {
        let scale = size / 32.0
        ZStack {
            RoundedRectangle(cornerRadius: 8 * scale, style: .continuous)
                .fill(Color(red: 0.094, green: 0.102, blue: 0.125))
                .overlay(
                    RoundedRectangle(cornerRadius: 8 * scale, style: .continuous)
                        .strokeBorder(Color(red: 0.239, green: 0.267, blue: 0.329), lineWidth: max(0.75, scale))
                )
            RoundedRectangle(cornerRadius: 2.4 * scale, style: .continuous)
                .strokeBorder(Color(red: 0.549, green: 0.584, blue: 0.639), lineWidth: max(1.4, 2 * scale))
                .frame(width: 12 * scale, height: 9 * scale)
                .offset(x: -3 * scale, y: -3.5 * scale)
            RoundedRectangle(cornerRadius: 2.4 * scale, style: .continuous)
                .fill(Color(red: 0.094, green: 0.102, blue: 0.125))
                .overlay(
                    RoundedRectangle(cornerRadius: 2.4 * scale, style: .continuous)
                        .strokeBorder(Color(red: 0.957, green: 0.969, blue: 0.984), lineWidth: max(1.4, 2 * scale))
                )
                .frame(width: 13 * scale, height: 10 * scale)
                .offset(x: 2.5 * scale, y: 3 * scale)
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Shared SwiftUI Primitives

struct MCDialogHeader<Badge: View, Actions: View>: View {
    let title: String
    let subtitle: String?
    let showBrandMark: Bool
    let close: () -> Void
    let closeShortcut: KeyboardShortcut?
    let closeDisabled: Bool
    @ViewBuilder let badge: () -> Badge
    @ViewBuilder let actions: () -> Actions

    init(
        title: String,
        subtitle: String? = nil,
        showBrandMark: Bool = true,
        close: @escaping () -> Void,
        closeShortcut: KeyboardShortcut? = .cancelAction,
        closeDisabled: Bool = false,
        @ViewBuilder badge: @escaping () -> Badge,
        @ViewBuilder actions: @escaping () -> Actions
    ) {
        self.title = title
        self.subtitle = subtitle
        self.showBrandMark = showBrandMark
        self.close = close
        self.closeShortcut = closeShortcut
        self.closeDisabled = closeDisabled
        self.badge = badge
        self.actions = actions
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if showBrandMark {
                    MCBrandMark(size: 24)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(title)
                            .font(.system(size: 15.5, weight: .bold))
                            .foregroundStyle(MCTheme.textPrimary)
                            .accessibilityAddTraits(.isHeader)
                        badge()
                    }
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 11.5))
                            .foregroundStyle(MCTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                actions()
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .buttonStyle(MCButtonStyle(.ghost, iconOnly: true))
                .accessibilityLabel("关闭")
                .disabled(closeDisabled)
                .keyboardShortcut(closeDisabled ? nil : closeShortcut)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .background(MCTheme.cardSurface)
            Rectangle().fill(MCTheme.border).frame(height: 1)
        }
    }
}

extension MCDialogHeader where Badge == EmptyView {
    init(
        title: String,
        subtitle: String? = nil,
        showBrandMark: Bool = true,
        close: @escaping () -> Void,
        closeShortcut: KeyboardShortcut? = .cancelAction,
        closeDisabled: Bool = false,
        @ViewBuilder actions: @escaping () -> Actions
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            showBrandMark: showBrandMark,
            close: close,
            closeShortcut: closeShortcut,
            closeDisabled: closeDisabled,
            badge: { EmptyView() },
            actions: actions
        )
    }
}

extension MCDialogHeader where Badge == EmptyView, Actions == EmptyView {
    init(
        title: String,
        subtitle: String? = nil,
        showBrandMark: Bool = true,
        close: @escaping () -> Void,
        closeShortcut: KeyboardShortcut? = .cancelAction,
        closeDisabled: Bool = false
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            showBrandMark: showBrandMark,
            close: close,
            closeShortcut: closeShortcut,
            closeDisabled: closeDisabled,
            badge: { EmptyView() },
            actions: { EmptyView() }
        )
    }
}

struct MCDialogFooter<Leading: View, Trailing: View>: View {
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing

    init(
        @ViewBuilder leading: @escaping () -> Leading,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.leading = leading
        self.trailing = trailing
    }

    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(MCTheme.border).frame(height: 1)
            HStack(spacing: 10) {
                leading()
                Spacer(minLength: 8)
                HStack(spacing: 8) {
                    trailing()
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(MCTheme.cardSubtle)
        }
    }
}

extension MCDialogFooter where Leading == EmptyView {
    init(@ViewBuilder trailing: @escaping () -> Trailing) {
        self.init(leading: { EmptyView() }, trailing: trailing)
    }
}

struct MCSheetContainer<Badge: View, HeaderActions: View, BodyContent: View, FooterLeading: View, FooterTrailing: View>: View {
    let title: String
    let subtitle: String?
    let showBrandMark: Bool
    let width: CGFloat
    let height: CGFloat?
    let bodyPadding: CGFloat
    let close: () -> Void
    let closeShortcut: KeyboardShortcut?
    let closeDisabled: Bool
    @ViewBuilder let badge: () -> Badge
    @ViewBuilder let headerActions: () -> HeaderActions
    @ViewBuilder let bodyContent: () -> BodyContent
    @ViewBuilder let footerLeading: () -> FooterLeading
    @ViewBuilder let footerTrailing: () -> FooterTrailing

    init(
        title: String,
        subtitle: String? = nil,
        showBrandMark: Bool = false,
        width: CGFloat,
        height: CGFloat? = nil,
        bodyPadding: CGFloat = 18,
        close: @escaping () -> Void,
        closeShortcut: KeyboardShortcut? = .cancelAction,
        closeDisabled: Bool = false,
        @ViewBuilder badge: @escaping () -> Badge,
        @ViewBuilder headerActions: @escaping () -> HeaderActions,
        @ViewBuilder content: @escaping () -> BodyContent,
        @ViewBuilder footerLeading: @escaping () -> FooterLeading,
        @ViewBuilder footerTrailing: @escaping () -> FooterTrailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.showBrandMark = showBrandMark
        self.width = width
        self.height = height
        self.bodyPadding = bodyPadding
        self.close = close
        self.closeShortcut = closeShortcut
        self.closeDisabled = closeDisabled
        self.badge = badge
        self.headerActions = headerActions
        self.bodyContent = content
        self.footerLeading = footerLeading
        self.footerTrailing = footerTrailing
    }

    var body: some View {
        VStack(spacing: 0) {
            MCDialogHeader(
                title: title,
                subtitle: subtitle,
                showBrandMark: showBrandMark,
                close: close,
                closeShortcut: closeShortcut,
                closeDisabled: closeDisabled,
                badge: badge,
                actions: headerActions
            )
            bodyContent()
                .padding(bodyPadding)
                .frame(maxWidth: .infinity, maxHeight: height == nil ? nil : .infinity, alignment: .topLeading)
            MCDialogFooter(leading: footerLeading, trailing: footerTrailing)
        }
        .frame(width: width, height: height)
        .foregroundStyle(MCTheme.textPrimary)
        .background(MCTheme.windowBackground)
    }
}

extension MCSheetContainer where Badge == EmptyView, HeaderActions == EmptyView {
    init(
        title: String,
        subtitle: String? = nil,
        showBrandMark: Bool = false,
        width: CGFloat,
        height: CGFloat? = nil,
        bodyPadding: CGFloat = 18,
        close: @escaping () -> Void,
        closeShortcut: KeyboardShortcut? = .cancelAction,
        closeDisabled: Bool = false,
        @ViewBuilder content: @escaping () -> BodyContent,
        @ViewBuilder footerLeading: @escaping () -> FooterLeading,
        @ViewBuilder footerTrailing: @escaping () -> FooterTrailing
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            showBrandMark: showBrandMark,
            width: width,
            height: height,
            bodyPadding: bodyPadding,
            close: close,
            closeShortcut: closeShortcut,
            closeDisabled: closeDisabled,
            badge: { EmptyView() },
            headerActions: { EmptyView() },
            content: content,
            footerLeading: footerLeading,
            footerTrailing: footerTrailing
        )
    }
}

extension MCSheetContainer where Badge == EmptyView, HeaderActions == EmptyView, FooterLeading == EmptyView {
    init(
        title: String,
        subtitle: String? = nil,
        showBrandMark: Bool = false,
        width: CGFloat,
        height: CGFloat? = nil,
        bodyPadding: CGFloat = 18,
        close: @escaping () -> Void,
        closeShortcut: KeyboardShortcut? = .cancelAction,
        closeDisabled: Bool = false,
        @ViewBuilder content: @escaping () -> BodyContent,
        @ViewBuilder footerTrailing: @escaping () -> FooterTrailing
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            showBrandMark: showBrandMark,
            width: width,
            height: height,
            bodyPadding: bodyPadding,
            close: close,
            closeShortcut: closeShortcut,
            closeDisabled: closeDisabled,
            badge: { EmptyView() },
            headerActions: { EmptyView() },
            content: content,
            footerLeading: { EmptyView() },
            footerTrailing: footerTrailing
        )
    }
}

/// Standardized Precision Card modal alert builders (Scheme A) that enforce consistent
/// MetalCast visual hierarchy, Escape cancellation, and destructive action safety.
@MainActor
enum MCAlert {
    static func makeInfoSpec(
        title: String,
        subtitle: String? = nil,
        subtitleMonospaced: Bool = false,
        symbol: String? = nil,
        tone: MCAlertTone = .accent,
        details: [MCAlertDetailRow] = [],
        message: String? = nil,
        callout: MCAlertCallout? = nil,
        buttonTitle: String = "好",
        accessoryView: NSView? = nil
    ) -> MCAlertSpec {
        MCAlertSpec(
            title: title,
            subtitle: subtitle,
            subtitleMonospaced: subtitleMonospaced,
            symbol: symbol ?? (tone == .accent ? "info.circle.fill" : tone.defaultSymbol),
            tone: tone,
            details: details,
            message: message,
            callout: callout,
            accessoryView: accessoryView,
            actions: [
                MCAlertAction(
                    id: 0,
                    title: buttonTitle,
                    role: .primary,
                    isDefault: true,
                    isCancel: true
                )
            ]
        )
    }

    static func info(
        title: String,
        subtitle: String? = nil,
        subtitleMonospaced: Bool = false,
        symbol: String? = nil,
        tone: MCAlertTone = .accent,
        details: [MCAlertDetailRow] = [],
        message: String? = nil,
        callout: MCAlertCallout? = nil,
        buttonTitle: String = "好",
        accessoryView: NSView? = nil
    ) {
        let spec = makeInfoSpec(
            title: title,
            subtitle: subtitle,
            subtitleMonospaced: subtitleMonospaced,
            symbol: symbol,
            tone: tone,
            details: details,
            message: message,
            callout: callout,
            buttonTitle: buttonTitle,
            accessoryView: accessoryView
        )
        _ = MCAlertPresenter.run(spec)
    }

    static func makeConfirmSpec(
        title: String,
        subtitle: String? = nil,
        subtitleMonospaced: Bool = false,
        symbol: String? = nil,
        tone: MCAlertTone? = nil,
        details: [MCAlertDetailRow] = [],
        detailLines: [String] = [],
        message: String? = nil,
        callout: MCAlertCallout? = nil,
        confirmTitle: String,
        cancelTitle: String = "取消",
        destructive: Bool = false,
        style: NSAlert.Style? = nil,
        accessoryView: NSView? = nil
    ) -> MCAlertSpec {
        let resolvedTone: MCAlertTone = tone ?? {
            if destructive { return .danger }
            if style == .warning || style == .critical { return .warning }
            return .accent
        }()
        let resolvedSymbol = symbol ?? (destructive ? "exclamationmark.triangle.fill" : resolvedTone.defaultSymbol)
        let actions = [
            MCAlertAction(
                id: 0,
                title: cancelTitle,
                role: .cancel,
                isDefault: false,
                isCancel: true
            ),
            MCAlertAction(
                id: 1,
                title: confirmTitle,
                role: destructive ? .destructive : .primary,
                isDefault: !destructive,
                isCancel: false
            )
        ]
        return MCAlertSpec(
            title: title,
            subtitle: subtitle,
            subtitleMonospaced: subtitleMonospaced,
            symbol: resolvedSymbol,
            tone: resolvedTone,
            details: details,
            detailLines: detailLines,
            message: message,
            callout: callout,
            accessoryView: accessoryView,
            actions: actions
        )
    }

    static func confirm(
        title: String,
        subtitle: String? = nil,
        subtitleMonospaced: Bool = false,
        symbol: String? = nil,
        tone: MCAlertTone? = nil,
        details: [MCAlertDetailRow] = [],
        detailLines: [String] = [],
        message: String? = nil,
        callout: MCAlertCallout? = nil,
        confirmTitle: String,
        cancelTitle: String = "取消",
        destructive: Bool = false,
        style: NSAlert.Style? = nil,
        accessoryView: NSView? = nil
    ) -> Bool {
        let spec = makeConfirmSpec(
            title: title,
            subtitle: subtitle,
            subtitleMonospaced: subtitleMonospaced,
            symbol: symbol,
            tone: tone,
            details: details,
            detailLines: detailLines,
            message: message,
            callout: callout,
            confirmTitle: confirmTitle,
            cancelTitle: cancelTitle,
            destructive: destructive,
            style: style,
            accessoryView: accessoryView
        )
        return MCAlertPresenter.run(spec).actionID == 1
    }

    static func makePromptSpec(
        title: String,
        subtitle: String? = nil,
        subtitleMonospaced: Bool = false,
        symbol: String = "pencil.line",
        tone: MCAlertTone = .accent,
        details: [MCAlertDetailRow] = [],
        message: String? = nil,
        input: MCAlertInput,
        confirmTitle: String = "保存",
        cancelTitle: String = "取消"
    ) -> MCAlertSpec {
        MCAlertSpec(
            title: title,
            subtitle: subtitle,
            subtitleMonospaced: subtitleMonospaced,
            symbol: symbol,
            tone: tone,
            details: details,
            message: message,
            input: input,
            actions: [
                MCAlertAction(id: 0, title: cancelTitle, role: .cancel, isDefault: false, isCancel: true),
                MCAlertAction(id: 1, title: confirmTitle, role: .primary, isDefault: true, isCancel: false)
            ]
        )
    }

    static func prompt(
        title: String,
        subtitle: String? = nil,
        subtitleMonospaced: Bool = false,
        symbol: String = "pencil.line",
        tone: MCAlertTone = .accent,
        details: [MCAlertDetailRow] = [],
        message: String? = nil,
        input: MCAlertInput,
        confirmTitle: String = "保存",
        cancelTitle: String = "取消"
    ) -> String? {
        let spec = makePromptSpec(
            title: title,
            subtitle: subtitle,
            subtitleMonospaced: subtitleMonospaced,
            symbol: symbol,
            tone: tone,
            details: details,
            message: message,
            input: input,
            confirmTitle: confirmTitle,
            cancelTitle: cancelTitle
        )
        let result = MCAlertPresenter.run(spec)
        return result.actionID == 1 ? result.inputText : nil
    }

    static func run(_ spec: MCAlertSpec) -> Int {
        MCAlertPresenter.run(spec).actionID
    }

    static func makePanel(for spec: MCAlertSpec, onSelect: @escaping (Int) -> Void = { _ in }) -> MCAlertPanel {
        MCAlertPanel(spec: spec, onSelect: onSelect)
    }
}

public struct MCCard<Content: View>: View {
    private let padding: CGFloat
    private let radius: CGFloat
    private let backgroundColor: Color
    private let borderColor: Color
    private let content: Content

    public init(
        padding: CGFloat = 16,
        radius: CGFloat = MCRadius.card,
        backgroundColor: Color = MCTheme.cardSurface,
        borderColor: Color = MCTheme.border,
        @ViewBuilder content: () -> Content
    ) {
        self.padding = padding
        self.radius = radius
        self.backgroundColor = backgroundColor
        self.borderColor = borderColor
        self.content = content()
    }

    public var body: some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(backgroundColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 1)
            )
    }
}

public enum MCPillTone {
    case neutral, accent, success, warning, danger

    var foreground: Color {
        switch self {
        case .neutral: return MCTheme.textSecondary
        case .accent: return MCTheme.accent
        case .success: return MCTheme.success
        case .warning: return MCTheme.warning
        case .danger: return MCTheme.danger
        }
    }

    var background: Color {
        switch self {
        case .neutral: return MCTheme.controlWell
        case .accent: return MCTheme.accentSoft
        case .success: return MCTheme.successSoft
        case .warning: return MCTheme.warningSoft
        case .danger: return MCTheme.dangerSoft
        }
    }
}

public struct MCPillBadge: View {
    private let text: String
    private let tone: MCPillTone
    private let showDot: Bool
    private let monospaced: Bool

    public init(
        _ text: String,
        tone: MCPillTone = .neutral,
        showDot: Bool = false,
        monospaced: Bool = false
    ) {
        self.text = text
        self.tone = tone
        self.showDot = showDot
        self.monospaced = monospaced
    }

    public var body: some View {
        HStack(spacing: 5) {
            if showDot {
                Circle()
                    .fill(tone.foreground)
                    .frame(width: 6, height: 6)
            }
            Text(text)
                .font(monospaced ? .system(size: 11, weight: .medium, design: .monospaced) : .system(size: 11, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
        }
        .foregroundColor(tone.foreground)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(tone.background))
    }
}

public struct MCKeyCap: View {
    private let text: String

    public init(_ text: String) {
        self.text = text
    }

    public var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .foregroundColor(MCTheme.textPrimary)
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
    }
}

public struct MCSegmentedControl<Value: Hashable>: View {
    public struct Option: Identifiable {
        public var id: Value { value }
        public let title: String
        public let value: Value

        public init(_ title: String, value: Value) {
            self.title = title
            self.value = value
        }
    }

    private let options: [Option]
    @Binding private var selection: Value

    public init(options: [Option], selection: Binding<Value>) {
        self.options = options
        self._selection = selection
    }

    public var body: some View {
        HStack(spacing: 3) {
            ForEach(options) { option in
                let isSelected = selection == option.value
                Button(action: {
                    selection = option.value
                }) {
                    Text(option.title)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(isSelected ? MCTheme.textPrimary : MCTheme.textSecondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .padding(.horizontal, 8)
                        .background(
                            RoundedRectangle(cornerRadius: MCRadius.small, style: .continuous)
                                .fill(isSelected ? MCTheme.cardSurface : Color.clear)
                        )
                        .shadow(color: isSelected ? Color.black.opacity(0.08) : Color.clear, radius: 2, y: 1)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                .fill(MCTheme.controlWell)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                .strokeBorder(MCTheme.borderSubtle, lineWidth: 1)
        )
    }
}

public struct MCUnderlineTabBar<Tab: Hashable>: View {
    public struct TabItem: Identifiable {
        public var id: Tab { value }
        public let value: Tab
        public let title: String

        public init(value: Tab, title: String) {
            self.value = value
            self.title = title
        }
    }

    private let items: [TabItem]
    @Binding private var selection: Tab
    private let showBottomDivider: Bool
    private let onBeforeSelect: ((Tab) -> Bool)?

    public init(
        items: [TabItem],
        selection: Binding<Tab>,
        showBottomDivider: Bool = true,
        onBeforeSelect: ((Tab) -> Bool)? = nil
    ) {
        self.items = items
        self._selection = selection
        self.showBottomDivider = showBottomDivider
        self.onBeforeSelect = onBeforeSelect
    }

    public var body: some View {
        HStack(spacing: 4) {
            ForEach(items) { item in
                let isSelected = selection == item.value
                Button(action: {
                    if let onBeforeSelect, !onBeforeSelect(item.value) {
                        return
                    }
                    selection = item.value
                }) {
                    VStack(spacing: 0) {
                        Text(item.title)
                            .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                            .foregroundColor(isSelected ? MCTheme.accent : MCTheme.textSecondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                        Rectangle()
                            .fill(isSelected ? MCTheme.accent : Color.clear)
                            .frame(height: 2.5)
                            .padding(.horizontal, 6)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .overlay(alignment: .bottom) {
            if showBottomDivider {
                Rectangle()
                    .fill(MCTheme.border)
                    .frame(height: 1)
            }
        }
    }
}

public struct MCButtonStyle: ButtonStyle {
    public enum Variant {
        case primary
        case secondary
        case destructive
        case destructiveOutline
        case ghost
    }

    private let variant: Variant
    private let compact: Bool
    private let iconOnly: Bool
    private let isActive: Bool
    @Environment(\.isEnabled) private var isEnabled

    public init(
        _ variant: Variant = .secondary,
        compact: Bool = false,
        iconOnly: Bool = false,
        isActive: Bool = false
    ) {
        self.variant = variant
        self.compact = compact
        self.iconOnly = iconOnly
        self.isActive = isActive
    }

    public func makeBody(configuration: Configuration) -> some View {
        MCButtonStyleBody(
            configuration: configuration,
            variant: variant,
            compact: compact,
            iconOnly: iconOnly,
            isActive: isActive,
            isEnabled: isEnabled
        )
    }

    private struct MCButtonStyleBody: View {
        let configuration: Configuration
        let variant: Variant
        let compact: Bool
        let iconOnly: Bool
        let isActive: Bool
        let isEnabled: Bool
        @State private var isHovered = false

        private var cornerRadius: CGFloat {
            (compact || iconOnly) ? MCRadius.small : MCRadius.control
        }

        var body: some View {
            configuration.label
                .font(.system(size: (compact || iconOnly) ? 11.5 : 12.5, weight: .medium))
                .foregroundColor(foregroundColor)
                .padding(.horizontal, iconOnly ? 0 : (compact ? 10 : 12))
                .padding(.vertical, iconOnly ? 0 : (compact ? 5 : 7))
                .frame(width: iconOnly ? 28 : nil, height: iconOnly ? 28 : nil)
                .background(
                    ZStack {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(baseBackgroundColor)
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(hoverOverlayColor)
                    }
                )
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(borderColor, lineWidth: 1)
                )
                .opacity(isEnabled ? (configuration.isPressed ? 0.88 : 1.0) : 0.42)
                .contentShape(Rectangle())
                .onHover { hovering in
                    isHovered = hovering
                }
        }

        private var foregroundColor: Color {
            switch variant {
            case .primary, .destructive:
                return .white
            case .destructiveOutline:
                return MCTheme.danger
            case .secondary:
                return isActive ? MCTheme.accent : MCTheme.textPrimary
            case .ghost:
                return isHovered ? MCTheme.textPrimary : MCTheme.textSecondary
            }
        }

        private var baseBackgroundColor: Color {
            switch variant {
            case .primary:
                return (isHovered && isEnabled) ? MCTheme.accentHover : MCTheme.accentButton
            case .destructive:
                return MCTheme.danger.opacity((isHovered && isEnabled) ? 0.88 : 1.0)
            case .secondary:
                return isActive ? MCTheme.accentSoft : MCTheme.cardSurface
            case .destructiveOutline:
                return MCTheme.cardSurface
            case .ghost:
                return Color.clear
            }
        }

        private var hoverOverlayColor: Color {
            guard isHovered && isEnabled else { return Color.clear }
            switch variant {
            case .primary, .destructive:
                return Color.clear
            case .secondary, .ghost:
                return MCTheme.hoverFill
            case .destructiveOutline:
                return MCTheme.dangerSoft
            }
        }

        private var borderColor: Color {
            switch variant {
            case .primary, .destructive, .ghost:
                return Color.clear
            case .secondary:
                return isActive ? MCTheme.accentBorder : MCTheme.border
            case .destructiveOutline:
                return (isHovered && isEnabled) ? Color.clear : MCTheme.border
            }
        }
    }
}

public struct MCInputFieldModifier: ViewModifier {
    private let height: CGFloat

    public init(height: CGFloat = 32) {
        self.height = height
    }

    public func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .padding(.horizontal, 10)
            .frame(height: height)
            .background(
                RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                    .fill(MCTheme.cardSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                    .strokeBorder(MCTheme.border, lineWidth: 1)
            )
    }
}

public extension View {
    /// Applies the unified compact bordered field appearance matching `MCButtonStyle` controls.
    func mcInputField(height: CGFloat = 32) -> some View {
        modifier(MCInputFieldModifier(height: height))
    }
}
