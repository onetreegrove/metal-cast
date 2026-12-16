import MetalCastCore
import SwiftUI

private enum DashboardRoute: Equatable {
    case allWindows
    case device(ADBDevice.ID)
}

private enum DeviceWorkspaceTab: String, CaseIterable, Hashable {
    case mirror = "投屏"
    case apps = "应用与分身"
    case settings = "投屏设置"
}

private enum FullDeviceToolTab: Int, CaseIterable, Hashable {
    case keyMap = 0
    case autoClick = 1
    case clipboardAndDrop = 2
}

public struct DashboardView: View {
    @ObservedObject var session = SessionManager.shared
    @ObservedObject var keyMap = KeyMapManager.shared
    @ObservedObject var fileCoordinator = FileManagerWindowCoordinator.shared

    @State private var showingDevice = false
    private var route: DashboardRoute {
        guard showingDevice, let device = session.selectedDevice else { return .allWindows }
        return .device(device.id)
    }
    @State private var deviceTab: DeviceWorkspaceTab = .mirror
    @State private var settingsMode: SettingsConfigMode = .fullDevice
    @State private var fullToolTab: FullDeviceToolTab = .keyMap
    @State private var overviewQuery = ""

    @State private var connectSheetDevice: ADBDevice?
    @State private var showingConnectSheet = false
    @State private var switchModeDevice: ADBDevice?
    @State private var showingInlineSwitchToAppBanner = false
    @State private var showingShortcutsModal = false
    @State private var showingScopeSheet = false
    @State private var showingKeyMapPopover = false
    @State private var diagnosticsSession: MirrorSession?

    private var isAppSession: Bool { session.selectedSession?.projection != nil }

    public init() {}

    private var onlineDevices: [ADBDevice] {
        session.devices.filter { $0.state == .device }
    }

    private var pendingDevices: [ADBDevice] {
        session.devices.filter { $0.state != .device }
    }

    private func selectDevice(_ device: ADBDevice) {
        guard let current = session.devices.first(where: { $0.id == device.id }) else { return }
        session.selectedDevice = current
        deviceTab = .mirror
        showingInlineSwitchToAppBanner = false
        showingDevice = true
    }

    private func showApps(for device: ADBDevice) {
        guard session.selectedDevice?.id == device.id else { return }
        let needsStop = session.mode(for: device) == .fullDevice
        deviceTab = needsStop ? .mirror : .apps
        showingInlineSwitchToAppBanner = needsStop
    }

    private func openConnectSheet(inspecting device: ADBDevice? = nil) {
        connectSheetDevice = device
        showingConnectSheet = true
    }

    public var body: some View {
        ZStack {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    sidebarView
                        .frame(width: 256)

                    Rectangle()
                        .fill(MCTheme.border)
                        .frame(width: 1)

                    workspaceContent
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                Rectangle()
                    .fill(MCTheme.border)
                    .frame(height: 1)

                footerStatusBar
            }
            .allowsHitTesting(!showingShortcutsModal)

            // Hidden Cmd+/ shortcut trigger
            Button("") {
                withAnimation(.easeOut(duration: 0.15)) {
                    showingShortcutsModal.toggle()
                }
            }
            .keyboardShortcut("/", modifiers: .command)
            .frame(width: 0, height: 0)
            .opacity(0)
            .buttonStyle(.plain)
            .accessibilityHidden(true)

            if showingShortcutsModal {
                MCTheme.modalScrim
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

                Button("") {
                    withAnimation(.easeOut(duration: 0.15)) {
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
        .frame(minWidth: 960, minHeight: 640)
        .ignoresSafeArea(.container, edges: .top)
        .onAppear {
            Task {
                await session.refreshDevices()
                keyMap.refreshPresets()
            }
        }
        .onChange(of: session.selectedDevice?.id) { id in
            if id == nil { showingDevice = false }
            deviceTab = .mirror
            showingKeyMapPopover = false
            showingInlineSwitchToAppBanner = false
        }
        .sheet(isPresented: $showingConnectSheet) {
            DeviceConnectAndInfoSheet(
                session: session,
                inspectedDevice: connectSheetDevice,
                onManageDevice: { dev in
                    selectDevice(dev)
                }
            )
        }
        .sheet(item: $switchModeDevice) { device in
            SwitchModeConfirmSheet(device: device)
        }
        .sheet(isPresented: $showingScopeSheet) {
            ConfigurationScopeSheet()
        }
        .sheet(item: $diagnosticsSession) { mirror in
            SessionDiagnosticsSheet(mirror: mirror)
        }
    }

    // MARK: - Left Sidebar

    private var sidebarView: some View {
        VStack(spacing: 0) {
            // Top Traffic-Light Clearance + Light/Dark Switcher (matches artboards 01–09)
            HStack {
                Spacer()
                MCAppearanceSwitcher()
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 6)
            .frame(height: 38)

            // Obsidian Titanium Brand Header
            HStack(spacing: 10) {
                MCBrandMark(size: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text("MetalCast")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(MCTheme.textPrimary)
                    Text("控制中心")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(MCTheme.textSecondary)
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 12)

            // Primary Route: All Windows
            Button(action: { showingDevice = false }) {
                HStack(spacing: 9) {
                    Image(systemName: "square.grid.2x2")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(route == .allWindows ? MCTheme.accent : MCTheme.textSecondary)
                    Text("全部窗口")
                        .font(.system(size: 13.5, weight: route == .allWindows ? .semibold : .medium))
                        .foregroundColor(route == .allWindows ? MCTheme.accent : MCTheme.textPrimary)
                    Spacer()
                    let activeCount = session.sessions.count
                    Text("\(activeCount)")
                        .font(.system(size: 11, weight: .bold))
                        .monospacedDigit()
                        .foregroundColor(route == .allWindows ? .white : MCTheme.textSecondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            Capsule().fill(route == .allWindows ? MCTheme.accentButton : MCTheme.controlWell)
                        )
                }
                .padding(.horizontal, 12)
                .frame(height: 40)
                .background(
                    RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                        .fill(route == .allWindows ? MCTheme.accentSoft : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                        .strokeBorder(route == .allWindows ? MCTheme.accentBorder : Color.clear, lineWidth: 1)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 10)
            .padding(.bottom, 6)

            // Connected Devices Header
            HStack {
                Text("已连接设备")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(MCTheme.textSecondary)
                Spacer()
                HStack(spacing: 2) {
                    Button(action: { openConnectSheet() }) {
                        Image(systemName: "plus")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .buttonStyle(MCButtonStyle(.ghost, iconOnly: true))
                    .help("无线发现与手动 IP 连接")

                    Button(action: { Task { await session.refreshDevices() } }) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .buttonStyle(MCButtonStyle(.ghost, iconOnly: true))
                    .help("刷新已连接设备")
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 6)
            .padding(.bottom, 4)

            if session.devices.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "iphone.slash")
                        .font(.system(size: 22))
                        .foregroundColor(MCTheme.textTertiary)
                    Text("未检测到已连接设备")
                        .font(.system(size: 12.5, weight: .medium))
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
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(onlineDevices) { device in
                            DeviceSidebarRow(
                                device: device,
                                sessions: session.sessions(for: device),
                                failure: session.failures[device.id],
                                isSelected: route == .device(device.id)
                            ) {
                                selectDevice(device)
                            }
                        }

                        if !pendingDevices.isEmpty {
                            Text("待处理")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundColor(MCTheme.textSecondary)
                                .padding(.horizontal, 6)
                                .padding(.top, 10)
                                .padding(.bottom, 2)

                            ForEach(pendingDevices) { device in
                                DeviceSidebarRow(
                                    device: device,
                                    sessions: [],
                                    failure: session.failures[device.id],
                                    isSelected: route == .device(device.id)
                                ) {
                                    selectDevice(device)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                }
            }

            VStack(spacing: 8) {
                WirelessTriggerButton(nearbyCount: session.discoveredWirelessDevices.count) {
                    openConnectSheet()
                }

                Rectangle()
                    .fill(MCTheme.border)
                    .frame(height: 1)

                HStack(spacing: 6) {
                    PreferencesLink {
                        HStack(spacing: 6) {
                            Image(systemName: "gearshape")
                                .font(.system(size: 12.5, weight: .medium))
                            Text("偏好设置")
                                .font(.system(size: 12.5, weight: .medium))
                            Spacer()
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 34)
                    }
                    .buttonStyle(MCButtonStyle(.ghost, compact: true))

                    Button("⌘/") {
                        withAnimation(.easeOut(duration: 0.15)) {
                            showingShortcutsModal = true
                        }
                    }
                    .buttonStyle(MCButtonStyle(.secondary, compact: true))
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .help("快捷键速查 (⌘/)")
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 10)
            .padding(.top, 4)
        }
        .background(MCTheme.sidebarBackground)
    }

    // MARK: - Main Workspace Router

    @ViewBuilder
    private var workspaceContent: some View {
        switch route {
        case .allWindows:
            allWindowsOverview
        case .device(let deviceID):
            if let device = session.devices.first(where: { $0.id == deviceID }) {
                deviceDetailWorkspace(for: device).id(device.id)
            } else {
                allWindowsOverview
            }
        }
    }

    // MARK: - Route 1: All Windows Overview (`01 全部窗口`)

    private var allWindowsOverview: some View {
        let trimmedQuery = overviewQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeSessions = session.orderedSessions.filter { mirror in
            guard !trimmedQuery.isEmpty else { return true }
            let haystack = "\(mirror.title) \(mirror.device.serial) \(mirror.projection?.app.packageName ?? "")"
            return haystack.localizedCaseInsensitiveContains(trimmedQuery)
        }
        let activeDeviceIDs = Set(activeSessions.map { $0.device.id })
        let activeDevices = onlineDevices.filter { activeDeviceIDs.contains($0.id) }
        let idleDevices = onlineDevices.filter { device in
            session.sessions(for: device).isEmpty && (
                trimmedQuery.isEmpty ||
                device.mirrorTitle.localizedCaseInsensitiveContains(trimmedQuery) ||
                device.serial.localizedCaseInsensitiveContains(trimmedQuery)
            )
        }

        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("全部窗口")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundColor(MCTheme.textPrimary)
                    Text("多设备投屏总览 · 多窗口时仅焦点窗口自动同步剪贴板")
                        .font(.system(size: 12))
                        .foregroundColor(MCTheme.textSecondary)
                }
                Spacer(minLength: 8)
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12.5))
                        .foregroundColor(MCTheme.textTertiary)
                    TextField("搜索设备、应用或分身…", text: $overviewQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                    if !overviewQuery.isEmpty {
                        Button { overviewQuery = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(MCTheme.textTertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .frame(width: 240, height: 34)
                .background(MCTheme.windowBackground, in: RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                        .strokeBorder(MCTheme.border, lineWidth: 1)
                )

                if !session.orderedSessions.isEmpty {
                    Button {
                        for mirror in session.orderedSessions where mirror.isStreaming {
                            mirror.focus()
                        }
                    } label: {
                        Label("置前投屏窗口", systemImage: "macwindow.on.rectangle")
                    }
                    .buttonStyle(MCButtonStyle(.secondary))
                    .fixedSize()
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)
            .padding(.bottom, 16)
            .background(MCTheme.cardSurface)

            Rectangle().fill(MCTheme.border).frame(height: 1)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    AggregateTelemetryBar(session: session)

                    if activeDevices.isEmpty && idleDevices.isEmpty {
                        MCCard(padding: 32) {
                            VStack(spacing: 10) {
                                Image(systemName: trimmedQuery.isEmpty ? "ipad.and.iphone" : "magnifyingglass")
                                    .font(.system(size: 28))
                                    .foregroundColor(MCTheme.textTertiary)
                                Text(trimmedQuery.isEmpty ? "暂无已连接的 Android 设备" : "未找到匹配的窗口或设备")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundColor(MCTheme.textPrimary)
                                Text(trimmedQuery.isEmpty
                                     ? "插入 USB 数据线并允许 USB 调试，或通过无线连接接入手机与模拟器。"
                                     : "可尝试搜索设备型号、ADB 序列号、分身别名或应用包名。")
                                    .font(.system(size: 12.5))
                                    .foregroundColor(MCTheme.textSecondary)
                                if trimmedQuery.isEmpty {
                                    Button("无线连接与发现") { openConnectSheet() }
                                        .buttonStyle(MCButtonStyle(.primary))
                                        .padding(.top, 4)
                                }
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }

                    ForEach(activeDevices) { device in
                        let deviceSessions = activeSessions.filter { $0.device.id == device.id }
                        activeDeviceGroupSection(device: device, sessions: deviceSessions)
                    }

                    if !idleDevices.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            if !activeDevices.isEmpty {
                                Text("其他在线设备（尚未投屏）")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(MCTheme.textSecondary)
                                    .padding(.horizontal, 2)
                            }
                            ForEach(idleDevices) { device in
                                idleDeviceCard(device: device)
                            }
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 18)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func activeDeviceGroupSection(device: ADBDevice, sessions: [MirrorSession]) -> some View {
        let isAppMode = session.mode(for: device) == .applications
        let isFileReady = device.state == .device && device.transportId != nil

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: isAppMode ? "square.stack.3d.up" : (device.isWifi ? "wifi" : "iphone"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(MCTheme.textSecondary)
                Text(device.model ?? "Android 设备")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundColor(MCTheme.textPrimary)
                Text("\(device.isWifi ? "Wi-Fi" : "USB") · \(device.serial)\(device.transportId.map { " · tid:\($0)" } ?? "")")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(MCTheme.textSecondary)
                    .lineLimit(1)
                MCPillBadge(isAppMode ? "应用多窗模式" : "整机投屏", tone: isAppMode ? .accent : .success)

                Spacer(minLength: 8)

                if isFileReady {
                    Button {
                        fileCoordinator.openOrFocus(device: device)
                    } label: {
                        Label("手机文件", systemImage: "folder")
                    }
                    .buttonStyle(MCButtonStyle(.ghost, compact: true))
                }

                Button {
                    selectDevice(device)
                } label: {
                    HStack(spacing: 3) {
                        Text("管理设备")
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                }
                .buttonStyle(MCButtonStyle(.ghost, compact: true))
            }
            .padding(.horizontal, 2)

            MCCard(padding: 0) {
                VStack(spacing: 0) {
                    ForEach(Array(sessions.enumerated()), id: \.element.id) { idx, mirror in
                        if idx > 0 {
                            Rectangle().fill(MCTheme.borderSubtle).frame(height: 1)
                        }
                        OverviewSessionRow(
                            mirror: mirror,
                            onDiagnose: { diagnosticsSession = mirror }
                        )
                    }
                }
            }
        }
    }

    private func idleDeviceCard(device: ADBDevice) -> some View {
        let isFileReady = device.state == .device && device.transportId != nil
        return MCCard(padding: 13) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(MCTheme.controlWell)
                    Image(systemName: device.isWifi ? "wifi" : "iphone")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(MCTheme.textSecondary)
                }
                .frame(width: 36, height: 36)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(device.model ?? "Android 设备")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(MCTheme.textPrimary)
                        Text("\(device.serial)\(device.transportId.map { " · tid:\($0)" } ?? "")")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundColor(MCTheme.textSecondary)
                    }
                    Text("已授权在线，尚未投屏 · 支持整机投屏、应用多窗与文件传输")
                        .font(.system(size: 12))
                        .foregroundColor(MCTheme.textSecondary)
                }

                Spacer(minLength: 8)

                if isFileReady {
                    Button("手机文件") { fileCoordinator.openOrFocus(device: device) }
                        .buttonStyle(MCButtonStyle(.secondary, compact: true))
                }
                Button("管理设备") { selectDevice(device) }
                    .buttonStyle(MCButtonStyle(.secondary, compact: true))
                Button {
                    session.startOrFocus(device: device)
                } label: {
                    Label("开始投屏", systemImage: "play.fill")
                }
                .buttonStyle(MCButtonStyle(.primary, compact: true))
                .disabled(device.state != .device || session.switchingSerial == device.serial || session.packageOperations.contains(device.id))
            }
        }
    }

    // MARK: - Route 2: Device Detail Workspace (`02` / `03` / `05` / `06` / `09`)

    private func deviceDetailWorkspace(for device: ADBDevice) -> some View {
        let mode = session.mode(for: device)
        let isFileReady = device.state == .device && device.transportId != nil

        return VStack(spacing: 0) {
            // Sticky Device Header + Underline Tabs
            VStack(spacing: 0) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 14) {
                        heroIdentityView(for: device, mode: mode)
                            .frame(minWidth: 220, maxWidth: .infinity, alignment: .leading)
                        heroActionsRow(for: device, mode: mode, isFileReady: isFileReady)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        heroIdentityView(for: device, mode: mode)
                        heroActionsRow(for: device, mode: mode, isFileReady: isFileReady)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, 10)

                MCUnderlineTabBar(
                    items: [
                        .init(value: DeviceWorkspaceTab.mirror, title: mode == .fullDevice ? "投屏与工具" : "投屏"),
                        .init(value: DeviceWorkspaceTab.apps, title: "应用与分身"),
                        .init(value: DeviceWorkspaceTab.settings, title: "投屏设置")
                    ],
                    selection: $deviceTab,
                    showBottomDivider: true,
                    onBeforeSelect: { target in
                        if target == .apps {
                            showApps(for: device)
                            return false
                        }
                        if target == .settings {
                            settingsMode = mode == .applications ? .appMirror : .fullDevice
                        }
                        showingInlineSwitchToAppBanner = false
                        return true
                    }
                )
                .padding(.horizontal, 14)
            }
            .background(MCTheme.cardSurface)

            switch deviceTab {
            case .mirror:
                deviceMirrorTab(for: device, mode: mode)
            case .apps:
                deviceAppsTab(for: device)
            case .settings:
                DeviceSettingsView(session: session, device: device, settingsMode: $settingsMode,
                                   showingScopeSheet: $showingScopeSheet, openApps: { showApps(for: device) })
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func deviceMirrorTab(for device: ADBDevice, mode: DeviceMirrorMode) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                switch mode {
                case .idle:
                    idleDeviceReadyView(for: device)
                case .fullDevice:
                    if let fullMirror = session.session(for: device) {
                        fullDeviceWorkbenchView(for: device, mirror: fullMirror)
                    } else {
                        idleDeviceReadyView(for: device)
                    }
                case .applications:
                    appMultiWindowDeviceView(for: device)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
        }
    }

    // MARK: - State A: Device Ready Dual-Mode Launcher (`05 设备就绪` / `Single.dc.html`)

    private func idleDeviceReadyView(for device: ADBDevice) -> some View {
        let catalog = session.cachedCatalog(for: device)
        let isMuMu = catalog?.profile == .muMu
        let canLaunch = device.state == .device && session.switchingSerial != device.serial && !session.packageOperations.contains(device.id)

        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Text("选择投屏方式")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(MCTheme.textPrimary)
                Text("同一设备整机与应用模式互斥，随时可无感切换")
                    .font(.system(size: 12.5))
                    .foregroundColor(MCTheme.textSecondary)
                Spacer()
                MCPillBadge(device.state == .device ? "设备就绪" : statusTitle(for: device.state),
                            tone: device.state == .device ? .success : .warning,
                            showDot: device.state == .device)
            }

            activeOverrideStrip

            // Dual Mode Selection Cards
            HStack(alignment: .top, spacing: 14) {
                // Card 1: Full-Device Mirroring
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(MCTheme.accentButton)
                            Image(systemName: "iphone")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundColor(.white)
                        }
                        .frame(width: 36, height: 36)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("整机投屏")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundColor(MCTheme.textPrimary)
                            Text("VideoToolbox + Metal NV12 0-Copy")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundColor(MCTheme.accent)
                        }
                    }

                    Text("完整显示并控制手机主屏幕，独立停靠工具栏不遮挡画面，支持低延迟音频转发、物理息屏、键鼠映射、连点宏与 APK / 文件拖放。")
                        .font(.system(size: 12.5))
                        .foregroundColor(MCTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 4)

                    Button {
                        session.startOrFocus(device: device)
                    } label: {
                        Label("开始整机投屏", systemImage: "play.fill")
                    }
                    .buttonStyle(MCButtonStyle(.primary))
                    .disabled(!canLaunch)
                }
                .padding(18)
                .frame(maxWidth: .infinity, minHeight: 172, alignment: .topLeading)
                .background(
                    RoundedRectangle(cornerRadius: MCRadius.card, style: .continuous)
                        .fill(MCTheme.accentSoft)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MCRadius.card, style: .continuous)
                        .strokeBorder(MCTheme.accentBorder, lineWidth: 1)
                )

                // Card 2: Application & Clone Mirroring
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color(red: 0.094, green: 0.102, blue: 0.125))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .strokeBorder(Color(red: 0.239, green: 0.267, blue: 0.329), lineWidth: 1)
                                )
                            Image(systemName: "square.stack.3d.up")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundColor(.white)
                        }
                        .frame(width: 36, height: 36)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("应用与分身投屏")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundColor(MCTheme.textPrimary)
                            Text(isMuMu ? "MuMu 独立副屏 · 内置多开分身" : "scrcpy 4.1 独立虚拟屏 · 工作资料双开")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundColor(MCTheme.textSecondary)
                        }
                    }

                    Text("将指定应用或分身投至独立 Mac 窗口，多账号各自操作互不干扰，不转发音频与自动剪贴板，支持单次授权中文输入与 ⌘V。")
                        .font(.system(size: 12.5))
                        .foregroundColor(MCTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 4)

                    Button("选择应用或分身") {
                        deviceTab = .apps
                    }
                    .buttonStyle(MCButtonStyle(.secondary))
                    .disabled(!session.canManageApps(on: device))
                }
                .padding(18)
                .frame(maxWidth: .infinity, minHeight: 172, alignment: .topLeading)
                .background(
                    RoundedRectangle(cornerRadius: MCRadius.card, style: .continuous)
                        .fill(MCTheme.cardSurface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MCRadius.card, style: .continuous)
                        .strokeBorder(MCTheme.border, lineWidth: 1)
                )
            }

            // Next Launch Summary Strip
            MCCard(padding: 12) {
                HStack(spacing: 10) {
                    MCPillBadge("下次启动参数", tone: .neutral)
                    Text(session.options.qualityPreset.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(MCTheme.textPrimary)
                    Text("\(session.options.videoShortSummary)\(session.autoMuteAdditionalWindows && !session.sessions.isEmpty ? " · 新窗自动静音" : "")")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(MCTheme.textSecondary)
                        .lineLimit(1)
                    Spacer()
                    Button("调整设置") {
                        settingsMode = .fullDevice
                        deviceTab = .settings
                    }
                    .buttonStyle(MCButtonStyle(.ghost, compact: true))
                }
            }
        }
    }

    // MARK: - State B: Full-Device Live Workbench (`06 整机操作与工具` / `Full.dc.html`)

    private func fullDeviceWorkbenchView(for device: ADBDevice, mirror: MirrorSession) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            // Inline Switch-to-App Confirmation Banner (matches `Full.dc.html` lines 99–105)
            if showingInlineSwitchToAppBanner {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(MCTheme.warning)
                    Text("切换到应用投屏需先停止 \(device.model ?? device.serial) 的整机投屏；文件传输与其他设备窗口将继续运行。")
                        .font(.system(size: 12.5))
                        .foregroundColor(MCTheme.warning)
                    Spacer(minLength: 8)
                    Button("取消") {
                        withAnimation(.easeOut(duration: 0.15)) {
                            showingInlineSwitchToAppBanner = false
                        }
                    }
                    .buttonStyle(MCButtonStyle(.secondary, compact: true))
                    Button("停止整机并进入应用") {
                        mirror.stop()
                        showingInlineSwitchToAppBanner = false
                        deviceTab = .apps
                    }
                    .buttonStyle(MCButtonStyle(.destructive, compact: true))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(MCTheme.warningSoft, in: RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                        .strokeBorder(MCTheme.warning.opacity(0.32), lineWidth: 1)
                )
            }

            // Unified Telemetry + Live Controls Card
            FullDeviceLiveControlCard(
                mirror: mirror,
                onDiagnose: { diagnosticsSession = mirror }
            )

            // Unified 「整机专属工具」 3-Tab Card
            MCCard(padding: 0) {
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Text("整机专属工具")
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundColor(MCTheme.textPrimary)
                        Spacer()
                        MCSegmentedControl(
                            options: [
                                .init("键鼠映射 KeyMap", value: FullDeviceToolTab.keyMap),
                                .init("连点器与宏", value: FullDeviceToolTab.autoClick),
                                .init("拖放与剪贴板", value: FullDeviceToolTab.clipboardAndDrop)
                            ],
                            selection: $fullToolTab
                        )
                        .frame(width: 340)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(MCTheme.cardSubtle)

                    Rectangle().fill(MCTheme.borderSubtle).frame(height: 1)

                    Group {
                        switch fullToolTab {
                        case .keyMap:
                            fullKeyMapToolPane(for: device)
                        case .autoClick:
                            FullAutoClickToolPane(mirror: mirror)
                        case .clipboardAndDrop:
                            fullClipboardAndDropToolPane(mirror: mirror)
                        }
                    }
                    .padding(16)
                }
            }

            // Independent File Manager Strip
            if device.state == .device && device.transportId != nil {
                MCCard(padding: 13) {
                    HStack(spacing: 12) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 16))
                            .foregroundColor(MCTheme.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("独立手机文件传输 · 停止投屏不中断传输")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(MCTheme.textPrimary)
                            Text("支持原子暂存上传、APFS 冲突策略、批量下载与清理账本核对")
                                .font(.system(size: 11.5))
                                .foregroundColor(MCTheme.textSecondary)
                        }
                        Spacer()
                        Button(fileCoordinator.isWindowOpen(for: device) ? "置前任务与账本 →" : "打开手机文件 →") {
                            fileCoordinator.openOrFocus(device: device)
                        }
                        .buttonStyle(MCButtonStyle(.secondary, compact: true))
                    }
                }
            }
        }
    }

    private func fullKeyMapToolPane(for device: ADBDevice) -> some View {
        let selectedPreset = keyMap.preset(for: session.options.presetID)
        let quickPresets = Array(keyMap.availablePresets.prefix(3))

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("当前方案：\(selectedPreset?.shortTitle ?? "未选择")")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(MCTheme.textPrimary)
                        MCPillBadge(
                            session.options.readOnlyMode ? "只读已暂停" : (session.options.keyMapEnabled ? "已启用" : "已关闭"),
                            tone: session.options.readOnlyMode ? .warning : (session.options.keyMapEnabled ? .success : .neutral)
                        )
                        Toggle("", isOn: Binding(
                            get: { session.options.keyMapEnabled },
                            set: { if session.selectedDevice?.id == device.id { session.options.keyMapEnabled = $0 } }
                        ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .disabled(session.options.readOnlyMode)
                    }
                    Text(keyMapMetaHintText(selectedPreset: selectedPreset))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(MCTheme.textSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    ForEach(quickPresets) { preset in
                        let isCurrent = preset.id == session.options.presetID && session.options.keyMapEnabled
                        Button(preset.shortTitle) {
                            var next = session.options
                            next.presetID = preset.id
                            next.keyMapEnabled = true
                            if session.selectedDevice?.id == device.id { session.options = next }
                        }
                        .buttonStyle(MCButtonStyle(.secondary, compact: true, isActive: isCurrent))
                        .disabled(session.options.readOnlyMode)
                    }

                    Button("全部方案") {
                        showingKeyMapPopover.toggle()
                    }
                    .buttonStyle(MCButtonStyle(.ghost, compact: true))
                    .disabled(session.options.readOnlyMode)
                    .popover(isPresented: $showingKeyMapPopover, arrowEdge: .top) {
                        KeyMapPickerPopoverView(
                            keyMap: keyMap,
                            selectedID: selectedPreset?.id,
                            select: { id in
                                var next = session.options
                                next.presetID = id
                                next.keyMapEnabled = true
                                if session.selectedDevice?.id == device.id { session.options = next }
                            },
                            onOpenDirectory: openCustomKeyMapDirectory
                        )
                    }

                    Button(action: openCustomKeyMapDirectory) {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(MCButtonStyle(.ghost, iconOnly: true))
                    .help("打开自定义 JSON 映射目录")
                }
            }

            // Keycap Quick Guide Strip
            HStack(spacing: 8) {
                MCKeyCap("~")
                Text("锁定 / 释放 FPS 鼠标视角")
                Text("·").foregroundColor(MCTheme.textTertiary)
                MCKeyCap("WASD")
                Text("摇杆方向轮盘")
                Text("·").foregroundColor(MCTheme.textTertiary)
                MCKeyCap("Alt")
                Text("小眼睛自由视角")
                Spacer()
            }
            .font(.system(size: 12))
            .foregroundColor(MCTheme.textSecondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(MCTheme.cardSubtle, in: RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous))
        }
        .onChange(of: keyMap.revision) { _ in
            session.selectedSession?.updateKeyMapProfile()
        }
    }

    private struct FullAutoClickToolPane: View {
        @ObservedObject var mirror: MirrorSession

        var body: some View {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("连点器与触摸宏录制")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(MCTheme.textPrimary)
                        MCPillBadge(
                            mirror.autoClickActive ? "运行 / 录制中" : "就绪",
                            tone: mirror.autoClickActive ? .warning : .neutral,
                            showDot: mirror.autoClickActive
                        )
                    }
                    Text("支持画面取点、滑动、多指并发、定时启动与随机抖动 · 窗口失焦或最小化后仍继续运行")
                        .font(.system(size: 12))
                        .foregroundColor(MCTheme.textSecondary)
                }
                Spacer(minLength: 8)
                if mirror.autoClickActive {
                    Button("停止连点 (⌘⇧A)") {
                        mirror.stopAutoClick()
                    }
                    .buttonStyle(MCButtonStyle(.destructive, compact: true))
                }
                Button("打开连点与宏面板") {
                    mirror.openLiveAutoClickPanel()
                }
                .buttonStyle(MCButtonStyle(.primary, compact: true))
                .disabled(!mirror.isStreaming || mirror.options.readOnlyMode)
            }
        }
    }

    private func fullClipboardAndDropToolPane(mirror: MirrorSession) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                MCPillBadge(
                    mirror.ownsClipboard ? "双向剪贴板同步中" : "剪贴板同步已暂停",
                    tone: mirror.ownsClipboard ? .success : .neutral
                )
                Text("多窗口时仅当前焦点且可控的整机窗口与 Mac 自动同步。")
                    .font(.system(size: 12))
                    .foregroundColor(MCTheme.textSecondary)
            }
            HStack(spacing: 8) {
                MCPillBadge(
                    mirror.options.readOnlyMode ? "只读已禁用拖放" : "视窗拖放已启用",
                    tone: mirror.options.readOnlyMode ? .warning : .accent
                )
                Text("拖入本地 .apk 确认目标设备与用户后安装；拖入普通文件自动唤起文件管理器上传至 /sdcard/Download。")
                    .font(.system(size: 12))
                    .foregroundColor(MCTheme.textSecondary)
            }
        }
    }

    // MARK: - State C: App Multi-Window Mode (`02 同设备多窗口` / `MuMu.dc.html`)

    private func appMultiWindowDeviceView(for device: ADBDevice) -> some View {
        let activeSessions = session.sessions(for: device)
        let recentApps = session.cachedRecentApps(for: device)

        return VStack(alignment: .leading, spacing: 16) {
            // Top Action Row
            HStack(spacing: 10) {
                Text("应用投屏中")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(MCTheme.textPrimary)
                MCPillBadge("\(activeSessions.count) 个独立窗口", tone: .accent)
                Text("同设备整机投屏已锁定（互斥保护）")
                    .font(.system(size: 12))
                    .foregroundColor(MCTheme.textSecondary)
                Spacer(minLength: 8)

                Button("切换为整机…") {
                    switchModeDevice = device
                }
                .buttonStyle(MCButtonStyle(.secondary, compact: true))

                Button("全部停止") {
                    session.stopSessions(for: device)
                }
                .buttonStyle(MCButtonStyle(.destructiveOutline, compact: true))
                .disabled(!activeSessions.contains(where: \.canStop))

                Button {
                    deviceTab = .apps
                } label: {
                    Label("投应用", systemImage: "plus")
                }
                .buttonStyle(MCButtonStyle(.primary, compact: true))
            }

            // Running App Windows List
            MCCard(padding: 0) {
                VStack(spacing: 0) {
                    ForEach(Array(activeSessions.enumerated()), id: \.element.id) { idx, mirror in
                        if idx > 0 {
                            Rectangle().fill(MCTheme.borderSubtle).frame(height: 1)
                        }
                        OverviewSessionRow(
                            mirror: mirror,
                            showStopButton: true,
                            onDiagnose: { diagnosticsSession = mirror }
                        )
                    }
                }
            }

            // Next-New-Window Summary Bar
            MCCard(padding: 12) {
                HStack(spacing: 10) {
                    MCPillBadge("下次新开窗口", tone: .neutral)
                    Text(session.appOptions.qualityPreset.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(MCTheme.textPrimary)
                    Text("\(session.cachedCatalog(for: device)?.profile == .muMu && session.appOptions.preferMuMuNativeDisplay ? "优先 MuMu 独立屏" : "scrcpy 虚拟屏") · \(session.appOptions.shortSummary)")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(MCTheme.textSecondary)
                        .lineLimit(1)
                    Spacer()
                    Button("调整配置") {
                        settingsMode = .appMirror
                        deviceTab = .settings
                    }
                    .buttonStyle(MCButtonStyle(.ghost, compact: true))
                }
            }

            // Multi-Window Encoding Load Banner
            HStack(spacing: 8) {
                Image(systemName: "info.circle.fill")
                    .font(.system(size: 12.5))
                    .foregroundColor(MCTheme.warning)
                Text("每个应用窗口独占一路视频编码。同时开启 2 个以上窗口时，建议保持 720P / 30 fps，缩放 Mac 窗口不会降低编码负载。")
                    .font(.system(size: 12))
                    .foregroundColor(MCTheme.warning)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MCTheme.warningSoft, in: RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                    .strokeBorder(MCTheme.warning.opacity(0.30), lineWidth: 1)
            )

            // Recent Apps 4-Card Grid
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("最近投屏")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundColor(MCTheme.textPrimary)
                    Text("按本设备自动记录最近 4 个应用实例")
                        .font(.system(size: 12))
                        .foregroundColor(MCTheme.textSecondary)
                    Spacer()
                    Button("查看全部应用 →") { deviceTab = .apps }
                        .buttonStyle(MCButtonStyle(.ghost, compact: true))
                }

                if recentApps.isEmpty {
                    MCCard(padding: 14) {
                        HStack {
                            Text("打开「应用与分身」即可浏览全部应用与分身，投屏后将自动收录至此处。")
                                .font(.system(size: 12))
                                .foregroundColor(MCTheme.textSecondary)
                            Spacer()
                            Button("前往选择") { deviceTab = .apps }
                                .buttonStyle(MCButtonStyle(.secondary, compact: true))
                        }
                    }
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 10)], spacing: 10) {
                        ForEach(recentApps) { app in
                            Button {
                                var projection = AppProjection(app: app)
                                if session.cachedCatalog(for: device)?.profile == .muMu {
                                    projection.screen = session.appOptions.preferMuMuNativeDisplay ? .muMuNative : .muMuVirtual
                                }
                                session.startOrFocus(device: device, projection: projection)
                            } label: {
                                HStack(spacing: 10) {
                                    Text(String(app.name.split(separator: ".").last?.prefix(1) ?? "?").uppercased())
                                        .font(.system(size: 14, weight: .bold))
                                        .foregroundColor(.white)
                                        .frame(width: 34, height: 34)
                                        .background(MCTheme.accentButton, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(app.title)
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundColor(MCTheme.textPrimary)
                                            .lineLimit(1)
                                        Text(app.space.badge ?? "原应用 · 用户 \(app.space.user)")
                                            .font(.system(size: 11))
                                            .foregroundColor(MCTheme.textSecondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(MCTheme.cardSurface, in: RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                                        .strokeBorder(MCTheme.border, lineWidth: 1)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Tab 2: Embedded App Manager (`03 应用与分身`)

    @ViewBuilder
    private func deviceAppsTab(for device: ADBDevice) -> some View {
        if session.canManageApps(on: device) {
            EmbeddedAppManager(session: session, device: device)
                .id("\(device.id)-\(session.generation ?? 0)")
        } else {
            VStack(spacing: 10) {
                Image(systemName: "cable.connector.slash")
                    .font(.system(size: 26))
                    .foregroundColor(MCTheme.textTertiary)
                Text("当前设备暂不可管理应用")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(MCTheme.textPrimary)
                Text("请确认设备已完成 USB 调试授权且具备有效的 ADB transport_id。")
                    .font(.system(size: 12))
                    .foregroundColor(MCTheme.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
        }
    }

    // MARK: - Device Header Identity & Actions

    private func heroIdentityView(for device: ADBDevice, mode: DeviceMirrorMode) -> some View {
        let catalog = session.cachedCatalog(for: device)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(device.model ?? "Android 设备")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(MCTheme.textPrimary)
                    .lineLimit(1)

                MCPillBadge(
                    statusTitle(for: device.state),
                    tone: device.state == .device ? .success : .warning,
                    showDot: device.state == .device
                )
                .fixedSize()

                if catalog?.profile == .muMu {
                    MCPillBadge("MuMu 独立屏引擎", tone: .accent).fixedSize()
                } else if session.clipboardOwnerSession?.device.id == device.id {
                    MCPillBadge("剪贴板焦点", tone: .accent).fixedSize()
                }
            }

            Text("\(device.isWifi ? "Wi-Fi" : "USB") · \(device.serial)\(device.transportId.map { " · tid:\($0)" } ?? "")")
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(MCTheme.textSecondary)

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

    private func heroActionsRow(for device: ADBDevice, mode: DeviceMirrorMode, isFileReady: Bool) -> some View {
        HStack(spacing: 8) {
            Button(action: { fileCoordinator.openOrFocus(device: device) }) {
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

            Button("设备详情") {
                openConnectSheet(inspecting: device)
            }
            .buttonStyle(MCButtonStyle(.secondary))
            .fixedSize()

            if !device.isWifi {
                Button(action: {
                    Task { await session.requestWirelessSwitch(device, confirm: confirmWirelessSwitch) }
                }) {
                    if session.switchingSerial == device.serial {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("切换无线中…").lineLimit(1)
                        }
                    } else {
                        Label("一键切无线", systemImage: "bolt.fill").lineLimit(1)
                    }
                }
                .buttonStyle(MCButtonStyle(.secondary))
                .fixedSize()
                .disabled(device.state != .device || session.isSwitchingWireless || session.packageOperations.contains(device.id) || session.sessions(for: device).contains { $0.phase == .stopping })
            }

            if let mirror = session.session(for: device) {
                Button {
                    mirror.stop()
                } label: {
                    Label(mirror.phase == .starting ? "取消连接" : mirror.isStreaming ? "停止投屏" : "停止中",
                          systemImage: "stop.fill")
                }
                .buttonStyle(MCButtonStyle(.destructiveOutline))
                .fixedSize()
                .disabled(mirror.phase == .stopping)
            }
        }
    }

    // MARK: - Full-Device Live Control Card (ObservedObject for 1 Hz Telemetry)

    private struct FullDeviceLiveControlCard: View {
        @ObservedObject var mirror: MirrorSession
        private var isAudioEnabled: Bool { mirror.isAudioAvailable }
        let onDiagnose: () -> Void

        var body: some View {
            let t = mirror.liveTelemetry
            return MCCard(padding: 0) {
                VStack(spacing: 0) {
                    // Telemetry Sub-Header
                    HStack(spacing: 10) {
                        MCPillBadge(
                            mirror.isStreaming ? "实时串流" : mirror.phase.rawValue,
                            tone: mirror.isStreaming ? .success : .warning,
                            showDot: mirror.isStreaming
                        )
                        Text(telemetrySummary(t))
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundColor(MCTheme.textPrimary)
                            .monospacedDigit()
                            .lineLimit(1)
                        MCPillBadge("Metal NV12 0-Copy", tone: .neutral, monospaced: true)
                        Spacer(minLength: 8)
                        Text(DashboardView.formatDuration(t.elapsedSeconds))
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundColor(MCTheme.textSecondary)
                            .monospacedDigit()
                        Button("显示视窗") { mirror.focus() }
                            .buttonStyle(MCButtonStyle(.ghost, compact: true))
                            .disabled(!mirror.isStreaming)
                        Button("连接诊断") { onDiagnose() }
                            .buttonStyle(MCButtonStyle(.ghost, compact: true))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(MCTheme.cardSubtle)

                    Rectangle().fill(MCTheme.borderSubtle).frame(height: 1)

                    // Live Immediate Controls Row
                    HStack(spacing: 12) {
                        HStack(spacing: 8) {
                            Text("Mac 播放音量")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundColor(MCTheme.textPrimary)
                            Slider(value: $mirror.playbackVolume, in: 0...1)
                                .controlSize(.small)
                                .frame(width: 112)
                                .disabled(!isAudioEnabled)
                            Text("\(Int(round(mirror.playbackVolume * 100)))%")
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundColor(MCTheme.textSecondary)
                                .monospacedDigit()
                                .frame(width: 34, alignment: .trailing)
                        }
                        .opacity(isAudioEnabled ? 1 : 0.45)

                        Button {
                            mirror.toggleLiveScreenPower()
                        } label: {
                            Label(
                                mirror.isScreenOffState ? "物理息屏已开启 (⌘⇧P)" : "熄灭手机屏幕 (⌘⇧P)",
                                systemImage: mirror.isScreenOffState ? "moon.fill" : "moon"
                            )
                        }
                        .buttonStyle(MCButtonStyle(.secondary, compact: true, isActive: mirror.isScreenOffState))
                        .disabled(!mirror.canControl)

                        Button {
                            mirror.toggleLiveAlwaysOnTop()
                        } label: {
                            Label(
                                mirror.isAlwaysOnTopActive ? "窗口已置顶" : "窗口置顶",
                                systemImage: mirror.isAlwaysOnTopActive ? "pin.fill" : "pin"
                            )
                        }
                        .buttonStyle(MCButtonStyle(.secondary, compact: true, isActive: mirror.isAlwaysOnTopActive))
                        .disabled(!mirror.isStreaming)

                        Spacer(minLength: 4)

                        Text("以上均立即生效 · 仅作用于本窗口")
                            .font(.system(size: 11))
                            .foregroundColor(MCTheme.textTertiary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                }
            }
        }

        private func telemetrySummary(_ t: LiveStreamTelemetry) -> String {
            let fps = t.fps > 0.1 ? String(format: "%.0f fps", t.fps) : "-- fps"
            let mbps = t.bitrateMbps > 0.05 ? String(format: "%.1f Mbps", t.bitrateMbps) : "-- Mbps"
            let lat = t.decodeLatencyMs > 0.05 ? String(format: "解码 %.1f ms", t.decodeLatencyMs) : "解码 --"
            let dim = (t.width > 0 && t.height > 0) ? " · \(t.width)×\(t.height)" : ""
            return "\(fps) · \(mbps) · \(lat)\(dim)"
        }
    }

    // MARK: - Overview / Multi-Window Session Row

    private struct OverviewSessionRow: View {
        @ObservedObject var mirror: MirrorSession
        var showStopButton: Bool = false
        let onDiagnose: () -> Void
        @State private var hovered = false

        var body: some View {
            let stats = mirror.liveTelemetry
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(mirror.projection == nil ? MCTheme.controlWell : MCTheme.accentButton)
                    Image(systemName: mirror.projection == nil ? "iphone" : "rectangle.on.rectangle")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(mirror.projection == nil ? MCTheme.textPrimary : .white)
                }
                .frame(width: 38, height: 38)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(mirror.appTitle ?? "整机主屏")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(MCTheme.textPrimary)
                            .lineLimit(1)

                        if let badge = mirror.projection?.app.space.badge {
                            MCPillBadge(badge, tone: .accent)
                        } else if mirror.projection != nil {
                            MCPillBadge("原应用 · 用户 \(mirror.projection?.app.space.user ?? 0)", tone: .neutral)
                        }

                        if mirror.isScreenOffState {
                            MCPillBadge("物理息屏", tone: .neutral)
                        }
                        if mirror.isAlwaysOnTopActive {
                            MCPillBadge("已置顶", tone: .warning)
                        }
                        if let keyMapName = mirror.activeKeyMapName {
                            MCPillBadge("键鼠映射：\(keyMapName)", tone: .accent)
                        }
                    }

                    Text(subtitleText)
                        .font(.system(size: 11.5))
                        .foregroundColor(MCTheme.textSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                if mirror.isStreaming && stats.width > 0 {
                    HStack(spacing: 10) {
                        Text("\(stats.width)×\(stats.height)")
                            .foregroundColor(MCTheme.textSecondary)
                        Text("\(Int(round(stats.fps))) fps")
                            .fontWeight(.semibold)
                            .foregroundColor(MCTheme.textPrimary)
                        if stats.decodeLatencyMs > 0.05 {
                            Text(String(format: "%.1f ms", stats.decodeLatencyMs))
                                .foregroundColor(MCTheme.textSecondary)
                        }
                    }
                    .font(.system(size: 12, design: .monospaced))
                    .monospacedDigit()
                } else {
                    MCPillBadge(mirror.phase.rawValue, tone: .warning)
                }

                HStack(spacing: 6) {
                    if mirror.projection == nil && mirror.isAudioAvailable {
                        Button {
                            mirror.toggleLocalAudioMute()
                        } label: {
                            Image(systemName: mirror.isAudioMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .font(.system(size: 12.5, weight: .medium))
                        }
                        .buttonStyle(MCButtonStyle(.secondary, iconOnly: true, isActive: mirror.isAudioMuted))
                        .help(mirror.isAudioMuted ? "取消静音" : "本地静音")
                    }

                    Button("显示窗口") { mirror.focus() }
                        .buttonStyle(MCButtonStyle(.secondary, compact: true))
                        .disabled(!mirror.isStreaming)

                    Button(action: onDiagnose) {
                        Image(systemName: "waveform.path.ecg")
                            .font(.system(size: 12.5, weight: .medium))
                    }
                    .buttonStyle(MCButtonStyle(.ghost, iconOnly: true))
                    .help("单窗管线连接诊断")

                    if showStopButton {
                        Button(mirror.restartPending ? "取消重启" : "停止") { mirror.stop() }
                            .buttonStyle(MCButtonStyle(.destructiveOutline, compact: true))
                            .disabled(!mirror.canStop)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(hovered ? MCTheme.hoverFill : Color.clear)
            .onHover { hovered = $0 }
        }

        private var subtitleText: String {
            if let projection = mirror.projection {
                let screen = projection.screen == .muMuNative ? "MuMu 独立屏 · 关窗后模拟器内保活" : "scrcpy 虚拟屏 · 关窗即释放任务"
                let paste = projection.allowClipboardPaste ? "已单次授权 ⌘V" : "未授权 ⌘V"
                return "\(screen) · 无音频转发 · \(paste)"
            }
            let audio = mirror.isAudioAvailable
                ? (mirror.isAudioMuted ? "本地已静音" : "Mac 音频播放中")
                : "音频已关闭"
            let clip = mirror.ownsClipboard ? "双向剪贴板同步" : "剪贴板同步已暂停"
            return "\(audio) · \(clip) · " + (mirror.options.readOnlyMode ? "只读模式" : "支持拖入 APK / 文件")
        }
    }

    // MARK: - Active Override Strip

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
            settingsMode = .fullDevice
            deviceTab = .settings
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
            .background(Capsule().fill(isWarning ? MCTheme.warningSoft : MCTheme.accentSoft))
            .overlay(
                Capsule()
                    .strokeBorder(isWarning ? MCTheme.warning.opacity(0.35) : MCTheme.accentBorder, lineWidth: 1)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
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
        return "\(preset.fileName) · \(preset.keysCount) 键\(switchPart) · \(preset.summary)"
    }

    // MARK: - Shortcuts Cheat Sheet Modal

    private var shortcutsCheatSheetModal: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("投屏窗口快捷键与手势速查")
                        .font(.system(size: 14, weight: .semibold))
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
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Rectangle().fill(MCTheme.borderSubtle).frame(height: 1)

            if isAppSession {
                flatInsetGroup {
                    shortcutRow("返回", keys: ["Cmd", "B"])
                    shortcutRow("收起 / 唤出工具栏", keys: ["Cmd", "T"])
                    shortcutRow("截图", keys: ["Cmd", "Shift", "S"])
                    if session.selectedSessions.contains(where: { $0.projection?.allowClipboardPaste == true }) {
                        shortcutRow("手动粘贴", keys: ["Cmd", "V"])
                    }
                }
                .padding(16)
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
        .shadow(color: Color.black.opacity(0.28), radius: 22, y: 8)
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

    // MARK: - Building Blocks

    private func drawerGroup<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(MCTheme.textTertiary)
            content()
        }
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
        let streamingCount = session.sessions.values.filter(\.isStreaming).count
        return HStack(spacing: 12) {
            HStack(spacing: 7) {
                Circle()
                    .fill(streamingCount > 0 ? MCTheme.success : MCTheme.textTertiary)
                    .frame(width: 7, height: 7)
                Group {
                    if case .allWindows = route {
                        Text("VideoToolbox + Metal 0-Copy 就绪")
                    } else if isAppSession {
                        Text("当前设备有 \(session.selectedSessions.count) 个应用窗口")
                    } else if let mirror = session.selectedSession {
                        MirrorStatusText(mirror: mirror)
                    } else {
                        Text(session.statusMessage)
                    }
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(MCTheme.textPrimary)
                .lineLimit(1)
            }

            Spacer()

            Text("投屏中 \(streamingCount) 个窗口 · 已接入 \(onlineDevices.count) 台 · 待授权 \(pendingDevices.count) 台 · 附近无线 \(session.discoveredWirelessDevices.count) 台")
                .font(.system(size: 11.5, design: .monospaced))
                .monospacedDigit()
                .foregroundColor(MCTheme.textSecondary)
        }
        .padding(.horizontal, 16)
        .frame(height: 32)
        .background(MCTheme.sidebarBackground)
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

    fileprivate static func formatDuration(_ totalSeconds: Int) -> String {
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
}

// MARK: - Sidebar Subviews

private struct MirrorStatusText: View {
    @ObservedObject var mirror: MirrorSession
    var body: some View {
        Text(mirror.phase == .stopping ? "正在停止投屏…" : mirror.statusMessage)
    }
}

private struct DeviceSidebarRow: View {
    let device: ADBDevice
    let sessions: [MirrorSession]
    let failure: String?
    let isSelected: Bool
    let onSelect: () -> Void
    @State private var isHovered = false

    private var isAppMode: Bool { sessions.contains { $0.projection != nil } }
    private var hasStreaming: Bool { sessions.contains(where: \.isStreaming) }

    private var badgeInfo: (title: String?, tone: MCPillTone, showDotOnly: Bool) {
        if !sessions.isEmpty {
            if isAppMode {
                return ("\(sessions.count) 窗", hasStreaming ? .success : .accent, false)
            }
            return ("整机", hasStreaming ? .success : .accent, false)
        }
        if failure != nil { return ("失败", .warning, false) }
        switch device.state {
        case .device: return (nil, .success, true)
        case .unauthorized: return ("待授权", .warning, false)
        case .offline: return ("离线", .warning, false)
        case .recovery: return ("Recovery", .warning, false)
        case .bootloader: return ("Bootloader", .warning, false)
        case .unknown: return ("未知", .warning, false)
        }
    }

    var body: some View {
        let isWarningState = device.state != .device
        Button(action: onSelect) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isSelected ? MCTheme.accentButton : (isWarningState ? MCTheme.warningSoft : MCTheme.controlWell))
                    Image(systemName: isAppMode ? "square.stack.3d.up" : (device.isWifi ? "wifi" : "iphone"))
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundColor(isSelected ? .white : (isWarningState ? MCTheme.warning : MCTheme.textSecondary))
                }
                .frame(width: 30, height: 30)

                VStack(alignment: .leading, spacing: 2) {
                    Text(device.model ?? "Android 设备")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(isSelected ? MCTheme.accent : MCTheme.textPrimary)
                        .lineLimit(1)
                    Text("\(device.isWifi ? "Wi-Fi" : "USB") · \(device.transportId.map { "tid:\($0)" } ?? device.serial)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(isWarningState ? MCTheme.warning : MCTheme.textSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                let badge = badgeInfo
                if let title = badge.title {
                    MCPillBadge(title, tone: badge.tone)
                } else if badge.showDotOnly {
                    Circle()
                        .fill(MCTheme.success)
                        .frame(width: 7, height: 7)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                    .fill(isSelected ? MCTheme.accentSoft : (isWarningState ? MCTheme.warningSoft : (isHovered ? MCTheme.hoverFill : Color.clear)))
            )
            .overlay(
                RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                    .strokeBorder(isSelected ? MCTheme.accentBorder : (isWarningState ? MCTheme.warning.opacity(0.32) : Color.clear), lineWidth: 1)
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
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(MCTheme.accent)
                    Text("无线连接")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(MCTheme.textPrimary)
                        .lineLimit(1)
                }

                Spacer()

                HStack(spacing: 4) {
                    MCPillBadge(
                        nearbyCount > 0 ? "\(nearbyCount) 附近" : "扫描",
                        tone: nearbyCount > 0 ? .accent : .neutral
                    )
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(MCTheme.textTertiary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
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
