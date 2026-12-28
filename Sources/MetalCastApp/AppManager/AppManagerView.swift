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

    static func rows(_ apps: [AndroidApp], type: AppTypeFilter = .user, query: String = "") -> [AndroidApp] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return type.filter(apps).filter { app in
            term.isEmpty || app.title.localizedCaseInsensitiveContains(term) ||
                app.packageName.localizedCaseInsensitiveContains(term)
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
        AppManagerView(model: model, session: model.session, embedded: true, savedList: $list)
            .onAppear { model.refresh(force: false) }
    }
}

struct AppManagerView: View {
    @ObservedObject var model: AppManagerModel
    @ObservedObject var session: SessionManager
    var embedded: Bool = false
    var savedList: Binding<AppList>?

    @State private var localList = AppList()
    private var list: Binding<AppList> { savedList ?? $localList }
    @State private var dropping = false

    private var device: ADBDevice { model.device }
    private var apps: [AndroidApp] {
        (model.catalog?.apps ?? []).map { app in
            guard app.space.badge != nil, let alias = session.copyAlias(for: app, on: device) else { return app }
            return AndroidApp(packageName: app.packageName, name: alias, isSystem: app.isSystem,
                              canLaunch: app.canLaunch, versionCode: app.versionCode, space: app.space) ?? app
        }
    }

    var body: some View {
        let rows = AppList.rows(apps, type: list.wrappedValue.type, query: list.wrappedValue.query)
        VStack(spacing: 0) {
            toolbar(count: rows.count)
            notices
            contents(rows)
            if !embedded {
                Rectangle().fill(MCTheme.borderSubtle).frame(height: 1)
                HStack(spacing: 8) {
                    Circle().fill(model.isConnected ? MCTheme.success : MCTheme.warning).frame(width: 7, height: 7)
                    Text(model.isConnected ? device.serial : "设备已断开或连接已变化")
                    if let user = model.catalog?.user { Text("· 用户 \(user)") }
                    Spacer()
                    Text("显示 \(rows.count) / \(apps.count) 个应用").monospacedDigit()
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
        .frame(minWidth: embedded ? 0 : 760, maxWidth: .infinity, minHeight: embedded ? 0 : 470, maxHeight: .infinity)
        .clipped()
        .overlay {
            if dropping && model.canChange {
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

    private func toolbar(count: Int) -> some View {
        VStack(spacing: 8) {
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
                .frame(minWidth: 0, maxWidth: .infinity)
                .frame(height: 30)
                .background(MCTheme.cardSurface, in: RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: MCRadius.control, style: .continuous)
                        .strokeBorder(MCTheme.border, lineWidth: 1)
                )

                Button(action: model.chooseAPK) { Label("安装 APK", systemImage: "plus") }
                    .buttonStyle(MCButtonStyle(.primary, compact: true))
                    .fixedSize()
                    .disabled(!model.canChange)
            }

            HStack(spacing: 8) {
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
                    .buttonStyle(MCButtonStyle(.ghost, compact: true, iconOnly: true))
                    .help("刷新列表 (⌘R)")
                    .keyboardShortcut("r")
                    .disabled(model.busy || !model.isConnected)

                Spacer(minLength: 4)

                Text(model.isReadOnly ? "显示 \(count) 项 · 只读" : "显示 \(count) 项 · 支持拖入 .apk")
                    .font(.system(size: 11))
                    .foregroundStyle(MCTheme.textTertiary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(embedded ? MCTheme.windowBackground : MCTheme.cardSurface)
        .overlay(alignment: .bottom) {
            Rectangle().fill(MCTheme.borderSubtle).frame(height: 1)
        }
    }

    @ViewBuilder
    private var notices: some View {
        if model.isConnected {
            if model.isReadOnly {
                note("只读模式下无法打开、安装或卸载应用，也无法创建或删除分身。文件管理不受影响。", warning: false)
            }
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
                note("投屏窗口正在安装应用，完成后会自动刷新。")
            } else if let warning = model.catalog?.launchWarning {
                note(warning)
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
        if !model.isConnected {
            empty("连接已变化，请刷新或重新选择设备", symbol: "cable.connector.slash")
        } else if rows.isEmpty {
            empty(model.busy ? "正在准备应用列表" : model.hasError ? "请刷新后重试" : "没有匹配的应用",
                  symbol: "square.grid.2x2")
        } else {
            let readOnly = model.isReadOnly
            let canChange = model.canChange
            ScrollView {
                VStack(spacing: 0) {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { app in
                            AppManagerRow(
                                app: app,
                                model: model,
                                readOnly: readOnly,
                                canChange: canChange,
                                unavailable: model.catalog?.isUnavailable(app) == true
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
    @ObservedObject private var iconCache = AppIconCache.shared
    let readOnly: Bool
    let canChange: Bool
    let unavailable: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            if let icon = iconCache.icon(for: app.packageName, versionCode: app.versionCode) {
                Image(nsImage: icon)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 28, height: 28)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(MCTheme.controlWell)
                    .frame(width: 28, height: 28)
                    .overlay(
                        Text(String(app.name.prefix(1)).uppercased())
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(MCTheme.textSecondary)
                    )
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(app.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle)
                    if let badge = app.space.badge {
                        MCPillBadge(badge, tone: .accent).fixedSize()
                    } else if app.isSystem {
                        MCPillBadge("系统", tone: .neutral).fixedSize()
                    }
                }
                Text(app.packageName)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(MCTheme.textTertiary)
                    .lineLimit(1).truncationMode(.middle)
            }

            Spacer(minLength: 0)

            if unavailable || !app.canLaunch {
                Text(unavailable ? (model.catalog?.copiesIncomplete == true ? "读取中" : "已锁定") : "无启动入口")
                    .font(.system(size: 12)).foregroundStyle(unavailable ? MCTheme.warning : MCTheme.textTertiary)
            } else {
                Button(model.openingAppID == app.id ? "打开中…" : "打开") {
                    Task { await model.open(app) }
                }
                .buttonStyle(MCButtonStyle(.secondary, compact: true))
                .fixedSize()
                .disabled(!canChange)
                .accessibilityLabel("打开\(app.title)")
                .help(readOnly ? "只读模式下无法打开应用" : "在设备上打开「\(app.title)」")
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
        .lineLimit(1)
        .padding(.horizontal, 16)
        .frame(height: 52)
        .background(hovering ? MCTheme.hoverFill : Color.clear)
        .contentShape(Rectangle())
        .task(id: "\(app.id)-\(app.versionCode ?? "")") {
            if app.canLaunch && model.isConnected {
                await iconCache.loadIfNeeded(packageName: app.packageName, versionCode: app.versionCode, user: app.space.user,
                                             device: model.device, adb: model.iconService)
            }
        }
        .onHover { hovering = $0 }
        .contextMenu { actions }
        .help("\(app.title) · 用户 \(app.space.user) · \(app.packageName)")
    }

    @ViewBuilder
    private var actions: some View {
        if app.space.badge != nil {
            Button("修改分身别名…") { model.renameCopy(app) }.disabled(!model.canUseCatalog)
        } else if !app.isSystem && !app.isHelper && app.canLaunch {
            let exists = model.catalog?.profile != .muMu && model.catalog?.copyExists(for: app) == true
            Button(exists ? "已创建分身" : "创建分身…") { model.configureProfile(for: app) }
                .disabled(exists || !canChange)
        }
        Button("应用详情") {
            var rows = [
                MCAlertDetailRow(label: "包名", value: app.packageName, monospaced: true),
                MCAlertDetailRow(label: "用户空间", value: "Android 用户 \(app.space.user)")
            ]
            if let versionCode = app.versionCode {
                rows.append(MCAlertDetailRow(label: "版本号", value: "\(versionCode)", monospaced: true))
            }
            MCAlert.info(
                title: app.title,
                symbol: "app.badge",
                tone: .accent,
                details: rows,
                buttonTitle: "完成"
            )
        }
        Button("复制包名") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(app.packageName, forType: .string)
        }
        Divider()
        if model.catalog?.requiresMuMuManager(app) == true {
            Button("请先在 MuMu 中管理分身…") { model.configureProfile(for: app) }.disabled(!canChange)
        } else if app.canRemove {
            Button(app.space.badge == nil ? "卸载应用…" : "删除分身…", role: .destructive) { model.uninstall(app) }
                .disabled(!canChange || unavailable)
        } else if case .muMu = app.space {
            Button("在 MuMu 中管理分身…") { model.configureProfile(for: app) }.disabled(!canChange)
        } else {
            Button(app.isSystem ? "系统应用不可卸载" : "请在手机设置中管理") {}.disabled(true)
        }
    }
}
