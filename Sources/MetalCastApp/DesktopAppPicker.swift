import MetalCastCore
import SwiftUI

/// Shared by the dashboard and the desktop's app launcher. A sheet opened
/// for a running session may never create a replacement after a disconnect.
struct DesktopAppPicker: View {
    @StateObject private var model: AppManagerModel
    @ObservedObject private var session: SessionManager
    private let desktop: MirrorSession?
    private let dismiss: () -> Void
    @State private var configuration = DesktopConfiguration(mode: .windows)
    @State private var query = ""
    @State private var failure = ""
    @FocusState private var searching: Bool

    init(model: AppManagerModel, desktop: MirrorSession? = nil, dismiss: @escaping () -> Void) {
        _model = StateObject(wrappedValue: model)
        session = model.session
        self.desktop = desktop
        self.dismiss = dismiss
    }

    private var launchingHost: Bool { desktop == nil && configuration.mode == .windows }

    private var ready: Bool {
        guard model.canChange, session.canChooseApp(on: model.device) else { return false }
        if let desktop { return desktop.canControl }
        return session.mode(for: model.device) == .idle && configuration.isValid
    }

    private func open(_ app: AndroidApp) {
        guard ready else { return }
        let accepted: Bool
        if let desktop {
            accepted = desktop.openDesktopApp(app)
        } else {
            accepted = session.startDesktop(on: model.device, app: app, configuration: configuration)
        }
        if accepted { dismiss() }
        else { failure = session.failures[model.device.id] ?? "设备或应用状态已变化，请刷新后重试。" }
    }

    var body: some View {
        let recent = session.recentAppIDs(for: model.device)
        let apps = model.catalog?.desktopApps(user: desktop?.desktopUser) ?? []
        let packages = desktop?.desktopPackages ?? []
        let active = Set(apps.filter { packages.contains($0.packageName) }.map(\.id))
        let rows = AppList.rows(apps, active: active, recent: recent, type: .all, query: query)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "desktopcomputer").font(.system(size: 22)).foregroundStyle(MCTheme.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text(desktop == nil ? "远程桌面" : "打开或切换应用").font(.system(size: 17, weight: .semibold))
                    Text(model.device.mirrorTitle).lineLimit(1).font(.caption).foregroundStyle(MCTheme.textSecondary)
                }
                Spacer()
                Button("取消", action: dismiss).keyboardShortcut(.cancelAction)
            }
            if desktop == nil {
                Picker("桌面布局", selection: $configuration.mode) {
                    Text("自由窗口").tag(DesktopConfiguration.Mode.windows)
                    Text("同屏切换").tag(DesktopConfiguration.Mode.shared)
                    Text("系统自由窗口").tag(DesktopConfiguration.Mode.native)
                }.pickerStyle(.segmented)
                HStack {
                    Text("自适应长边上限")
                    TextField("像素", value: $configuration.longEdge, format: .number.grouping(.never))
                        .frame(width: 52).multilineTextAlignment(.trailing)
                    Menu("px") {
                        ForEach([1280, 1920, 2560, 3840], id: \.self) { edge in
                            Button("\(edge) px") { configuration.longEdge = edge }
                        }
                    }.fixedSize()
                    Spacer()
                    Picker("密度", selection: $configuration.dpi) {
                        ForEach([160, 200, 240, 280, 320], id: \.self) { value in
                            Text("\(value) DPI").tag(value)
                        }
                    }.fixedSize()
                }
                Text(configuration.isValid
                     ? configuration.mode.hint
                     : "长边上限需在 960 到 4096 像素之间。")
                    .foregroundStyle(configuration.isValid ? MCTheme.textSecondary : MCTheme.warning).font(.caption)
            }
            if launchingHost {
                if !failure.isEmpty { Text(failure).foregroundStyle(MCTheme.warning).font(.caption) }
                HStack {
                    Spacer()
                    Button("进入桌面") {
                        if session.startDesktop(on: model.device, configuration: configuration) { dismiss() }
                        else { failure = session.failures[model.device.id] ?? "设备状态已变化，请重试。" }
                    }
                    .disabled(!configuration.isValid || !session.canChooseApp(on: model.device))
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(MCButtonStyle(.primary))
                }
            } else {
                HStack {
                    TextField("搜索应用名称或包名", text: $query)
                        .textFieldStyle(.roundedBorder).focused($searching)
                        .onSubmit { if let app = rows.first { open(app) } }
                    Button { failure = ""; model.refresh() } label: { Image(systemName: "arrow.clockwise") }
                        .help("刷新应用列表").disabled(!model.isConnected || model.busy)
                }
                if !failure.isEmpty || model.hasError || !model.isConnected {
                    Text(!model.isConnected ? "设备连接已变化，请重新选择设备。" : failure.isEmpty ? model.message : failure)
                        .foregroundStyle(MCTheme.warning).font(.caption).lineLimit(3)
                }
                if let notice = model.catalog?.launchWarning, apps.isEmpty {
                    Text(notice).font(.caption).foregroundStyle(MCTheme.warning).lineLimit(2)
                }
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { app in
                            Button { open(app) } label: {
                                HStack(spacing: 10) {
                                    DesktopIcon(app: app, device: model.device, adb: session.appService, cache: session.desktopIcons, size: 32)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(app.name).fontWeight(.medium)
                                        Text(app.packageName).font(.caption).foregroundStyle(MCTheme.textSecondary)
                                    }.lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    if desktop?.activePane?.foregroundApp?.id == app.id {
                                        MCPillBadge("当前", tone: .success)
                                    } else if active.contains(app.id) {
                                        MCPillBadge("本桌面", tone: .accent)
                                    } else if recent.contains(app.id) {
                                        MCPillBadge("最近", tone: .neutral)
                                    }
                                    if app.isSystem { MCPillBadge("系统", tone: .neutral) }
                                    Image(systemName: "arrow.up.forward").foregroundStyle(MCTheme.accent)
                                }
                                .padding(.horizontal, 12).padding(.vertical, 8).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).disabled(!ready)
                            Divider()
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(MCTheme.cardSurface, in: RoundedRectangle(cornerRadius: MCRadius.card))
                .overlay {
                    if model.busy { ProgressView().controlSize(.small) }
                    else if rows.isEmpty { Text("没有匹配的可启动应用").foregroundStyle(MCTheme.textSecondary) }
                }
                .id(query)
                Text("仅显示当前用户的应用。已打开的任务可能移到桌面，关闭桌面会释放其中的任务，请先保存内容。")
                    .font(.caption).foregroundStyle(MCTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(18).frame(width: 470, height: launchingHost ? nil : (desktop == nil ? 530 : 346))
        .foregroundStyle(MCTheme.textPrimary).background(MCTheme.windowBackground)
        .task(id: launchingHost) {
            guard !launchingHost else { return }
            searching = true
            let staleUser = desktop != nil && model.catalog?.user != desktop?.desktopUser
            if !model.busy && (model.catalog == nil || session.cachedCatalog(for: model.device) == nil || staleUser) {
                model.refresh(force: false)
            }
        }
        .onChange(of: model.isConnected) { online in if !online { dismiss() } }
    }
}
private extension DesktopConfiguration.Mode {
    var hint: String {
        switch self {
        case .windows: return "每个应用使用独立虚拟屏。默认恢复上次未关闭的窗口，可在桌面控制中心关闭。"
        case .shared: return "所有应用共用一块虚拟屏，按 ⌘K 切换前台应用。"
        case .native: return "在同一虚拟屏请求 Android 自由窗口。系统不支持时应用可能全屏显示。"
        }
    }
}
