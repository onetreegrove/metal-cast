import AppKit
import MetalCastCore
import SwiftUI

enum AppTypeFilter: String, CaseIterable {
    case user = "用户应用", copies = "应用分身", system = "系统应用", all = "全部应用"

    func filter(_ apps: [AndroidApp]) -> [AndroidApp] {
        switch self {
        case .user: return apps.filter { !$0.isSystem }
        case .copies: return apps.filter { $0.space.badge != nil }
        case .system: return apps.filter(\.isSystem)
        case .all: return apps
        }
    }
}

enum AppCategory: String, CaseIterable {
    case apps = "应用", casting = "投屏中", recent = "最近投屏"

    var symbol: String {
        switch self {
        case .apps: return "square.grid.2x2"
        case .casting: return "rectangle.on.rectangle"
        case .recent: return "clock"
        }
    }

    func filter(_ apps: [AndroidApp], active: Set<String>, recent: [String],
                type: AppTypeFilter = .user, query: String = "") -> [AndroidApp] {
        let matches: [AndroidApp]
        switch self {
        case .apps: matches = type.filter(apps)
        case .casting: matches = apps.filter { active.contains($0.id) }
        case .recent: matches = recent.compactMap { id in apps.first { $0.id == id } }
        }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return matches }
        return matches.filter { $0.title.localizedCaseInsensitiveContains(term) || $0.packageName.localizedCaseInsensitiveContains(term) }
    }
}

struct AppManagerView: View {
    @ObservedObject var model: AppManagerModel
    @ObservedObject var session: SessionManager
    @State private var category = AppCategory.apps
    @State private var appType = AppTypeFilter.user
    @State private var query = ""
    @State private var dropping = false

    private var device: ADBDevice { model.device }
    private var apps: [AndroidApp] {
        (model.catalog?.apps ?? []).map { app in
            guard app.space.badge != nil, let alias = session.copyAlias(for: app, on: device) else { return app }
            return AndroidApp(packageName: app.packageName, name: alias, isSystem: app.isSystem,
                              canLaunch: app.canLaunch, versionCode: app.versionCode, space: app.space) ?? app
        }
    }
    private var active: Set<String> { Set(session.sessions(for: device).compactMap { $0.projection?.app.id }) }
    private var recent: [String] { session.recentAppIDs(for: device) }

    var body: some View {
        let rows = category.filter(apps, active: active, recent: recent, type: appType, query: query)
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                sidebar
                Divider()
                VStack(spacing: 0) {
                    toolbar
                    Divider()
                    notices
                    contents(rows)
                    Divider()
                    if model.catalog?.profile == .muMu {
                        Toggle("使用 MuMu 独立屏", isOn: $model.useMuMuScreen)
                            .toggleStyle(.checkbox).font(.callout)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 18).padding(.top, 10)
                            .help("需要 MuMu 后台保活。停止投屏时应用继续运行。取消勾选可改用虚拟屏。")
                    }
                    Toggle("下个窗口允许中文输入和 ⌘V（会覆盖手机剪贴板，可能跨空间共享）", isOn: $model.allowPaste)
                        .toggleStyle(.checkbox).font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 18).padding(.vertical, 11)
                        .disabled(!session.canChooseApp(on: device) || model.busy)
                        .background(MCTheme.cardSubtle)
                }
            }
            Divider()
            HStack(spacing: 8) {
                Circle().fill(model.isConnected ? MCTheme.success : MCTheme.warning).frame(width: 7, height: 7)
                Text(model.isConnected ? device.serial : "设备已断开或连接已变化")
                if let user = model.catalog?.user { Text("· 用户 \(user)") }
                Spacer()
                Text("显示 \(rows.count) / \(apps.count) 个应用   ·   \(active.count) 个投屏窗口").monospacedDigit()
            }.font(.caption).foregroundStyle(MCTheme.textSecondary).padding(.horizontal, 16).frame(height: 30)
        }
        .foregroundStyle(MCTheme.textPrimary)
        .background(MCTheme.cardSurface)
        .frame(minWidth: 760, minHeight: 470)
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 10).fill(MCTheme.accentSoft)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(MCTheme.accent, lineWidth: 2))
                    .overlay(Text("松开以安装 APK").font(.title2.bold()).padding().background(.regularMaterial, in: Capsule()))
                    .padding(6).allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard model.canChange, urls.count == 1, let url = urls.first else { return false }
            DispatchQueue.main.async { model.install(url) }
            return true
        } isTargeted: { dropping = $0 && model.canChange }
        .onChange(of: model.isConnected) { connected in
            if !connected { model.close() }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(AppCategory.allCases, id: \.self) { item in
                Button {
                    category = item
                    query = ""
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: item.symbol).frame(width: 17).foregroundStyle(MCTheme.accent)
                        Text(item.rawValue).fontWeight(category == item ? .semibold : .regular)
                        Spacer()
                        Text("\(item.filter(apps, active: active, recent: recent, type: appType).count)")
                            .font(.caption.monospacedDigit()).foregroundStyle(MCTheme.textSecondary)
                    }
                    .padding(.horizontal, 10).frame(height: 34)
                    .background(category == item ? MCTheme.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            Spacer()
            Button { model.configureProfile() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "square.on.square").foregroundStyle(MCTheme.accent)
                    Text(model.catalog?.profile == .muMu ? "MuMu 分身管理" : "分身管理")
                    Spacer()
                    if let version = model.catalog?.helperVersion, let helper = BundledHelper.current, helper.version > version {
                        MCPillBadge("可更新", tone: .success).fixedSize()
                    } else if case .ready = model.catalog?.profile {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(MCTheme.success)
                    } else {
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(MCTheme.textSecondary)
                    }
                }.padding(.horizontal, 10).frame(height: 34).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(!model.canChange)
            Divider()
            Label("拖入 APK 安装", systemImage: "square.and.arrow.down")
                .font(.caption).foregroundStyle(MCTheme.textSecondary).padding(8)
        }
        .padding(.horizontal, 10).padding(.vertical, 18)
        .frame(width: 168).background(MCTheme.sidebarBackground)
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(MCTheme.textTertiary)
                TextField("搜索应用名称或包名", text: $query).textFieldStyle(.plain)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(MCTheme.textSecondary)
                }
            }
            .padding(.horizontal, 10).frame(height: 31)
            .background(MCTheme.controlWell, in: RoundedRectangle(cornerRadius: 8))
            if category == .apps {
                Picker("应用类型", selection: $appType) {
                    ForEach(AppTypeFilter.allCases, id: \.self) { type in
                        Text(type.rawValue).tag(type)
                    }
                }
                .labelsHidden().pickerStyle(.menu).controlSize(.large).fixedSize()
                .help("筛选应用类型")
            }
            Button { model.refresh() } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(MCButtonStyle(.ghost, iconOnly: true)).help("刷新列表").keyboardShortcut("r")
                .disabled(model.busy || !model.isConnected)
            Button(action: model.chooseAPK) { Label("安装应用", systemImage: "plus") }
                .buttonStyle(MCButtonStyle(.primary)).fixedSize().disabled(!model.canChange)
        }.padding(.horizontal, 16).padding(.vertical, 13)
    }

    @ViewBuilder
    private var notices: some View {
        if model.isConnected {
            if model.busy || !model.message.isEmpty {
                HStack {
                    if model.busy { ProgressView().controlSize(.small) }
                    Text(model.loading ? "\(model.message) 正在读取应用…" : model.message).lineLimit(3)
                        .textSelection(.enabled)
                    Spacer()
                    if case .ready = model.catalog?.profile, let app = model.pendingCopy {
                        Button("继续创建「\(app.name)」分身") { model.configureProfile(for: app) }
                            .buttonStyle(MCButtonStyle(.primary, compact: true)).disabled(!model.canChange)
                    }
                }.font(.callout).foregroundStyle(model.hasError ? MCTheme.warning : MCTheme.textSecondary)
                    .padding(.horizontal, 16).padding(.vertical, 8)
            }
            if case .unavailable(_, let reason) = model.catalog?.profile { note(reason) }
            if session.packageOperations.contains(device.id) && !model.mutatingPackage {
                note("整机投屏窗口正在安装应用，完成后会自动刷新。")
            } else if let warning = model.catalog?.launchWarning {
                note(warning)
            } else if session.mode(for: device) == .fullDevice {
                note("整机投屏中，停止该设备的整机投屏后可启动应用窗口。")
            } else if !session.canChooseApp(on: device) && !model.busy {
                note("应用投屏需要控制通道，请在控制中心关闭此设备的只读投屏。")
            } else if let error = session.failures[device.id] {
                note(error)
            } else if active.count >= 2 {
                note("每个窗口都需要设备编码视频。继续增加窗口前，建议使用 720P、30 fps，并保存应用内的工作。")
            }
        }
    }

    private func note(_ text: String) -> some View {
        Label(text, systemImage: "info.circle").font(.callout).foregroundStyle(MCTheme.warning)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 7)
    }

    @ViewBuilder
    private func contents(_ rows: [AndroidApp]) -> some View {
        let canStart = session.canChooseApp(on: device) && !model.busy
        if !model.isConnected {
            empty("连接已变化，请从控制中心重新打开此设备", symbol: "cable.connector.slash")
        } else if rows.isEmpty {
            empty(model.busy ? "正在准备应用列表" : model.hasError ? "请刷新后重试" : "没有匹配的应用",
                  symbol: "square.grid.2x2")
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { app in
                        let mirror = session.session(for: device, app: app)
                        AppManagerRow(app: app, model: model, mirror: mirror, phase: mirror?.phase, canStart: canStart,
                                      unavailable: model.catalog?.isUnavailable(app) == true)
                        Divider().padding(.leading, 62)
                    }
                }
            }.id(category.rawValue + appType.rawValue + query)
        }
    }

    private func empty(_ text: String, symbol: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.title)
            Text(text)
        }.foregroundStyle(MCTheme.textSecondary).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct AppManagerRow: View {
    let app: AndroidApp
    @ObservedObject var model: AppManagerModel
    let mirror: MirrorSession?
    let phase: MirrorSession.Phase?
    let canStart: Bool
    let unavailable: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            Text(String(app.name.split(separator: ".").last?.prefix(1) ?? "?").uppercased())
                .font(.system(size: 16, weight: .semibold)).foregroundStyle(MCTheme.accent)
                .frame(width: 34, height: 34).background(MCTheme.accentSoft, in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(app.name).font(.body.weight(.medium)).truncationMode(.middle)
                    if let badge = app.space.badge {
                        MCPillBadge(badge, tone: .success).fixedSize()
                    }
                    if app.isSystem { MCPillBadge("系统", tone: .neutral).fixedSize() }
                }
                Text(app.name != app.packageName ? app.packageName : app.canLaunch ? "可投屏" :
                    model.catalog?.launchWarning != nil ? "无法读取启动入口" : "无启动入口")
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(MCTheme.textSecondary)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
            if let version = app.versionCode {
                Text("构建 \(version)").font(.caption.monospacedDigit()).foregroundStyle(MCTheme.textTertiary)
                    .frame(maxWidth: 110, alignment: .trailing)
            }
            if let mirror, let phase {
                MCPillBadge(phase.rawValue, tone: phase == .streaming ? .success : .neutral).fixedSize()
                Button("显示") { mirror.focus() }.disabled(phase != .streaming)
                    .buttonStyle(MCButtonStyle(.secondary, compact: true)).fixedSize()
                Button { mirror.stop() } label: { Image(systemName: "stop.fill") }
                    .buttonStyle(MCButtonStyle(.ghost, iconOnly: true)).disabled(!mirror.canStop)
                    .help(mirror.restartPending ? "取消重启" : "停止此应用投屏")
            } else if unavailable {
                Text(model.catalog?.copiesIncomplete == true ? "等待读取分身" : "工作资料不可用").font(.callout).foregroundStyle(MCTheme.warning)
            } else {
                Button("投屏") { model.launch(app) }
                    .buttonStyle(MCButtonStyle(.secondary, compact: true)).fixedSize()
                    .disabled(!canStart || !app.canLaunch)
                    .help(app.canLaunch ? "在独立虚拟屏上打开" : "此应用没有可用的启动入口")
            }
            Menu { actions } label: { Image(systemName: "ellipsis.circle").font(.title3) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("更多操作")
        }
        .lineLimit(1).padding(.horizontal, 16).frame(height: 61)
        .background(hovering ? MCTheme.hoverFill : Color.clear)
        .contentShape(Rectangle()).onHover { hovering = $0 }
        .contextMenu { actions }
        .help("\(app.title) · 用户 \(app.space.user) · \(app.packageName)")
    }

    @ViewBuilder
    private var actions: some View {
        if let mirror {
            Button("显示窗口") { mirror.focus() }.disabled(!mirror.isStreaming)
            Button("重启应用…") { mirror.openProjectedApp(restart: true) }
                .disabled(!mirror.canControl || model.busy)
            Button(mirror.restartPending ? "取消重启" : "停止投屏") { mirror.stop() }.disabled(!mirror.canStop)
        } else if app.canLaunch && !unavailable {
            Button("开始投屏") { model.launch(app) }.disabled(!canStart)
        }
        if app.space.badge != nil {
            Button("修改分身别名…") { model.renameCopy(app) }.disabled(!model.canChange)
        } else if !app.isSystem && !app.isHelper && app.canLaunch {
            let exists = model.catalog?.profile != .muMu && model.catalog?.copyExists(for: app) == true
            Button(exists ? "已创建分身" : "创建分身…") { model.configureProfile(for: app) }
                .disabled(exists || !model.canChange)
        }
        Button("复制包名") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(app.packageName, forType: .string)
        }
        Divider()
        if model.catalog?.requiresMuMuManager(app) == true {
            Button("请先在 MuMu 中管理分身…") { model.configureProfile(for: app) }.disabled(!model.canChange)
        } else if app.canRemove {
            Button(app.space.badge == nil ? "卸载应用…" : "删除分身…", role: .destructive) { model.uninstall(app) }
                .disabled(!model.canChange || unavailable)
        } else if case .muMu = app.space {
            Button("在 MuMu 中管理分身…") { model.configureProfile(for: app) }.disabled(!model.canChange)
        } else {
            Button(app.isSystem ? "系统应用不可卸载" : "请在手机设置中管理") {}.disabled(true)
        }
    }
}
