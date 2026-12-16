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

struct EmbeddedAppManager: View {
    @StateObject private var model: AppManagerModel

    init(session: SessionManager, device: ADBDevice) {
        _model = StateObject(wrappedValue: session.appManager(for: device))
    }

    var body: some View {
        AppManagerView(model: model, session: model.session, embedded: true) {
            AppManagerWindowCoordinator.shared.openOrFocus(model.device)
        }
        .onAppear { model.refresh(force: false) }
    }
}

private enum DisplayChoice: String, CaseIterable {
    case inherit = "继承设备默认", native = "MuMu 独立屏", virtual = "scrcpy 虚拟屏"

    var override: AppProjection.Screen? {
        switch self {
        case .inherit: return nil
        case .native: return .muMuNative
        case .virtual: return .muMuVirtual
        }
    }
}

struct AppManagerView: View {
    @ObservedObject var model: AppManagerModel
    @ObservedObject var session: SessionManager
    var embedded: Bool = false
    var onOpenStandalone: (() -> Void)? = nil

    @State private var category = AppCategory.apps
    @State private var appType = AppTypeFilter.user
    @State private var query = ""
    @State private var dropping = false
    @State private var launchOptionApp: AndroidApp?
    @State private var displayChoice: DisplayChoice = .inherit
    @State private var requestID = UUID()

    private var pasteEnabled: Binding<Bool> {
        Binding(get: { model.pasteGrant == requestID }, set: { model.pasteGrant = $0 ? requestID : nil })
    }

    private func launch(_ app: AndroidApp) {
        model.launch(app, screenOverride: displayChoice.override, requestID: requestID)
        displayChoice = .inherit
    }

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
                if !embedded {
                    sidebar
                    Rectangle().fill(MCTheme.border).frame(width: 1)
                }
                VStack(spacing: 0) {
                    toolbar
                    Rectangle().fill(MCTheme.borderSubtle).frame(height: 1)
                    notices
                    contents(rows)
                    Rectangle().fill(MCTheme.borderSubtle).frame(height: 1)
                    launchOptionsFooter(visibleCount: rows.count)
                }
            }
            if !embedded {
                Rectangle().fill(MCTheme.borderSubtle).frame(height: 1)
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
            if !connected { model.close() }
        }
        .onDisappear {
            if model.pasteGrant == requestID { model.pasteGrant = nil }
        }
        .onChange(of: model.catalog?.user) { _ in
            launchOptionApp = nil
            displayChoice = .inherit
        }
        .sheet(item: $launchOptionApp) { app in
            AppLaunchOptionsSheet(app: app, model: model, session: session, display: displayChoice, requestID: requestID) {
                displayChoice = .inherit
            }
        }
    }

    private func launchOptionsFooter(visibleCount: Int) -> some View {
        HStack(spacing: 12) {
            if model.catalog?.profile == .muMu {
                Picker("下个窗口的屏幕来源", selection: $displayChoice) {
                    ForEach(DisplayChoice.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .help("设备默认使用" + (model.useMuMuScreen ? " MuMu 独立屏" : " scrcpy 虚拟屏"))
            }
            Toggle("下个窗口允许中文输入与 ⌘V", isOn: pasteEnabled)
                .toggleStyle(.checkbox)
                .font(.system(size: 12))
                .disabled(!session.canChooseApp(on: device) || model.busy)
                .help("会覆盖手机剪贴板，可能跨空间共享；仅对下一个启动的应用窗口生效一次。")
            MCPillBadge("单次生效", tone: pasteEnabled.wrappedValue ? .warning : .neutral)
            Spacer()
            if embedded {
                Text("拖入 .apk 安装 · 显示 \(visibleCount) 项")
                    .font(.system(size: 11))
                    .foregroundStyle(MCTheme.textTertiary)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(MCTheme.cardSubtle)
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
            cloneProfileButton
            Rectangle().fill(MCTheme.borderSubtle).frame(height: 1)
            Label("拖入 APK 安装", systemImage: "square.and.arrow.down")
                .font(.caption).foregroundStyle(MCTheme.textSecondary).padding(8)
        }
        .padding(.horizontal, 10).padding(.vertical, 16)
        .frame(width: 168).background(MCTheme.sidebarBackground)
    }

    private var cloneProfileButton: some View {
        Button { model.configureProfile() } label: {
            HStack(spacing: 6) {
                Image(systemName: "square.on.square")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(MCTheme.accent)
                Text(model.catalog?.profile == .muMu ? "MuMu 分身管理" : "分身管理")
                    .font(.system(size: 12, weight: .medium))
                if !embedded { Spacer() }
                if let version = model.catalog?.helperVersion, let helper = BundledHelper.current, helper.version > version {
                    MCPillBadge("可更新", tone: .warning).fixedSize()
                } else if case .ready = model.catalog?.profile {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(MCTheme.success)
                } else if !embedded {
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(MCTheme.textSecondary)
                }
            }
            .padding(.horizontal, embedded ? 10 : 10)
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
        Group {
            if embedded {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        categoryPicker
                        toolbarActions
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        categoryPicker
                        toolbarActions
                    }
                }
            } else {
                toolbarActions
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(embedded ? MCTheme.windowBackground : MCTheme.cardSurface)
    }

    private var categoryPicker: some View {
        MCSegmentedControl(
            options: AppCategory.allCases.map {
                .init("\($0.rawValue) \($0.filter(apps, active: active, recent: recent, type: appType).count)", value: $0)
            },
            selection: $category
        )
        .frame(width: 270)
    }

    private var toolbarActions: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(MCTheme.textTertiary)
                TextField("搜索应用、包名或分身别名…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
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

            if category == .apps {
                Picker("应用类型", selection: $appType) {
                    ForEach(AppTypeFilter.allCases, id: \.self) { type in
                        Text(type.rawValue).tag(type)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .help("筛选应用类型")
            }

            if embedded {
                cloneProfileButton
            }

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
            } else if session.mode(for: device) == .fullDevice {
                note("整机投屏中，停止该设备的整机投屏后可启动应用窗口。")
            } else if !session.canChooseApp(on: device) && !model.busy {
                note("应用投屏需要控制通道，请在「投屏设置」中关闭此设备的只读投屏。")
            } else if let error = session.failures[device.id] {
                note(error)
            } else if active.count >= 2 {
                note("每个窗口都需要设备编码视频。继续增加窗口前，建议使用 720P、30 fps，并保存应用内的工作。")
            }
        }
    }

    private func note(_ text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "info.circle")
                .font(.system(size: 12, weight: .semibold))
            Text(text)
                .font(.system(size: 12))
        }
        .foregroundStyle(MCTheme.warning)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(MCTheme.warningSoft)
    }

    @ViewBuilder
    private func contents(_ rows: [AndroidApp]) -> some View {
        let canStart = session.canChooseApp(on: device) && !model.busy
        if !model.isConnected {
            empty("连接已变化，请刷新或重新选择设备", symbol: "cable.connector.slash")
        } else if rows.isEmpty {
            empty(model.busy ? "正在准备应用列表" : model.hasError ? "请刷新后重试" : "没有匹配的应用",
                  symbol: "square.grid.2x2")
        } else {
            ScrollView {
                VStack(spacing: 0) {
                    // 4-Column Table Header (`Apps.dc.html`)
                    HStack(spacing: 12) {
                        Text("应用与包名")
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("实例与空间")
                            .frame(width: 150, alignment: .leading)
                        Text("状态")
                            .frame(width: 84, alignment: .leading)
                        Text("操作")
                            .frame(width: 148, alignment: .trailing)
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(MCTheme.textSecondary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(MCTheme.cardSubtle)

                    Rectangle().fill(MCTheme.border).frame(height: 1)

                    LazyVStack(spacing: 0) {
                        ForEach(rows) { app in
                            let mirror = session.session(for: device, app: app)
                            AppManagerRow(
                                app: app,
                                model: model,
                                mirror: mirror,
                                phase: mirror?.phase,
                                canStart: canStart,
                                unavailable: model.catalog?.isUnavailable(app) == true,
                                onLaunch: { launch(app) },
                                onOpenLaunchOptions: { launchOptionApp = app }
                            )
                            Rectangle()
                                .fill(MCTheme.borderSubtle)
                                .frame(height: 1)
                                .padding(.leading, 62)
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
            .id(category.rawValue + appType.rawValue + query)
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
    let canStart: Bool
    let unavailable: Bool
    let onLaunch: () -> Void
    let onOpenLaunchOptions: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            // Col 1: App & Package
            HStack(spacing: 11) {
                Text(String(app.name.split(separator: ".").last?.prefix(1) ?? "?").uppercased())
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(MCTheme.accentButton, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .truncationMode(.middle)
                    Text(app.name != app.packageName ? "\(app.packageName)\(app.versionCode.map { " · #\($0)" } ?? "")" : app.canLaunch ? "可投屏" :
                        model.catalog?.launchWarning != nil ? "无法读取启动入口" : "无启动入口")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(MCTheme.textSecondary)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Col 2: Instance & Space
            VStack(alignment: .leading, spacing: 3) {
                Text(app.space.badge == nil ? (app.isSystem ? "系统应用" : "原应用") : app.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(MCTheme.textPrimary)
                    .lineLimit(1)
                if let badge = app.space.badge {
                    MCPillBadge(badge, tone: .accent).fixedSize()
                } else {
                    MCPillBadge("用户 \(app.space.user)", tone: .neutral).fixedSize()
                }
            }
            .frame(width: 150, alignment: .leading)

            // Col 3: Status
            Group {
                if let phase {
                    MCPillBadge(phase.rawValue, tone: phase == .streaming ? .success : .neutral, showDot: phase == .streaming).fixedSize()
                } else if unavailable {
                    Text(model.catalog?.copiesIncomplete == true ? "读取中" : "已锁定")
                        .font(.system(size: 12))
                        .foregroundStyle(MCTheme.warning)
                } else {
                    Text(app.canLaunch ? "可投屏" : "不可启动")
                        .font(.system(size: 12))
                        .foregroundStyle(MCTheme.textSecondary)
                }
            }
            .frame(width: 84, alignment: .leading)

            // Col 4: Actions (Split [投屏 | ▾] button matching `Apps.dc.html`)
            HStack(spacing: 6) {
                if let mirror, let phase {
                    Button("显示窗口") { mirror.focus() }
                        .disabled(phase != .streaming)
                        .buttonStyle(MCButtonStyle(.secondary, compact: true))
                        .fixedSize()
                    Button { mirror.stop() } label: { Image(systemName: "stop.fill") }
                        .buttonStyle(MCButtonStyle(.ghost, iconOnly: true))
                        .disabled(!mirror.canStop)
                        .help(mirror.restartPending ? "取消重启" : "停止此应用投屏")
                } else if !unavailable {
                    HStack(spacing: 0) {
                        Button("投屏") { onLaunch() }
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 11)
                            .frame(height: 29)
                            .background(MCTheme.accentButton)
                            .buttonStyle(.plain)
                            .disabled(!canStart || !app.canLaunch)
                            .help(app.canLaunch ? "立即启动应用独立投屏窗口" : "此应用没有可用的启动入口")

                        Rectangle()
                            .fill(Color.white.opacity(0.24))
                            .frame(width: 1, height: 29)

                        Button(action: onOpenLaunchOptions) {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(MCTheme.accent)
                                .frame(width: 26, height: 29)
                                .background(MCTheme.accentSoft)
                        }
                        .buttonStyle(.plain)
                        .disabled(!canStart || !app.canLaunch)
                        .help("本次投屏选项（临时画质、屏幕来源与单次 ⌘V 授权）")
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(MCTheme.accentBorder, lineWidth: 1)
                    )
                    .opacity((canStart && app.canLaunch) ? 1.0 : 0.42)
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
        .frame(height: 58)
        .background(hovering ? MCTheme.hoverFill : Color.clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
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
            Button("开始投屏") { onLaunch() }.disabled(!canStart)
            Button("本次投屏选项…") { onOpenLaunchOptions() }.disabled(!canStart)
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

/// Tier-4 One-Shot Launch Options sheet (`Launch.dc.html`): memory-only, never persisted.
private struct AppLaunchOptionsSheet: View {
    let app: AndroidApp
    @ObservedObject var model: AppManagerModel
    @ObservedObject var session: SessionManager
    @Environment(\.dismiss) private var dismiss

    private enum QualityChoice: String, CaseIterable, Identifiable {
        case inherit
        case multiWindow
        case balanced
        case smooth

        var id: String { rawValue }
        var title: String {
            switch self {
            case .inherit: return "沿用设备配置"
            case .multiWindow: return "720P · 30fps"
            case .balanced: return "1080P · 60fps"
            case .smooth: return "原生 · 120fps"
            }
        }
    }

    @State private var qualityChoice: QualityChoice = .inherit
    @State private var display: DisplayChoice
    let onLaunch: () -> Void
    let requestID: UUID
    @State private var allowOneShotPaste: Bool

    init(app: AndroidApp, model: AppManagerModel, session: SessionManager,
         display: DisplayChoice, requestID: UUID, onLaunch: @escaping () -> Void) {
        self.app = app
        self.model = model
        self.session = session
        _display = State(initialValue: display)
        self.onLaunch = onLaunch
        self.requestID = requestID
        _allowOneShotPaste = State(initialValue: model.pasteGrant == requestID)
    }

    private var isMuMu: Bool { model.catalog?.profile == .muMu }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                MCBrandMark(size: 24)
                Text("本次投屏选项")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(MCTheme.textPrimary)
                MCPillBadge("仅此一次 · 不保存", tone: .warning)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .buttonStyle(MCButtonStyle(.ghost, iconOnly: true))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .background(MCTheme.cardSubtle)

            Rectangle().fill(MCTheme.border).frame(height: 1)

            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 11) {
                    Text(String(app.name.split(separator: ".").last?.prefix(1) ?? "?").uppercased())
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(MCTheme.accent)
                        .frame(width: 36, height: 36)
                        .background(MCTheme.accentSoft, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(app.title)
                                .font(.system(size: 14, weight: .semibold))
                            if let badge = app.space.badge {
                                MCPillBadge(badge, tone: .accent)
                            }
                        }
                        Text("\(model.device.mirrorTitle) · \(app.packageName) · 用户 \(app.space.user)")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(MCTheme.textSecondary)
                    }
                    Spacer()
                }

                MCCard(padding: 14) {
                    VStack(alignment: .leading, spacing: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("临时画质方案")
                                    .font(.system(size: 12.5, weight: .semibold))
                                Spacer()
                                Text(session.appOptions(for: model.device).shortSummary)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(MCTheme.textTertiary)
                            }
                            MCSegmentedControl(
                                options: QualityChoice.allCases.map { .init($0.title, value: $0) },
                                selection: $qualityChoice
                            )
                        }

                        if isMuMu {
                            Rectangle().fill(MCTheme.borderSubtle).frame(height: 1)
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("投屏屏幕来源")
                                        .font(.system(size: 12.5, weight: .semibold))
                                    Text((display == .native || (display == .inherit && model.useMuMuScreen)) ? "挂载 MuMu 独立副屏，关窗后应用在模拟器保活" : "新建 scrcpy 虚拟屏，关窗即释放任务")
                                        .font(.system(size: 11))
                                        .foregroundStyle(MCTheme.textSecondary)
                                }
                                Spacer()
                                Picker("屏幕来源", selection: $display) {
                                    ForEach(DisplayChoice.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                                }
                                .labelsHidden()
                                .frame(width: 210)
                            }
                        }

                        Rectangle().fill(MCTheme.borderSubtle).frame(height: 1)

                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text("允许中文输入与 ⌘V 手动粘贴")
                                        .font(.system(size: 12.5, weight: .semibold))
                                    MCPillBadge("关闭或重连即失效", tone: .danger)
                                }
                                Text("临时允许通过手机剪贴板注入文本，不开启后台双向自动同步")
                                    .font(.system(size: 11))
                                    .foregroundStyle(MCTheme.textSecondary)
                            }
                            Spacer()
                            Toggle("", isOn: $allowOneShotPaste)
                                .toggleStyle(.switch)
                                .labelsHidden()
                        }
                    }
                }
            }
            .padding(20)

            Rectangle().fill(MCTheme.border).frame(height: 1)

            HStack {
                Text("不会修改当前设备的整机或应用默认配置")
                    .font(.system(size: 11.5))
                    .foregroundStyle(MCTheme.textTertiary)
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(MCButtonStyle(.secondary))
                Button("立即启动窗口") {
                    launchWithOptions()
                    dismiss()
                }
                .buttonStyle(MCButtonStyle(.primary))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(MCTheme.cardSubtle)
        }
        .frame(width: 540)
        .background(MCTheme.windowBackground)
    }

    private func launchWithOptions() {
        var oneShot: AppMirrorOptions?
        switch qualityChoice {
        case .inherit:
            oneShot = nil
        case .multiWindow:
            var opt = AppMirrorOptions()
            opt.applyPreset(.multiWindow)
            oneShot = opt
        case .balanced:
            var opt = AppMirrorOptions()
            opt.applyPreset(.balanced)
            oneShot = opt
        case .smooth:
            var opt = AppMirrorOptions()
            opt.applyPreset(.smooth)
            oneShot = opt
        }
        onLaunch()
        model.launch(
            app,
            oneShotQuality: oneShot,
            screenOverride: isMuMu ? display.override : nil,
            requestID: requestID,
            allowPasteOverride: allowOneShotPaste
        )
    }
}
