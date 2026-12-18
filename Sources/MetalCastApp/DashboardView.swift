import MetalCastCore
import SwiftUI

private enum DashboardRoute: Equatable {
    case allWindows
    case device(ADBDevice.ID)
}

private enum DeviceWorkspaceTab: String, CaseIterable, Hashable {
    case apps = "应用管理"
    case files = "文件管理"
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
    @ObservedObject var fileCoordinator = FilePanelCoordinator.shared

    @StateObject private var projectionGuard = ProjectionEditGuard()
    private struct WindowAppEditor: Identifiable {
        let id: UUID
        let app: AndroidApp
        let model: AppManagerModel
    }
    @State private var editingMirror: WindowAppEditor?
    @State private var showingDevice = false
    private var route: DashboardRoute {
        guard showingDevice, let device = session.selectedDevice else { return .allWindows }
        return .device(device.id)
    }
    private struct Workspace {
        var tab: DeviceWorkspaceTab = .apps
        var apps = AppList()
    }
    @State private var workspaces: [ADBDevice.ID: Workspace] = [:]
    private var deviceTab: DeviceWorkspaceTab {
        get { session.selectedDevice.flatMap { workspaces[$0.id]?.tab } ?? .apps }
        nonmutating set {
            if let device = session.selectedDevice { workspaces[device.id, default: Workspace()].tab = newValue }
        }
    }
    @State private var settingsMode: SettingsConfigMode = .fullDevice
    @State private var fullToolTab: FullDeviceToolTab = .keyMap
    @State private var overviewQuery = ""

    @State private var connectSheetDevice: ADBDevice?
    @State private var showingConnectSheet = false
    @State private var switchModeDevice: ADBDevice?
    @State private var desktopDevice: ADBDevice?
    @State private var expandedToolsID: UUID?
    @State private var showingShortcutsModal = false
    @State private var showingScopeSheet = false
    @State private var showingKeyMapPopover = false
    @State private var diagnosticsSession: MirrorSession?

    private var isAppSession: Bool { session.selectedSession?.isFullDevice == false }

    public init() {}

    private var onlineDevices: [ADBDevice] {
        session.devices.filter { $0.state == .device }
    }

    private var pendingDevices: [ADBDevice] {
        session.devices.filter { $0.state != .device }
    }

    private func selectDevice(_ device: ADBDevice, tab: DeviceWorkspaceTab? = nil) {
        guard let current = session.devices.first(where: { $0.id == device.id }) else { return }
        guard projectionGuard.leave() else { return }
        session.selectedDevice = current
        if let tab { workspaces[current.id, default: Workspace()].tab = tab }
        expandedToolsID = nil
        showingDevice = true
    }

    private func openRequestedFiles() {
        if let device = fileCoordinator.takeRequest() { selectDevice(device, tab: .files) }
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
            fileCoordinator.discardDisconnectedDevices(session.devices)
            openRequestedFiles()
            Task {
                await session.refreshDevices()
                keyMap.refreshPresets()
            }
        }
        .onChange(of: fileCoordinator.request?.id) { _ in openRequestedFiles() }
        .onChange(of: session.devices) { devices in
            fileCoordinator.discardDisconnectedDevices(devices)
            let currentIDs = Set(devices.map(\.id))
            workspaces = workspaces.filter { currentIDs.contains($0.key) }
        }
        .onChange(of: session.selectedDevice?.id) { id in
            if id == nil { showingDevice = false }
            settingsMode = isAppSession ? .appMirror : .fullDevice
            showingKeyMapPopover = false
            expandedToolsID = nil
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
        .sheet(item: $desktopDevice) { device in
            DesktopAppPicker(model: session.appManager(for: device)) { desktopDevice = nil }
        }
        .sheet(item: $switchModeDevice) { device in
            SwitchModeConfirmSheet(device: device)
        }
        .sheet(isPresented: $showingScopeSheet) {
            ConfigurationScopeSheet()
        }
        .sheet(item: $editingMirror) { editor in
            AppProjectionSettingsSheet(app: editor.app, model: editor.model, session: session)
        }
        .sheet(item: $diagnosticsSession) { mirror in
            SessionDiagnosticsSheet(mirror: mirror)
        }
    }

    // MARK: - Left Sidebar

    private var sidebarView: some View {
        VStack(spacing: 0) {
            // Primary Route: All Windows
            Button(action: { if projectionGuard.leave() { showingDevice = false } }) {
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
            .padding(.top, 34) // Leave room for the macOS window controls.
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

            ForEach(session.pendingDesktops.keys.sorted(), id: \.self) { serial in
                HStack {
                    Text("等待桌面重连 · \(serial)").lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("取消") { session.cancelDesktopReturn(serial) }
                }
                .font(.caption)
                .padding(.horizontal, 14)
            }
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
                MCPillBadge(session.desktop(for: device) != nil ? "远程桌面" : (isAppMode ? "应用多窗模式" : "整机投屏"), tone: isAppMode ? .accent : .success)

                Spacer(minLength: 8)

                if isFileReady {
                    Button {
                        selectDevice(device, tab: .files)
                    } label: {
                        Label("文件管理", systemImage: "folder")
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
                            mirror: mirror, showStopButton: mirror.isDesktop,
                            onSettings: {
                                if let app = mirror.projection?.app {
                                    let model = session.appManager(for: device)
                                    editingMirror = WindowAppEditor(id: mirror.id, app: app, model: model)
                                    if model.catalog == nil { model.refresh(force: false) }
                                } else {
                                    selectDevice(device, tab: .settings)
                                    settingsMode = .fullDevice
                                }
                            },
                            onDiagnose: { diagnosticsSession = mirror }
                        )
                    }
                }
            }
        }
    }

    private func desktopButton(_ device: ADBDevice, compact: Bool = false) -> some View {
        HStack(spacing: 2) {
            Button { session.startDesktop(on: device) } label: {
                Label("远程桌面", systemImage: "desktopcomputer")
            }
            .buttonStyle(MCButtonStyle(.secondary, compact: compact))
            .help(session.preferences.protected(device.serial) ? "请先关闭设备只读保护" : "直接进入自由窗口桌面")
            Button { desktopDevice = device } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .buttonStyle(MCButtonStyle(.secondary, compact: compact, iconOnly: true))
            .accessibilityLabel("远程桌面选项")
            .help("设置桌面布局、分辨率上限和密度")
        }
        .disabled(!session.canChooseApp(on: device))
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
                    Text("已授权在线，尚未投屏")
                        .font(.system(size: 12))
                        .foregroundColor(MCTheme.textSecondary)
                }

                Spacer(minLength: 8)

                if isFileReady {
                    Button("文件管理") { selectDevice(device, tab: .files) }
                        .buttonStyle(MCButtonStyle(.secondary, compact: true))
                }
                desktopButton(device, compact: true)
                Button("管理设备") { selectDevice(device) }
                    .buttonStyle(MCButtonStyle(.secondary, compact: true))
                Button {
                    session.startOrFocus(device: device)
                } label: {
                    Label("整机投屏", systemImage: "play.fill")
                }
                .buttonStyle(MCButtonStyle(.primary, compact: true))
                .disabled(device.state != .device || session.switchingSerial == device.serial || session.packageOperations.contains(device.id))
            }
        }
    }

    // MARK: - Device workspace

    private func deviceDetailWorkspace(for device: ADBDevice) -> some View {
        let mode = session.mode(for: device)
        return VStack(spacing: 0) {
            VStack(spacing: 0) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        heroIdentityView(for: device, mode: mode)
                            .frame(minWidth: 200, maxWidth: .infinity, alignment: .leading)
                        heroActionsRow(for: device, mode: mode)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        heroIdentityView(for: device, mode: mode)
                        heroActionsRow(for: device, mode: mode)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 10)

                if let mirror = session.session(for: device) {
                    FullDeviceLiveControlCard(
                        mirror: mirror, expanded: expandedToolsID == mirror.id,
                        onTools: {
                            if expandedToolsID != mirror.id, deviceTab == .files {
                                fileCoordinator.model(for: device).isDrawerOpen = false
                            }
                            expandedToolsID = expandedToolsID == mirror.id ? nil : mirror.id
                        },
                        onDiagnose: { diagnosticsSession = mirror }
                    )
                    .padding(.horizontal, 18)
                    if expandedToolsID == mirror.id {
                        ScrollView {
                            fullTools(for: device, mirror: mirror)
                                .padding(.horizontal, 18)
                                .padding(.top, 6)
                        }
                        .frame(maxHeight: 180)
                    }
                } else if mode == .idle {
                    activeOverrideStrip.padding(.horizontal, 20)
                }

                MCUnderlineTabBar(
                    items: DeviceWorkspaceTab.allCases.map { .init(value: $0, title: $0.rawValue) },
                    selection: Binding(get: { deviceTab }, set: { deviceTab = $0 }),
                    showBottomDivider: true,
                    onBeforeSelect: { target in
                        guard target != deviceTab, projectionGuard.leave() else { return false }
                        if target == .settings {
                            settingsMode = mode == .applications || mode == .desktop ? .appMirror : .fullDevice
                        }
                        expandedToolsID = nil
                        return true
                    }
                )
                .padding(.horizontal, 14)
            }
            .background(MCTheme.cardSurface)

            switch deviceTab {
            case .apps:
                deviceAppsTab(for: device)
            case .files:
                if device.state == .device, device.transportId?.isEmpty == false {
                    FileManagerView(viewModel: fileCoordinator.model(for: device), onShowTransfers: { expandedToolsID = nil })
                        .id("\(device.id)-\(session.generation ?? 0)")
                } else {
                    Text("请先授权设备并确认 ADB 连接具备有效的 transport_id。")
                        .foregroundStyle(MCTheme.textSecondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            case .settings:
                DeviceSettingsView(session: session, device: device, settingsMode: $settingsMode,
                                   showingScopeSheet: $showingScopeSheet, guardEdits: projectionGuard)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: device.state == .device ? session.generation : nil) {
            await session.detectVideoEncoders(for: device)
        }
    }

    private func fullTools(for device: ADBDevice, mirror: MirrorSession) -> some View {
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
                Text("拖入本地 .apk 确认目标设备与用户后安装；拖入普通文件会在「文件管理」中上传至 /sdcard/Download。")
                    .font(.system(size: 12))
                    .foregroundColor(MCTheme.textSecondary)
            }
        }
    }

    @ViewBuilder
    private func deviceAppsTab(for device: ADBDevice) -> some View {
        if session.canManageApps(on: device) {
            EmbeddedAppManager(session: session, device: device, list: Binding(
                get: { workspaces[device.id]?.apps ?? AppList() },
                set: { workspaces[device.id, default: Workspace()].apps = $0 }
            ))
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
                    mode == .desktop ? "远程桌面" :
                    mode == .applications ? "应用投屏中 · \(session.sessions(for: device).count) 窗" :
                        mode == .fullDevice ? "整机投屏" : statusTitle(for: device.state),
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

    private func heroActionsRow(for device: ADBDevice, mode: DeviceMirrorMode) -> some View {
        let canStart = device.state == .device && session.switchingSerial != device.serial &&
            !session.packageOperations.contains(device.id)
        return HStack(spacing: 8) {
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
                Button("显示窗口") { mirror.focus() }
                    .buttonStyle(MCButtonStyle(.secondary))
                    .disabled(!mirror.isStreaming)
                let pending = session.hasPendingRestart(mirror)
                Button {
                    mirror.stop()
                } label: {
                    Label(pending ? "取消切换或重启" : mirror.phase == .starting ? "取消连接" :
                            mirror.isStreaming ? "停止投屏" : "停止中", systemImage: "stop.fill")
                }
                .buttonStyle(MCButtonStyle(.destructiveOutline))
                .disabled(mirror.phase == .stopping && !pending)
            } else if let desktop = session.desktop(for: device) {
                Button("显示桌面") { desktop.focus() }
                    .buttonStyle(MCButtonStyle(.secondary)).disabled(!desktop.isStreaming)
                Button(desktop.userStopTitle) { desktop.requestUserStop() }
                    .buttonStyle(MCButtonStyle(.destructiveOutline)).disabled(!desktop.canStop)
            } else if mode == .applications {
                let switching = session.isSwitchingToFull(device)
                Button(switching ? "取消切换" : "全部停止") {
                    if switching { session.stopSessions(for: device) } else { session.requestAppWindowStop(on: device) }
                }
                .buttonStyle(MCButtonStyle(.destructiveOutline))
                .disabled(!switching && !session.sessions(for: device).contains(where: \.canStop))
                Button(switching ? "切换中…" : "切换整机投屏") { switchModeDevice = device }
                    .buttonStyle(MCButtonStyle(.primary))
                    .disabled(!canStart || session.sessions(for: device).contains { $0.phase == .stopping })
            } else {
                desktopButton(device)
                Button {
                    session.startOrFocus(device: device)
                } label: {
                    Label("整机投屏", systemImage: "play.fill")
                }
                .buttonStyle(MCButtonStyle(.primary))
                .disabled(!canStart)
            }
        }
        .fixedSize()
    }

    private struct FullDeviceLiveControlCard: View {
        @ObservedObject var mirror: MirrorSession
        let expanded: Bool
        let onTools: () -> Void
        let onDiagnose: () -> Void

        var body: some View {
            let t = mirror.liveTelemetry
            HStack(spacing: 10) {
                Image(systemName: "waveform")
                    .foregroundColor(MCTheme.accent)
                Text(mirror.isStreaming ? telemetrySummary(t) : mirror.phase.rawValue)
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundColor(MCTheme.textSecondary)
                    .lineLimit(1)
                    .help(telemetrySummary(t) + " · " + DashboardView.formatDuration(t.elapsedSeconds))
                Spacer(minLength: 0)
                HStack(spacing: 5) {
                    Button { mirror.toggleLocalAudioMute() } label: {
                        Image(systemName: mirror.isAudioMuted ? "speaker.slash.fill" : "speaker.wave.2")
                    }
                    .buttonStyle(.plain)
                    .help(mirror.isAudioMuted ? "取消静音" : "本地静音")
                    Slider(value: $mirror.playbackVolume, in: 0...1)
                        .controlSize(.small)
                        .frame(width: 75)
                }
                .disabled(!mirror.isAudioAvailable)
                .help("Mac 播放音量 \(Int(round(mirror.playbackVolume * 100)))%")
                Button { mirror.toggleLiveScreenPower() } label: {
                    Image(systemName: mirror.isScreenOffState ? "moon.fill" : "moon")
                }
                .buttonStyle(MCButtonStyle(.secondary, compact: true, isActive: mirror.isScreenOffState))
                .disabled(!mirror.canControl)
                .help(mirror.isScreenOffState ? "点亮手机屏幕" : "熄灭手机屏幕")
                Button { mirror.toggleLiveAlwaysOnTop() } label: {
                    Image(systemName: mirror.isAlwaysOnTopActive ? "pin.fill" : "pin")
                }
                .buttonStyle(MCButtonStyle(.secondary, compact: true, isActive: mirror.isAlwaysOnTopActive))
                .disabled(!mirror.isStreaming)
                .help("切换窗口置顶")
                Button("诊断", action: onDiagnose)
                    .buttonStyle(MCButtonStyle(.ghost, compact: true))
                Button(action: onTools) {
                    Label("投屏工具", systemImage: expanded ? "chevron.up" : "chevron.down")
                }
                .buttonStyle(MCButtonStyle(.secondary, compact: true, isActive: expanded))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(MCTheme.cardSubtle, in: RoundedRectangle(cornerRadius: MCRadius.control))
        }

        private func telemetrySummary(_ t: LiveStreamTelemetry) -> String {
            let fps = t.fps > 0.1 ? String(format: "%.0f fps", t.fps) : "-- fps"
            let mbps = t.bitrateMbps > 0.05 ? String(format: "%.1f Mbps", t.bitrateMbps) : "-- Mbps"
            let dim = (t.width > 0 && t.height > 0) ? " · \(t.width)×\(t.height)" : ""
            return "\(fps) · \(mbps)\(dim)"
        }
    }

    // MARK: - Overview / Multi-Window Session Row

    private struct OverviewSessionRow: View {
        @ObservedObject var mirror: MirrorSession
        var showStopButton: Bool = false
        let onSettings: () -> Void
        let onDiagnose: () -> Void
        @State private var hovered = false

        var body: some View {
            let stats = mirror.liveTelemetry
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(mirror.isFullDevice ? MCTheme.controlWell : MCTheme.accentButton)
                    Image(systemName: mirror.isDesktop ? "desktopcomputer" : (mirror.projection == nil ? "iphone" : "rectangle.on.rectangle"))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(mirror.isFullDevice ? MCTheme.textPrimary : .white)
                }
                .frame(width: 38, height: 38)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(mirror.visibleAppTitle ?? "整机主屏")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(MCTheme.textPrimary)
                            .lineLimit(1)

                        if let badge = mirror.projection?.app.space.badge {
                            MCPillBadge(badge, tone: .accent)
                        } else if mirror.projection != nil && !mirror.isDesktop {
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

                    Text(mirror.options.videoShortSummary)
                        .font(.system(size: 11.5)).foregroundStyle(MCTheme.textSecondary).lineLimit(1)
                    Text(subtitleText)
                        .font(.system(size: 11.5))
                        .foregroundColor(MCTheme.textSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                if mirror.desktopHost != nil && mirror.isStreaming {
                    MCPillBadge("\(mirror.desktopPanes.count) 个应用", tone: .accent)
                } else if mirror.isStreaming && stats.width > 0 {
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

                    if mirror.isDesktop {
                        Button { mirror.focus(); mirror.mirrorWindowController?.showDesktopApps() } label: {
                            Image(systemName: "square.grid.2x2")
                        }
                        .buttonStyle(MCButtonStyle(.ghost, iconOnly: true))
                        .disabled(!mirror.isStreaming).help("打开或切换应用")
                    } else {
                        Button(action: onSettings) { Image(systemName: "slider.horizontal.3") }
                            .buttonStyle(MCButtonStyle(.ghost, iconOnly: true))
                            .help("投屏设置 · " + mirror.options.videoShortSummary)
                    }
                    if mirror.desktopHost == nil {
                        Button(action: onDiagnose) {
                            Image(systemName: "waveform.path.ecg")
                                .font(.system(size: 12.5, weight: .medium))
                        }
                        .buttonStyle(MCButtonStyle(.ghost, iconOnly: true))
                        .help("单窗管线连接诊断")
                    }

                    if showStopButton {
                        Button(mirror.restartPending ? "取消重启" : "停止") { mirror.requestUserStop() }
                            .buttonStyle(MCButtonStyle(.destructiveOutline, compact: true))
                            .help(mirror.userStopTitle)
                            .accessibilityLabel(mirror.userStopTitle)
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
            if mirror.isDesktop { return "自适应分辨率 · ⌘K 打开或切换应用 · 关闭时释放桌面任务" }
            if let projection = mirror.projection {
                let screen = projection.screen == .muMuNative ? "MuMu 独立屏 · 关窗后模拟器内保活" : "scrcpy 虚拟屏 · 关窗即释放任务"
                let paste = projection.allowClipboardPaste ? "中文输入与 ⌘V 已开启" : "中文输入与 ⌘V 已关闭"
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
            guard projectionGuard.leave() else { return }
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
                    Text(isAppSession ? "应用投屏已禁用整机按键、键鼠映射、宏和文件拖放" : "按 Esc 或 ⌘/ 关闭 · 拖放 APK 可安装，普通文件通过「文件管理」上传至 Download")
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

    private var isAppMode: Bool { sessions.contains { !$0.isFullDevice } }
    private var hasStreaming: Bool { sessions.contains(where: \.isStreaming) }

    private var badgeInfo: (title: String?, tone: MCPillTone, showDotOnly: Bool) {
        if !sessions.isEmpty {
            if sessions.first?.isDesktop == true { return ("桌面", hasStreaming ? .success : .accent, false) }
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
