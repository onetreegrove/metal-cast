import AppKit
import MetalCastCore
import SwiftUI

/// Keep SwiftUI's status button and transient window in sync, including on reopen.
@MainActor
final class MenuBarPopover {
    private weak var anchor: NSView?
    private var pendingShow: Task<Void, Never>?

    func show() {
        guard pendingShow == nil, anchor?.window?.isVisible != true else { return }
        // At launch AppKit briefly parks the status item at the edge of the screen
        // before moving it into the menu bar. Wait for a stable, on-screen frame.
        pendingShow = Task { @MainActor [weak self] in
            defer { self?.pendingShow = nil }
            var previous: NSRect?
            let deadline = ContinuousClock.now + .seconds(1)
            while true {
                guard let self, !Task.isCancelled, self.anchor?.window?.isVisible != true,
                      NSApp.modalWindow == nil else { return }
                let timedOut = ContinuousClock.now >= deadline
                if let button = self.statusButton, let frame = button.window?.frame {
                    let ready = frame == previous && Self.menuScreen(for: frame, screens: NSScreen.screens.map(\.frame)) != nil
                    if ready || timedOut {
                        button.performClick(nil)
                        self.align()
                        return
                    }
                    previous = frame
                }
                if timedOut { return }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }
    }

    private var statusButton: NSStatusBarButton? {
        NSApp.windows.lazy.filter { $0.level == .statusBar }
            .compactMap { $0.contentView?.statusButton }.first
    }

    // On a secondary display the status item's backing window can sit above
    // the display, so window.screen may be nil even with a valid horizontal position.
    static func menuScreen(for item: NSRect, screens: [NSRect]) -> NSRect? {
        guard !item.isEmpty else { return nil }
        return screens.filter {
            $0.minX <= item.midX && item.midX < $0.maxX && abs($0.maxY - item.maxY) <= item.height * 3
        }.min { abs($0.maxY - item.maxY) < abs($1.maxY - item.maxY) }
    }

    static func topLeft(item: NSRect, width: CGFloat, screen: NSRect) -> NSPoint {
        let x = min(max(item.midX - width / 2, screen.minX + 6), screen.maxX - width - 6)
        return NSPoint(x: x.rounded(), y: screen.maxY - item.height - 2)
    }

    private func align() {
        guard let panel = anchor?.window, panel.isVisible, let item = statusButton?.window?.frame,
              let screen = Self.menuScreen(for: item, screens: NSScreen.screens.map(\.frame)) else { return }
        let target = Self.topLeft(item: item, width: panel.frame.width, screen: screen)
        guard abs(panel.frame.minX - target.x) >= 1 || abs(panel.frame.maxY - target.y) >= 1 else { return }
        panel.setFrameTopLeftPoint(target)
    }

    func dismiss() {
        pendingShow?.cancel()
        guard let window = anchor?.window else { return }
        // Closing only the window can leave the button selected and swallow the next click.
        if window.isVisible, let button = statusButton, button.state == .on {
            button.performClick(nil)
        } else {
            window.close()
        }
    }

    struct Anchor: NSViewRepresentable {
        let popover: MenuBarPopover

        final class PanelAnchor: NSView {
            weak var popover: MenuBarPopover?

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                let center = NotificationCenter.default
                center.removeObserver(self)
                guard let window else { return }
                // MenuBarExtra repositions its panel when the device list changes height.
                for name in [NSWindow.didBecomeKeyNotification, NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
                    center.addObserver(self, selector: #selector(realign), name: name, object: window)
                }
                if let bar = popover?.statusButton?.window {
                    center.addObserver(self, selector: #selector(realign), name: NSWindow.didMoveNotification, object: bar)
                }
                realign()
            }

            @objc private func realign() {
                DispatchQueue.main.async { [weak self] in self?.popover?.align() }
            }
        }

        func makeNSView(context: Context) -> PanelAnchor {
            let view = PanelAnchor()
            view.popover = popover
            popover.anchor = view
            return view
        }

        func updateNSView(_ nsView: PanelAnchor, context: Context) {}
    }
}

private extension NSView {
    var statusButton: NSStatusBarButton? {
        if let button = self as? NSStatusBarButton { return button }
        return subviews.lazy.compactMap(\.statusButton).first
    }
}

/// The device list lives exclusively in the menu bar.
struct DeviceLauncherView: View {
    enum Destination: Identifiable {
        case add(DiscoveredWirelessDevice?)
        case details(ADBDevice)

        var id: String {
            switch self {
            case .add(let target): return "add:\(target?.id ?? "")"
            case .details(let device): return "details:\(device.id)"
            }
        }
    }

    @ObservedObject private var session = SessionManager.shared
    @ObservedObject private var coordinator = DeviceWorkspaceCoordinator.shared
    @ObservedObject private var updates = AppUpdateModel.shared

    let popover: MenuBarPopover
    let openDeviceWindow: (Destination) -> Void
    @State private var hoveredID: String?

    private var onlineDevices: [ADBDevice] {
        session.devices.filter { $0.state == .device }
    }

    private var pendingDevices: [ADBDevice] {
        session.devices.filter { $0.state != .device }
    }

    private var removableDevices: [ADBDevice] {
        pendingDevices.filter { session.canRemoveConnection($0) }
    }

    private func removeConnections(_ devices: [ADBDevice]) {
        let generation = session.generation
        Task { await session.removeOfflineConnections(devices, generation: generation) }
    }

    @ViewBuilder
    private var cleanupFeedback: some View {
        if session.cleanupOperation == .connections {
            HStack {
                ProgressView().controlSize(.small)
                Text("正在核对并移除离线连接…")
                Spacer()
            }
            .padding(.vertical, 8)
        } else if let message = session.connectionCleanupMessage {
            HStack {
                Text(message).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button { session.connectionCleanupMessage = nil } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(MCButtonStyle(.ghost, compact: true, iconOnly: true))
                .help("关闭提示")
            }
            .padding(.vertical, 6)
        }
    }

    @ViewBuilder
    private var wirelessSwitchFeedbackBar: some View {
        if let serial = session.switchingSerial {
            let name = session.devices.first { $0.serial == serial }?.model ?? serial
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在为 \(name) 切换无线连接…")
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
            }
            .padding(.vertical, 8)
        } else if let feedback = session.wirelessSwitchFeedback {
            switch feedback {
            case .connected(let target):
                let live = session.resolve(target)
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(MCTheme.success)
                    Text("已切至无线 (\(target.device.serial))，可拔掉 USB 线")
                        .foregroundStyle(MCTheme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if let live, !coordinator.isOpen(device: live) {
                        Button("打开 ›") {
                            session.wirelessSwitchFeedback = nil
                            showWorkspace(live, autoStart: true)
                        }
                        .buttonStyle(MCButtonStyle(.primary, compact: true))
                        .fixedSize()
                    }
                    Button { session.wirelessSwitchFeedback = nil } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(MCButtonStyle(.ghost, compact: true, iconOnly: true))
                    .help("关闭提示")
                }
                .padding(.vertical, 7)
            case .failed(let message):
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(MCTheme.danger)
                    Text(message)
                        .foregroundStyle(MCTheme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button { session.wirelessSwitchFeedback = nil } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(MCButtonStyle(.ghost, compact: true, iconOnly: true))
                    .help("关闭提示")
                }
                .padding(.vertical, 7)
            }
        }
    }

    private func switchDeviceToWireless(_ device: ADBDevice) {
        Task {
            _ = await session.switchToWirelessWithFeedback(device) { mirrors in
                popover.dismiss()
                NSApp.activate(ignoringOtherApps: true)
                return confirmWirelessSwitch(mirrors)
            }
        }
    }

    private var streamingSessions: [MirrorSession] {
        session.orderedSessions.filter(\.isStreaming)
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            Rectangle().fill(MCTheme.border).frame(height: 1)

            if let release = updates.reminder {
                HStack {
                    Button {
                        popover.dismiss()
                        PreferencesWindow.show(.about)
                    } label: {
                        Label("发现新版本 v\(release.version.rawValue)", systemImage: "arrow.up.circle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(MCTheme.accent)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help("查看更新内容和下载选项")
                    Button("稍后提醒") { updates.remindLater() }
                        .buttonStyle(MCButtonStyle(.ghost, compact: true))
                }
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background(MCTheme.accentSoft)
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader("已连接设备 (\(onlineDevices.count))") {
                        if coordinator.hasOpenWindows {
                            windowActions
                        }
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

                    ForEach(session.wirelessKeepAlive.pendingSerials, id: \.self) { serial in
                        HStack {
                            Text("\(serial) · 等待无线重连").font(.caption)
                            Spacer()
                            Button("取消重连") { session.wirelessKeepAlive.cancel(serial) }
                                .buttonStyle(MCButtonStyle(.ghost, compact: true))
                        }
                    }
                    if let warning = session.wirelessKeepAlive.warning {
                        HStack {
                            Text(warning).font(.caption).foregroundStyle(MCTheme.warning)
                            Spacer()
                            Button("关闭") { session.wirelessKeepAlive.dismissWarning() }
                        }
                    }
                    if !pendingDevices.isEmpty {
                        let candidates = removableDevices
                        sectionHeader("待处理 (\(pendingDevices.count))") {
                            if !candidates.isEmpty {
                                Button("清理无效设备 (\(candidates.count))") { removeConnections(candidates) }
                                    .buttonStyle(MCButtonStyle(.ghost, compact: true))
                                    .disabled(!session.canStartCleanup)
                                    .help("仅移除离线的网络连接，保留设备配置和配对信息")
                            }
                        }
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

                    if session.groupControlEnabled || streamingSessions.count >= 2 {
                        groupControlCard
                            .padding(.top, 4)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Rectangle().fill(MCTheme.border).frame(height: 1)

            VStack(spacing: 0) {
                wirelessSwitchFeedbackBar
                cleanupFeedback
            }
            .font(.system(size: 11.5))
            .foregroundStyle(MCTheme.textSecondary)
            .padding(.horizontal, 12)
            .background(MCTheme.cardSurface)
            footerBar
        }
        .frame(width: 356, height: min(540, max(320, CGFloat(onlineDevices.count * 64 + pendingDevices.count * 58 + 250))))
        .background(MCTheme.windowBackground)
        .background(MenuBarPopover.Anchor(popover: popover).allowsHitTesting(false))
        .onAppear {
            Task { await session.refreshDevices() }
        }
    }

    private func showWindow(_ destination: Destination) {
        popover.dismiss()
        openDeviceWindow(destination)
    }

    private func showWorkspace(_ device: ADBDevice, autoStart: Bool) {
        popover.dismiss()
        coordinator.openOrFocus(device: device, autoStart: autoStart)
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 8) {
            Text("控制中心")
                .font(.system(size: 13.5, weight: .bold))
                .foregroundStyle(MCTheme.textPrimary)
                .lineLimit(1)

            MCPillBadge(
                "\(streamingSessions.count) 投屏",
                tone: streamingSessions.isEmpty ? .neutral : .success,
                showDot: !streamingSessions.isEmpty
            )

            Spacer(minLength: 4)

            Button {
                showWindow(.add(nil))
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(MCButtonStyle(.ghost, compact: true, iconOnly: true))
            .help("添加或配对无线设备")
        }
        .padding(.horizontal, 12)
        .frame(height: 42)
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
                    showWindow(.add(nil))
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

            HStack(spacing: 6) {
                if !device.isWifi {
                    let isSwitchingThis = session.switchingSerial == device.serial
                    Button {
                        switchDeviceToWireless(device)
                    } label: {
                        if isSwitchingThis {
                            ProgressView().controlSize(.mini)
                                .frame(width: 14, height: 14)
                        } else {
                            Text("切无线")
                        }
                    }
                    .buttonStyle(MCButtonStyle(.secondary, compact: true))
                    .fixedSize()
                    .disabled(!session.canSwitchToWireless(device))
                    .help("切换到无线连接，完成后即可拔掉 USB 数据线")
                }

                Button(isOpen ? "显示" : "打开 ›") {
                    showWorkspace(device, autoStart: true)
                }
                .buttonStyle(MCButtonStyle(isOpen ? .secondary : .primary, compact: true))
                .fixedSize()
            }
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
                showWorkspace(device, autoStart: true)
            }
            Button("打开设备窗口（不自动投屏）") {
                showWorkspace(device, autoStart: false)
            }
            if !device.isWifi {
                Button("切换到无线连接") {
                    switchDeviceToWireless(device)
                }
                .disabled(!session.canSwitchToWireless(device))
            }
            Divider()
            Button("设备详情…") {
                showWindow(.details(device))
            }
            if let mirror, mirror.isStreaming, device.isRemoteVideoTransport, !mirror.usesMuMuPacing {
                let enabled = session.wirelessKeepAlive.isEnabled(for: mirror)
                Button(enabled ? "关闭持续无线重连" : "本次投屏持续无线重连") {
                    if enabled { session.wirelessKeepAlive.cancel(device.serial) }
                    else { session.wirelessKeepAlive.enable(mirror) }
                }
                .disabled(!enabled && !session.wirelessKeepAlive.canEnable(mirror))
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
                    Text(device.model ?? (device.offlineEndpoint != nil ? "网络设备" : "Android 设备"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(MCTheme.textPrimary)
                        .lineLimit(1)
                    MCPillBadge(device.state == .offline ? "离线" : device.state == .unauthorized ? "待授权" : device.state.rawValue, tone: .warning)
                        .fixedSize()
                }
                Text(device.serial)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(MCTheme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(device.serial)
            }

            Spacer(minLength: 4)

            if session.canRemoveConnection(device) {
                Button("移除") { removeConnections([device]) }
                    .buttonStyle(MCButtonStyle(.destructiveOutline, compact: true))
                    .fixedSize()
                    .disabled(!session.canStartCleanup)
                    .help("仅移除此离线连接，保留设备配置和配对信息")
            }
            Button("详情") {
                showWindow(.details(device))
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
                Text(nearby.address)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(MCTheme.textTertiary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button(nearby.isPairing ? "配对…" : "连接") {
                showWindow(.add(nearby))
            }
            .buttonStyle(MCButtonStyle(.secondary, compact: true))
            .disabled(session.isScanningWireless || WirelessEndpoint(address: nearby.address) == nil)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(MCTheme.cardSurface, in: RoundedRectangle(cornerRadius: MCRadius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: MCRadius.card, style: .continuous).strokeBorder(MCTheme.border, lineWidth: 1))
    }

    private var windowActions: some View {
        Menu {
            Button("平铺投屏窗口（收起侧栏）") {
                popover.dismiss()
                coordinator.tileMirrors()
            }.disabled(streamingSessions.count < 2)
            Button("显示全部设备窗口") {
                popover.dismiss()
                coordinator.setWindowsMinimized(false)
            }
            Button("最小化全部普通窗口") { coordinator.setWindowsMinimized(true) }
            Divider()
            Button("停止全部录屏") {
                for mirror in streamingSessions where mirror.isRecordingVideo { mirror.toggleVideoRecording() }
            }.disabled(!streamingSessions.contains(where: \.isRecordingVideo))
            Button("停止全部自动操作") {
                for mirror in streamingSessions where mirror.autoClickActive { mirror.stopAutoClick() }
            }.disabled(!streamingSessions.contains(where: \.autoClickActive))
        } label: {
            Label("窗口", systemImage: "rectangle.grid.2x2")
        }
        .menuStyle(.borderlessButton).fixedSize().help("批量管理设备窗口、录屏与自动操作")
    }

    private var groupControlCard: some View {
        let isEnabled = session.groupControlEnabled
        let leaderTitle = session.orderedSessions.first { $0.id == session.groupControlLeaderID }?.title
        return MCCard(padding: 10) {
            VStack(alignment: .leading, spacing: 8) {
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
                    Button(isEnabled ? "关闭群控" : "开启群控") {
                        session.setGroupControlEnabled(!isEnabled)
                    }
                    .buttonStyle(MCButtonStyle(.secondary, compact: true, isActive: isEnabled))
                    .disabled(!isEnabled && !streamingSessions.contains(where: \.canControl))
                }
                if isEnabled {
                    Toggle("同步触控、滚动与导航键", isOn: Binding(
                        get: { session.syncManualInput }, set: { session.setManualInputSync($0) }))
                        .toggleStyle(.switch).controlSize(.small)
                        .help("按画面比例同步到可控窗口，不发送文字、剪贴板、宏或键位映射。切换主控后需重新开启。")
                }
            }
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 6) {
            Button {
                popover.dismiss()
                PreferencesWindow.show(.globalDefaults)
            } label: {
                Text("投屏方案")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(MCButtonStyle(.ghost, compact: true))

            Button {
                popover.dismiss()
                PreferencesWindow.show(.general)
            } label: {
                Text("偏好设置")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(MCButtonStyle(.ghost, compact: true))

            Button("检查更新") {
                popover.dismiss()
                PreferencesWindow.checkForUpdates()
            }
            .buttonStyle(MCButtonStyle(.ghost, compact: true))

            Spacer()

            Button("退出") { NSApp.terminate(nil) }
                .buttonStyle(MCButtonStyle(.ghost, compact: true))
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
