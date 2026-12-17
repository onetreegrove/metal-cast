import MetalCastCore
import SwiftUI

struct DesktopAppMenu: View {
    @ObservedObject var workspace: DesktopWorkspace
    let app: AndroidApp

    var body: some View {
        let root = workspace.root
        if let pane = workspace.pane(for: app) {
            Button(pane.isPaneMinimized ? "还原「\(app.name)」" : "切换到「\(app.name)」") { workspace.focus(pane) }
            if !pane.isPaneMinimized {
                Button("最小化") { workspace.dismiss(); root.canvas?.minimize(pane) }
                Button(pane.isPaneMaximized ? "还原窗口" : "最大化") { workspace.dismiss(); root.canvas?.zoom(pane) }
                Button("移到左半屏") { workspace.dismiss(); root.canvas?.snap(pane, right: false) }
                Button("移到右半屏") { workspace.dismiss(); root.canvas?.snap(pane, right: true) }
            }
            Button("关闭此窗口") { pane.requestUserStop() }
        } else {
            Button("打开「\(app.name)」") { workspace.open(app) }
        }
        DesktopShapeMenu(workspace: workspace, app: app)
        Divider()
        if let index = workspace.pinned.firstIndex(of: app.id) {
            Button("从程序坞移除") { workspace.pin(app) }
            if index > 0 { Button("向左移") { workspace.movePin(app.id, by: -1) } }
            if index + 1 < workspace.pinned.count { Button("向右移") { workspace.movePin(app.id, by: 1) } }
        } else {
            Button("保留在程序坞") { workspace.pin(app) }
        }
        Button("应用管理…") { workspace.manageApps() }
    }
}

struct DesktopShapeMenu: View {
    @ObservedObject var workspace: DesktopWorkspace
    let app: AndroidApp

    var body: some View {
        Picker("窗口比例", selection: Binding(get: { workspace.windowShape(for: app) },
                                           set: { workspace.setWindowShape($0, for: app) })) {
            ForEach(DesktopWindowShape.allCases, id: \.self) { Text($0.title) }
        }.pickerStyle(.menu)
    }
}

struct DesktopDock: View {
    @ObservedObject var workspace: DesktopWorkspace
    @State private var hover: String?
    @State private var dropping = false
    @State private var destination: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let slot: CGFloat = 52

    var body: some View {
        let apps = workspace.dockApps
        GeometryReader { area in
            HStack(spacing: 0) {
                tool(.files)
                tool(.launch)
                tool(.apps)
                if !apps.isEmpty {
                    separator
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 0) {
                                ForEach(apps) { app in
                                    dockItem(app).id(app.id)
                                }
                            }
                        }
                        .frame(width: min(CGFloat(apps.count) * slot, max(slot, area.size.width - 332)), height: 74)
                        .onChange(of: workspace.root.activePane?.projection?.app.id) { id in
                            if let id { proxy.scrollTo(id, anchor: .center) }
                        }
                    }
                }
                separator
                tool(.overview)
                tool(.desktop)
            }
            .padding(.horizontal, 8)
            .frame(height: 62)
            .background {
                let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
                shape.fill(.ultraThinMaterial)
                    .overlay(shape.fill(.white.opacity(0.15)))
                    .overlay(shape.stroke(.white.opacity(0.34), lineWidth: 0.85))
                    .shadow(color: .black.opacity(0.28), radius: 9, y: 4)
            }
            .overlay {
                if dropping {
                    RoundedRectangle(cornerRadius: 20).stroke(.white.opacity(0.86), lineWidth: 2).allowsHitTesting(false)
                }
            }
            .dropDestination(for: DesktopAppDrag.self) { items, _ in
                workspace.drop(items.first)
            } isTargeted: { dropping = $0 }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, 10)
        }
        .environment(\.colorScheme, .dark)
        .task { await workspace.loadPins() }
        .task(id: workspace.phoneBadges) { await workspace.watchBadges() }
    }

    private var separator: some View {
        Rectangle().fill(.white.opacity(0.34)).frame(width: 1, height: 42).padding(.horizontal, 7)
    }

    private func tool(_ tool: DesktopTool) -> some View {
        let restoring = tool == .desktop && workspace.root.canvas?.showingDesktop == true
        let name = restoring ? "恢复窗口" : tool.rawValue
        return item(tool.rawValue, name: name, action: { tool.perform(in: workspace) }) {
            DesktopToolIcon(tool: tool, size: 42)
        }
        .contextMenu {
            Button(name) { tool.perform(in: workspace) }
            Divider()
            Toggle("悬停放大", isOn: $workspace.magnify)
            Button("桌面设置…") { workspace.toggle(.controls) }
        }
    }

    private func dockItem(_ app: AndroidApp) -> some View {
        let pane = workspace.pane(for: app)
        let selected = pane != nil && pane === workspace.root.activePane
        let minimized = pane?.isPaneMinimized == true
        let name = app.name + (minimized ? " · 已最小化" : "")
        return item(app.id, name: name, action: {
            if let pane { workspace.focus(pane) } else { workspace.open(app) }
        }) {
            DesktopIcon(app: app, device: workspace.root.device, adb: workspace.owner.appService,
                        cache: workspace.owner.desktopIcons, size: 44)
                .opacity(minimized ? 0.68 : 1)
                .overlay(alignment: .topTrailing) {
                    if !workspace.quiet, let count = workspace.badges[app.packageName] {
                        Text(count > 99 ? "99+" : String(count))
                            .font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                            .padding(.horizontal, 4).frame(minWidth: 16, minHeight: 16)
                            .background(.red, in: Capsule()).offset(x: 2, y: -2)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if pane?.phase == .starting {
                        ProgressView().controlSize(.mini)
                    } else if minimized {
                        Image(systemName: "minus.circle.fill").symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .black.opacity(0.74))
                    }
                }
        }
        .overlay(alignment: .bottom) {
            if pane != nil {
                Capsule().fill(.white.opacity(selected ? 1 : 0.62))
                    .frame(width: selected ? 11 : 4, height: 4).padding(.bottom, 4)
            }
        }
        .background(.white.opacity(destination == app.id ? 0.22 : 0), in: RoundedRectangle(cornerRadius: 12))
        .draggable(workspace.drag(app))
        .dropDestination(for: DesktopAppDrag.self) { items, point in
            workspace.drop(items.first, beside: app.id, after: point.x > slot / 2)
        } isTargeted: { targeted in
            if targeted { destination = app.id } else if destination == app.id { destination = nil }
        }
        .contextMenu { DesktopAppMenu(workspace: workspace, app: app) }
    }

    private func item<Icon: View>(_ key: String, name: String, action: @escaping () -> Void,
                                  @ViewBuilder icon: () -> Icon) -> some View {
        let enlarged = workspace.magnify && !reduceMotion && hover == key
        return Button(action: action) {
            icon().shadow(color: .black.opacity(0.25), radius: 2, y: 2)
                .scaleEffect(enlarged ? 1.17 : 1)
                .offset(y: enlarged ? -7 : -2)
                .animation(.easeOut(duration: 0.14), value: enlarged)
                .frame(width: slot, height: 62).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(name).accessibilityLabel(name)
        .onHover { inside in
            if inside { hover = key } else if hover == key { hover = nil }
        }
    }
}
