import AppKit
import SwiftUI

public enum PreferencesTab: String, CaseIterable, Identifiable {
    case general
    case globalDefaults
    case screenshots
    case shortcuts
    case management
    case about

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .general: return "通用与外观"
        case .globalDefaults: return "投屏方案"
        case .management: return "配置管理"
        case .screenshots: return "截图保存"
        case .shortcuts: return "快捷键"
        case .about: return "关于与更新"
        }
    }

    var icon: String {
        switch self {
        case .general: return "gearshape"
        case .globalDefaults: return "rectangle.on.rectangle"
        case .screenshots: return "camera"
        case .shortcuts: return "keyboard"
        case .management: return "externaldrive"
        case .about: return "info.circle"
        }
    }
}

/// Shared by the control center and preferences, never persisted as a device preference.
@MainActor
final class PreferencesNavigation: ObservableObject {
    static let shared = PreferencesNavigation()
    let guardEdits = ProjectionEditGuard()
    @Published var request = UUID()
    @Published var selected: PreferencesTab

    init(_ selected: PreferencesTab = .general) {
        self.selected = selected
    }
}

final class PreferencesWindow: DialogWindow {
    private static var current: PreferencesWindow?

    static func checkForUpdates() {
        show(.about)
        // The projection editor can veto navigation when it has unsaved changes.
        if PreferencesNavigation.shared.selected == .about { AppUpdateModel.shared.checkNow() }
    }

    static func show(_ tab: PreferencesTab? = nil) {
        let navigation = PreferencesNavigation.shared
        if let tab, navigation.selected != tab, navigation.guardEdits.leave() {
            navigation.selected = tab
            navigation.request = UUID()
        }

        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        let window = current ?? PreferencesWindow(navigation: navigation, session: .shared, appearance: .shared)
        current = window
        NSApp.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    init(navigation: PreferencesNavigation, session: SessionManager, appearance: AppAppearanceManager) {
        super.init(resizable: true)
        title = "偏好设置"
        let root = PreferencesView(navigation: navigation, session: session, appearance: appearance) { [weak self] in
            self?.performClose(nil)
        }
        install(root, size: NSSize(width: 974, height: 626))
        contentMinSize = NSSize(width: 680, height: 380)
        contentMaxSize = NSSize(width: 1320, height: 940)
        center()
        setFrameAutosaveName("MetalCast.Preferences")
    }

    override func close() {
        super.close()
        if Self.current === self { Self.current = nil }
    }
}

@MainActor
public struct PreferencesView: View {
    @ObservedObject private var session: SessionManager
    @ObservedObject private var appearance: AppAppearanceManager
    @ObservedObject private var navigation: PreferencesNavigation
    @Environment(\.dismiss) private var dismiss
    private let closeWindow: (() -> Void)?
    @State private var hoveredTab: PreferencesTab?
    @State private var showingScopeSheet = false
    @State private var showingCleanup = false
    @State private var shortcutQuery = ""

    public init(initialTab: PreferencesTab = .general) {
        self.init(navigation: PreferencesNavigation(initialTab), session: .shared, appearance: .shared)
    }

    init(navigation: PreferencesNavigation, session: SessionManager, appearance: AppAppearanceManager,
         closeWindow: (() -> Void)? = nil) {
        self.closeWindow = closeWindow
        self.navigation = navigation
        self.session = session
        self.appearance = appearance
    }

    public var body: some View {
        VStack(spacing: 0) {
            MCDialogHeader(title: "偏好设置", close: closeWindow ?? { dismiss() },
                           closeShortcut: KeyboardShortcut("w", modifiers: .command)) {
                EmptyView()
            }
            panes
        }
        .frame(minWidth: 680, idealWidth: 974, maxWidth: 1320, minHeight: 380, idealHeight: 626, maxHeight: 940)
        .foregroundStyle(MCTheme.textPrimary)
        .background(MCTheme.windowBackground)
        .onChange(of: navigation.selected) { _ in shortcutQuery = "" }
        .sheet(isPresented: $showingScopeSheet) { ConfigurationScopeSheet() }
        .sheet(isPresented: $showingCleanup) { ProjectionCleanupSheet(session: session) }
    }

    private var panes: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(MCTheme.border).frame(width: 1)
            VStack(alignment: .leading, spacing: 0) {
                if navigation.selected == .globalDefaults {
                    ProjectionLibraryView(session: session, navigation: navigation)
                        .id(navigation.request)
                } else {
                    HStack(spacing: 12) {
                        Text(navigation.selected.title)
                            .font(.system(size: 20, weight: .bold))
                            .accessibilityAddTraits(.isHeader)
                        Spacer()
                        if navigation.selected == .shortcuts {
                            shortcutSearch
                        } else if navigation.selected != .management && navigation.selected != .about {
                            Label("更改自动保存", systemImage: "checkmark.circle")
                                .font(.system(size: 11.5))
                                .foregroundStyle(MCTheme.textSecondary)
                        }
                    }
                    .frame(height: 30)
                    .padding(.horizontal, 26)
                    .padding(.top, 22)
                    .padding(.bottom, 14)

                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            switch navigation.selected {
                            case .general: generalTab
                            case .globalDefaults: EmptyView()
                            case .management: managementTab
                            case .screenshots: screenshotsTab
                            case .shortcuts: PreferencesShortcuts(query: shortcutQuery)
                            case .about: AboutMetalCastView(updates: .shared)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 26)
                        .padding(.top, 4)
                        .padding(.bottom, navigation.selected == .shortcuts ? 10 : 22)
                    }
                    .id(navigation.selected)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var sidebar: some View {
        VStack(spacing: 4) {
            ForEach(PreferencesTab.allCases) { tab in
                let selected = tab == navigation.selected
                Button {
                    if !selected && navigation.guardEdits.leave() { navigation.selected = tab }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 14, weight: .medium))
                            .frame(width: 19)
                        Text(tab.title)
                            .font(.system(size: 13, weight: selected ? .semibold : .medium))
                    }
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: 37, alignment: .leading)
                    .foregroundStyle(selected ? MCTheme.accent : MCTheme.textPrimary)
                    .background(selected ? MCTheme.accentSoft : (hoveredTab == tab ? MCTheme.hoverFill : Color.clear),
                                in: RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { inside in hoveredTab = inside ? tab : nil }
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer()
            Button {
                showingScopeSheet = true
            } label: {
                Label("设置生效范围", systemImage: "questionmark.circle")
                    .font(.system(size: 12))
                    .foregroundStyle(MCTheme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(MCButtonStyle(.ghost, compact: true))
        }
        .padding(.horizontal, 10)
        .padding(.top, 19)
        .padding(.bottom, 15)
        .frame(width: 166)
        .background(MCTheme.sidebarBackground)
    }

    @ViewBuilder
    private var generalTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("界面外观")
            HStack(spacing: 14) {
                ForEach(AppAppearanceMode.allCases) { item in
                    let selected = appearance.mode == item
                    Button {
                        appearance.mode = item
                    } label: {
                        VStack(spacing: 8) {
                            AppearancePreview(mode: item)
                                .frame(height: 82)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .padding(3)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .strokeBorder(selected ? MCTheme.accentButton : MCTheme.border,
                                                      lineWidth: selected ? 2 : 1)
                                )
                            HStack(spacing: 5) {
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected ? MCTheme.accent : MCTheme.textTertiary)
                                Text(item.title)
                            }
                            .font(.system(size: 12, weight: selected ? .semibold : .regular))
                            .foregroundStyle(selected ? MCTheme.accent : MCTheme.textPrimary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(item.title)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }

        VStack(alignment: .leading, spacing: 9) {
            sectionTitle("窗口与声音")
            MCCard(padding: 0) {
                VStack(spacing: 0) {
                    toggleRow("关闭所有窗口后隐藏 Dock 图标",
                              detail: "MetalCast 会继续在菜单栏运行，可随时打开控制中心。",
                              isOn: $session.keepMenuBarResident)
                    Divider().padding(.leading, 16)
                    toggleRow("新增投屏窗口默认静音",
                              detail: "从第二个窗口开始在 Mac 上静音，可在窗口控制页开启声音。",
                              isOn: $session.autoMuteAdditionalWindows)

                }
            }
        }
    }

    @ViewBuilder
    private var managementTab: some View {
        let state = session.preferences.snapshot()
        if session.preferences.defaults.dictionary(forKey: MirrorPreferenceStore.backupKey) != nil {
            let migrated = state.links.filter { $0.value.legacy }
            sectionTitle("旧版配置迁移")
            note("已备份旧设置，\(migrated.count) 份设备配置待复核。打开设备投屏设置，可将与上级相同的项目恢复跟随。")
            ForEach(migrated.keys.sorted(), id: \.self) { serial in
                let online = session.devices.contains { $0.serial == serial && $0.state == .device }
                note("\(serial) · \(migrated[serial]?.custom.count ?? 0) 项旧版独立值" + (online ? "" : " · 未连接"))
            }
        }
        MCCard(padding: 14) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    sectionTitle("清理历史设备配置")
                    note("按最后在线时间筛选未连接设备，清理本机历史和投屏配置。")
                }
                Spacer(minLength: 0)
                Button("检查并清理…") { showingCleanup = true }
                    .buttonStyle(MCButtonStyle(.secondary)).fixedSize()
            }
        }
    }

    @ViewBuilder private var screenshotsTab: some View {
        let directory = session.resolvedScreenshotDirectoryURL
        let custom = session.hasValidCustomScreenshotDirectory
        let canReset = !session.screenshotDirectoryPath.isEmpty
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionTitle("截图方式")
                Spacer()
                MCKeyCap("⌘⇧S")
            }
            MCCard(padding: 0) {
                toggleRow("仅复制到剪贴板",
                          detail: session.screenshotCopyOnly ? "截图后可直接粘贴，不在 Mac 上保存文件。" : "截图会复制到剪贴板，同时保存为 PNG 文件。",
                          isOn: $session.screenshotCopyOnly)
            }
        }
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("保存位置")
            MCCard(padding: 16) {
                VStack(alignment: .leading, spacing: 15) {
                    HStack(spacing: 12) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 27))
                            .foregroundStyle(MCTheme.accent)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(custom ? directory.lastPathComponent : "桌面")
                                .font(.system(size: 13, weight: .semibold))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text((directory.path as NSString).abbreviatingWithTildeInPath)
                                .font(.system(size: 12))
                                .foregroundStyle(MCTheme.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .help(directory.path)
                        Spacer()
                        Button("选择目录…", action: pickScreenshotDirectory)
                            .buttonStyle(MCButtonStyle(.secondary))
                            .fixedSize()
                    }
                    Divider()
                    HStack(spacing: 12) {
                        Button("在 Finder 中打开") {
                            if !NSWorkspace.shared.open(directory) {
                                MCAlert.info(
                                    title: "无法打开截图目录",
                                    symbol: "folder.badge.questionmark",
                                    tone: .warning,
                                    message: "请检查文件夹是否存在，或重新选择目录。"
                                )
                            }
                        }
                        .foregroundStyle(MCTheme.accent)
                        Spacer()
                        if canReset {
                            Button("恢复桌面") { session.screenshotDirectoryPath = "" }
                                .foregroundStyle(MCTheme.accent)
                        }
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 12))
                }
            }
            .disabled(session.screenshotCopyOnly)
            .opacity(session.screenshotCopyOnly ? 0.55 : 1)
            if !session.screenshotCopyOnly && canReset && !custom {
                Label("原目录不可用，截图将保存到桌面。", systemImage: "exclamationmark.triangle")
                    .font(.system(size: 12))
                    .foregroundStyle(MCTheme.warning)
                    .help(session.screenshotDirectoryPath)
            } else {
                note("所有设备共用此目录，修改位置不会移动已保存的截图。")
            }
        }
    }

    private var shortcutSearch: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(MCTheme.textTertiary)
            TextField("搜索操作或按键", text: $shortcutQuery)
                .textFieldStyle(.plain)
            if !shortcutQuery.isEmpty {
                Button {
                    shortcutQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(MCTheme.textTertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .font(.system(size: 12))
        .frame(width: 176)
        .mcInputField(height: 29)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 13.5, weight: .semibold))
            .accessibilityAddTraits(.isHeader)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(MCTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func toggleRow(_ title: String, detail: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 13, weight: .medium))
                note(detail)
            }
            Spacer(minLength: 0)
            Toggle(title, isOn: isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .accessibilityHint(detail)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 15)
    }

    private func pickScreenshotDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "设为截图目录"
        panel.directoryURL = session.resolvedScreenshotDirectoryURL
        if panel.runModal() == .OK, let url = panel.url {
            session.screenshotDirectoryPath = url.path
        }
    }
}

/// Keep both halves of the automatic preview independent of the current Mac appearance.
private struct AppearancePreview: View {
    let mode: AppAppearanceMode

    var body: some View {
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            func draw(_ canvas: GraphicsContext, dark: Bool) {
                let colors = dark
                    ? [Color(red: 0.12, green: 0.14, blue: 0.35), Color.indigo, Color.blue]
                    : [Color.cyan.opacity(0.65), Color.blue.opacity(0.85), Color.indigo]
                canvas.fill(Path(bounds), with: .linearGradient(Gradient(colors: colors), startPoint: .zero,
                                                                 endPoint: CGPoint(x: size.width, y: size.height)))
                let frame = bounds.insetBy(dx: size.width * 0.125, dy: 11)
                let surface = dark ? Color(white: 0.15) : .white
                let ink = dark ? Color.white : Color.black
                let window = Path(roundedRect: frame, cornerRadius: 5)
                var shadow = canvas
                shadow.addFilter(.shadow(color: .black.opacity(0.24), radius: 4, y: 2))
                shadow.fill(window, with: .color(surface))
                var clipped = canvas
                clipped.clip(to: window)
                let sidebarWidth = frame.width * 0.32
                clipped.fill(Path(CGRect(origin: frame.origin, size: CGSize(width: sidebarWidth, height: frame.height))),
                             with: .color(ink.opacity(0.06)))
                for (index, color) in [Color.red, .orange, .green].enumerated() {
                    let dot = CGRect(x: frame.minX + 5 + CGFloat(index) * 5, y: frame.minY + 5, width: 3, height: 3)
                    clipped.fill(Path(ellipseIn: dot), with: .color(color))
                }
                for row in 0..<3 {
                    let y = frame.minY + 16 + CGFloat(row) * 12
                    let line = CGRect(x: frame.minX + 4, y: y, width: sidebarWidth - 8, height: 7)
                    let detail = CGRect(x: frame.minX + sidebarWidth + 7, y: y + 1,
                                        width: (frame.width - sidebarWidth - 14) * (row == 2 ? 0.66 : 1), height: 5)
                    clipped.fill(Path(roundedRect: line, cornerRadius: 2), with: .color(row == 0 ? .blue : ink.opacity(0.10)))
                    clipped.fill(Path(roundedRect: detail, cornerRadius: 2), with: .color(ink.opacity(row == 0 ? 0.28 : 0.12)))
                }
            }

            draw(context, dark: mode == .dark)
            if mode == .system {
                context.clip(to: Path(bounds.divided(atDistance: size.width / 2, from: .maxXEdge).slice))
                draw(context, dark: true)
            }
        }
        .accessibilityHidden(true)
    }
}

struct PreferenceShortcutGroup: Identifiable {
    struct Entry: Identifiable {
        let title: String
        let keys: String
        var id: String { title }

        init(_ title: String, _ keys: String) {
            self.title = title
            self.keys = keys
        }
    }

    let title: String
    let entries: [Entry]
    var id: String { title }

    static let all = [
        Self(title: "控制中心", entries: [
            .init("偏好设置", "⌘,"), .init("快捷键速查", "⌘/")
        ]),
        Self(title: "投屏窗口", entries: [
            .init("返回", "⌘B / Esc"), .init("截图", "⌘⇧S"),
            .init("切换工作台模式与精简模式", "⌘]"), .init("进入或退出沉浸模式", "⌘⇧F"),
            .init("显示或隐藏快捷工具栏", "⌘T"), .init("粘贴文本", "⌘V")
        ]),
        Self(title: "投屏", entries: [
            .init("回到桌面", "⌘H"), .init("打开多任务", "⌘S"), .init("快速启动浮窗", "⌘K"),
            .init("开始 / 停止录屏", "⌘⇧E"),
            .init("旋转屏幕", "⌘R"), .init("熄灭或点亮屏幕", "⌘⇧P"),
            .init("调整音量", "⌘↑ / ⌘↓"), .init("展开通知栏", "⌘N"),
            .init("展开快捷设置", "⌘⇧N"), .init("收起系统面板", "⌘⇧C"),
            .init("运行或停止连点", "⌘⇧A"), .init("开始或结束宏录制", "⌘⇧R"),
            .init("锁定或释放视角", "~")
        ])
    ]

    static func matching(_ query: String) -> [Self] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let chord = text.lowercased()
            .replacingOccurrences(of: "command", with: "⌘")
            .replacingOccurrences(of: "cmd", with: "⌘")
            .replacingOccurrences(of: "shift", with: "⇧")
            .filter { !$0.isWhitespace && $0 != "+" }
        guard !chord.isEmpty else { return all }
        return all.compactMap { group in
            if group.title.localizedCaseInsensitiveContains(text) { return group }
            let matches = group.entries.filter { entry in
                entry.title.localizedCaseInsensitiveContains(text) || entry.keys.lowercased()
                    .components(separatedBy: " / ").contains { key in
                        key == "esc" ? key.hasPrefix(chord) : key.contains(chord)
                    }
            }
            return matches.isEmpty ? nil : Self(title: group.title, entries: matches)
        }
    }
}

private struct PreferencesShortcuts: View {
    let query: String

    var body: some View {
        let groups = PreferenceShortcutGroup.matching(query)
        if groups.isEmpty {
            Label("没有匹配的快捷键", systemImage: "magnifyingglass")
                .foregroundStyle(MCTheme.textSecondary)
                .frame(maxWidth: .infinity, minHeight: 180)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(group.title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(MCTheme.textSecondary)
                        MCCard(padding: 0) {
                            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 0) {
                                ForEach(group.entries) { entry in
                                    HStack(spacing: 6) {
                                        Text(entry.title).font(.system(size: 12.5))
                                        Spacer(minLength: 0)
                                        MCKeyCap(entry.keys).fixedSize()
                                    }
                                    .padding(.horizontal, 12)
                                    .frame(minHeight: 29)
                                    .accessibilityElement(children: .combine)
                                }
                            }
                        }
                    }
                }
                if query.isEmpty {
                    Text("游戏视角锁定键以当前键位方案为准。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(MCTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

public struct ConfigurationScopeSheet: View {
    @Environment(\.dismiss) private var dismiss

    public var body: some View {
        MCSheetContainer(
            title: "设置生效范围",
            subtitle: "每项设置独立继承。单独调整的值优先，设备只读保护始终有效。",
            width: 560,
            bodyPadding: 20,
            close: { dismiss() },
            content: {
                MCCard(padding: 0) {
                    VStack(spacing: 0) {
                        scope("本机偏好", tone: .neutral, "外观、菜单栏、静音偏好和截图目录由这台 Mac 上的所有设备共用。")
                        Rectangle().fill(MCTheme.borderSubtle).frame(height: 1)
                        scope("投屏方案", tone: .accent, "可创建与管理多套投屏方案。设备可直接指定方案，也可跟随星标默认。")
                        Rectangle().fill(MCTheme.borderSubtle).frame(height: 1)
                        scope("设备设置", tone: .warning, "在控制中心选中设备后设置。画质、声音与电源在下次投屏时生效，输入与快捷键偏好保存后立即更新。")
                        Rectangle().fill(MCTheme.borderSubtle).frame(height: 1)
                        scope("当前窗口", tone: .success, "工具栏中的音量、静音和置顶操作即时生效。初始模式、位置和大小在下次开窗时生效，选择「记忆上次」可按设备分别保存。")
                    }
                }
            },
            footerLeading: {
                Text("优先级：只读保护 > 设备覆盖 > 投屏方案")
                    .font(.system(size: 11.5))
                    .foregroundStyle(MCTheme.textTertiary)
            },
            footerTrailing: {
                Button("完成") { dismiss() }
                    .buttonStyle(MCButtonStyle(.primary))
                    .keyboardShortcut(.defaultAction)
            }
        )
    }

    private func scope(_ title: String, tone: MCPillTone, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            MCPillBadge(title, tone: tone)
                .frame(width: 78, alignment: .leading)
            Text(detail)
                .font(.system(size: 12))
                .foregroundStyle(MCTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 12)
    }
}
