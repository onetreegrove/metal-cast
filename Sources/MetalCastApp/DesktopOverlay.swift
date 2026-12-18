import MetalCastCore
import SwiftUI

struct DesktopOverlay: View {
    @ObservedObject var workspace: DesktopWorkspace
    let panel: DesktopPanel

    var body: some View {
        let wide = panel == .launcher || panel == .overview
        ZStack(alignment: .topTrailing) {
            ZStack {
                if wide { DesktopWallpaper(workspace: workspace).blur(radius: 16).scaleEffect(1.14) }
                Color.black.opacity(wide ? 0.4 : 0.12)
            }
            .contentShape(Rectangle()).onTapGesture { workspace.dismiss() }
            if wide {
                VStack(spacing: 14) {
                    HStack {
                        Text(panel == .launcher ? "启动台" : "窗口总览").font(.title2.bold())
                        Spacer()
                        if panel == .launcher {
                            Button("应用管理…") { workspace.manageApps() }
                        } else {
                            Button("平铺可见窗口") { workspace.dismiss(); workspace.root.canvas?.tile() }
                                .disabled(workspace.root.activePane == nil)
                        }
                        close
                    }
                    if panel == .launcher {
                        DesktopLauncher(workspace: workspace)
                    } else {
                        overview
                    }
                }
                .padding(.horizontal, 28).padding(.vertical, 18)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(panel == .controls ? "控制中心" : "通知中心").font(.headline)
                        Spacer()
                        if panel == .notifications && !workspace.events.isEmpty {
                            Button("清除活动") { workspace.clear() }.controlSize(.small)
                        }
                        close
                    }
                    if panel == .controls { controls } else { notifications }
                }
                .padding(16).frame(width: 320)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                .overlay(RoundedRectangle(cornerRadius: 20).stroke(.white.opacity(0.18)))
                .shadow(color: .black.opacity(0.25), radius: 12, y: 6)
                .padding(12)
            }
        }
        .foregroundStyle(.white).environment(\.colorScheme, .dark).clipped()
    }

    private var close: some View {
        Button { workspace.dismiss() } label: {
            Image(systemName: "xmark.circle.fill").font(.system(size: 18))
                .symbolRenderingMode(.hierarchical)
        }.buttonStyle(.plain).help("关闭 (Esc)").accessibilityLabel("关闭")
    }

    private var controls: some View {
        let root = workspace.root
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Label(root.device.mirrorTitle, systemImage: root.device.isWifi ? "wifi" : "cable.connector")
                    .font(.headline).lineLimit(1)
                Text("\(root.device.isWifi ? "Wi-Fi" : "USB") · Android 用户 \(workspace.user) · \(root.desktopPanes.count) 个窗口")
                    .font(.caption).foregroundStyle(.secondary)
                DesktopRuntimeView(network: root.desktopNetwork, resources: workspace.owner.desktopResources, root: root, wifi: root.device.isWifi)
                Divider()
                option("桌面置顶", "pin.fill", Binding(get: { root.isAlwaysOnTopActive }, set: { _ in root.toggleLiveAlwaysOnTop() }))
                option("恢复上次桌面会话", "arrow.counterclockwise", $workspace.reopenWindows)
                    .help("下次进入桌面时重新打开未关闭的应用，并恢复窗口位置、大小和层级。")
                option("显示桌面图标", "square.grid.2x2.fill", $workspace.showIcons)
                option("程序坞悬停放大", "plus.magnifyingglass", $workspace.magnify)
                option("勿扰模式", "moon.fill", $workspace.quiet)
                option("手机通知角标", "app.badge.fill", $workspace.phoneBadges)
                    .help("仅本次桌面统计当前用户各应用的通知数量，不读取通知正文。")
                Divider()
                Picker("墙纸", selection: $workspace.backdrop) {
                    ForEach(DesktopBackdrop.allCases, id: \.self) { Text($0.rawValue) }
                }.pickerStyle(.segmented)
                HStack {
                    Button("文件管理…") { workspace.manageFiles() }
                    Button("应用管理…") { workspace.manageApps() }
                }
            }
            .toggleStyle(.switch).controlSize(.small)
            .padding(.vertical, 2)
        }
        .frame(maxHeight: 312)
    }

    private func option(_ label: String, _ symbol: String, _ value: Binding<Bool>) -> some View {
        HStack {
            Image(systemName: symbol).frame(width: 20)
            Text(label)
            Spacer()
            Toggle(label, isOn: value).labelsHidden()
        }
    }

    private var notifications: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TimelineView(.everyMinute) { clock in
                    Text(clock.date, format: .dateTime.month().day().weekday(.wide).locale(Locale(identifier: "zh_CN")))
                        .font(.title3.weight(.medium))
                }
                Spacer()
                Toggle("勿扰", isOn: $workspace.quiet).toggleStyle(.switch).controlSize(.small)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if workspace.phoneBadges {
                        Text("手机应用通知 · 仅显示数量").font(.caption).foregroundStyle(.secondary)
                        if workspace.badges.isEmpty { Text("暂无通知").font(.caption) }
                        ForEach(workspace.apps.filter { workspace.badges[$0.packageName] != nil }) { app in
                            Button { workspace.open(app) } label: {
                                HStack {
                                    DesktopIcon(app: app, device: workspace.root.device, adb: workspace.owner.appService,
                                                cache: workspace.owner.desktopIcons, size: 24)
                                    Text(app.name).lineLimit(1)
                                    Spacer()
                                    Text(String(workspace.badges[app.packageName] ?? 0)).monospacedDigit()
                                }
                                .padding(9).background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                            }.buttonStyle(.plain)
                        }
                    }
                    Text("本次远程桌面的活动").font(.caption).foregroundStyle(.secondary)
                    if workspace.events.isEmpty {
                        Text("没有新通知").foregroundStyle(.secondary).padding(.vertical, 28)
                    }
                    ForEach(workspace.events) { event in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: event.symbol).font(.title3).frame(width: 24, height: 28)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(event.title).fontWeight(.semibold).lineLimit(1)
                                    Spacer()
                                    Text(event.date, style: .time).font(.caption).foregroundStyle(.secondary)
                                }
                                Text(event.detail).font(.callout).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            }
                            Button { workspace.clear(event.id) } label: {
                                Image(systemName: "xmark").font(.caption)
                            }.buttonStyle(.plain).accessibilityLabel("清除这条通知")
                        }
                        .padding(11).background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 14))
                    }
                }
            }.frame(maxHeight: 348)
        }
    }

    @ViewBuilder private var overview: some View {
        let panes = workspace.root.desktopPanes
        if panes.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "macwindow").font(.system(size: 42))
                Text("没有打开的窗口").font(.headline)
                Button("打开启动台") { workspace.toggle(.launcher) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            GeometryReader { area in
                let count = min(panes.count, max(1, Int(area.size.width / 245)))
                let rows = CGFloat((panes.count + count - 1) / count)
                let height = min(300, max(120, (area.size.height + 18) / rows - 74))
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(maximum: 450), spacing: 18), count: count), spacing: 18) {
                        ForEach(panes) { pane in
                            if let app = pane.projection?.app {
                                DesktopWindowPreview(workspace: workspace, pane: pane, app: app, height: height, snapshot: pane.desktopSnapshot)
                            }
                        }
                    }
                    .padding(4)
                    .frame(minHeight: area.size.height)
                }
            }
        }
    }
}

private struct DesktopWindowPreview: View {
    @ObservedObject var workspace: DesktopWorkspace
    @ObservedObject var pane: MirrorSession
    let app: AndroidApp
    let height: CGFloat
    @ObservedObject var snapshot: DesktopSnapshot
    @State private var hovered = false

    var body: some View {
        Button { workspace.focus(pane) } label: {
            VStack(spacing: 8) {
                ZStack {
                    Color.black.opacity(0.45)
                    if let image = snapshot.image { Image(decorative: image, scale: 1).resizable().scaledToFit() }
                    else { Image(systemName: "macwindow").font(.largeTitle) }
                }
                .frame(height: height).clipShape(RoundedRectangle(cornerRadius: 10))
                HStack {
                    DesktopIcon(app: app, device: pane.device, adb: workspace.owner.appService, cache: workspace.owner.desktopIcons, size: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pane.foregroundApp?.name ?? app.name).lineLimit(1)
                        Text(pane.recoveringDesktop ? pane.desktopRetry.message : pane.decoderLabel)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    if pane.isPaneMinimized { Text("已最小化").font(.caption) }
                    else if pane === workspace.root.activePane { Image(systemName: "checkmark.circle.fill") }
                }
            }
            .padding(10).background(.white.opacity(hovered ? 0.22 : 0.09), in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain).onHover { hovered = $0 }
        .contextMenu { DesktopAppMenu(workspace: workspace, app: app) }
        .task(id: pane.isStreaming) {
            if pane.isStreaming { _ = await pane.mirrorWindowController?.desktopThumbnail() }
        }
    }
}

private struct DesktopLauncher: View {
    @ObservedObject var workspace: DesktopWorkspace
    @StateObject private var model: AppManagerModel
    @State private var query = ""
    @State private var filter = AppTypeFilter.all
    @State private var hover: String?
    @FocusState private var searching: Bool

    init(workspace: DesktopWorkspace) {
        self.workspace = workspace
        _model = StateObject(wrappedValue: workspace.owner.appManager(for: workspace.root.device))
    }

    var body: some View {
        let root = workspace.root
        let apps = model.catalog?.desktopApps(user: workspace.user) ?? []
        let running = root.desktopPackages
        let ids = Set(apps.filter { running.contains($0.packageName) }.map(\.id))
        let rows = AppList.rows(apps, active: ids, recent: workspace.owner.recentAppIDs(for: root.device),
                                type: filter, query: query)
        let ready = model.canChange && root.canControl && workspace.owner.canChooseApp(on: root.device)
        HStack {
            Image(systemName: "magnifyingglass")
            TextField("搜索名称或包名", text: $query)
                .textFieldStyle(.plain).focused($searching)
                .onSubmit { if ready, let first = rows.first { workspace.open(first) } }
            Picker("应用类型", selection: $filter) {
                Text("全部").tag(AppTypeFilter.all)
                Text("用户").tag(AppTypeFilter.user)
                Text("系统").tag(AppTypeFilter.system)
            }
            .labelsHidden().pickerStyle(.segmented).frame(width: 160)
            Button { model.refresh() } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.plain).help("刷新应用列表").disabled(model.busy || !model.isConnected)
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 12)).frame(maxWidth: 560)
        if model.hasError || root.desktopNotice != nil {
            Text(root.desktopNotice ?? model.message).font(.callout).foregroundStyle(.yellow).lineLimit(2)
        }
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 92, maximum: 126), spacing: 12)], spacing: 14) {
                ForEach(rows) { app in
                    Button { workspace.open(app) } label: {
                        VStack(spacing: 7) {
                            DesktopIcon(app: app, device: root.device, adb: workspace.owner.appService, cache: workspace.owner.desktopIcons, size: 52)
                                .shadow(color: .black.opacity(0.2), radius: 3, y: 2)
                                .overlay(alignment: .topTrailing) {
                                    if workspace.pinned.contains(app.id) {
                                        Image(systemName: "pin.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, .blue)
                                    }
                                }
                            Text(app.name).lineLimit(1).fontWeight(.medium)
                            Circle().fill(ids.contains(app.id) ? Color.white : .clear).frame(width: 4, height: 4)
                        }
                        .padding(6).frame(maxWidth: .infinity)
                        .background(.white.opacity(hover == app.id ? 0.16 : 0), in: RoundedRectangle(cornerRadius: 14))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(!ready)
                    .onHover { hover = $0 ? app.id : nil }.help(app.name + " · " + app.packageName)
                    .draggable(workspace.drag(app))
                    .contextMenu { DesktopAppMenu(workspace: workspace, app: app) }
                }
            }
        }
        .id(AppList(type: filter, query: query))
        .overlay {
            if model.busy { ProgressView().controlSize(.small) }
            else if rows.isEmpty { Text(model.catalog?.launchWarning ?? "没有匹配的应用").foregroundStyle(.secondary) }
        }
        Text("可将应用拖到程序坞固定。打开应用可能转移手机上的任务，关窗前请保存内容。")
            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            .task {
                searching = true
                if model.catalog?.user != workspace.user || workspace.owner.cachedCatalog(for: root.device) == nil {
                    model.refresh(force: false)
                }
            }
    }
}
