import SwiftUI
import MetalCastCore

struct DesktopTaskbar: View {
    @ObservedObject var root: MirrorSession
    @ObservedObject var owner: SessionManager
    @State private var hover: AndroidApp.ID?

    private var controller: MirrorWindowController? { root.mirrorWindowController }

    var body: some View {
        HStack(spacing: 6) {
            tool("square.grid.2x2.fill", "打开或切换应用 (⌘K)") { controller?.showDesktopApps() }
            tool("chevron.backward", "返回 (⌘B)") { controller?.toolbarDidClickBack() }
                .disabled(!root.activePane.canControl)
            Divider().frame(height: 24)
            ScrollViewReader { scroller in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        if root.usesPanes {
                            ForEach(root.desktopPanes) { pane in
                                if let app = pane.foregroundApp ?? pane.projection?.app {
                                    item(app, pane: pane).id(pane.id.uuidString)
                                }
                            }
                        } else {
                            ForEach(root.desktopTasks) { app in
                                item(app, pane: nil).id(app.id)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .onChange(of: selectedItem) { id in
                    if let id { scroller.scrollTo(id, anchor: .center) }
                }
            }
            Divider().frame(height: 24)
            if root.projection?.desktop?.mode == .native, root.desktopActivities?.freeform == false {
                Text("系统全屏").font(.caption).foregroundStyle(.secondary)
                    .help("Android 将当前应用全屏显示。如需并排，请在启动时选择「自由窗口」。")
            }
            if root.usesPanes {
                tool("rectangle.split.2x1", "平铺所有窗口") { root.canvas?.tile() }
            }
            tool("camera", "截取当前应用 (⇧⌘S)") { controller?.toolbarDidClickScreenshot() }
            tool(root.isAlwaysOnTopActive ? "pin.fill" : "pin", "桌面置顶") { root.toggleLiveAlwaysOnTop() }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .background(Color(red: 0.102, green: 0.123, blue: 0.16))
        .overlay(alignment: .top) { Divider() }
        .environment(\.colorScheme, .dark)
    }

    private var selectedItem: String? {
        if root.usesPanes { return root.activePane.id.uuidString }
        return (root.foregroundApp ?? root.projection?.app)?.id
    }

    private func item(_ app: AndroidApp, pane: MirrorSession?) -> some View {
        let key = pane?.id.uuidString ?? app.id
        let selected = key == selectedItem
        let highlighted = hover == key
        return Button {
            if root.usesPanes, let pane, pane.foregroundApp != nil { pane.activateDesktopPane() }
            else if !selected || root.activePane.foregroundApp == nil { root.openDesktopApp(app) }
            else { root.activateDesktopPane() }
        } label: {
            HStack(spacing: 6) {
                DesktopIcon(app: app, device: root.device, adb: owner.appService, cache: owner.desktopIcons)
                Text(app.name).font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .lineLimit(1).truncationMode(.tail).frame(maxWidth: 105)
                if pane?.phase == .starting { ProgressView().controlSize(.mini) }
            }
            .padding(.horizontal, 8).frame(height: 38)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(highlighted ? 0.2 : selected ? 0.11 : 0.035)))
            .overlay(alignment: .bottom) {
                Capsule().fill(selected ? Color.cyan : Color.white.opacity(0.42)).frame(width: selected ? 24 : 7, height: 3)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(app.name + " · " + app.packageName)
        .onHover { inside in hover = inside ? key : nil }
        .contextMenu {
            Button("切换到「\(app.name)」") {
                if let pane { pane.activateDesktopPane() } else { root.openDesktopApp(app) }
            }
            if let pane, root.usesPanes {
                Button("最大化或还原") { root.canvas?.zoom(pane) }
                Button("平铺所有窗口") { root.canvas?.tile() }
                if pane !== root {
                    Divider()
                    Button("关闭此窗口") { pane.requestUserStop() }
                }
            }
            Divider()
            Button("打开其他应用…") { controller?.showDesktopApps() }
        }
    }

    private func tool(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium))
                .frame(width: 29, height: 32).contentShape(Rectangle())
        }.buttonStyle(.borderless).help(label).accessibilityLabel(label)
    }
}
