import MetalCastCore
import SwiftUI

public struct DashboardView: View {
    @ObservedObject var session = SessionManager.shared
    @ObservedObject var keyMap = KeyMapManager.shared
    @ObservedObject var fileCoordinator = FileManagerWindowCoordinator.shared

    @State private var showingWirelessSheet = false
    private var isAppSession: Bool { session.selectedSession?.projection != nil }
    @State private var showingPreferencesDrawer = false
    @State private var showingShortcutsModal = false
    @State private var showingKeyMapPopover = false

    public init() {}

    private var hasActiveOverlay: Bool {
        showingPreferencesDrawer || showingShortcutsModal
    }

    private var nonDefaultAdvancedPreferenceCount: Int {
        var count = 0
        if session.options.audioSource != .output { count += 1 }
        if session.options.audioDuplicate { count += 1 }
        if session.options.captureOrientation != .auto { count += 1 }
        if !session.options.stayAwake { count += 1 }
        if session.options.powerOffOnClose { count += 1 }
        if session.options.showTouches { count += 1 }
        if session.options.readOnlyMode { count += 1 }
        if !session.options.clipboardSyncEnabled { count += 1 }
        if session.options.invertScroll { count += 1 }
        if session.options.rightClickAction != .back { count += 1 }
        if session.screenshotCopyOnly || session.hasValidCustomScreenshotDirectory { count += 1 }
        return count
    }

    private var hasAnyNonDefaultAdvancedPreference: Bool {
        nonDefaultAdvancedPreferenceCount > 0
    }

    // These switches change server launch flags. Never display a permission the active server lacks.
    private func confirmStopForPrivacyChange() -> Bool {
        let mirrors = session.selectedSessions
        guard let mirror = mirrors.first else { return true }
        let alert = NSAlert()
        alert.messageText = "更改设置需要停止 \(mirror.device.mirrorTitle) 的投屏"
        alert.informativeText = "这台设备的 \(mirrors.count) 个窗口、连点和录制都会结束。请先保存内容。"
        alert.addButton(withTitle: "停止投屏并更改")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        guard session.selectedSessions.map(\.id) == mirrors.map(\.id) else { return false }
        for item in mirrors { item.stop() }
        return true
    }

    private func privacySetting(_ value: Binding<Bool>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue }, set: { requested in
            guard requested != value.wrappedValue, confirmStopForPrivacyChange() else { return }
            value.wrappedValue = requested
        })
    }

    private func resetAdvancedPreferencesToDefaults() {
        if !isAppSession && (session.options.readOnlyMode || !session.options.clipboardSyncEnabled) && !confirmStopForPrivacyChange() { return }
        session.options.audioSource = .output
        session.options.audioDuplicate = false
        session.options.captureOrientation = .auto
        session.options.stayAwake = true
        session.options.powerOffOnClose = false
        session.options.showTouches = false
        session.options.readOnlyMode = false
        session.options.clipboardSyncEnabled = true
        session.options.invertScroll = false
        session.options.rightClickAction = .back
        session.screenshotCopyOnly = false
        session.screenshotDirectoryPath = ""
    }

    public var body: some View {
        ZStack {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    sidebarView
                        .frame(width: 254)

                    Rectangle()
                        .fill(MCTheme.border)
                        .frame(width: 1)

                    workspaceView
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                Rectangle()
                    .fill(MCTheme.borderSubtle)
                    .frame(height: 1)

                footerStatusBar
            }
            .allowsHitTesting(!hasActiveOverlay)

            if showingPreferencesDrawer {
                Color.black.opacity(0.32)
                    .ignoresSafeArea()
                    .onTapGesture {
                        withAnimation(.easeOut(duration: 0.18)) {
                            showingPreferencesDrawer = false
                        }
                    }
                    .transition(.opacity)
                    .zIndex(10)

                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    advancedPreferencesDrawer
                }
                .transition(.move(edge: .trailing))
                .zIndex(11)
            }

            if showingShortcutsModal {
                Color.black.opacity(0.42)
                    .ignoresSafeArea()
                    .onTapGesture {
                        withAnimation(.easeOut(duration: 0.15)) {
                            showingShortcutsModal = false
                        }
                    }
                    .transition(.opacity)
                    .zIndex(20)

                shortcutsCheatSheetModal
                    .transition(.scale(scale: 0.96).combined(with: .opacity))
                    .zIndex(21)
            }

            if hasActiveOverlay {
                Button("") {
                    withAnimation(.easeOut(duration: 0.16)) {
                        showingPreferencesDrawer = false
                        showingShortcutsModal = false
                    }
                }
                .keyboardShortcut(.cancelAction)
                .frame(width: 0, height: 0)
                .opacity(0)
                .buttonStyle(.plain)
                .accessibilityHidden(true)
            }
        }
        .background(MCTheme.windowBackground)
        .frame(minWidth: 880, minHeight: 600)
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button {
                    withAnimation(.easeOut(duration: 0.2)) {
                        showingShortcutsModal = false
                        showingPreferencesDrawer.toggle()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 12, weight: .medium))
                        Text("进阶偏好")
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                        if nonDefaultAdvancedPreferenceCount > 0 {
                            Text("\(nonDefaultAdvancedPreferenceCount)")
                                .font(.system(size: 10, weight: .semibold))
                                .monospacedDigit()
                                .foregroundColor(.white)
                                .padding(.horizontal, 5)
                                .frame(minWidth: 16, minHeight: 16)
                                .background(Capsule().fill(MCTheme.accent))
                        }
                    }
                    .padding(.leading, 4)
                    .padding(.trailing, 6)
                    .foregroundStyle(showingPreferencesDrawer ? MCTheme.accent : MCTheme.textPrimary)
                }
                .help("打开进阶音频、方向、电源、只读、剪贴板与截图设置")
            }

            if #available(macOS 26.0, *) {
                ToolbarSpacer(.fixed, placement: .automatic)
            }

            ToolbarItem(placement: .automatic) {
                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        showingPreferencesDrawer = false
                        showingShortcutsModal.toggle()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "questionmark.circle")
                            .font(.system(size: 12, weight: .medium))
                        Text("快捷键")
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                    }
                    .padding(.leading, 4)
                    .padding(.trailing, 6)
                    .foregroundStyle(showingShortcutsModal ? MCTheme.accent : MCTheme.textPrimary)
                }
                .keyboardShortcut("/", modifiers: .command)
                .help("投屏窗口快捷键速查 (⌘/)")
            }
        }
        .onAppear {
            Task {
                await session.refreshDevices()
                keyMap.refreshPresets()
            }
        }
        .sheet(isPresented: $showingWirelessSheet) {
            if #available(macOS 13.3, *) {
                WirelessConnectSheet(session: session)
                    .presentationBackground(MCTheme.cardSurface)
            } else {
                WirelessConnectSheet(session: session)
            }
        }
    }

    // MARK: - Left Sidebar (Connected Devices Only + Compact Wireless Sheet Trigger)

    private var sidebarView: some View {
        VStack(spacing: 0) {
            HStack {
                Text("已连接设备")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(MCTheme.textTertiary)
                Spacer()
                HStack(spacing: 4) {
                    Button(action: {
                        showingWirelessSheet = true
                    }) {
                        Image(systemName: "plus")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .buttonStyle(MCButtonStyle(.ghost, iconOnly: true))
                    .help("无线发现与手动 IP 连接")

                    Button(action: {
                        Task { await session.refreshDevices() }
                    }) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .buttonStyle(MCButtonStyle(.ghost, iconOnly: true))
                    .help("刷新已连接设备")
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 8)

            if session.devices.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "iphone.slash")
                        .font(.system(size: 22))
                        .foregroundColor(MCTheme.textTertiary)
                    Text("未检测到已连接设备")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(MCTheme.textSecondary)
                    Text("通过 USB 接入手机开启调试，或点击下方连接无线设备")
                        .font(.system(size: 11))
                        .foregroundColor(MCTheme.textTertiary)
                        .multilineTextAlignment(.center)
                }
                .padding(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(session.devices) { device in
                            DeviceSidebarRow(
                                device: device,
                                phase: session.sessions(for: device).first(where: \.isStreaming)?.phase ?? session.sessions(for: device).first?.phase,
                                failure: session.failures[device.id],
                                isSelected: session.selectedDevice?.id == device.id
                            ) {
                                session.selectedDevice = device
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                }
            }

            VStack(spacing: 0) {
                Rectangle()
                    .fill(MCTheme.borderSubtle)
                    .frame(height: 1)
                    .padding(.horizontal, 12)

                WirelessTriggerButton(nearbyCount: session.discoveredWirelessDevices.count) {
                    showingWirelessSheet = true
                }
                .padding(12)
            }
        }
        .background(MCTheme.sidebarBackground)
    }

    // MARK: - Right Workspace (Zero-Tab Scheme A)

    private var workspaceView: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 10) {
                heroDeviceCard

                workspaceStatusSlot

                coreWorkbenchGrid

                if isAppSession {
                    Label("应用窗口不转发音频和自动同步剪贴板。可在各窗口工具栏重启应用或单独置顶。", systemImage: "rectangle.on.rectangle")
                        .font(.callout).foregroundStyle(MCTheme.textSecondary)
                    Text("应用跳转可能显示其他界面。关闭窗口会移除虚拟屏任务，请先保存内容。")
                        .font(.caption).foregroundStyle(MCTheme.textTertiary)
                } else {
                    keyMapCard
                    workspaceFootnote
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private var heroDeviceCard: some View {
        if let device = session.selectedDevice {
            let isFileReady = device.state == .device && device.transportId != nil
            MCCard(padding: 14) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 14) {
                        heroIdentityView(for: device)
                            .frame(minWidth: 220, maxWidth: .infinity, alignment: .leading)
                        heroActionsRow(for: device, isFileReady: isFileReady)
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        heroIdentityView(for: device)
                        heroActionsRow(for: device, isFileReady: isFileReady)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        } else {
            MCCard(padding: 18) {
                HStack(spacing: 12) {
                    Image(systemName: "ipad.and.iphone")
                        .font(.system(size: 20))
                        .foregroundColor(MCTheme.textTertiary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("未选择操作设备")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(MCTheme.textPrimary)
                        Text("请在左侧已连接设备列表中点选一台设备，或打开无线连接与发现接入手机。")
                            .font(.system(size: 12))
                            .foregroundColor(MCTheme.textSecondary)
                    }
                    Spacer()
                    Button("无线连接与发现") {
                        showingWirelessSheet = true
                    }
                    .buttonStyle(MCButtonStyle(.secondary))
                    .fixedSize()
                }
            }
        }
    }

    private func heroIdentityView(for device: ADBDevice) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(device.model ?? "Android 设备")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundColor(MCTheme.textPrimary)
                    .lineLimit(1)

                MCPillBadge(
                    statusTitle(for: device.state),
                    tone: device.state == .device ? .success : .warning
                )
                .fixedSize()

                MCPillBadge(
                    device.isWifi ? "Wi-Fi 无线" : "USB 有线",
                    tone: .neutral
                )
                .fixedSize()
            }

            HStack(spacing: 6) {
                MCPillBadge(device.serial, tone: .neutral, monospaced: true)
                    .fixedSize()
                if let tid = device.transportId {
                    MCPillBadge("tid:\(tid)", tone: .neutral, monospaced: true)
                        .fixedSize()
                }
            }

            if session.mode(for: device) == .applications {
                Label("已打开 \(session.sessions(for: device).count) 个应用窗口", systemImage: "rectangle.on.rectangle")
                    .font(.callout.weight(.medium)).foregroundStyle(MCTheme.accent).lineLimit(1)
            }
            if let failure = session.failures[device.id] {
                Text(failure)
                    .font(.system(size: 11.5))
                    .foregroundColor(MCTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if device.state == .device && device.transportId == nil {
                Text("当前连接缺少 transport_id，请升级或重新初始化 ADB 连接后使用文件和应用管理")
                    .font(.system(size: 11.5))
                    .foregroundColor(MCTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            } else if device.state != .device {
                Text("当前设备状态为 \(device.state.rawValue)，请在手机端确认 USB 调试授权")
                    .font(.system(size: 11.5))
                    .foregroundColor(MCTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func heroActionsRow(for device: ADBDevice, isFileReady: Bool) -> some View {
        HStack(spacing: 8) {
            Button(action: {
                fileCoordinator.openOrFocus(device: device)
            }) {
                Label(
                    fileCoordinator.isWindowOpen(for: device) ? "置前文件窗口" : "手机文件",
                    systemImage: "folder"
                )
                .lineLimit(1)
            }
            .buttonStyle(MCButtonStyle(.secondary))
            .fixedSize()
            .disabled(!isFileReady)
            .help("打开独立手机文件管理窗口（不依赖投屏状态）")

            if !device.isWifi {
                Button(action: {
                    let mirrors = session.sessions(for: device)
                    if let mirror = mirrors.first {
                        let alert = NSAlert()
                        alert.messageText = "将 \(mirror.device.mirrorTitle) 切换到无线连接？"
                        alert.informativeText = "这台设备的投屏、连点和录制会停止。切换后可重新开始投屏。"
                        alert.addButton(withTitle: "停止并切换")
                        alert.addButton(withTitle: "取消")
                        guard alert.runModal() == .alertFirstButtonReturn else { return }
                    }
                    Task { await session.switchToWireless(device, stopping: mirrors) }
                }) {
                    if session.switchingSerial == device.serial {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text("切换无线中…")
                                .lineLimit(1)
                        }
                    } else {
                        Label("一键切无线", systemImage: "bolt.fill")
                            .lineLimit(1)
                    }
                }
                .buttonStyle(MCButtonStyle(.secondary))
                .fixedSize()
                .disabled(device.state != .device || session.isSwitchingWireless || session.packageOperations.contains(device.id) || session.sessions(for: device).contains { $0.phase == .stopping })
                .help("自动开启 tcpip 5555 并连入无线")
            }

            Button {
                AppManagerWindowCoordinator.shared.openOrFocus(device)
            } label: {
                Label("应用管理", systemImage: "square.grid.2x2")
            }
            .buttonStyle(MCButtonStyle(.secondary))
            .fixedSize()
            .disabled(!session.canManageApps(on: device))
            .help("管理已安装的应用、安装 APK 或开启多个应用窗口")

            if let mirror = session.session(for: device) {
                if mirror.isStreaming {
                    Button("显示窗口") { mirror.focus() }
                        .buttonStyle(MCButtonStyle(.secondary))
                        .fixedSize()
                }
                Button {
                    mirror.stop()
                } label: {
                    Label(mirror.phase == .starting ? "取消连接" : mirror.isStreaming ? "停止投屏" : "停止中",
                          systemImage: "stop.fill")
                }
                .buttonStyle(MCButtonStyle(.destructive))
                .fixedSize()
                .disabled(mirror.phase == .stopping)
            } else {
                let locked = session.mode(for: device) == .applications
                Button {
                    session.startOrFocus(device: device)
                } label: {
                    Label("整机投屏", systemImage: locked ? "lock.fill" : "play.fill")
                }
                .buttonStyle(MCButtonStyle(.primary))
                .fixedSize()
                .disabled(locked || device.state != .device || session.switchingSerial == device.serial || session.packageOperations.contains(device.id))
                .help(locked ? "请先关闭这台设备的所有应用投屏窗口" : "投屏手机主屏幕")
            }
        }
    }

    @ViewBuilder
    private var workspaceStatusSlot: some View {
        if isAppSession, let device = session.selectedDevice {
            MCCard(padding: 12) {
                VStack(spacing: 8) {
                    HStack {
                        Text("应用投屏").font(.headline)
                        Text("全部关闭后可开启整机投屏").font(.caption).foregroundStyle(MCTheme.textSecondary)
                        Spacer()
                        Button("全部停止") { session.stopSessions(for: device) }
                            .buttonStyle(MCButtonStyle(.destructiveOutline, compact: true))
                            .disabled(!session.selectedSessions.contains(where: \.canStop))
                    }
                    ForEach(session.selectedSessions) { mirror in
                        Divider()
                        AppStreamRow(mirror: mirror)
                    }
                }
            }
        } else if let mirror = session.selectedSession, mirror.isStreaming {
            MirrorTelemetryView(mirror: mirror)
        } else {
            activeOverrideStrip
        }
    }

    private struct AppStreamRow: View {
        @ObservedObject var mirror: MirrorSession
        var body: some View {
            let stats = mirror.liveTelemetry
            HStack(spacing: 9) {
                Text(mirror.appTitle ?? "").lineLimit(1).fontWeight(.medium)
                if mirror.projection?.allowClipboardPaste == true {
                    Image(systemName: "doc.on.clipboard").help("已允许中文输入和手动粘贴")
                }
                Spacer(minLength: 0)
                if mirror.isStreaming {
                    Text("\(stats.width) × \(stats.height)   \(Int(stats.fps)) fps")
                        .font(.caption.monospacedDigit()).foregroundStyle(MCTheme.textSecondary)
                }
                MCPillBadge(mirror.phase.rawValue, tone: mirror.isStreaming ? .success : .neutral)
                Button("显示") { mirror.focus() }
                    .buttonStyle(MCButtonStyle(.secondary, compact: true)).disabled(!mirror.isStreaming)
                Button(mirror.restartPending ? "取消重启" : mirror.phase == .starting ? "取消" : "停止") { mirror.stop() }
                    .buttonStyle(MCButtonStyle(.destructiveOutline, compact: true)).disabled(!mirror.canStop)
            }
            .help(mirror.projection?.app.id ?? "")
        }
    }

    private struct MirrorTelemetryView: View {
        @ObservedObject var mirror: MirrorSession

        var body: some View {
            let telemetry = mirror.liveTelemetry
            return ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    liveTelemetryMetricsGroup(telemetry)
                    Spacer(minLength: 8)
                    HStack(spacing: 8) {
                        Text("Metal NV12 0-Copy")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundColor(MCTheme.textTertiary)
                            .lineLimit(1)
                        liveTelemetryTimerBadge(telemetry.elapsedSeconds)
                    }
                    .fixedSize()
                }

                HStack(spacing: 8) {
                    liveTelemetryMetricsGroup(telemetry)
                    Spacer(minLength: 8)
                    liveTelemetryTimerBadge(telemetry.elapsedSeconds)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        liveTelemetryMetricsGroup(telemetry)
                        liveTelemetryTimerBadge(telemetry.elapsedSeconds)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                    .fill(MCTheme.cardSubtle)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                    .strokeBorder(MCTheme.success.opacity(0.28), lineWidth: 1)
            )
        }

        private func liveTelemetryMetricsGroup(_ t: LiveStreamTelemetry) -> some View {
            HStack(spacing: 7) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(MCTheme.success)
                        .frame(width: 6, height: 6)
                    Text("实时串流")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(MCTheme.success)
                }
                .fixedSize()

                telemetryDotSeparator

                Text(t.fps > 0.1 ? String(format: "%.1f fps", t.fps) : "-- fps")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(MCTheme.textPrimary)
                    .monospacedDigit()

                telemetryDotSeparator

                Text(t.bitrateMbps > 0.05 ? String(format: "%.1f Mbps", t.bitrateMbps) : "-- Mbps")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(MCTheme.textPrimary)
                    .monospacedDigit()

                telemetryDotSeparator

                HStack(spacing: 3) {
                    Text("解码")
                        .font(.system(size: 11))
                        .foregroundColor(MCTheme.textTertiary)
                    Text(t.decodeLatencyMs > 0.05 ? String(format: "%.1f ms", t.decodeLatencyMs) : "--")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(MCTheme.textPrimary)
                        .monospacedDigit()
                }

                if t.width > 0 && t.height > 0 {
                    telemetryDotSeparator
                    Text("\(t.width)×\(t.height)")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(MCTheme.textPrimary)
                        .monospacedDigit()
                }
            }
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
        }

        private var telemetryDotSeparator: some View {
            Text("·")
                .font(.system(size: 11))
                .foregroundColor(MCTheme.textTertiary.opacity(0.75))
        }

        private func liveTelemetryTimerBadge(_ seconds: Int) -> some View {
            Text(DashboardView.formatDuration(seconds))
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .foregroundColor(MCTheme.textSecondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(MCTheme.controlWell)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(MCTheme.borderSubtle, lineWidth: 1)
                )
                .fixedSize()
        }
    }

    @ViewBuilder
    private var activeOverrideStrip: some View {
        let hasMicOverride = session.options.isAudioEnabled && session.options.audioSource == .mic
        let hasOrientationOverride = session.options.captureOrientation != .auto
        if session.options.readOnlyMode || hasMicOverride || hasOrientationOverride {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    if session.options.readOnlyMode {
                        overrideAlertPill("只读模式已开启（键鼠与熄屏已禁用）· 点击调整", isWarning: true)
                    }
                    if hasMicOverride {
                        overrideAlertPill("音频来源：手机麦克风 · 点击调整", isWarning: false)
                    }
                    if hasOrientationOverride {
                        overrideAlertPill("采集方向锁定：\(session.options.captureOrientation.title) · 点击调整", isWarning: false)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func overrideAlertPill(_ text: String, isWarning: Bool) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.2)) {
                showingShortcutsModal = false
                showingPreferencesDrawer = true
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: 11, weight: .semibold))
                Text(text)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundColor(isWarning ? MCTheme.warning : MCTheme.accent)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(isWarning ? MCTheme.warningSoft : MCTheme.accentSoft)
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        isWarning ? MCTheme.warning.opacity(0.35) : MCTheme.accentBorder,
                        lineWidth: 1
                    )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("点击打开进阶偏好设置调整此项覆盖")
    }

    // MARK: - Core Workbench (Left Video + Right Core Audio/Behavior)

    private var coreWorkbenchGrid: some View {
        HStack(alignment: .top, spacing: 11) {
            MCCard(padding: 13) {
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Text("画面与编码参数")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(MCTheme.textPrimary)
                        Spacer()
                        Text(session.selectedDevice == nil ? "默认设置" : "本设备 · 下次连接生效")
                            .font(.system(size: 10.5))
                            .foregroundColor(MCTheme.textTertiary)
                    }

                    labeledSegment("目标分辨率限制") {
                        MCSegmentedControl(
                            options: [
                                .init("原生原画", value: UInt16(0)),
                                .init("1080P", value: UInt16(1080)),
                                .init("720P", value: UInt16(720))
                            ],
                            selection: $session.options.selectedResolution
                        )
                    }

                    labeledSegment("最大帧率上限") {
                        MCSegmentedControl(
                            options: [
                                .init("自适应", value: UInt16(0)),
                                .init("30 fps", value: UInt16(30)),
                                .init("60 fps", value: UInt16(60)),
                                .init("120 fps", value: UInt16(120))
                            ],
                            selection: $session.options.selectedFps
                        )
                    }

                    labeledSegment("视频比特率") {
                        MCSegmentedControl(
                            options: [
                                .init("8 Mbps", value: UInt32(8_000_000)),
                                .init("16 Mbps", value: UInt32(16_000_000)),
                                .init("32 Mbps", value: UInt32(32_000_000))
                            ],
                            selection: $session.options.selectedBitrate
                        )
                    }

                    labeledSegment("硬件视频编码") {
                        MCSegmentedControl(
                            options: [
                                .init("H.264（高兼容）", value: "h264"),
                                .init("H.265（省带宽）", value: "h265")
                            ],
                            selection: $session.options.selectedCodec
                        )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity)

            MCCard(padding: 13) {
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Text("常用音频与设备行为")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(MCTheme.textPrimary)
                        Spacer()
                        Text(isAppSession ? "应用投屏仅支持置顶" : "音量与置顶即时生效")
                            .font(.system(size: 10.5))
                            .foregroundColor(MCTheme.textTertiary)
                    }

                    flatInsetGroup {
                        flatSwitchRow(
                            title: "低延迟音频转发",
                            description: "将手机媒体与游戏音频通过 Mac 播放",
                            isOn: isAppSession ? .constant(false) : $session.options.isAudioEnabled
                        )
                        .disabled(isAppSession)

                        flatDivider

                        flatAudioVolumeRow
                            .disabled(isAppSession || !session.options.isAudioEnabled)
                            .opacity(!isAppSession && session.options.isAudioEnabled ? 1.0 : 0.45)

                        flatDivider

                        flatSwitchRow(
                            title: "投屏窗口置顶显示",
                            description: "让投屏画面悬浮在其他应用窗口上方",
                            isOn: $session.options.alwaysOnTop
                        )

                        flatDivider

                        flatSwitchRow(
                            title: "启动后自动熄灭手机屏幕",
                            description: "降低手机发热并保持电脑端触控渲染",
                            isOn: isAppSession ? .constant(false) : $session.options.screenOffOnStart
                        )
                        .disabled(isAppSession || session.options.readOnlyMode)
                        .opacity(session.options.readOnlyMode ? 0.45 : 1.0)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - KeyMap Card (Lightweight Subtitle Row) & Footnote

    private var keyMapCard: some View {
        let selectedPreset = keyMap.preset(for: session.options.presetID)
        let isDimmed = session.options.readOnlyMode || !session.options.keyMapEnabled

        return MCCard(padding: 12) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Text("键鼠映射")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(MCTheme.textPrimary)
                            .fixedSize()

                        Toggle("", isOn: $session.options.keyMapEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .disabled(session.options.readOnlyMode)

                        if session.options.readOnlyMode {
                            MCPillBadge("只读已暂停", tone: .warning)
                                .fixedSize()
                        }

                        KeyMapSelectorTriggerButton(
                            preset: selectedPreset,
                            totalCount: keyMap.availablePresets.count,
                            isMappingEnabled: session.options.keyMapEnabled
                        ) {
                            showingKeyMapPopover.toggle()
                        }
                        .disabled(session.options.readOnlyMode)
                        .popover(isPresented: $showingKeyMapPopover, arrowEdge: .top) {
                            KeyMapPickerPopoverView(
                                keyMap: keyMap,
                                selectedID: selectedPreset?.id,
                                select: { id in
                                    var next = session.options
                                    next.presetID = id
                                    next.keyMapEnabled = true
                                    session.options = next
                                },
                                onOpenDirectory: openCustomKeyMapDirectory
                            )
                        }
                    }

                    Spacer(minLength: 8)

                    HStack(spacing: 6) {
                        Button {
                            keyMap.refreshPresets()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .buttonStyle(MCButtonStyle(.ghost, iconOnly: true))
                        .help("重新扫描内置与自定义 JSON 方案")

                        Button(action: openCustomKeyMapDirectory) {
                            Label("配置 JSON", systemImage: "folder")
                                .lineLimit(1)
                        }
                        .buttonStyle(MCButtonStyle(.secondary, compact: true))
                        .fixedSize()
                        .help("打开 ~/Library/Application Support/MetalCast/keymap 目录添加或编辑 JSON 配置文件")
                    }
                }

                HStack(spacing: 12) {
                    Text(keyMapMetaHintText(selectedPreset: selectedPreset))
                        .font(.system(size: 11))
                        .foregroundColor(MCTheme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(keyMapMetaHintText(selectedPreset: selectedPreset))

                    Spacer(minLength: 8)

                    if let preset = selectedPreset, !session.options.readOnlyMode {
                        Text(preset.fileName)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundColor(MCTheme.textTertiary.opacity(0.8))
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                .opacity(isDimmed ? 0.55 : 1.0)
            }
        }
        .onChange(of: keyMap.revision) { _ in
            session.selectedSession?.updateKeyMapProfile()
        }
    }

    private func keyMapMetaHintText(selectedPreset: KeyMapPreset?) -> String {
        if session.options.readOnlyMode {
            return "只读保护中，已禁用键鼠回传"
        }
        if let error = keyMap.loadErrors.first { return "映射加载失败 · \(error)" }
        guard let preset = selectedPreset else {
            return "请在目录中添加或刷新 JSON 映射方案"
        }
        if !session.options.keyMapEnabled {
            return "开关开启后自动恢复「\(preset.shortTitle)」"
        }
        let switchPart = preset.switchKeyLabel.map { " · \($0) 锁视角" } ?? ""
        return "\(preset.keysCount) 键\(switchPart) · \(preset.summary)"
    }

    private var footnoteCapabilityStatus: String {
        if session.options.readOnlyMode {
            return "只读投屏已开启 · 键鼠、输入法与剪贴板回传已暂停"
        }
        if session.sessions.count > 1 && session.options.clipboardSyncEnabled {
            return "仅当前投屏窗口同步剪贴板 · ⌘V 粘贴到此设备"
        }
        return "原生输入法直通 · 双向剪贴板 \(session.options.clipboardSyncEnabled ? "已开启" : "已暂停")"
    }

    private var workspaceFootnote: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                Text("拖放本地 APK 至投屏画面可静默安装，拖入普通文件推送至 /sdcard/Download")
                    .lineLimit(1)
                    .fixedSize()
                Spacer(minLength: 8)
                Text(footnoteCapabilityStatus)
                    .lineLimit(1)
                    .fixedSize()
            }

            VStack(alignment: .leading, spacing: 3) {
                Text("拖放本地 APK 至投屏画面可静默安装，拖入普通文件推送至 /sdcard/Download")
                    .fixedSize(horizontal: false, vertical: true)
                Text(footnoteCapabilityStatus)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 11))
        .foregroundColor(MCTheme.textTertiary)
        .padding(.horizontal, 4)
    }

    // MARK: - Slide-Over Advanced Preferences Drawer

    private var advancedPreferencesDrawer: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.selectedDevice.map { "本设备 · \($0.mirrorTitle)" } ?? "默认设置")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(MCTheme.textPrimary)
                    Text("所有改动自动持久化 · 标注项支持实时生效")
                        .font(.system(size: 11))
                        .foregroundColor(MCTheme.textTertiary)
                }
                Spacer()
                if hasAnyNonDefaultAdvancedPreference {
                    Button("恢复默认") {
                        resetAdvancedPreferencesToDefaults()
                    }
                    .buttonStyle(MCButtonStyle(.ghost, compact: true))
                    .fixedSize()
                    .help("将全部进阶偏好恢复为默认设置")
                }
                Button {
                    withAnimation(.easeOut(duration: 0.18)) {
                        showingPreferencesDrawer = false
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .buttonStyle(MCButtonStyle(.ghost, iconOnly: true))
                .help("关闭 (Esc)")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Rectangle()
                .fill(MCTheme.borderSubtle)
                .frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    drawerGroup(title: "音频与采集方向") {
                        labeledSegment("音频来源") {
                            MCSegmentedControl(
                                options: MirrorAudioSource.allCases.map { .init($0.title, value: $0) },
                                selection: $session.options.audioSource
                            )
                        }
                        .disabled(!session.options.isAudioEnabled)
                        .opacity(session.options.isAudioEnabled ? 1.0 : 0.45)

                        flatInsetGroup {
                            flatSwitchRow(
                                title: "手机端保留发声",
                                description: "Android 13+ 转发音频时保留手机扬声器同时播放",
                                isOn: $session.options.audioDuplicate
                            )
                            .disabled(!session.options.isAudioEnabled || session.options.audioSource == .mic)
                            .opacity((!session.options.isAudioEnabled || session.options.audioSource == .mic) ? 0.45 : 1.0)
                        }

                        labeledSegment("采集方向锁定") {
                            MCSegmentedControl(
                                options: MirrorCaptureOrientation.allCases.map { .init($0.title, value: $0) },
                                selection: $session.options.captureOrientation
                            )
                        }
                    }
                    .disabled(isAppSession)
                    .opacity(isAppSession ? 0.45 : 1)

                    drawerGroup(title: "设备电源与画面反馈") {
                        flatInsetGroup {
                            flatSwitchRow(
                                title: "保持手机屏幕常亮",
                                description: "投屏期间阻止设备自动休眠锁屏，避免中断操作",
                                isOn: $session.options.stayAwake
                            )
                            .disabled(session.options.readOnlyMode)
                            .opacity(session.options.readOnlyMode ? 0.45 : 1.0)

                            flatDivider

                            flatSwitchRow(
                                title: "关闭投屏时自动息屏",
                                description: "结束投屏或关闭窗口时自动熄灭手机屏幕",
                                isOn: $session.options.powerOffOnClose
                            )
                            .disabled(session.options.readOnlyMode)
                            .opacity(session.options.readOnlyMode ? 0.45 : 1.0)

                            flatDivider

                            flatSwitchRow(
                                title: "显示触控点",
                                description: "在手机画面上显示触控白点，便于演示或键位调试",
                                isOn: $session.options.showTouches
                            )
                            .disabled(session.options.readOnlyMode)
                            .opacity(session.options.readOnlyMode ? 0.45 : 1.0)
                        }
                    }
                    .disabled(isAppSession)
                    .opacity(isAppSession ? 0.45 : 1)

                    drawerGroup(title: "键鼠、剪贴板与只读保护") {
                        flatInsetGroup {
                            flatSwitchRow(
                                title: "只读投屏模式",
                                description: "仅观看画面，禁止控制、同步和窗口拖放（重新投屏生效）",
                                isOn: privacySetting($session.options.readOnlyMode)
                            )

                            flatDivider

                            flatSwitchRow(
                                title: "双向剪贴板自动同步",
                                description: "多窗时只同步当前投屏窗口，重新投屏后生效",
                                isOn: isAppSession ? .constant(false) : privacySetting($session.options.clipboardSyncEnabled)
                            )
                            .disabled(isAppSession || session.options.readOnlyMode)
                            .opacity(session.options.readOnlyMode ? 0.45 : 1.0)

                            flatDivider

                            flatSwitchRow(
                                title: "反转滚轮方向",
                                description: "切换投屏窗口内的垂直滚轮滚动方向（实时生效）",
                                isOn: $session.options.invertScroll
                            )
                            .disabled(session.options.readOnlyMode)
                            .opacity(session.options.readOnlyMode ? 0.45 : 1.0)
                        }

                        labeledSegment("鼠标右键行为（实时生效）") {
                            MCSegmentedControl(
                                options: MirrorRightClickAction.allCases.map { .init($0.title, value: $0) },
                                selection: $session.options.rightClickAction
                            )
                        }
                        .disabled(session.options.readOnlyMode)
                        .opacity(session.options.readOnlyMode ? 0.45 : 1.0)
                    }

                    drawerGroup(title: "截图输出（所有设备共用）") {
                        flatInsetGroup {
                            flatSwitchRow(
                                title: "截图仅复制到剪贴板",
                                description: "截图后直接写入剪贴板，不保存 PNG 文件到磁盘",
                                isOn: $session.screenshotCopyOnly
                            )

                            flatDivider

                            screenshotDirectoryRow
                                .disabled(session.screenshotCopyOnly)
                                .opacity(session.screenshotCopyOnly ? 0.45 : 1.0)
                        }
                    }
                }
                .padding(16)
            }
        }
        .frame(width: 372)
        .frame(maxHeight: .infinity)
        .background(MCTheme.cardSurface.onTapGesture {})
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(MCTheme.border)
                .frame(width: 1)
        }
        .shadow(color: Color.black.opacity(0.36), radius: 18, x: -6, y: 0)
    }

    // MARK: - Shortcuts Cheat Sheet Modal

    private var shortcutsCheatSheetModal: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("投屏窗口快捷键与手势速查")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(MCTheme.textPrimary)
                    Text(isAppSession ? "应用投屏已禁用整机按键、键鼠映射、宏和文件拖放" : "按 Esc 或 ⌘/ 关闭 · 拖放 APK 可安装，普通文件通过文件管理器上传至 Download")
                        .font(.system(size: 11))
                        .foregroundColor(MCTheme.textTertiary)
                }
                Spacer()
                Button {
                    withAnimation(.easeOut(duration: 0.15)) {
                        showingShortcutsModal = false
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .buttonStyle(MCButtonStyle(.ghost, iconOnly: true))
                .help("关闭 (Esc)")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Rectangle()
                .fill(MCTheme.borderSubtle)
                .frame(height: 1)

            if isAppSession {
                flatInsetGroup {
                    shortcutRow("返回", keys: ["Cmd", "B"])
                    shortcutRow("收起 / 唤出工具栏", keys: ["Cmd", "T"])
                    shortcutRow("截图", keys: ["Cmd", "Shift", "S"])
                    if session.selectedSessions.contains(where: { $0.projection?.allowClipboardPaste == true }) { shortcutRow("手动粘贴", keys: ["Cmd", "V"]) }
                }.padding(16)
            } else {
                deviceShortcuts
            }
        }
        .frame(width: 560)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(MCTheme.cardSurface)
                .onTapGesture {}
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(MCTheme.border, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.45), radius: 24, y: 8)
    }

    private var deviceShortcuts: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 14) {
                drawerGroup(title: "导航与系统按键") {
                    flatInsetGroup {
                        shortcutRow("返回（Back）", keys: ["Cmd", "B"])
                        flatDivider
                        shortcutRow("主屏幕（Home）", keys: ["Cmd", "H"])
                        flatDivider
                        shortcutRow("多任务后台（Recents）", keys: ["Cmd", "S"])
                        flatDivider
                        shortcutRow("熄灭 / 点亮手机屏幕", keys: ["Cmd", "Shift", "P"])
                        flatDivider
                        shortcutRow("手机音量增减", keys: ["Cmd", "↑ / ↓"])
                    }
                }

                drawerGroup(title: "工具栏与键鼠映射") {
                    flatInsetGroup {
                        shortcutRow("收起 / 唤出侧边工具栏", keys: ["Cmd", "T"])
                        flatDivider
                        shortcutRow("键鼠视角锁定 / 释放", keys: ["~"])
                        flatDivider
                        shortcutRow("粘贴到当前设备", keys: ["Cmd", "V"])
                    }
                }
            }
            .frame(maxWidth: .infinity)

            drawerGroup(title: "画面、截图与面板") {
                flatInsetGroup {
                    shortcutRow("原画级截图", keys: ["Cmd", "Shift", "S"])
                    shortcutRow("开始 / 停止连点", keys: ["Cmd", "Shift", "A"])
                    shortcutRow("开始 / 结束宏录制", keys: ["Cmd", "Shift", "R"])
                    flatDivider
                    shortcutRow("旋转手机屏幕", keys: ["Cmd", "R"])
                    flatDivider
                    shortcutRow("展开手机通知栏", keys: ["Cmd", "N"])
                    flatDivider
                    shortcutRow("展开快捷设置", keys: ["Cmd", "Shift", "N"])
                    flatDivider
                    shortcutRow("收起下拉面板", keys: ["Cmd", "Shift", "C"])
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(16)
    }

    // MARK: - Flat Inset List Building Blocks

    private func drawerGroup<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(MCTheme.textTertiary)
            content()
        }
    }

    private func flatInsetGroup<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            content()
        }
        .background(
            RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                .fill(MCTheme.cardSubtle)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                .strokeBorder(MCTheme.borderSubtle, lineWidth: 1)
        )
    }

    private var flatDivider: some View {
        Rectangle()
            .fill(MCTheme.borderSubtle)
            .frame(height: 1)
    }

    private func labeledSegment<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(MCTheme.textSecondary)
            content()
        }
    }

    private func flatSwitchRow(title: String, description: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(MCTheme.textPrimary)
                Text(description)
                    .font(.system(size: 10.5))
                    .foregroundColor(MCTheme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7.5)
    }

    private var flatAudioVolumeRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Mac 播放音量")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(MCTheme.textPrimary)
                Spacer()
                Text("\(Int(round(session.options.audioVolume * 100)))%")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(MCTheme.textSecondary)
                    .monospacedDigit()
            }

            HStack(spacing: 8) {
                Image(systemName: session.options.audioVolume <= 0.001 ? "speaker.slash" : "speaker.wave.2")
                    .font(.system(size: 11.5))
                    .foregroundColor(MCTheme.textSecondary)
                    .frame(width: 14)
                Slider(value: $session.options.audioVolume, in: 0...1)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7.5)
    }

    private var screenshotDirectoryRow: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("截图保存目录")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(MCTheme.textPrimary)
                Text(session.screenshotDirectoryDisplayName)
                    .font(.system(size: 10.5))
                    .foregroundColor(MCTheme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            if session.hasValidCustomScreenshotDirectory {
                Button("默认") {
                    session.screenshotDirectoryPath = ""
                }
                .buttonStyle(MCButtonStyle(.ghost, compact: true))
            }

            Button("选择…") {
                chooseScreenshotDirectory()
            }
            .buttonStyle(MCButtonStyle(.secondary, compact: true))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private func shortcutRow(_ label: String, keys: [String]) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 11.5))
                .foregroundColor(MCTheme.textSecondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            HStack(spacing: 3) {
                ForEach(Array(keys.enumerated()), id: \.offset) { idx, key in
                    if idx > 0 {
                        Text("+")
                            .font(.system(size: 10.5))
                            .foregroundColor(MCTheme.textTertiary)
                    }
                    MCKeyCap(key)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    // MARK: - Bottom Status Bar

    private var footerStatusBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 7) {
                Circle()
                    .fill(session.selectedSessions.contains(where: \.isStreaming) ? MCTheme.success : MCTheme.textTertiary)
                    .frame(width: 7, height: 7)
                Group {
                    if isAppSession {
                        Text("当前设备有 \(session.selectedSessions.count) 个应用窗口")
                    } else if let mirror = session.selectedSession {
                        MirrorStatusText(mirror: mirror)
                    } else {
                        Text(session.statusMessage)
                    }
                }
                    .font(.system(size: 11))
                    .foregroundColor(MCTheme.textSecondary)
                    .lineLimit(1)
            }

            Spacer()

            Text("投屏中 \(session.sessions.values.filter(\.isStreaming).count) 个窗口 · 已接入 \(session.devices.count) 台 · 附近无线 \(session.discoveredWirelessDevices.count) 台")
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundColor(MCTheme.textTertiary)
        }
        .padding(.horizontal, 14)
        .frame(height: 30)
        .background(MCTheme.cardSubtle)
    }

    // MARK: - Helpers

    private func statusTitle(for state: ADBDevice.DeviceState) -> String {
        switch state {
        case .device: return "已授权在线"
        case .unauthorized: return "未授权"
        case .offline: return "离线"
        case .recovery: return "Recovery"
        case .bootloader: return "Bootloader"
        case .unknown: return "未知状态"
        }
    }

    private static func formatDuration(_ totalSeconds: Int) -> String {
        let clamped = max(0, totalSeconds)
        let hours = clamped / 3600
        let minutes = (clamped % 3600) / 60
        let seconds = clamped % 60
        return String(format: "%02d:%02d:%02d", hours, minutes, seconds)
    }

    private func openCustomKeyMapDirectory() {
        if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let dir = appSupport.appendingPathComponent("MetalCast/keymap")
            if !FileManager.default.fileExists(atPath: dir.path) {
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: dir.path)
            keyMap.refreshPresets()
        }
    }

    private func chooseScreenshotDirectory() {
        let panel = NSOpenPanel()
        panel.title = "选择截图保存目录"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = session.resolvedScreenshotDirectoryURL
        if panel.runModal() == .OK, let url = panel.url {
            session.screenshotDirectoryPath = url.path
        }
    }
}

// MARK: - Sidebar Views

private struct MirrorStatusText: View {
    @ObservedObject var mirror: MirrorSession
    var body: some View {
        Text(mirror.phase == .stopping ? "正在停止投屏…" : mirror.statusMessage)
    }
}

private struct DeviceSidebarRow: View {
    let device: ADBDevice
    let phase: MirrorSession.Phase?
    let failure: String?
    let isSelected: Bool
    let onSelect: () -> Void
    @State private var isHovered = false

    private var badgeTitle: String {
        if let phase { return phase.rawValue }
        if failure != nil { return "失败" }
        switch device.state {
        case .device: return device.isWifi ? "Wi-Fi" : "USB"
        case .unauthorized: return "未授权"
        case .offline: return "离线"
        case .recovery: return "Recovery"
        case .bootloader: return "Bootloader"
        case .unknown: return "未知"
        }
    }

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isSelected ? MCTheme.accent : MCTheme.controlWell)
                    Image(systemName: device.isWifi ? "wifi" : "iphone")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(isSelected ? .white : MCTheme.textSecondary)
                }
                .frame(width: 30, height: 30)

                VStack(alignment: .leading, spacing: 2) {
                    Text(device.model ?? "Android 设备")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(MCTheme.textPrimary)
                        .lineLimit(1)
                    Text(device.serial)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(MCTheme.textTertiary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Text(badgeTitle)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(phase == .streaming ? MCTheme.success : device.state == .device && failure == nil ? MCTheme.textSecondary : MCTheme.warning)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(device.state == .device ? MCTheme.controlWell : MCTheme.warningSoft)
                    )
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                    .fill(isSelected ? MCTheme.accentSoft : (isHovered ? MCTheme.hoverFill : Color.clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                    .strokeBorder(isSelected ? MCTheme.accentBorder : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(failure ?? "\(device.mirrorTitle) · \(device.serial)")
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

private struct WirelessTriggerButton: View {
    let nearbyCount: Int
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "wifi")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(MCTheme.textSecondary)
                    Text("无线连接与发现")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(MCTheme.textPrimary)
                        .lineLimit(1)
                }

                Spacer()

                HStack(spacing: 4) {
                    MCPillBadge(
                        nearbyCount > 0 ? "\(nearbyCount) 附近" : "无广播",
                        tone: nearbyCount > 0 ? .success : .neutral,
                        showDot: nearbyCount > 0
                    )
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(MCTheme.textTertiary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                        .fill(MCTheme.cardSurface)
                    RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                        .fill(isHovered ? MCTheme.hoverFill : Color.clear)
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                    .strokeBorder(isHovered ? MCTheme.borderStrong : MCTheme.border, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

// MARK: - Unified Wireless Discovery + Manual IP Sheet

private struct WirelessSheetBodyHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct WirelessConnectSheet: View {
    private enum ManualWirelessMode: String, CaseIterable {
        case connect
        case pair
    }

    private enum FeedbackTone {
        case success
        case warning
        case danger

        var color: Color {
            switch self {
            case .success: return MCTheme.success
            case .warning: return MCTheme.warning
            case .danger: return MCTheme.danger
            }
        }
    }

    @ObservedObject var session: SessionManager
    @Environment(\.dismiss) private var dismiss

    private let maxBodyHeight: CGFloat = 480

    @State private var manualMode: ManualWirelessMode = .connect
    @State private var connectInput: WirelessEndpointInput
    @State private var pairInput: WirelessEndpointInput
    @FocusState private var focusedHost: ManualWirelessMode?
    @State private var manualPairCodeInput = ""
    @State private var pairingTarget: DiscoveredWirelessDevice?
    @State private var pairCodeInput = ""
    @State private var isSubmittingPair = false
    @State private var isConnecting = false
    @State private var feedbackMessage: String?
    @State private var feedbackTone: FeedbackTone = .success
    @State private var measuredBodyHeight: CGFloat = 0

    @MainActor
    init(session: SessionManager) {
        self.session = session
        let history = session.wirelessEndpointHistory
        _connectInput = State(initialValue: WirelessEndpointInput(host: history.initialConnectIP, port: history.initialConnectPort))
        _pairInput = State(initialValue: WirelessEndpointInput(host: history.initialPairIP, port: history.initialPairPort))
    }

    private var isPairBusy: Bool {
        isSubmittingPair || session.isPairingWireless
    }

    private var isManualPairValid: Bool {
        pairInput.endpoint != nil && !manualPairCodeInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func submitPair(address: String, code: String, clearInlineTarget: Bool) {
        let trimmedAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAddress.isEmpty, !trimmedCode.isEmpty, !isPairBusy else { return }
        isSubmittingPair = true
        feedbackMessage = nil
        Task {
            let outcome = await session.pairAndConnectWirelessDevice(address: trimmedAddress, code: trimmedCode)
            isSubmittingPair = false
            handlePairOutcome(outcome, clearInlineTarget: clearInlineTarget)
        }
    }

    private func handlePairOutcome(_ outcome: SessionManager.WirelessPairOutcome, clearInlineTarget: Bool) {
        switch outcome {
        case .pairedAndConnected(_, let connectedTarget):
            if clearInlineTarget {
                pairingTarget = nil
                pairCodeInput = ""
            }
            manualPairCodeInput = ""
            feedbackTone = .success
            feedbackMessage = "已完成配对并连接 \(connectedTarget)"
            dismiss()
        case .pairedOnly(_, let hostIP, let message):
            if clearInlineTarget {
                pairingTarget = nil
                pairCodeInput = ""
            }
            manualPairCodeInput = ""
            if !hostIP.isEmpty {
                connectInput = WirelessEndpointInput(host: hostIP, port: "")
            }
            manualMode = .connect
            feedbackTone = .warning
            feedbackMessage = message
        case .failed(let message):
            feedbackTone = .danger
            feedbackMessage = message
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Image(systemName: "wifi")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(MCTheme.accent)
                    Text("无线连接与局域网发现")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(MCTheme.textPrimary)
                }
                Text("局域网 mDNS 自动发现与手动配对 / IP 连接统一收口在此面板，不占用主侧栏空间。")
                    .font(.system(size: 12))
                    .foregroundColor(MCTheme.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 12)

            Rectangle()
                .fill(MCTheme.borderSubtle)
                .frame(height: 1)

            Group {
                if measuredBodyHeight > maxBodyHeight || session.discoveredWirelessDevices.count > 2 {
                    ScrollView {
                        measuredSheetBodyContent
                    }
                    .frame(height: maxBodyHeight)
                } else {
                    measuredSheetBodyContent
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .onPreferenceChange(WirelessSheetBodyHeightKey.self) { height in
                if abs(measuredBodyHeight - height) > 0.5 {
                    measuredBodyHeight = height
                }
            }

            Rectangle()
                .fill(MCTheme.borderSubtle)
                .frame(height: 1)

            HStack {
                Spacer()
                Button("完成") {
                    dismiss()
                }
                .buttonStyle(MCButtonStyle(.secondary))
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 540)
        .fixedSize(horizontal: false, vertical: true)
        .background(MCTheme.cardSurface)
        .onAppear {
            Task { await session.scanWirelessDevices() }
        }
        .onChange(of: focusedHost) { focus in
            if focus != .connect { connectInput.finishEditingHost() }
            if focus != .pair { pairInput.finishEditingHost() }
        }
        .onChange(of: session.discoveredWirelessDevices.map(\.id)) { ids in
            if !isPairBusy, let target = pairingTarget, !ids.contains(target.id) {
                pairingTarget = nil
                pairCodeInput = ""
            }
        }
    }

    private var measuredSheetBodyContent: some View {
        sheetBodyContent
            .background(
                GeometryReader { geo in
                    Color.clear.preference(key: WirelessSheetBodyHeightKey.self, value: geo.size.height)
                }
            )
    }

    private var sheetBodyContent: some View {
        VStack(spacing: 12) {
            // Section 1: mDNS Auto-Discovery
            MCCard(padding: 14, backgroundColor: MCTheme.cardSubtle, borderColor: MCTheme.borderSubtle) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("局域网无线发现（mDNS / Bonjour）")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(MCTheme.textPrimary)
                            Text("手机开启「开发者选项 → 无线调试」后自动显现")
                                .font(.system(size: 11))
                                .foregroundColor(MCTheme.textTertiary)
                        }
                        Spacer()
                        Button(action: {
                            Task { await session.scanWirelessDevices() }
                        }) {
                            HStack(spacing: 5) {
                                if session.isScanningWireless {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                }
                                Text("重新扫描")
                            }
                        }
                        .buttonStyle(MCButtonStyle(.secondary, compact: true))
                        .disabled(session.isScanningWireless || isConnecting || isPairBusy)
                    }

                    if session.discoveredWirelessDevices.isEmpty {
                        HStack {
                            Spacer()
                            Text("暂未发现局域网无线调试广播")
                                .font(.system(size: 12))
                                .foregroundColor(MCTheme.textTertiary)
                                .padding(.vertical, 12)
                            Spacer()
                        }
                    } else {
                        VStack(spacing: 6) {
                            ForEach(session.discoveredWirelessDevices) { dev in
                                HStack(spacing: 10) {
                                    Circle()
                                        .fill(dev.isPairing ? MCTheme.warning : MCTheme.success)
                                        .frame(width: 7, height: 7)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(dev.displayName)
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundColor(MCTheme.textPrimary)
                                            .lineLimit(1)
                                        Text(dev.address)
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundColor(MCTheme.textTertiary)
                                            .lineLimit(1)
                                    }

                                    Spacer()

                                    if dev.isPairing {
                                        Button("配对") {
                                            pairingTarget = dev
                                            pairCodeInput = ""
                                            feedbackMessage = nil
                                        }
                                        .buttonStyle(MCButtonStyle(.secondary, compact: true))
                                        .disabled(isConnecting || isPairBusy)
                                    } else {
                                        Button("连接") {
                                            isConnecting = true
                                            feedbackMessage = nil
                                            Task {
                                                let ok = await session.connectDiscoveredWirelessDevice(dev)
                                                isConnecting = false
                                                if ok {
                                                    dismiss()
                                                } else {
                                                    feedbackTone = .danger
                                                    feedbackMessage = session.statusMessage
                                                }
                                            }
                                        }
                                        .buttonStyle(MCButtonStyle(.primary, compact: true))
                                        .disabled(isConnecting || isPairBusy)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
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

                    if let target = pairingTarget {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("正在配对：\(target.displayName) (\(target.address))")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundColor(MCTheme.textPrimary)
                                    .lineLimit(1)
                                Spacer()
                                Button("取消配对") {
                                    pairingTarget = nil
                                    pairCodeInput = ""
                                }
                                .buttonStyle(MCButtonStyle(.ghost, compact: true))
                                .disabled(isPairBusy)
                            }

                            HStack(alignment: .bottom, spacing: 8) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("6 位无线配对码")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(MCTheme.textSecondary)
                                    TextField("输入手机显示的 6 位配对码", text: $pairCodeInput)
                                        .font(.system(size: 13, design: .monospaced))
                                        .mcInputField(height: 32)
                                }

                                Button {
                                    submitPair(address: target.address, code: pairCodeInput, clearInlineTarget: true)
                                } label: {
                                    Text(isPairBusy ? "配对连接中…" : "配对并连接")
                                        .frame(minHeight: 18)
                                }
                                .buttonStyle(MCButtonStyle(.primary))
                                .disabled(pairCodeInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isPairBusy || isConnecting)
                            }
                        }
                        .padding(12)
                        .background(
                            RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                                .fill(MCTheme.cardSurface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                                .strokeBorder(MCTheme.accentBorder, lineWidth: 1)
                        )
                    }
                }
            }

            // Section 2: Manual IP Connect / Manual adb pair
            MCCard(padding: 14, backgroundColor: MCTheme.cardSubtle, borderColor: MCTheme.borderSubtle) {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .center, spacing: 10) {
                            Text("手动无线配对与连接")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(MCTheme.textPrimary)
                            Spacer()
                        }

                        MCSegmentedControl(
                            options: [
                                .init("IP 端口连接", value: ManualWirelessMode.connect),
                                .init("配对码配对 (adb pair)", value: ManualWirelessMode.pair)
                            ],
                            selection: $manualMode
                        )

                        Text(
                            manualMode == .connect
                                ? "适用于已知 IP 的 tcpip 5555 或无线调试连接端口（支持直接粘贴 IP:端口）"
                                : "在手机「无线调试 → 使用配对码配对设备」中查看配对 IP:端口 与 6 位配对码"
                        )
                        .font(.system(size: 11))
                        .foregroundColor(MCTheme.textTertiary)
                    }

                    if manualMode == .connect {
                        HStack(alignment: .bottom, spacing: 8) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("IP 地址")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(MCTheme.textSecondary)
                                TextField("例如 192.168.1.50", text: $connectInput.host)
                                    .focused($focusedHost, equals: .connect)
                                    .onSubmit { connectInput.finishEditingHost() }
                                    .font(.system(size: 12.5, design: .monospaced))
                                    .mcInputField(height: 32)
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text("端口")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(MCTheme.textSecondary)
                                TextField("5555", text: $connectInput.port)
                                    .font(.system(size: 12.5, design: .monospaced))
                                    .mcInputField(height: 32)
                            }
                            .frame(width: 90)

                            Button {
                                guard let endpoint = connectInput.endpoint else { return }
                                connectInput = WirelessEndpointInput(host: endpoint.ip, port: String(endpoint.port))
                                session.rememberWirelessConnectEndpoint(ip: endpoint.ip, port: endpoint.port)
                                isConnecting = true
                                feedbackMessage = nil
                                Task {
                                    let ok = await session.connectWifi(ip: endpoint.ip, port: endpoint.port)
                                    isConnecting = false
                                    if ok {
                                        dismiss()
                                    } else {
                                        feedbackTone = .danger
                                        feedbackMessage = session.statusMessage
                                    }
                                }
                            } label: {
                                Text(isConnecting ? "连接中…" : "连接")
                                    .frame(minHeight: 18)
                            }
                            .buttonStyle(MCButtonStyle(.primary))
                            .disabled(connectInput.endpoint == nil || isConnecting || isPairBusy)
                        }
                    } else {
                        VStack(spacing: 8) {
                            HStack(alignment: .bottom, spacing: 8) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("配对 IP 地址")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(MCTheme.textSecondary)
                                    TextField("例如 192.168.1.50（可粘贴 IP:端口）", text: $pairInput.host)
                                        .focused($focusedHost, equals: .pair)
                                        .onSubmit { pairInput.finishEditingHost() }
                                        .font(.system(size: 12.5, design: .monospaced))
                                        .mcInputField(height: 32)
                                }

                                VStack(alignment: .leading, spacing: 4) {
                                    Text("配对端口")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(MCTheme.textSecondary)
                                    TextField("如 37123", text: $pairInput.port)
                                        .font(.system(size: 12.5, design: .monospaced))
                                        .mcInputField(height: 32)
                                }
                                .frame(width: 100)
                            }

                            HStack(alignment: .bottom, spacing: 8) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("6 位无线配对码")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(MCTheme.textSecondary)
                                    TextField("输入手机显示的 6 位配对码", text: $manualPairCodeInput)
                                        .font(.system(size: 12.5, design: .monospaced))
                                        .mcInputField(height: 32)
                                }

                                Button {
                                    guard let endpoint = pairInput.endpoint else { return }
                                    pairInput = WirelessEndpointInput(host: endpoint.ip, port: String(endpoint.port))
                                    session.rememberWirelessPairEndpoint(ip: endpoint.ip, port: endpoint.port)
                                    let target = ADBManager.formatEndpointTarget(ip: endpoint.ip, port: endpoint.port)
                                    submitPair(address: target, code: manualPairCodeInput, clearInlineTarget: false)
                                } label: {
                                    Text(isPairBusy ? "配对连接中…" : "配对并连接")
                                        .frame(minHeight: 18)
                                }
                                .buttonStyle(MCButtonStyle(.primary))
                                .disabled(!isManualPairValid || isConnecting || isPairBusy)
                            }
                        }
                    }
                    let input = manualMode == .connect ? connectInput : pairInput
                    if !input.host.isEmpty && input.endpoint == nil {
                        Text("请输入有效地址和 1–65535 的端口。IPv6 地址带端口时请使用 [地址]:端口。")
                            .font(.system(size: 11))
                            .foregroundColor(MCTheme.warning)
                    }
                }
            }

            if let msg = feedbackMessage {
                Text(msg)
                    .font(.system(size: 11.5))
                    .foregroundColor(feedbackTone.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(18)
    }
}
