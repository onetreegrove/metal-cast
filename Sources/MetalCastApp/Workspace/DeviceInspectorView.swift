import AppKit
import MetalCastCore
import SwiftUI

/// Observable UI state owned by a single-device workspace window.
/// Survives mirror session stops, reconnects, and codec fallback retries.
@MainActor
final class DeviceWorkspaceState: ObservableObject {
    @Published var device: ADBDevice
    @Published var isConnected = true
    @Published var activeTab: DeviceInspectorTab = .control
    @Published var isInspectorCollapsed = false
    @Published var isBorderless = false
    var inspectorHidden: Bool { isInspectorCollapsed || isBorderless }
    @Published var toolbarAtBottom = false
    @Published var toolbarHidden = false
    @Published var isAlwaysOnTop = false
    @Published var isLandscape = false
    @Published var activeSession: MirrorSession?
    @Published var lastFrameSnapshot: NSImage?
    @Published var failureMessage: String?
    @Published var autoClickModel: AutoClickModel?
    @Published var showingAutoClickEditor = false
    @Published var showingKeyMapPopover = false
    @Published var showingDiagnosticsSheet = false
    @Published var showingQuickSwitcher = false
    @Published var appList = AppList()

    let projectionGuard = ProjectionEditGuard()

    init(device: ADBDevice, initialSnapshot: NSImage? = nil) {
        self.device = device
        self.lastFrameSnapshot = initialSnapshot
    }
}

// MARK: - Unified Workspace Titlebar

struct WorkspaceTitlebarView: View {
    @ObservedObject var state: DeviceWorkspaceState
    @ObservedObject var session: SessionManager
    let onToggleBorderless: () -> Void
    let onToggleCollapse: () -> Void
    let onTogglePin: () -> Void
    let onToggleQuickSwitcher: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            // Room for macOS traffic light window buttons
            Color.clear.frame(width: 68, height: 1)

            Text(state.device.model ?? "Android 设备")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(MCTheme.textPrimary)
                .lineLimit(1)

            if !state.isInspectorCollapsed {
                if let mirror = state.activeSession {
                    TitlebarTelemetryText(mirror: mirror, device: state.device)
                } else {
                    Text(state.device.isWifi ? "Wi-Fi" : "USB")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(MCTheme.textSecondary)
                }
            }

            if let mirror = state.activeSession {
                TitlebarStatusBadges(mirror: mirror, session: session)
            } else {
                MCPillBadge(state.isConnected ? "息屏待机" : "已断开", tone: state.isConnected ? .neutral : .warning)
            }

            Spacer(minLength: 6)

            Button(action: onToggleQuickSwitcher) {
                Text("⌘K")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
            }
            .buttonStyle(MCButtonStyle(.ghost, compact: true))
            .help("快速启动 / 切换应用 (⌘K)")

            Button(action: onTogglePin) {
                Image(systemName: state.isAlwaysOnTop ? "pin.fill" : "pin")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(MCButtonStyle(.ghost, compact: true, iconOnly: true, isActive: state.isAlwaysOnTop))
            .help(state.isAlwaysOnTop ? "取消窗口置顶" : "窗口置顶")

            if state.activeSession != nil {
                Button(action: onToggleBorderless) {
                    Image(systemName: "viewfinder")
                        .font(.system(size: 13, weight: .medium))
                }
                .buttonStyle(MCButtonStyle(.ghost, compact: true, iconOnly: true))
                .accessibilityLabel("进入沉浸模式")
                .help("进入沉浸模式 (⌘⇧F) · 按住 ⌘ 拖动窗口，⌘ 右键退出")
            }

            Button(action: onToggleCollapse) {
                Image(systemName: "sidebar.right")
                    .font(.system(size: 12.5, weight: .medium))
            }
            .buttonStyle(MCButtonStyle(state.isInspectorCollapsed ? .secondary : .ghost, compact: true, iconOnly: true, isActive: state.isInspectorCollapsed))
            .accessibilityLabel(state.isInspectorCollapsed ? "切换到工作台模式" : "切换到精简模式")
            .help(state.isInspectorCollapsed ? "切换到工作台模式 (⌘])" : "切换到精简模式 (⌘])")
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .frame(height: 38)
        .background(MCTheme.cardSurface)
        .overlay(alignment: .bottom) {
            Rectangle().fill(MCTheme.border).frame(height: 1)
        }
        .ignoresSafeArea(.container, edges: .top)
    }
}

private struct TitlebarTelemetryText: View {
    @ObservedObject var mirror: MirrorSession
    let device: ADBDevice

    var body: some View {
        let conn = device.isWifi ? "Wi-Fi" : "USB"
        let t = mirror.liveTelemetry
        let detail = mirror.isStreaming
            ? String(format: " · %.0ffps · %.1f Mbps", t.fps, t.bitrateMbps)
            : ""
        Text("\(conn)\(detail)")
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(MCTheme.textSecondary)
            .lineLimit(1)
    }
}

private struct TitlebarStatusBadges: View {
    @ObservedObject var mirror: MirrorSession
    @ObservedObject var session: SessionManager

    var body: some View {
        HStack(spacing: 5) {
            MCPillBadge(
                mirror.isStreaming ? "投屏中" : mirror.phase.rawValue,
                tone: mirror.isStreaming ? .success : .accent,
                showDot: mirror.isStreaming
            )
            if session.groupControlEnabled {
                if session.groupControlLeaderID == mirror.id {
                    MCPillBadge("群控主控", tone: .accent)
                } else if mirror.canControl {
                    MCPillBadge("跟随群控", tone: .warning)
                }
            }
            if mirror.isRecordingVideo {
                MCPillBadge("REC", tone: .danger, showDot: true)
            }
            if mirror.options.readOnlyMode {
                MCPillBadge("只读", tone: .warning)
            }
        }
    }
}

// MARK: - Compact mode toolbar (46pt)

struct WorkspaceCompactToolbarView: View {
    @ObservedObject var state: DeviceWorkspaceState
    let actions: WorkspaceControlActions

    var body: some View {
        if state.toolbarAtBottom {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) { buttons }.padding(.horizontal, 8)
            }
            .frame(height: 46)
            .background(MCTheme.cardSurface)
        } else {
            // Short landscape windows still need access to every control.
            GeometryReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 6) { buttons }
                        .padding(.vertical, 10)
                        .frame(width: 46).frame(minHeight: proxy.size.height)
                }
            }
            .frame(width: 46)
            .background(MCTheme.cardSurface)
        }
    }

    @ViewBuilder private var buttons: some View {
        Group {
            CompactModeIconButton(icon: "chevron.backward", help: "返回 (⌘B / Esc)", enabled: state.activeSession?.canControl == true, action: actions.back)
            CompactModeIconButton(icon: "circle", help: "主屏幕 (⌘H)", enabled: state.activeSession?.canControl == true, action: actions.home)
            CompactModeIconButton(icon: "rectangle.stack", help: "多任务 / 快启 (⌘S / ⌘K)", enabled: true, action: actions.openTasks)

            Divider().padding(.horizontal, 8)

            if let mirror = state.activeSession {
                CompactModeLiveToolsGroup(mirror: mirror, actions: actions, horizontal: state.toolbarAtBottom)
            } else {
                CompactModeIconButton(icon: "moon.fill", help: "物理息屏", enabled: false, action: {})
                CompactModeIconButton(icon: "camera.fill", help: "原画截图", enabled: false, action: {})
                CompactModeIconButton(icon: "record.circle", help: "MP4 录屏", enabled: false, action: {})
                CompactModeIconButton(icon: "speaker.wave.2.fill", help: "本地声音", enabled: false, action: {})
                CompactModeIconButton(icon: "rotate.right", help: "旋转屏幕", enabled: false, action: {})
            }

            CompactModeIconButton(icon: "hand.tap.fill", help: "连点器与宏", enabled: state.activeSession?.canControl == true, action: actions.openAutoClick)

            Spacer(minLength: 4)

            Divider().padding(.horizontal, 8)

            if let mirror = state.activeSession {
                CompactModeSessionStopButton(mirror: mirror, action: actions.startOrStop)
            } else {
                Button(action: actions.startOrStop) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(state.isConnected ? MCTheme.accent : MCTheme.textTertiary)
                        .frame(width: 32, height: 32)
                        .background(RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous).fill(MCTheme.accentSoft))
                }
                .buttonStyle(.plain)
                .disabled(!state.isConnected)
                .help("开始投屏")
            }
        }
    }
}

private struct CompactModeLiveToolsGroup: View {
    @ObservedObject var mirror: MirrorSession
    let actions: WorkspaceControlActions

    let horizontal: Bool
    var body: some View {
        let controllable = mirror.canControl
        let streaming = mirror.isStreaming
        let layout = horizontal ? AnyLayout(HStackLayout(spacing: 6)) : AnyLayout(VStackLayout(spacing: 6))
        layout {
            CompactModeIconButton(
                icon: mirror.isScreenOffState ? "sun.max.fill" : "moon.fill",
                help: mirror.isScreenOffState ? "点亮手机物理屏 (⌘⇧P)" : "熄灭手机物理屏 (⌘⇧P)",
                enabled: controllable,
                active: mirror.isScreenOffState,
                action: actions.toggleScreenPower
            )
            CompactModeIconButton(
                icon: "camera.fill",
                help: "原画截图 (⌘⇧S)",
                enabled: streaming,
                action: actions.takeScreenshot
            )
            CompactModeIconButton(
                icon: mirror.isRecordingVideo ? "stop.circle.fill" : "record.circle",
                help: mirror.isRecordingVideo ? "停止 MP4 录屏 (⌘⇧E)" : "开始零重编码 MP4 录屏 (⌘⇧E)",
                enabled: streaming || mirror.isRecordingVideo,
                active: mirror.isRecordingVideo,
                danger: mirror.isRecordingVideo,
                action: actions.toggleRecording
            )
            CompactModeIconButton(
                icon: mirror.isAudioMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                help: mirror.isAudioMuted ? "取消静音" : "本地静音",
                enabled: mirror.isAudioAvailable,
                active: mirror.isAudioMuted,
                danger: mirror.isAudioMuted,
                action: actions.toggleMute
            )
            CompactModeIconButton(
                icon: "rotate.right",
                help: "旋转屏幕 (⌘R)",
                enabled: controllable,
                action: actions.rotate
            )
        }
    }
}

private struct CompactModeIconButton: View {
    let icon: String
    let help: String
    let enabled: Bool
    var active: Bool = false
    var danger: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(active ? (danger ? MCTheme.danger : MCTheme.accent) : MCTheme.textPrimary)
                .frame(width: 32, height: 32)
                .background(
                    RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                        .fill(active ? (danger ? MCTheme.dangerSoft : MCTheme.accentSoft) : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.36)
        .help(help)
    }
}

private struct CompactModeSessionStopButton: View {
    @ObservedObject var mirror: MirrorSession
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "stop.fill")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(MCTheme.danger)
                .frame(width: 32, height: 32)
                .background(RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous).fill(MCTheme.dangerSoft))
        }
        .buttonStyle(.plain)
        .disabled(mirror.phase == .stopping)
        .help(mirror.userStopTitle)
    }
}

// MARK: - Idle / Stopped Phone Placeholder Overlay

struct IdlePhonePlaceholderView: View {
    @ObservedObject var state: DeviceWorkspaceState
    let onStartStreaming: () -> Void

    var body: some View {
        ZStack {
            if let snapshot = state.lastFrameSnapshot {
                Image(nsImage: snapshot)
                    .resizable()
                    .scaledToFill()
                    .blur(radius: 14)
                    .opacity(0.32)
            }

            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(Color.black.opacity(0.76))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                )
                .padding(14)

            VStack(spacing: 12) {
                if let mirror = state.activeSession, mirror.phase == .starting {
                    ProgressView()
                        .controlSize(.regular)
                        .colorScheme(.dark)
                    Text("正在连接投屏…")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.white)
                    Text(mirror.statusMessage)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.white.opacity(0.68))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                } else {
                    Image(systemName: state.isConnected ? "iphone.gen3" : "cable.connector.slash")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(Color.white.opacity(0.72))

                    Text(state.isConnected ? "未在投屏 · 息屏待机" : "设备已断开连接")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.white)

                    Text(state.failureMessage ?? "\(state.device.mirrorTitle)\n右侧应用、文件与设置仍可正常管理")
                        .font(.system(size: 11.5))
                        .foregroundStyle(state.failureMessage != nil ? Color.orange : Color.white.opacity(0.65))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)

                    if state.isConnected {
                        Button(action: onStartStreaming) {
                            Label("开始投屏", systemImage: "play.fill")
                        }
                        .buttonStyle(MCButtonStyle(.primary))
                        .padding(.top, 4)
                    }
                }
            }
        }
        .background(Color(red: 0.06, green: 0.07, blue: 0.1))
        .clipped()
    }
}

// MARK: - Right Inspector Pane (5 Unified Tabs)

struct DeviceInspectorView: View {
    @ObservedObject var state: DeviceWorkspaceState
    @ObservedObject var session: SessionManager
    @ObservedObject var fileCoordinator: FilePanelCoordinator
    @ObservedObject var taskModel: TaskSwitcherModel
    let actions: WorkspaceControlActions

    @State private var showingScopeSheet = false

    var body: some View {
        VStack(spacing: 0) {
            tabBar

            Group {
                switch state.activeTab {
                case .control:
                    ScrollView(.vertical, showsIndicators: true) {
                        WorkspaceControlTabView(
                            state: state,
                            session: session,
                            actions: actions
                        )
                        .padding(14)
                    }
                case .tasks:
                    if state.isConnected && taskModel.canQuery {
                        TaskSwitcherView(model: taskModel, isPopover: false)
                            .onAppear { taskModel.setVisible(!state.inspectorHidden) }
                    } else {
                        unavailableCard("当前设备不可用", subtitle: "重新连接设备后可查看任务。")
                    }
                case .apps:
                    if session.canManageApps(on: state.device) {
                        EmbeddedAppManager(
                            session: session,
                            device: state.device,
                            list: $state.appList
                        )
                        .id("\(state.device.id)-\(session.generation ?? 0)")
                    } else {
                        unavailableCard("当前设备暂不可管理应用", subtitle: "请确认设备已授权并具备有效的 ADB transport_id。")
                    }
                case .files:
                    if state.isConnected, state.device.state == .device, state.device.transportId?.isEmpty == false {
                        FileManagerView(viewModel: fileCoordinator.model(for: state.device))
                            .id("\(state.device.id)-\(session.generation ?? 0)")
                    } else {
                        unavailableCard("当前设备暂不可管理文件", subtitle: "请确认设备已授权并具备有效的 ADB transport_id。")
                    }
                case .settings:
                    DeviceSettingsView(
                        session: session,
                        device: state.device,
                        showingScopeSheet: $showingScopeSheet,
                        guardEdits: state.projectionGuard
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            footerBar
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        .background(MCTheme.windowBackground)
        .sheet(isPresented: $showingScopeSheet) {
            ConfigurationScopeSheet()
        }
        .sheet(isPresented: $state.showingDiagnosticsSheet) {
            if let mirror = state.activeSession {
                SessionDiagnosticsSheet(mirror: mirror)
            }
        }
        .onAppear {
            taskModel.setVisible(state.activeTab == .tasks && !state.inspectorHidden)
            if state.activeTab == .settings {
                session.selectedDevice = state.device
                Task { await session.detectVideoEncoders(for: state.device) }
            }
        }
        .onChange(of: state.activeTab) { newTab in
            taskModel.setVisible(newTab == .tasks && !state.inspectorHidden)
            if newTab == .settings {
                session.selectedDevice = state.device
                Task { await session.detectVideoEncoders(for: state.device) }
            }
        }
        .onChange(of: state.inspectorHidden) { collapsed in
            taskModel.setVisible(state.activeTab == .tasks && !collapsed)
        }
    }

    private var tabBar: some View {
        HStack(spacing: 2) {
            ForEach(DeviceInspectorTab.allCases) { tab in
                let selected = state.activeTab == tab
                Button {
                    guard tab != state.activeTab else { return }
                    guard state.projectionGuard.leave() else { return }
                    state.activeTab = tab
                    if tab == .settings {
                        session.selectedDevice = state.device
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(tab.title)
                            .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                        if tab == .tasks, taskModel.runningCount > 0 {
                            Text("\(taskModel.runningCount)")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(selected ? MCTheme.accentSoft : MCTheme.controlWell))
                                .foregroundStyle(selected ? MCTheme.accent : MCTheme.textSecondary)
                        }
                    }
                    .foregroundStyle(selected ? MCTheme.accent : MCTheme.textSecondary)
                    .padding(.horizontal, 12)
                    .frame(height: 40)
                    .overlay(alignment: .bottom) {
                        if selected {
                            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                .fill(MCTheme.accentButton)
                                .frame(height: 2)
                                .padding(.horizontal, 8)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(.horizontal, 8)
        .frame(height: 40)
        .background(MCTheme.cardSurface)
        .overlay(alignment: .bottom) {
            Rectangle().fill(MCTheme.border).frame(height: 1)
        }
    }

    private var footerBar: some View {
        let isClipOwner = state.activeSession.map { session.clipboardOwnerID == $0.id } ?? false
        let clipText = isClipOwner ? "剪贴板焦点" : (session.preferences.load(for: state.device).clipboardSyncEnabled ? "失焦暂停同步" : "剪贴板已关")
        return HStack(spacing: 8) {
            Circle()
                .fill(state.isConnected ? MCTheme.success : MCTheme.warning)
                .frame(width: 6.5, height: 6.5)
            Text("\(state.device.isWifi ? "Wi-Fi" : "USB") · \(state.device.serial)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(MCTheme.textSecondary)
                .lineLimit(1)
            Spacer()
            Text(clipText)
                .font(.system(size: 11, weight: isClipOwner ? .semibold : .regular))
                .foregroundStyle(isClipOwner ? MCTheme.accent : MCTheme.textTertiary)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity)
        .frame(height: 32)
        .background(MCTheme.sidebarBackground)
        .overlay(alignment: .top) {
            Rectangle().fill(MCTheme.border).frame(height: 1)
        }
    }

    private func unavailableCard(_ title: String, subtitle: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "cable.connector.slash")
                .font(.system(size: 24))
                .foregroundStyle(MCTheme.textTertiary)
            Text(title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(MCTheme.textPrimary)
            Text(subtitle)
                .font(.system(size: 12))
                .foregroundStyle(MCTheme.textSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Tab 1: Control Tab

struct WorkspaceControlActions {
    let back: () -> Void
    let home: () -> Void
    let openTasks: () -> Void
    let startOrStop: () -> Void
    let openAutoClick: () -> Void
    let toggleScreenPower: () -> Void
    let toggleMute: () -> Void
    let rotate: () -> Void
    let openNotifications: () -> Void
    let toggleRecording: () -> Void
    let takeScreenshot: () -> Void
    let pressPower: () -> Void
    let volumeUp: () -> Void
    let volumeDown: () -> Void
    let toggleGameMode: () -> Void
    let applyKeyMapPreset: (String) -> Void
    let toggleGroupControl: () -> Void
    let toggleReadOnlyQuick: () -> Void
}

private struct WorkspaceControlTabView: View {
    @ObservedObject var state: DeviceWorkspaceState
    @ObservedObject var session: SessionManager
    @ObservedObject private var keyMap = KeyMapManager.shared
    let actions: WorkspaceControlActions

    var body: some View {
        let mirror = state.activeSession
        let readOnly = session.preferences.load(for: state.device).readOnlyMode

        VStack(alignment: .leading, spacing: 12) {
            // Navigation & Session bar (replaces removed bottom bar)
            MCCard(padding: 8) {
                HStack(spacing: 6) {
                    if let mirror {
                        ControlLiveNavButtons(mirror: mirror, actions: actions)
                    } else {
                        Button(action: actions.back) {
                            Label("返回", systemImage: "chevron.backward")
                        }
                        .buttonStyle(MCButtonStyle(.secondary, compact: true))
                        .disabled(true)

                        Button(action: actions.home) {
                            Label("主屏", systemImage: "circle")
                        }
                        .buttonStyle(MCButtonStyle(.secondary, compact: true))
                        .disabled(true)

                        Button(action: actions.openTasks) {
                            Label("多任务", systemImage: "rectangle.stack")
                        }
                        .buttonStyle(MCButtonStyle(.secondary, compact: true))
                    }

                    Spacer(minLength: 4)

                    if let mirror {
                        ControlLiveSessionButton(mirror: mirror, action: actions.startOrStop)
                    } else {
                        Button(action: actions.startOrStop) {
                            Label("开始投屏", systemImage: "play.fill")
                        }
                        .buttonStyle(MCButtonStyle(.primary, compact: true))
                        .disabled(!state.isConnected)
                    }
                }
            }

            HStack {
                Text("高频设备控制")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(MCTheme.textSecondary)
                Spacer()
                if readOnly {
                    MCPillBadge("只读保护已开启", tone: .warning)
                }
            }

            if let mirror {
                ControlLiveTilesGrid(mirror: mirror, session: session, readOnly: readOnly, actions: actions)
                volumeSliderCard(mirror: mirror, controllable: mirror.canControl)
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 7), GridItem(.flexible(), spacing: 7), GridItem(.flexible(), spacing: 7)], spacing: 7) {
                    controlTile(title: "物理息屏", subtitle: "⌘⇧P", icon: "moon.fill", enabled: false, action: {})
                    controlTile(title: "本地声音", subtitle: "Mac 播放", icon: "speaker.wave.2.fill", enabled: false, action: {})
                    controlTile(title: "旋转屏幕", subtitle: "⌘R", icon: "rotate.right", enabled: false, action: {})
                    controlTile(title: "通知栏", subtitle: "⌘N", icon: "bell.badge", enabled: false, action: {})
                    controlTile(title: "MP4 录屏", subtitle: "零重编码 · ⌘⇧E", icon: "record.circle", enabled: false, action: {})
                    controlTile(title: "原画截图", subtitle: "⌘⇧S", icon: "camera.fill", enabled: false, action: {})
                    controlTile(title: "电源键", subtitle: "锁屏 / 唤醒", icon: "power", enabled: false, action: {})
                    controlTile(
                        title: "只读保护",
                        subtitle: readOnly ? "已锁定输入" : "允许键鼠控制",
                        icon: readOnly ? "lock.fill" : "lock.open",
                        active: readOnly,
                        enabled: true,
                        action: actions.toggleReadOnlyQuick
                    )
                    controlTile(title: "群控同步", subtitle: "广播导航/音量", icon: "person.2.wave.2", enabled: false, action: {})
                }
            }

            keyMapCard(readOnly: readOnly, controllable: mirror?.canControl == true)

            autoClickCard(controllable: mirror?.canControl == true)

            diagnosticsCard(mirror: mirror)
        }
    }

    private func volumeSliderCard(mirror: MirrorSession, controllable: Bool) -> some View {
        VolumeControlRow(mirror: mirror, controllable: controllable, onDown: actions.volumeDown, onUp: actions.volumeUp)
    }

    private func keyMapCard(readOnly: Bool, controllable: Bool) -> some View {
        let opts = session.preferences.load(for: state.device)
        let quickPresets = Array(keyMap.availablePresets.prefix(3))
        return MCCard(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("手游键鼠映射")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(MCTheme.textPrimary)
                    MCPillBadge(
                        readOnly ? "只读暂停" : (opts.keyMapEnabled ? "已启用" : "关闭"),
                        tone: readOnly ? .warning : (opts.keyMapEnabled ? .success : .neutral)
                    )
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { opts.keyMapEnabled },
                        set: { _ in actions.toggleGameMode() }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(readOnly || !controllable)
                }

                if !quickPresets.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(quickPresets) { preset in
                                let active = preset.id == opts.presetID && opts.keyMapEnabled
                                Button(preset.shortTitle) {
                                    actions.applyKeyMapPreset(preset.id)
                                }
                                .buttonStyle(MCButtonStyle(.secondary, compact: true, isActive: active))
                                .disabled(readOnly || !controllable)
                            }
                        }
                    }
                }

                Text("按 ~ 锁定 / 释放视角 · WASD 摇杆 · Alt 自由视角")
                    .font(.system(size: 10.5))
                    .foregroundStyle(MCTheme.textTertiary)
            }
        }
    }

    private func autoClickCard(controllable: Bool) -> some View {
        MCCard(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("连点器与宏（内嵌）")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(MCTheme.textPrimary)
                    if let auto = state.autoClickModel {
                        MCPillBadge(
                            auto.recording ? "录制中" : auto.running ? "运行中" : "就绪",
                            tone: auto.recording ? .danger : auto.running ? .warning : .neutral,
                            showDot: auto.running || auto.recording
                        )
                    }
                    Spacer()
                    if let auto = state.autoClickModel, controllable {
                        Button(state.showingAutoClickEditor ? "收起" : "展开编辑") {
                            withAnimation(.easeOut(duration: 0.16)) {
                                state.showingAutoClickEditor.toggle()
                            }
                            if state.showingAutoClickEditor {
                                auto.loadLibraryIfNeeded()
                            }
                        }
                        .buttonStyle(MCButtonStyle(.secondary, compact: true, isActive: state.showingAutoClickEditor))
                    }
                }

                if let auto = state.autoClickModel, controllable, state.showingAutoClickEditor {
                    AutoClickPanelView(model: auto)
                        .frame(minHeight: 380)
                } else {
                    Text(controllable
                         ? "展开后可在左侧手机画面直接取点/滑动并运行宏（⌘⇧A 运行/停止 · ⌘⇧R 录制）。"
                         : "开始投屏并解除只读后即可使用内嵌连点器与宏录制。")
                        .font(.system(size: 11))
                        .foregroundStyle(MCTheme.textSecondary)
                }
            }
        }
    }

    private func diagnosticsCard(mirror: MirrorSession?) -> some View {
        MCCard(padding: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("连接诊断摘要")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(MCTheme.textPrimary)
                    Spacer()
                    if mirror != nil {
                        Button("完整诊断") {
                            state.showingDiagnosticsSheet = true
                        }
                        .buttonStyle(MCButtonStyle(.ghost, compact: true))
                    }
                }
                if let mirror {
                    DiagnosticsSummaryRows(mirror: mirror, device: state.device)
                } else {
                    Text("\(state.device.isWifi ? "Wi-Fi" : "USB") · \(state.device.serial) · 当前未推流")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(MCTheme.textSecondary)
                }
            }
        }
    }

    private func controlTile(
        title: String,
        subtitle: String,
        icon: String,
        active: Bool = false,
        danger: Bool = false,
        enabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Image(systemName: icon)
                        .font(.system(size: 12, weight: .semibold))
                    Text(title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                }
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(active ? (danger ? MCTheme.danger : MCTheme.accent).opacity(0.85) : MCTheme.textTertiary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .foregroundStyle(active ? (danger ? MCTheme.danger : MCTheme.accent) : MCTheme.textPrimary)
            .background(
                RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                    .fill(active ? (danger ? MCTheme.dangerSoft : MCTheme.accentSoft) : MCTheme.cardSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                    .strokeBorder(active ? (danger ? MCTheme.danger.opacity(0.4) : MCTheme.accentBorder) : MCTheme.border, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.42)
    }
}

private struct ControlLiveNavButtons: View {
    @ObservedObject var mirror: MirrorSession
    let actions: WorkspaceControlActions

    var body: some View {
        let controllable = mirror.canControl
        HStack(spacing: 6) {
            Button(action: actions.back) {
                Label("返回", systemImage: "chevron.backward")
            }
            .buttonStyle(MCButtonStyle(.secondary, compact: true))
            .disabled(!controllable)
            .help("返回 (⌘B / Esc)")

            Button(action: actions.home) {
                Label("主屏", systemImage: "circle")
            }
            .buttonStyle(MCButtonStyle(.secondary, compact: true))
            .disabled(!controllable)
            .help("主屏幕 (⌘H)")

            Button(action: actions.openTasks) {
                Label("多任务", systemImage: "rectangle.stack")
            }
            .buttonStyle(MCButtonStyle(.secondary, compact: true))
            .help("切换到多任务 (⌘S)")
        }
    }
}

private struct ControlLiveSessionButton: View {
    @ObservedObject var mirror: MirrorSession
    let action: () -> Void

    var body: some View {
        let title: String = {
            if mirror.phase == .stopping { return "停止中" }
            if mirror.phase == .starting { return "取消连接" }
            return "停止投屏"
        }()
        Button(action: action) {
            Label(title, systemImage: "stop.fill")
        }
        .buttonStyle(MCButtonStyle(.destructiveOutline, compact: true))
        .disabled(mirror.phase == .stopping)
    }
}

private struct ControlLiveTilesGrid: View {
    @ObservedObject var mirror: MirrorSession
    @ObservedObject var session: SessionManager
    let readOnly: Bool
    let actions: WorkspaceControlActions

    var body: some View {
        let streaming = mirror.isStreaming
        let controllable = mirror.canControl
        let isLeader = session.groupControlEnabled && session.groupControlLeaderID == mirror.id
        let isFollower = session.groupControlEnabled && !isLeader && controllable

        LazyVGrid(columns: [GridItem(.flexible(), spacing: 7), GridItem(.flexible(), spacing: 7), GridItem(.flexible(), spacing: 7)], spacing: 7) {
            tile(
                title: mirror.isScreenOffState ? "点亮屏幕" : "物理息屏",
                subtitle: mirror.isScreenOffState ? "已熄灭省电" : "⌘⇧P",
                icon: mirror.isScreenOffState ? "sun.max.fill" : "moon.fill",
                active: mirror.isScreenOffState,
                enabled: controllable,
                action: actions.toggleScreenPower
            )
            tile(
                title: mirror.isAudioMuted ? "已静音" : "本地声音",
                subtitle: mirror.isAudioMuted ? "点击恢复" : "Mac 播放",
                icon: mirror.isAudioMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                active: mirror.isAudioMuted,
                danger: mirror.isAudioMuted,
                enabled: mirror.isAudioAvailable,
                action: actions.toggleMute
            )
            tile(title: "旋转屏幕", subtitle: "⌘R", icon: "rotate.right", enabled: controllable, action: actions.rotate)
            tile(title: "通知栏", subtitle: "⌘N", icon: "bell.badge", enabled: controllable, action: actions.openNotifications)
            tile(
                title: mirror.isRecordingVideo ? "停止录屏" : "MP4 录屏",
                subtitle: "零重编码 · ⌘⇧E",
                icon: mirror.isRecordingVideo ? "stop.circle.fill" : "record.circle",
                active: mirror.isRecordingVideo,
                danger: mirror.isRecordingVideo,
                enabled: streaming || mirror.isRecordingVideo,
                action: actions.toggleRecording
            )
            tile(title: "原画截图", subtitle: "⌘⇧S", icon: "camera.fill", enabled: streaming, action: actions.takeScreenshot)
            tile(title: "电源键", subtitle: "锁屏 / 唤醒", icon: "power", enabled: controllable, action: actions.pressPower)
            tile(
                title: "只读保护",
                subtitle: readOnly ? "已锁定输入" : "允许键鼠控制",
                icon: readOnly ? "lock.fill" : "lock.open",
                active: readOnly,
                enabled: true,
                action: actions.toggleReadOnlyQuick
            )
            tile(
                title: isLeader ? "群控主控中" : "群控同步",
                subtitle: isLeader ? "点击关闭" : isFollower ? "当前为跟随" : "广播导航/音量",
                icon: "person.2.wave.2",
                active: isLeader,
                enabled: controllable,
                action: actions.toggleGroupControl
            )
        }
    }

    private func tile(
        title: String,
        subtitle: String,
        icon: String,
        active: Bool = false,
        danger: Bool = false,
        enabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Image(systemName: icon)
                        .font(.system(size: 12, weight: .semibold))
                    Text(title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                }
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(active ? (danger ? MCTheme.danger : MCTheme.accent).opacity(0.85) : MCTheme.textTertiary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .foregroundStyle(active ? (danger ? MCTheme.danger : MCTheme.accent) : MCTheme.textPrimary)
            .background(
                RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                    .fill(active ? (danger ? MCTheme.dangerSoft : MCTheme.accentSoft) : MCTheme.cardSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                    .strokeBorder(active ? (danger ? MCTheme.danger.opacity(0.4) : MCTheme.accentBorder) : MCTheme.border, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.42)
    }
}

private struct VolumeControlRow: View {
    @ObservedObject var mirror: MirrorSession
    let controllable: Bool
    let onDown: () -> Void
    let onUp: () -> Void

    var body: some View {
        MCCard(padding: 10) {
            HStack(spacing: 8) {
                Button(action: onDown) {
                    Image(systemName: "speaker.minus.fill").font(.system(size: 11))
                }
                .buttonStyle(MCButtonStyle(.secondary, compact: true, iconOnly: true))
                .disabled(!controllable)

                Text("音量")
                    .font(.system(size: 11.5))
                    .foregroundStyle(MCTheme.textSecondary)

                Slider(value: $mirror.playbackVolume, in: 0...1)
                    .controlSize(.small)
                    .disabled(!mirror.isAudioAvailable)

                Text("\(Int(round(mirror.playbackVolume * 100)))%")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(MCTheme.textSecondary)
                    .frame(width: 34, alignment: .trailing)

                Button(action: onUp) {
                    Image(systemName: "speaker.plus.fill").font(.system(size: 11))
                }
                .buttonStyle(MCButtonStyle(.secondary, compact: true, iconOnly: true))
                .disabled(!controllable)
            }
        }
    }
}

private struct DiagnosticsSummaryRows: View {
    @ObservedObject var mirror: MirrorSession
    let device: ADBDevice

    var body: some View {
        let t = mirror.liveTelemetry
        VStack(spacing: 5) {
            row("ADB 通道", "\(device.isWifi ? "Wi-Fi" : "USB") · \(device.serial)")
            row("VideoToolbox", mirror.isStreaming ? "\(t.codecName) · \(Int(round(t.fps))) fps · \(String(format: "%.1f", t.decodeLatencyMs)) ms" : mirror.phase.rawValue)
            row("控制与剪贴板", mirror.options.readOnlyMode ? "只读" : (mirror.ownsClipboard ? "焦点自动同步中" : "手动 ⌘V"))
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k).font(.system(size: 11)).foregroundStyle(MCTheme.textSecondary)
            Spacer()
            Text(v).font(.system(size: 11, design: .monospaced)).foregroundStyle(MCTheme.textPrimary).lineLimit(1)
        }
    }
}
