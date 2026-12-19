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
    @Published var settingsDirty = false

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

            Button(action: onToggleCollapse) {
                HStack(spacing: 4) {
                    if state.isInspectorCollapsed {
                        Text("展开管理")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    Image(systemName: "sidebar.right")
                        .font(.system(size: 12.5, weight: .medium))
                }
            }
            .buttonStyle(MCButtonStyle(state.isInspectorCollapsed ? .secondary : .ghost, compact: true, isActive: state.isInspectorCollapsed))
            .help(state.isInspectorCollapsed ? "展开设备管理区 (⌘])" : "收起设备管理区进入纯净投屏 (⌘])")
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

// MARK: - Bottom Compact Action Bar under Phone Pane

struct WorkspaceBottomBarView: View {
    @ObservedObject var state: DeviceWorkspaceState
    let onBack: () -> Void
    let onHome: () -> Void
    let onTasks: () -> Void
    let onToggleScreenPower: () -> Void
    let onScreenshot: () -> Void
    let onToggleRecording: () -> Void
    let onStartOrStop: () -> Void

    var body: some View {
        let mirror = state.activeSession
        let streaming = mirror?.isStreaming == true
        let controllable = mirror?.canControl == true
        let screenOff = mirror?.isScreenOffState == true
        let recording = mirror?.isRecordingVideo == true
        let starting = mirror?.phase == .starting
        let stopping = mirror?.phase == .stopping

        HStack(spacing: 2) {
            Button(action: onBack) {
                Image(systemName: "chevron.backward").font(.system(size: 13.5, weight: .semibold))
            }
            .buttonStyle(MCButtonStyle(.ghost, iconOnly: true))
            .disabled(!controllable)
            .help("返回 (⌘B / Esc)")

            Button(action: onHome) {
                Image(systemName: "circle").font(.system(size: 13.5, weight: .semibold))
            }
            .buttonStyle(MCButtonStyle(.ghost, iconOnly: true))
            .disabled(!controllable)
            .help("主屏幕 (⌘H)")

            Button(action: onTasks) {
                Image(systemName: "rectangle.stack").font(.system(size: 13, weight: .medium))
            }
            .buttonStyle(MCButtonStyle(.ghost, iconOnly: true, isActive: state.activeTab == .tasks && !state.isInspectorCollapsed))
            .help("多任务 (⌘S)")

            Rectangle().fill(MCTheme.border).frame(width: 1, height: 18).padding(.horizontal, 4)

            Button(action: onToggleScreenPower) {
                Image(systemName: screenOff ? "sun.max.fill" : "moon.fill")
                    .font(.system(size: 13, weight: .medium))
            }
            .buttonStyle(MCButtonStyle(.ghost, iconOnly: true, isActive: screenOff))
            .disabled(!controllable)
            .help(screenOff ? "点亮手机物理屏 (⌘⇧P)" : "熄灭手机物理屏 (⌘⇧P)")

            Button(action: onScreenshot) {
                Image(systemName: "camera.fill").font(.system(size: 12.5, weight: .medium))
            }
            .buttonStyle(MCButtonStyle(.ghost, iconOnly: true))
            .disabled(!streaming)
            .help("原画截图 (⌘⇧S)")

            Button(action: onToggleRecording) {
                Image(systemName: recording ? "stop.circle.fill" : "record.circle")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(recording ? MCTheme.danger : MCTheme.textSecondary)
            }
            .buttonStyle(MCButtonStyle(.ghost, iconOnly: true, isActive: recording))
            .disabled(!streaming && !recording)
            .help(recording ? "停止 MP4 录屏 (⌘⇧E)" : "开始零重编码 MP4 录屏 (⌘⇧E)")

            Spacer(minLength: 4)

            if mirror != nil {
                Button(stopping ? "停止中" : starting ? "取消" : "停止", action: onStartOrStop)
                    .buttonStyle(MCButtonStyle(.destructiveOutline, compact: true))
                    .disabled(stopping)
            } else {
                Button(action: onStartOrStop) {
                    Label("投屏", systemImage: "play.fill")
                }
                .buttonStyle(MCButtonStyle(.primary, compact: true))
                .disabled(!state.isConnected)
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .frame(height: 44)
        .background(MCTheme.cardSurface)
        .overlay(alignment: .top) {
            Rectangle().fill(MCTheme.border).frame(height: 1)
        }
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
                    TaskSwitcherView(model: taskModel, isPopover: false)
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
                    if state.device.state == .device, state.device.transportId?.isEmpty == false {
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
            taskModel.setVisible(state.activeTab == .tasks && !state.isInspectorCollapsed)
            if state.activeTab == .settings {
                session.selectedDevice = state.device
                Task { await session.detectVideoEncoders(for: state.device) }
            }
        }
        .onChange(of: state.activeTab) { newTab in
            taskModel.setVisible(newTab == .tasks && !state.isInspectorCollapsed)
            if newTab == .settings {
                session.selectedDevice = state.device
                Task { await session.detectVideoEncoders(for: state.device) }
            }
        }
        .onChange(of: state.isInspectorCollapsed) { collapsed in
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
        .frame(height: 44)
        .background(MCTheme.cardSurface)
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
        let streaming = mirror?.isStreaming == true
        let controllable = mirror?.canControl == true
        let readOnly = session.preferences.load(for: state.device).readOnlyMode
        let isLeader = mirror.map { session.groupControlEnabled && session.groupControlLeaderID == $0.id } ?? false
        let isFollower = session.groupControlEnabled && !isLeader && controllable

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("高频设备控制")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(MCTheme.textSecondary)
                Spacer()
                if readOnly {
                    MCPillBadge("只读保护已开启", tone: .warning)
                }
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 7), GridItem(.flexible(), spacing: 7), GridItem(.flexible(), spacing: 7)], spacing: 7) {
                controlTile(
                    title: (mirror?.isScreenOffState == true) ? "点亮屏幕" : "物理息屏",
                    subtitle: (mirror?.isScreenOffState == true) ? "已熄灭省电" : "⌘⇧P",
                    icon: (mirror?.isScreenOffState == true) ? "sun.max.fill" : "moon.fill",
                    active: mirror?.isScreenOffState == true,
                    enabled: controllable,
                    action: actions.toggleScreenPower
                )
                controlTile(
                    title: (mirror?.isAudioMuted == true) ? "已静音" : "本地声音",
                    subtitle: (mirror?.isAudioMuted == true) ? "点击恢复" : "Mac 播放",
                    icon: (mirror?.isAudioMuted == true) ? "speaker.slash.fill" : "speaker.wave.2.fill",
                    active: mirror?.isAudioMuted == true,
                    danger: mirror?.isAudioMuted == true,
                    enabled: mirror?.isAudioAvailable == true,
                    action: actions.toggleMute
                )
                controlTile(
                    title: "旋转屏幕",
                    subtitle: "⌘R",
                    icon: "rotate.right",
                    enabled: controllable,
                    action: actions.rotate
                )
                controlTile(
                    title: "通知栏",
                    subtitle: "⌘N",
                    icon: "bell.badge",
                    enabled: controllable,
                    action: actions.openNotifications
                )
                controlTile(
                    title: (mirror?.isRecordingVideo == true) ? "停止录屏" : "MP4 录屏",
                    subtitle: "零重编码 · ⌘⇧E",
                    icon: (mirror?.isRecordingVideo == true) ? "stop.circle.fill" : "record.circle",
                    active: mirror?.isRecordingVideo == true,
                    danger: mirror?.isRecordingVideo == true,
                    enabled: streaming || mirror?.isRecordingVideo == true,
                    action: actions.toggleRecording
                )
                controlTile(
                    title: "原画截图",
                    subtitle: "⌘⇧S",
                    icon: "camera.fill",
                    enabled: streaming,
                    action: actions.takeScreenshot
                )
                controlTile(
                    title: "电源键",
                    subtitle: "锁屏 / 唤醒",
                    icon: "power",
                    enabled: controllable,
                    action: actions.pressPower
                )
                controlTile(
                    title: "只读保护",
                    subtitle: readOnly ? "已锁定输入" : "允许键鼠控制",
                    icon: readOnly ? "lock.fill" : "lock.open",
                    active: readOnly,
                    enabled: true,
                    action: actions.toggleReadOnlyQuick
                )
                controlTile(
                    title: isLeader ? "群控主控中" : "群控同步",
                    subtitle: isLeader ? "点击关闭" : isFollower ? "当前为跟随" : "广播导航/音量",
                    icon: "person.2.wave.2",
                    active: isLeader,
                    enabled: controllable,
                    action: actions.toggleGroupControl
                )
            }

            if let mirror {
                volumeSliderCard(mirror: mirror, controllable: controllable)
            }

            keyMapCard(readOnly: readOnly, controllable: controllable)

            autoClickCard(controllable: controllable)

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
