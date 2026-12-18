import MetalCastCore
import SwiftUI

struct DesktopMenuBar: View {
    @ObservedObject var workspace: DesktopWorkspace
    private var root: MirrorSession { workspace.root }
    private var active: MirrorSession? { root.activePane }

    var body: some View {
        GeometryReader { area in
            HStack(spacing: 12) {
                Menu {
                    Button("打开启动台       ⌘K") { workspace.toggle(.launcher) }
                    Button("应用管理…") { workspace.manageApps() }
                    Button("文件管理…") { workspace.manageFiles() }
                    Divider()
                    Button("返回应用上一页       ⌘B") { workspace.dismiss(); workspace.controller?.toolbarDidClickBack() }
                        .disabled(active?.canControl != true)
                    Button("截取当前应用       ⇧⌘S") { workspace.dismiss(); workspace.controller?.toolbarDidClickScreenshot() }
                        .disabled(active?.isStreaming != true)
                    Divider()
                    Button("关闭远程桌面") { root.requestUserStop() }
                } label: {
                    Text(active?.foregroundApp?.name ?? active?.projection?.app.name ?? "MetalCast")
                        .fontWeight(.bold).lineLimit(1).frame(maxWidth: area.size.width < 680 ? 78 : 144)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .fixedSize()
                Menu("显示") {
                    Toggle("桌面置顶", isOn: Binding(get: { root.isAlwaysOnTopActive }, set: { _ in root.toggleLiveAlwaysOnTop() }))
                    Toggle("显示桌面图标", isOn: $workspace.showIcons)
                    Toggle("程序坞放大", isOn: $workspace.magnify)
                    Button("控制中心") { workspace.toggle(.controls) }
                    Button("切换全屏") { workspace.controller?.window?.toggleFullScreen(nil) }
                }.fixedSize()
                windowMenu.fixedSize()
                DesktopDragRegion().frame(minWidth: 28, maxWidth: .infinity, maxHeight: .infinity)
                if workspace.isRestoring {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        if area.size.width >= 720 { Text("正在恢复窗口…").font(.caption) }
                    }.help("正在恢复上次桌面会话")
                } else if area.size.width >= 720 {
                    Button { workspace.toggle(.controls) } label: {
                        Label(root.device.mirrorTitle, systemImage: root.device.isWifi ? "wifi" : "cable.connector")
                            .lineLimit(1).truncationMode(.middle).font(.system(size: 12, weight: .medium))
                    }
                    .help("当前设备 · \(root.device.isWifi ? "Wi-Fi" : "USB")").layoutPriority(1)
                }
                if root.device.isWifi && area.size.width >= 830 {
                    Button { workspace.toggle(.controls) } label: {
                        DesktopLatencyLabel(network: root.desktopNetwork)
                    }.help("ADB 控制通道往返延迟 · 点击查看网络与资源占用")
                }
                status("magnifyingglass", "搜索应用 (⌘K)", .launcher)
                status("switch.2", "控制中心", .controls)
                status(workspace.quiet ? "moon.fill" : "bell.fill", "通知中心", .notifications)
                    .overlay(alignment: .topTrailing) {
                        if workspace.unread {
                            Circle().fill(.red).frame(width: 7, height: 7).padding(.top, 3).allowsHitTesting(false)
                        }
                    }
                Button { workspace.toggle(.notifications) } label: {
                    TimelineView(.everyMinute) { clock in
                        HStack(spacing: 8) {
                            if area.size.width >= 640 {
                                Text(clock.date, format: .dateTime.month().day().weekday(.abbreviated).locale(Locale(identifier: "zh_CN")))
                            }
                            Text(clock.date, style: .time).monospacedDigit()
                        }
                    }
                }.help("日期与通知中心").fixedSize()
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden)
            .buttonStyle(.plain).font(.system(size: 13, weight: .medium))
            .padding(.leading, 77).padding(.trailing, 14)
            .frame(width: area.size.width, height: area.size.height)
        }
        .foregroundStyle(.white).environment(\.colorScheme, .dark)
        .background(.black.opacity(0.26)).overlay(alignment: .bottom) { Divider() }
    }

    private var windowMenu: some View {
        Menu("窗口") {
            Button("窗口总览") { workspace.toggle(.overview) }
            Button(root.canvas?.showingDesktop == true ? "恢复窗口       ⇧⌘D" : "显示桌面       ⇧⌘D") {
                workspace.dismiss()
                root.canvas?.toggleDesktop()
            }
            .disabled(root.desktopPanes.isEmpty)
            Button("平铺可见窗口") { workspace.dismiss(); root.canvas?.tile() }.disabled(active == nil)
            if let active {
                Divider()
                Button("最小化       ⌘M") { workspace.dismiss(); root.canvas?.minimize(active) }
                Button(active.isPaneMaximized ? "还原窗口" : "最大化") { workspace.dismiss(); root.canvas?.zoom(active) }
                if let app = active.projection?.app { DesktopShapeMenu(workspace: workspace, app: app) }
                Button("移到左半屏") { workspace.dismiss(); root.canvas?.snap(active, right: false) }
                Button("移到右半屏") { workspace.dismiss(); root.canvas?.snap(active, right: true) }
                Button("关闭此窗口       ⌘W") { workspace.dismiss(); active.requestUserStop() }
            }
            Divider()
            Button("下一个窗口       ⌘\u{60}") { workspace.dismiss(); root.canvas?.cycle() }
                .disabled(root.desktopPanes.filter { !$0.isPaneMinimized }.count < 2)
            ForEach(root.desktopPanes) { pane in
                if let app = pane.foregroundApp ?? pane.projection?.app {
                    Button((pane === active ? "✓  " : "") + app.name + (pane.isPaneMinimized ? " － 已最小化" : "")) {
                        workspace.focus(pane)
                    }
                }
            }
        }
    }

    private func status(_ symbol: String, _ title: String, _ panel: DesktopPanel) -> some View {
        Button { workspace.toggle(panel) } label: {
            Image(systemName: symbol).frame(width: 20, height: 26)
                .background(.white.opacity(workspace.panel == panel ? 0.2 : 0), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }.help(title).accessibilityLabel(title)
    }
}

private struct DesktopDragRegion: NSViewRepresentable {
    final class Handle: NSView {
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { window?.zoom(nil) }
            else { window?.performDrag(with: event) }
        }
    }
    func makeNSView(context: Context) -> NSView { Handle() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
