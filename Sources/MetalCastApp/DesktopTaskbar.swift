import SwiftUI
import MetalCastCore

/// Single-display controls for shared and Android-native modes.
struct DesktopTaskbar: View {
    @ObservedObject var root: MirrorSession
    @ObservedObject var owner: SessionManager
    @State private var hover: AndroidApp.ID?

    private var controller: MirrorWindowController? { root.mirrorWindowController }

    var body: some View {
        HStack(spacing: 6) {
            tool("square.grid.2x2.fill", "打开或切换应用 (⌘K)") { controller?.showDesktopApps() }
            tool("chevron.backward", "返回 (⌘B)", enabled: root.activePane?.canControl == true) {
                controller?.toolbarDidClickBack()
            }
            Divider().frame(height: 24)
            ScrollViewReader { scroller in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(root.desktopTasks) { app in
                            item(app).id(app.id)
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
            tool("camera", "截取当前应用 (⇧⌘S)", enabled: root.activePane?.isStreaming == true) {
                controller?.toolbarDidClickScreenshot()
            }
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
        return (root.foregroundApp ?? root.projection?.app)?.id
    }

    private func item(_ app: AndroidApp) -> some View {
        let key = app.id
        let selected = key == selectedItem
        let highlighted = hover == key
        return Button {
            if !selected || root.activePane?.foregroundApp == nil { root.openDesktopApp(app) }
            else { root.activateDesktopPane() }
        } label: {
            HStack(spacing: 6) {
                DesktopIcon(app: app, device: root.device, adb: owner.appService, cache: owner.desktopIcons)
                Text(app.name).font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .lineLimit(1).truncationMode(.tail).frame(maxWidth: 105)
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
                root.openDesktopApp(app)
            }
            Divider()
            Button("打开其他应用…") { controller?.showDesktopApps() }
        }
    }

    private func tool(_ symbol: String, _ label: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium))
                .frame(width: 29, height: 32).contentShape(Rectangle())
        }.buttonStyle(.borderless).disabled(!enabled).opacity(enabled ? 1 : 0.36)
            .help(label).accessibilityLabel(label)
    }
}
