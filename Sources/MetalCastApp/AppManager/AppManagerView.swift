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

struct AppList: Hashable {
    var type = AppTypeFilter.user
    var query = ""

    /// Application instances use distinct IDs. Stable sorting preserves catalog order for ties.
    static func rows(_ apps: [AndroidApp], active: Set<String>, recent: [String],
                     type: AppTypeFilter = .user, query: String = "") -> [AndroidApp] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var rank: [String: Int] = [:]
        for (index, id) in recent.enumerated() where rank[id] == nil { rank[id] = index }
        return type.filter(apps).filter { app in
            term.isEmpty || app.title.localizedCaseInsensitiveContains(term) ||
                app.packageName.localizedCaseInsensitiveContains(term)
        }.sorted { lhs, rhs in
            let left = active.contains(lhs.id)
            if left != active.contains(rhs.id) { return left }
            return (rank[lhs.id] ?? .max) < (rank[rhs.id] ?? .max)
        }
    }
}

struct EmbeddedAppManager: View {
    @StateObject private var model: AppManagerModel

    @Binding var list: AppList

    init(session: SessionManager, device: ADBDevice, list: Binding<AppList>) {
        _list = list
        _model = StateObject(wrappedValue: session.appManager(for: device))
    }

    var body: some View {
        AppManagerView(model: model, session: model.session, embedded: true, savedList: $list) {
            AppManagerWindowCoordinator.shared.openOrFocus(model.device)
        }
        .onAppear { model.refresh(force: false) }
    }
}

struct AppManagerView: View {
    @ObservedObject var model: AppManagerModel
    @ObservedObject var session: SessionManager
    var embedded: Bool = false
    var savedList: Binding<AppList>?
    var onOpenStandalone: (() -> Void)? = nil

    @State private var diagnostics: MirrorSession?
    @State private var localList = AppList()
    private var list: Binding<AppList> { savedList ?? $localList }
    @State private var dropping = false
    @State private var settingsApp: AndroidApp?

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
        let rows = AppList.rows(apps, active: active, recent: recent, type: list.wrappedValue.type, query: list.wrappedValue.query)
        VStack(spacing: 0) {
            toolbar
            notices
            contents(rows)
            Rectangle().fill(MCTheme.borderSubtle).frame(height: 1)
            if embedded {
                Text("拖入 .apk 安装 · 显示 \(rows.count) 项")
                    .font(.system(size: 11))
                    .foregroundStyle(MCTheme.textTertiary)
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(MCTheme.cardSubtle)
            } else {
                HStack(spacing: 8) {
                    Circle().fill(model.isConnected ? MCTheme.success : MCTheme.warning).frame(width: 7, height: 7)
                    Text(model.isConnected ? device.serial : "设备已断开或连接已变化")
                    if let user = model.catalog?.user { Text("· 用户 \(user)") }
                    Spacer()
                    Text("显示 \(rows.count) / \(apps.count) 个应用 · \(active.count) 个投屏窗口").monospacedDigit()
                }
                .font(.system(size: 11))
                .foregroundStyle(MCTheme.textSecondary)
                .padding(.horizontal, 16)
                .frame(height: 30)
                .background(MCTheme.cardSubtle)
            }
        }
        .foregroundStyle(MCTheme.textPrimary)
        .background(embedded ? MCTheme.windowBackground : MCTheme.cardSurface)
        .frame(minWidth: embedded ? nil : 760, minHeight: embedded ? nil : 470)
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: MCRadius.card, style: .continuous)
                    .fill(MCTheme.accentSoft)
                    .overlay(
                        RoundedRectangle(cornerRadius: MCRadius.card, style: .continuous)
                            .strokeBorder(MCTheme.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    )
                    .overlay(
                        MCPillBadge("松开以安装 APK 至当前设备", tone: .accent)
                            .scaleEffect(1.15)
                    )
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard model.canChange, urls.count == 1, let url = urls.first else { return false }
            DispatchQueue.main.async { model.install(url) }
            return true
        } isTargeted: { dropping = $0 && model.canChange }
        .onChange(of: model.isConnected) { connected in
            if !connected {
                settingsApp = nil
                model.close()
            }
        }
        .onChange(of: model.catalog?.user) { _ in settingsApp = nil }
        .sheet(item: $diagnostics) { mirror in
            SessionDiagnosticsSheet(mirror: mirror, session: session)
        }
        .sheet(item: $settingsApp) { app in
            AppProjectionSettingsSheet(app: app, model: model, session: session)
        }
    }

    private var cloneProfileButton: some View {
        Button { model.configureProfile() } label: {
            HStack(spacing: 6) {
                Image(systemName: "square.on.square")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(MCTheme.accent)
                Text(model.catalog?.profile == .muMu ? "MuMu 分身管理" : "分身管理")
                    .font(.system(size: 12, weight: .medium))
                if let version = model.catalog?.helperVersion, let helper = BundledHelper.current, helper.version > version {
                    MCPillBadge("可更新", tone: .warning).fixedSize()
                } else if case .ready = model.catalog?.profile {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(MCTheme.success)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: embedded ? 30 : 34)
            .background(
                RoundedRectangle(cornerRadius: MCRadius.small, style: .continuous)
                    .fill(embedded ? MCTheme.cardSurface : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MCRadius.small, style: .continuous)
                    .strokeBorder(embedded ? MCTheme.border : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!model.canChange)
    }

    private var toolbar: some View {
        toolbarActions
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(embedded ? MCTheme.windowBackground : MCTheme.cardSurface)
    }

    private var toolbarActions: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(MCTheme.textTertiary)
                TextField("搜索应用、包名或分身别名…", text: list.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                if !list.wrappedValue.query.isEmpty {
                    Button { list.wrappedValue.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .foregroundStyle(MCTheme.textSecondary)
                }
            }
            .padding(.horizontal, 10)
            .frame(minWidth: embedded ? 202 : nil)
            .frame(height: 31)
            .background(MCTheme.cardSurface, in: RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                    .strokeBorder(MCTheme.border, lineWidth: 1)
            )

            Picker("应用类型", selection: list.type) {
                ForEach(AppTypeFilter.allCases, id: \.self) { type in
                    Text(type.rawValue).tag(type)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            .help("筛选应用类型")

            cloneProfileButton

            Button { model.refresh() } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(MCButtonStyle(.ghost, iconOnly: true))
                .help("刷新列表 (⌘R)")
                .keyboardShortcut("r")
                .disabled(model.busy || !model.isConnected)

            if embedded, let onOpenStandalone {
                Button(action: onOpenStandalone) {
                    Image(systemName: "arrow.up.forward.square")
                }
                .buttonStyle(MCButtonStyle(.ghost, iconOnly: true))
                .help("在独立窗口中打开应用管理")
            }

            Button(action: model.chooseAPK) { Label("安装 APK", systemImage: "plus") }
                .buttonStyle(MCButtonStyle(.primary, compact: embedded))
                .fixedSize()
                .disabled(!model.canChange)
        }
    }

    @ViewBuilder
    private var notices: some View {
        if model.isConnected {
            if model.busy || !model.message.isEmpty {
                HStack(spacing: 8) {
                    if model.busy { ProgressView().controlSize(.small) }
                    Text(model.loading ? "\(model.message) 正在读取应用…" : model.message)
                        .font(.system(size: 12))
                        .lineLimit(3)
                        .textSelection(.enabled)
                    Spacer()
                    if case .ready = model.catalog?.profile, let app = model.pendingCopy {
                        Button("继续创建「\(app.name)」分身") { model.configureProfile(for: app) }
                            .buttonStyle(MCButtonStyle(.primary, compact: true))
                            .disabled(!model.canChange)
                    }
                }
                .foregroundStyle(model.hasError ? MCTheme.warning : MCTheme.textSecondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(model.hasError ? MCTheme.warningSoft : MCTheme.cardSubtle)
            }
            if case .unavailable(_, let reason) = model.catalog?.profile { note(reason) }
            if session.packageOperations.contains(device.id) && !model.mutatingPackage {
                note("整机投屏窗口正在安装应用，完成后会自动刷新。")
            } else if let warning = model.catalog?.launchWarning {
                note(warning)
            } else if session.isSwitchingToFull(device) || session.session(for: device)?.phase == .stopping {
                note("正在关闭投屏窗口…", warning: false)
            } else if let desktop = session.desktop(for: device) {
                note(desktop.isStreaming ? "远程桌面正在运行。在此打开应用或在桌面按 ⌘K 切换。分身请使用应用投屏。" : desktop.statusMessage, warning: false)
            } else if session.mode(for: device) == .fullDevice && session.canRequestApp(on: device) {
                note("整机投屏中，可继续管理应用。启动应用窗口时将确认切换。", warning: false)
            } else if !session.canRequestApp(on: device) && !model.busy {
                note("应用投屏需要控制通道，请在「投屏设置」中关闭设备只读保护。")
            } else if let error = session.failures[device.id] {
                note(error)
            } else if active.count >= 2 {
                note("每个窗口都需要设备编码视频。继续增加窗口前，建议使用 720P、30 fps，并保存应用内的工作。")
            }
        }
    }

    private func note(_ text: String, warning: Bool = true) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "info.circle")
                .font(.system(size: 12, weight: .semibold))
            Text(text)
                .font(.system(size: 12))
        }
        .foregroundStyle(warning ? MCTheme.warning : MCTheme.accent)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(warning ? MCTheme.warningSoft : MCTheme.accentSoft)
    }

    @ViewBuilder
    private func contents(_ rows: [AndroidApp]) -> some View {
        let desktop = session.desktop(for: device)
        let canStart = session.canRequestApp(on: device) && !model.busy && desktop?.canControl != false
        let recentIDs = Set(recent)
        if !model.isConnected {
            empty("连接已变化，请刷新或重新选择设备", symbol: "cable.connector.slash")
        } else if rows.isEmpty {
            empty(model.busy ? "正在准备应用列表" : model.hasError ? "请刷新后重试" : "没有匹配的应用",
                  symbol: "square.grid.2x2")
        } else {
            ScrollView {
                VStack(spacing: 0) {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { app in
                            let mirror = session.session(for: device, app: app)
                            AppManagerRow(
                                app: app,
                                model: model,
                                mirror: mirror,
                                phase: mirror?.phase,
                                recent: recentIDs.contains(app.id),
                                onDiagnose: { diagnostics = $0 },
                                canStart: canStart && (desktop == nil || app.space == .personal(app.space.user) && app.space.user == desktop?.desktopUser),
                                onDesktop: desktop != nil,
                                unavailable: model.catalog?.isUnavailable(app) == true,
                                onLaunch: { model.launch(app) },
                                customized: !session.overrides(for: app, on: device).isEmpty,
                                onSettings: { settingsApp = app }
                            )
                            Rectangle()
                                .fill(MCTheme.borderSubtle)
                                .frame(height: 1)
                                .padding(.leading, 16)
                        }
                    }
                }
                .background(MCTheme.cardSurface)
                .clipShape(RoundedRectangle(cornerRadius: embedded ? MCRadius.card : 0, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: embedded ? MCRadius.card : 0, style: .continuous)
                        .strokeBorder(embedded ? MCTheme.border : Color.clear, lineWidth: 1)
                )
                .padding(.horizontal, embedded ? 16 : 0)
                .padding(.vertical, embedded ? 10 : 0)
            }
            .id(list.wrappedValue)
        }
    }

    private func empty(_ text: String, symbol: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.title)
            Text(text).font(.system(size: 13))
        }
        .foregroundStyle(MCTheme.textSecondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 32)
    }
}

private struct AppManagerRow: View {
    let app: AndroidApp
    @ObservedObject var model: AppManagerModel
    let mirror: MirrorSession?
    let phase: MirrorSession.Phase?
    let recent: Bool
    let onDiagnose: (MirrorSession) -> Void
    let canStart: Bool
    let onDesktop: Bool
    let unavailable: Bool
    let onLaunch: () -> Void
    let customized: Bool
    let onSettings: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            Text(app.name)
                .font(.system(size: 13.5, weight: .semibold))
                .lineLimit(1).truncationMode(.middle)
            if let badge = app.space.badge {
                MCPillBadge(badge, tone: .accent).fixedSize()
            } else if app.isSystem {
                MCPillBadge("系统", tone: .neutral).fixedSize()
            }
            if customized {
                Button(action: onSettings) { MCPillBadge("独立配置", tone: .accent) }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .disabled(unavailable || !model.canChange)
                    .help("编辑此应用的投屏设置")
            }
            Spacer(minLength: 0)
            if let phase {
                MCPillBadge(phase == .streaming ? "投屏中" : phase.rawValue,
                            tone: phase == .streaming ? .success : .neutral, showDot: phase == .streaming)
                    .fixedSize()
            } else if unavailable || !app.canLaunch {
                Text(unavailable ? (model.catalog?.copiesIncomplete == true ? "读取中" : "已锁定") : "不可启动")
                    .font(.system(size: 12)).foregroundStyle(MCTheme.warning)
            } else if recent {
                Label("最近投屏", systemImage: "clock")
                    .font(.system(size: 11.5)).foregroundStyle(MCTheme.textTertiary)
            }

            HStack(spacing: 6) {
                if let mirror, let phase {
                    Button("显示窗口") { mirror.focus() }
                        .disabled(phase != .streaming)
                        .buttonStyle(MCButtonStyle(.secondary, compact: true))
                        .fixedSize()
                    Button { mirror.requestUserStop() } label: { Image(systemName: "stop.fill") }
                        .buttonStyle(MCButtonStyle(.ghost, iconOnly: true))
                        .disabled(!mirror.canStop)
                        .help(mirror.userStopTitle)
                        .accessibilityLabel(mirror.userStopTitle)
                } else if !unavailable {
                    Button(onDesktop ? "在桌面打开" : "投屏", action: onLaunch)
                        .buttonStyle(MCButtonStyle(.primary, compact: true))
                        .fixedSize()
                        .disabled(!canStart || !app.canLaunch)
                        .help(onDesktop ? "在当前远程桌面打开此应用" : (app.canLaunch ? "按已保存的设置开始投屏" : "此应用没有可用的启动入口"))
                    Button(action: onSettings) { Image(systemName: "slider.horizontal.3") }
                        .buttonStyle(MCButtonStyle(.ghost, iconOnly: true))
                        .disabled(!model.canChange || !app.canLaunch)
                        .help("应用投屏设置")
                        .accessibilityLabel("应用投屏设置")
                }

                Menu { actions } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(MCTheme.textSecondary)
                        .frame(width: 26, height: 26)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("更多操作")
            }
            .frame(width: 148, alignment: .trailing)
        }
        .lineLimit(1)
        .padding(.horizontal, 16)
        .frame(height: 50)
        .background(hovering ? MCTheme.hoverFill : Color.clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu { actions }
        .help("\(app.title) · 用户 \(app.space.user) · \(app.packageName)")
    }

    @ViewBuilder
    private var appSettingsActions: some View {
        Button("应用投屏设置…", action: onSettings)
            .disabled(!model.canChange || unavailable)
        if customized {
            Button("恢复设备默认设置…") {
                let session = model.session
                let before = session.projectionSnapshot()
                let target = ProjectionTarget(serial: model.device.serial, mode: .app, appID: app.id)
                let installation = model.catalog?.muMuInstallations[app.id]
                let serial = model.catalog?.profileSerials[app.space.user]
                guard before.records[target]?.space == app.space else { return }
                var next = before
                next.links[target] = .init()
                var confirmed = false
                let saved = session.commitProjection(next, from: before, validate: {
                    model.canChange && model.catalog?.isUnavailable(app) == false &&
                    model.catalog?.apps.contains(app) == true &&
                    model.catalog?.muMuInstallations[app.id] == installation &&
                    model.catalog?.profileSerials[app.space.user] == serial
                }, confirm: { impact in
                    confirmed = impact.confirm("移除「\(app.title)」的独立设置并恢复跟随设备？")
                    return confirmed
                })
                if confirmed && !saved {
                    let notice = NSAlert()
                    notice.messageText = "未能恢复设备默认设置"
                    notice.informativeText = "应用、设置或连接已变化，请刷新应用列表后重试。"
                    notice.runModal()
                }
            }.disabled(!model.canChange || unavailable)
        }
    }

    @ViewBuilder
    private var actions: some View {
        if app.canLaunch {
            appSettingsActions
            Divider()
        }
        if let mirror {
            Button("显示窗口") { mirror.focus() }.disabled(!mirror.isStreaming)
            Button("连接诊断") { onDiagnose(mirror) }
            Button("重新连接") { model.session.reconnectSingleSession(mirror) }
                .disabled(!mirror.isCurrent || model.busy)
            Button("重启应用…") { mirror.openProjectedApp(restart: true) }
                .disabled(!mirror.canControl || model.busy)
            if mirror.isStreaming {
                Button("仅停止投屏") { mirror.stop() }
                Button("停止投屏并关闭应用…") { mirror.requestUserStop(confirmAppClose: true) }
                    .disabled(model.busy)
            } else {
                Button(mirror.userStopTitle) { mirror.stop() }.disabled(!mirror.canStop)
            }
        } else if app.canLaunch && !unavailable {
            Button(onDesktop ? "在桌面打开" : "开始投屏") { onLaunch() }.disabled(!canStart)
        }
        if app.space.badge != nil {
            Button("修改分身别名…") { model.renameCopy(app) }.disabled(!model.canChange)
        } else if !app.isSystem && !app.isHelper && app.canLaunch {
            let exists = model.catalog?.profile != .muMu && model.catalog?.copyExists(for: app) == true
            Button(exists ? "已创建分身" : "创建分身…") { model.configureProfile(for: app) }
                .disabled(exists || !model.canChange)
        }
        Button("应用详情") {
            let alert = NSAlert()
            alert.messageText = app.title
            alert.informativeText = "\(app.packageName)\nAndroid 用户 \(app.space.user)" +
                (app.versionCode.map { "\n版本号 \($0)" } ?? "")
            alert.runModal()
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
