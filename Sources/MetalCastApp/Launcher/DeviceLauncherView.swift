import AppKit
import MetalCastCore
import SwiftUI

/// Compact global device console shared by the standalone launcher window
/// and the menu bar control center popover.
public struct DeviceLauncherView: View {
    @ObservedObject private var session = SessionManager.shared
    @ObservedObject private var coordinator = DeviceWorkspaceCoordinator.shared
    @ObservedObject private var preferences = PreferencesNavigation.shared

    let isPopover: Bool
    var onOpenMainWindow: (() -> Void)?
    var onDismissPopover: (() -> Void)?

    @State private var connectSheetDevice: ADBDevice?
    @State private var showingConnectSheet = false
    @State private var hoveredID: String?

    public init(
        isPopover: Bool = false,
        onOpenMainWindow: (() -> Void)? = nil,
        onDismissPopover: (() -> Void)? = nil
    ) {
        self.isPopover = isPopover
        self.onOpenMainWindow = onOpenMainWindow
        self.onDismissPopover = onDismissPopover
    }

    private var onlineDevices: [ADBDevice] {
        session.devices.filter { $0.state == .device }
    }

    private var pendingDevices: [ADBDevice] {
        session.devices.filter { $0.state != .device }
    }

    private var streamingSessions: [MirrorSession] {
        session.orderedSessions.filter(\.isStreaming)
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar

            Rectangle().fill(MCTheme.border).frame(height: 1)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader("已连接设备 (\(onlineDevices.count))") {
                        Button {
                            Task { await session.refreshDevices() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .buttonStyle(MCButtonStyle(.ghost, compact: true, iconOnly: true))
                        .help("刷新已连接设备")
                    }

                    if onlineDevices.isEmpty {
                        emptyOnlineCard
                    } else {
                        ForEach(onlineDevices) { device in
                            onlineDeviceRow(device)
                        }
                    }

                    if !pendingDevices.isEmpty {
                        sectionHeader("待处理 (\(pendingDevices.count))") { EmptyView() }
                            .padding(.top, 4)
                        ForEach(pendingDevices) { device in
                            pendingDeviceRow(device)
                        }
                    }

                    if !session.discoveredWirelessDevices.isEmpty {
                        sectionHeader("附近无线广播 (\(session.discoveredWirelessDevices.count))") { EmptyView() }
                            .padding(.top, 4)
                        ForEach(session.discoveredWirelessDevices.prefix(3)) { nearby in
                            nearbyWirelessRow(nearby)
                        }
                    }

                    if streamingSessions.count >= 2 {
                        groupControlCard
                            .padding(.top, 4)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Rectangle().fill(MCTheme.border).frame(height: 1)

            footerBar
        }
        .frame(width: isPopover ? 356 : nil, height: isPopover ? min(540, max(320, CGFloat(onlineDevices.count * 64 + pendingDevices.count * 58 + 250))) : nil)
        .frame(minWidth: isPopover ? nil : 360, minHeight: isPopover ? nil : 460)
        .background(MCTheme.windowBackground)
        .onAppear {
            Task { await session.refreshDevices() }
        }
        .sheet(isPresented: $showingConnectSheet) {
            DeviceConnectAndInfoSheet(
                session: session,
                inspectedDevice: connectSheetDevice,
                onManageDevice: { dev in
                    coordinator.openOrFocus(device: dev, autoStart: true)
                    onDismissPopover?()
                }
            )
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 8) {
            if !isPopover {
                Color.clear.frame(width: 66, height: 1)
            }
            Text(isPopover ? "MetalCast 控制中心" : "MetalCast 设备")
                .font(.system(size: 13.5, weight: .bold))
                .foregroundStyle(MCTheme.textPrimary)
                .lineLimit(1)

            if isPopover {
                MCPillBadge(
                    "\(streamingSessions.count) 投屏",
                    tone: streamingSessions.isEmpty ? .neutral : .success,
                    showDot: !streamingSessions.isEmpty
                )
            }

            Spacer(minLength: 4)

            Button {
                connectSheetDevice = nil
                showingConnectSheet = true
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(MCButtonStyle(.ghost, compact: true, iconOnly: true))
            .help("添加或配对无线设备")

            if !isPopover {
                PreferencesTabButton(tab: .general, preferences: preferences, onBeforeOpen: onDismissPopover) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(MCButtonStyle(.ghost, compact: true, iconOnly: true))
                .help("偏好设置 (⌘,)")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: isPopover ? 42 : 38)
        .background(MCTheme.cardSurface)
        .ignoresSafeArea(.container, edges: .top)
    }

    // MARK: - Rows

    private var emptyOnlineCard: some View {
        MCCard(padding: 20) {
            VStack(spacing: 8) {
                Image(systemName: "iphone.slash")
                    .font(.system(size: 22))
                    .foregroundStyle(MCTheme.textTertiary)
                Text("未检测到已授权设备")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(MCTheme.textPrimary)
                Text("插入 USB 并允许调试，或点击「+ 添加设备」连接无线手机。")
                    .font(.system(size: 11))
                    .foregroundStyle(MCTheme.textSecondary)
                    .multilineTextAlignment(.center)
                Button("添加无线设备") {
                    connectSheetDevice = nil
                    showingConnectSheet = true
                }
                .buttonStyle(MCButtonStyle(.primary, compact: true))
                .padding(.top, 2)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func onlineDeviceRow(_ device: ADBDevice) -> some View {
        let mirror = session.session(for: device)
        let isOpen = coordinator.isOpen(device: device)
        let isStreaming = mirror?.isStreaming == true
        let isLeader = mirror.map { session.groupControlEnabled && session.groupControlLeaderID == $0.id } ?? false
        let hovered = hoveredID == device.id

        return HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isStreaming ? MCTheme.successSoft : MCTheme.controlWell)
                Image(systemName: device.isWifi ? "wifi" : "iphone")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(isStreaming ? MCTheme.success : MCTheme.textSecondary)
            }
            .frame(width: 36, height: 36)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(device.model ?? "Android 设备")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(MCTheme.textPrimary)
                        .lineLimit(1)

                    if let mirror {
                        MCPillBadge(
                            mirror.isStreaming ? "投屏中" : mirror.phase.rawValue,
                            tone: mirror.isStreaming ? .success : .accent,
                            showDot: mirror.isStreaming
                        )
                    } else if isOpen {
                        MCPillBadge("已打开", tone: .accent)
                    } else {
                        Circle()
                            .fill(MCTheme.success)
                            .frame(width: 6, height: 6)
                    }
                }

                Text(subtitle(for: device, mirror: mirror, isLeader: isLeader))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(MCTheme.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button(isOpen ? "显示" : "打开 ›") {
                onDismissPopover?()
                coordinator.openOrFocus(device: device, autoStart: true)
            }
            .buttonStyle(MCButtonStyle(isOpen ? .secondary : .primary, compact: true))
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: MCRadius.card, style: .continuous)
                .fill(hovered ? MCTheme.cardSubtle : MCTheme.cardSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MCRadius.card, style: .continuous)
                .strokeBorder(hovered ? MCTheme.borderStrong : MCTheme.border, lineWidth: 1)
        )
        .onHover { hoveredID = $0 ? device.id : nil }
        .contextMenu {
            Button(isOpen ? "显示设备窗口" : "打开设备窗口并投屏") {
                onDismissPopover?()
                coordinator.openOrFocus(device: device, autoStart: true)
            }
            Button("打开设备窗口（不自动投屏）") {
                onDismissPopover?()
                coordinator.openOrFocus(device: device, autoStart: false)
            }
            Divider()
            Button("设备详情…") {
                connectSheetDevice = device
                showingConnectSheet = true
            }
            if let mirror, mirror.canStop {
                Divider()
                Button(mirror.userStopTitle) { mirror.requestUserStop() }
            }
        }
    }

    private func pendingDeviceRow(_ device: ADBDevice) -> some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(MCTheme.warningSoft)
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(MCTheme.warning)
            }
            .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(device.model ?? device.serial)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(MCTheme.textPrimary)
                        .lineLimit(1)
                    MCPillBadge(device.state == .unauthorized ? "待授权" : device.state.rawValue, tone: .warning)
                }
                Text(device.serial)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(MCTheme.textTertiary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button("详情") {
                connectSheetDevice = device
                showingConnectSheet = true
            }
            .buttonStyle(MCButtonStyle(.secondary, compact: true))
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(MCTheme.cardSurface, in: RoundedRectangle(cornerRadius: MCRadius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: MCRadius.card, style: .continuous).strokeBorder(MCTheme.warning.opacity(0.3), lineWidth: 1))
    }

    private func nearbyWirelessRow(_ nearby: DiscoveredWirelessDevice) -> some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(MCTheme.accentSoft)
                Image(systemName: "wifi")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(MCTheme.accent)
            }
            .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 2) {
                Text(nearby.displayName)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(MCTheme.textPrimary)
                    .lineLimit(1)
                Text("\(nearby.ip):\(nearby.port)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(MCTheme.textTertiary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button("连接") {
                connectSheetDevice = nil
                showingConnectSheet = true
            }
            .buttonStyle(MCButtonStyle(.secondary, compact: true))
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(MCTheme.cardSurface, in: RoundedRectangle(cornerRadius: MCRadius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: MCRadius.card, style: .continuous).strokeBorder(MCTheme.border, lineWidth: 1))
    }

    private var groupControlCard: some View {
        let isEnabled = session.groupControlEnabled
        let leaderTitle = session.orderedSessions.first { $0.id == session.groupControlLeaderID }?.title
        return MCCard(padding: 10) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("多设备协同 (\(streamingSessions.count) 台)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(MCTheme.textPrimary)
                    Text(isEnabled ? "主控：\(leaderTitle ?? "已选择")" : "同步返回、主屏、息屏、音量与清后台")
                        .font(.system(size: 10.5))
                        .foregroundStyle(MCTheme.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if let first = streamingSessions.first {
                    Button(isEnabled ? "关闭群控" : "开启群控") {
                        session.toggleGroupControl(leader: first)
                    }
                    .buttonStyle(MCButtonStyle(.secondary, compact: true, isActive: isEnabled))
                }
            }
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 6) {
            PreferencesTabButton(tab: .globalDefaults, preferences: preferences, onBeforeOpen: onDismissPopover) {
                Text("投屏方案")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(MCButtonStyle(.ghost, compact: true))

            PreferencesTabButton(tab: .general, preferences: preferences, onBeforeOpen: onDismissPopover) {
                Text("偏好设置")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(MCButtonStyle(.ghost, compact: true))

            Spacer()

            if isPopover {
                Button("主窗口") {
                    onDismissPopover?()
                    onOpenMainWindow?()
                }
                .buttonStyle(MCButtonStyle(.ghost, compact: true))

                Button("退出") {
                    NSApp.terminate(nil)
                }
                .buttonStyle(MCButtonStyle(.ghost, compact: true))
            } else {
                Button("+ 添加设备") {
                    connectSheetDevice = nil
                    showingConnectSheet = true
                }
                .buttonStyle(MCButtonStyle(.secondary, compact: true))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 40)
        .background(MCTheme.sidebarBackground)
    }

    // MARK: - Helpers

    private func sectionHeader<Accessory: View>(_ title: String, @ViewBuilder accessory: () -> Accessory) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(MCTheme.textSecondary)
            Spacer()
            accessory()
        }
        .padding(.horizontal, 2)
    }

    private func subtitle(for device: ADBDevice, mirror: MirrorSession?, isLeader: Bool) -> String {
        let conn = device.isWifi ? "Wi-Fi" : "USB"
        if let mirror, mirror.isStreaming {
            let t = mirror.liveTelemetry
            let fps = t.fps > 0.1 ? String(format: "%.0ffps", t.fps) : "--fps"
            let rate = t.bitrateMbps > 0.05 ? String(format: "%.1f Mbps", t.bitrateMbps) : "-- Mbps"
            return "\(conn) · \(fps) · \(rate)\(isLeader ? " · 主控" : "")"
        }
        if let failure = session.failures[device.id] {
            return "\(conn) · \(failure)"
        }
        return "\(conn) · \(device.serial)"
    }
}

private struct PreferencesTabButton<Label: View>: View {
    let tab: PreferencesTab
    @ObservedObject var preferences: PreferencesNavigation
    let onBeforeOpen: (() -> Void)?
    @ViewBuilder let label: () -> Label

    var body: some View {
        if #available(macOS 14, *) {
            ModernPreferencesTabButton(tab: tab, preferences: preferences, onBeforeOpen: onBeforeOpen, label: label)
        } else {
            Button {
                if preferences.selected != tab && preferences.guardEdits.leave() {
                    preferences.selected = tab
                    preferences.request = UUID()
                }
                onBeforeOpen?()
                NSApp.setActivationPolicy(.regular)
                NSApp.activate(ignoringOtherApps: true)
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            } label: {
                label()
            }
        }
    }
}

@available(macOS 14, *)
private struct ModernPreferencesTabButton<Label: View>: View {
    @Environment(\.openSettings) private var openSettings
    let tab: PreferencesTab
    @ObservedObject var preferences: PreferencesNavigation
    let onBeforeOpen: (() -> Void)?
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button {
            if preferences.selected != tab && preferences.guardEdits.leave() {
                preferences.selected = tab
                preferences.request = UUID()
            }
            onBeforeOpen?()
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            openSettings()
        } label: {
            label()
        }
    }
}
