import AppKit
import SwiftUI

public enum PreferencesTab: String, CaseIterable, Identifiable {
    case general
    case globalDefaults
    case screenshots
    case shortcuts

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .general: return "通用与外观"
        case .globalDefaults: return "全局默认投屏"
        case .screenshots: return "截图与文件"
        case .shortcuts: return "快捷键 (⌘/)"
        }
    }
}

public struct PreferencesView: View {
    @ObservedObject private var session = SessionManager.shared
    @ObservedObject private var appearance = AppAppearanceManager.shared
    @State private var selectedTab: PreferencesTab
    @State private var showingScopeSheet = false

    public init(initialTab: PreferencesTab = .general) {
        _selectedTab = State(initialValue: initialTab)
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().background(MCTheme.border)

            VStack(spacing: 16) {
                MCSegmentedControl(
                    options: PreferencesTab.allCases.map { .init($0.title, value: $0) },
                    selection: $selectedTab
                )

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 14) {
                        switch selectedTab {
                        case .general:
                            generalTab
                        case .globalDefaults:
                            globalDefaultsTab
                        case .screenshots:
                            screenshotsTab
                        case .shortcuts:
                            shortcutsTab
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 18)

            Divider().background(MCTheme.border)
            footerBar
        }
        .frame(width: 640, height: 500)
        .onAppear {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        }
        .background(MCTheme.windowBackground)
        .sheet(isPresented: $showingScopeSheet) {
            ConfigurationScopeSheet()
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            MCBrandMark(size: 24)
            Text("MetalCast 偏好设置")
                .font(.system(size: 16, weight: .bold))
                .foregroundColor(MCTheme.textPrimary)
            MCPillBadge("仅作用于本机全局 · ⌘,", tone: .neutral)
            Spacer()
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
        .background(MCTheme.cardSubtle)
    }

    private var appearancePicker: some View {
        HStack(spacing: 2) {
            ForEach(AppAppearanceMode.allCases) { item in
                let active = appearance.mode == item
                Button(action: { appearance.mode = item }) {
                    Text(item.title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(active ? MCTheme.textPrimary : MCTheme.textSecondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(active ? MCTheme.cardSurface : Color.clear)
                        )
                        .shadow(color: active ? Color.black.opacity(0.08) : Color.clear, radius: 1.5, y: 0.5)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("切换至\(item.title)")
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(MCTheme.controlWell)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(MCTheme.borderSubtle, lineWidth: 1)
        )
    }

    private var generalTab: some View {
        MCCard(padding: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("外观主题（浅色 / 暗色 / 跟随系统）")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(MCTheme.textPrimary)
                        Text("对齐 macOS 原生外观；投屏视频画布始终保持纯净暗场")
                            .font(.system(size: 11.5))
                            .foregroundColor(MCTheme.textSecondary)
                    }
                    Spacer()
                    appearancePicker
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 13)

                Divider().background(MCTheme.borderSubtle)

                toggleRow(
                    title: "关闭所有窗口后转为菜单栏常驻",
                    subtitle: "动态切换 Dock 图标显隐（.regular ↔ .accessory），随时从菜单栏拉起窗口",
                    isOn: $session.keepMenuBarResident
                )

                Divider().background(MCTheme.borderSubtle)

                toggleRow(
                    title: "第 2 个及后续投屏窗口默认本地静音",
                    subtitle: "避免多设备并发串音，仍可在各窗口工具栏或总览中单独解除静音",
                    isOn: $session.autoMuteAdditionalWindows
                )
            }
        }
    }

    private var globalDefaultsTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("作为尚未单独自定义的新设备默认模板，不会覆盖已按 ADB 序列号保存过的设备配置。")
                .font(.system(size: 12))
                .foregroundColor(MCTheme.textSecondary)

            MCCard(padding: 0) {
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("整机投屏全局默认")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(MCTheme.textPrimary)
                            Text(session.globalDefaultFullOptions.videoShortSummary)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundColor(MCTheme.textSecondary)
                        }
                        Spacer()
                        Picker("", selection: fullDefaultPresetBinding) {
                            Text("均衡 · 1080P / 60fps").tag(MirrorQualityPreset.balanced)
                            Text("多窗省资源 · 720P / 30fps").tag(MirrorQualityPreset.multiWindow)
                            Text("流畅优先 · 原生 / 120fps").tag(MirrorQualityPreset.smooth)
                            if session.globalDefaultFullOptions.qualityPreset == .custom {
                                Text("自定义参数").tag(MirrorQualityPreset.custom)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 196)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 13)

                    Divider().background(MCTheme.borderSubtle)

                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("应用投屏全局默认")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(MCTheme.textPrimary)
                            Text(session.globalDefaultAppOptions.shortSummary)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundColor(MCTheme.textSecondary)
                        }
                        Spacer()
                        Picker("", selection: appDefaultPresetBinding) {
                            Text("多窗省资源 · 720P / 30fps").tag(MirrorQualityPreset.multiWindow)
                            Text("均衡 · 1080P / 60fps").tag(MirrorQualityPreset.balanced)
                            Text("流畅优先 · 原生 / 120fps").tag(MirrorQualityPreset.smooth)
                            if session.globalDefaultAppOptions.qualityPreset == .custom {
                                Text("自定义参数").tag(MirrorQualityPreset.custom)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 196)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 13)
                }
            }

            HStack(spacing: 8) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 12))
                    .foregroundColor(MCTheme.textSecondary)
                Text("全局模板不包含应用窗口的「中文输入与 ⌘V 粘贴授权」——该授权严格保持内存态，仅限单次启动有效。")
                    .font(.system(size: 11.5))
                    .foregroundColor(MCTheme.textSecondary)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                    .fill(MCTheme.cardSubtle)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                    .strokeBorder(MCTheme.borderSubtle, lineWidth: 1)
            )
        }
    }

    private var screenshotsTab: some View {
        MCCard(padding: 0) {
            VStack(spacing: 0) {
                toggleRow(
                    title: "高清截图仅写入 Mac 剪贴板",
                    subtitle: "关闭时同时将无损 PNG 保存至下方目录（所有设备共享）",
                    isOn: $session.screenshotCopyOnly
                )

                Divider().background(MCTheme.borderSubtle)

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("截图保存目录")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(MCTheme.textPrimary)
                        Text(session.screenshotDirectoryDisplayName)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundColor(MCTheme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    if session.hasValidCustomScreenshotDirectory {
                        Button("恢复桌面") {
                            session.screenshotDirectoryPath = ""
                        }
                        .buttonStyle(MCButtonStyle(.ghost, compact: true))
                    }
                    Button("选择目录…") {
                        pickScreenshotDirectory()
                    }
                    .buttonStyle(MCButtonStyle(.secondary, compact: true))
                    .disabled(session.screenshotCopyOnly)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 13)
                .opacity(session.screenshotCopyOnly ? 0.55 : 1)
            }
        }
    }

    private var shortcutsTab: some View {
        let items: [(String, String)] = [
            ("返回上一级 (Back)", "⌘B / Esc"),
            ("回到桌面 (Home)", "⌘H"),
            ("多任务后台 (Recents)", "⌘S"),
            ("折叠 / 展开停靠工具栏", "⌘T"),
            ("物理息屏省电", "⌘⇧P"),
            ("纯净高清截图", "⌘⇧S"),
            ("旋转屏幕方向", "⌘R"),
            ("展开手机通知栏", "⌘N"),
            ("键鼠视角锁切换", "~"),
            ("连点运行 / 宏录制", "⌘⇧A / ⌘⇧R"),
            ("打开本机偏好设置", "⌘,"),
            ("快捷键速查表", "⌘/")
        ]
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 8) {
            ForEach(items, id: \.0) { title, key in
                HStack {
                    Text(title)
                        .font(.system(size: 12.5))
                        .foregroundColor(MCTheme.textPrimary)
                    Spacer(minLength: 8)
                    MCKeyCap(key)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                        .fill(MCTheme.cardSurface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                        .strokeBorder(MCTheme.borderSubtle, lineWidth: 1)
                )
            }
        }
    }

    private var footerBar: some View {
        HStack {
            Button(action: { showingScopeSheet = true }) {
                HStack(spacing: 4) {
                    Text("查看 5 级设置生效范围")
                    Image(systemName: "arrow.right")
                        .font(.system(size: 11, weight: .semibold))
                }
            }
            .buttonStyle(MCButtonStyle(.ghost, compact: true))

            Spacer()
            Text("所有更改即时保存")
                .font(.system(size: 11.5))
                .foregroundColor(MCTheme.textTertiary)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
        .background(MCTheme.cardSubtle)
    }

    private func toggleRow(title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(MCTheme.textPrimary)
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundColor(MCTheme.textSecondary)
            }
            Spacer()
            Toggle("", isOn: isOn)
                .toggleStyle(.switch)
                .labelsHidden()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }

    private var fullDefaultPresetBinding: Binding<MirrorQualityPreset> {
        Binding(
            get: { session.globalDefaultFullOptions.qualityPreset },
            set: { preset in
                guard preset != .custom else { return }
                var next = session.globalDefaultFullOptions
                next.applyPreset(preset)
                session.globalDefaultFullOptions = next
            }
        )
    }

    private var appDefaultPresetBinding: Binding<MirrorQualityPreset> {
        Binding(
            get: { session.globalDefaultAppOptions.qualityPreset },
            set: { preset in
                guard preset != .custom else { return }
                var next = session.globalDefaultAppOptions
                next.applyPreset(preset)
                session.globalDefaultAppOptions = next
            }
        )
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

public struct ConfigurationScopeSheet: View {
    @Environment(\.dismiss) private var dismiss

    private struct ScopeRow: Identifiable {
        let id = UUID()
        let tier: String
        let storage: String
        let contents: String
        let timing: String
        let tone: MCPillTone
        let scope: String
    }

    private let rows: [ScopeRow] = [
        .init(tier: "1. Mac 全局偏好", storage: "UserDefaults 全局", contents: "浅/深色外观、菜单栏常驻、第 2+ 窗自动静音、截图目录、键位与宏脚本库", timing: "保存即生效", tone: .success, scope: "本台 Mac 上的全部设备"),
        .init(tier: "2. 全局投屏默认", storage: "MirrorOptions / AppMirrorOptions.default", contents: "整机投屏与应用投屏各一份基础画质、帧率、码率与编码模板", timing: "下次启动生效", tone: .accent, scope: "尚未单独自定义的新设备"),
        .init(tier: "3. 单设备投屏设置", storage: "device.<ADB_serial>", contents: "整机/应用两套画质与屏幕来源、音源、电源策略、只读保护、剪贴板自动同步、键鼠方案", timing: "分项即时 / 下次 / 停窗确认", tone: .warning, scope: "当前 ADB 序列号与对应模式"),
        .init(tier: "4. 本次投屏选项", storage: "内存一次性 · 不持久化", contents: "临时画质、MuMu 独立屏或虚拟屏选择、允许 Mac 中文输入法与 ⌘V 粘贴授权", timing: "仅此一次 · 重连失效", tone: .danger, scope: "单个新开应用窗口"),
        .init(tier: "5. 窗口工具栏与布局", storage: "geometryKey (含包名)", contents: "窗口置顶、播放音量、本地静音、物理息屏 (⌘⇧P)、右侧/底部停靠、折叠工具栏 (⌘T)", timing: "立即生效", tone: .success, scope: "当前窗口（位置按实例记忆）")
    ]

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                MCBrandMark(size: 24)
                Text("五级配置归属与生效范围")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(MCTheme.textPrimary)
                MCPillBadge("配置架构规范", tone: .accent)
                Spacer()
                Button("完成") { dismiss() }
                    .buttonStyle(MCButtonStyle(.primary, compact: true))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .background(MCTheme.cardSubtle)

            Divider().background(MCTheme.border)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("启动新窗口按「本次投屏选项 → 单设备投屏设置 → 全局投屏默认」依次继承；整机与应用模式互不覆盖。")
                        .font(.system(size: 12.5))
                        .foregroundColor(MCTheme.textSecondary)

                    MCCard(padding: 0) {
                        VStack(spacing: 0) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { idx, row in
                                if idx > 0 { Divider().background(MCTheme.borderSubtle) }
                                HStack(alignment: .top, spacing: 14) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(row.tier)
                                            .font(.system(size: 12.5, weight: .bold))
                                            .foregroundColor(MCTheme.accent)
                                        Text(row.storage)
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundColor(MCTheme.textTertiary)
                                    }
                                    .frame(width: 158, alignment: .leading)

                                    Text(row.contents)
                                        .font(.system(size: 12))
                                        .foregroundColor(MCTheme.textPrimary)
                                        .frame(maxWidth: .infinity, alignment: .leading)

                                    VStack(alignment: .trailing, spacing: 4) {
                                        MCPillBadge(row.timing, tone: row.tone)
                                        Text(row.scope)
                                            .font(.system(size: 11))
                                            .foregroundColor(MCTheme.textSecondary)
                                    }
                                    .frame(width: 164, alignment: .trailing)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 11)
                            }
                        }
                    }
                }
                .padding(20)
            }
        }
        .frame(width: 720, height: 470)
        .background(MCTheme.windowBackground)
    }
}
