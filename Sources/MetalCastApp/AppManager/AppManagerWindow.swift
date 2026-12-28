import AppKit
import MetalCastCore
import SwiftUI
import UniformTypeIdentifiers

struct BundledHelper {
    let apk: URL
    let version: Int

    static let current: Self? = {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources")
        let apk = Bundle.main.url(forResource: "MetalCastHelper", withExtension: "apk")
            ?? root.appendingPathComponent("MetalCastHelper.apk")
        let versionFile = apk.deletingPathExtension().appendingPathExtension("version")
        guard FileManager.default.fileExists(atPath: apk.path),
              let text = try? String(contentsOf: versionFile, encoding: .utf8),
              let version = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)), version > 0 else { return nil }
        return Self(apk: apk, version: version)
    }()
}

@MainActor
final class AppManagerModel: ObservableObject {
    let device: ADBDevice
    let session: SessionManager
    private let generation: UInt64?
    private var invalidated = false
    private var loadTask: Task<Void, Never>?
    private var profileTask: Task<Void, Never>?
    @Published private(set) var pendingCopy: AndroidApp?
    @Published private(set) var catalog: AndroidAppCatalog?
    @Published private(set) var openingAppID: AndroidApp.ID?
    @Published private(set) var loading = false
    @Published private(set) var mutatingPackage = false
    @Published private(set) var message = ""
    @Published private(set) var hasError = false

    init(device: ADBDevice, session: SessionManager) {
        self.device = device
        self.session = session
        self.generation = session.generation
    }

    var iconService: ADBManager {
        session.appService.scoped { [weak self] target in
            guard let self else { return false }
            return self.isConnected && self.device.id == target.id
        }
    }

    var isConnected: Bool { !invalidated && session.generation == generation && session.canManageApps(on: device) }
    var busy: Bool { loading || mutatingPackage }
    var canUseCatalog: Bool {
        isConnected && !busy && openingAppID == nil && !session.packageOperations.contains(device.id) && catalog != nil
    }
    var isReadOnly: Bool { session.isReadOnly(device) }
    var canChange: Bool { canUseCatalog && !isReadOnly }

    func cancelLoading() {
        loadTask?.cancel()
        loadTask = nil
        loading = false
    }

    func close() {
        guard !invalidated else { return }
        invalidated = true
        cancelLoading()
        catalog = nil
        profileTask?.cancel()
        profileTask = nil
        pendingCopy = nil
    }

    func refresh(force: Bool = true, success: String = "") {
        guard isConnected, !busy else { return }
        loading = true
        hasError = false
        message = success
        loadTask = Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.loading = false } }
            do {
                let list = try await session.catalog(for: device, refresh: force)
                guard !Task.isCancelled, isConnected else { return }
                if let old = catalog, old.user != list.user {
                    profileTask?.cancel()
                    profileTask = nil
                    pendingCopy = nil
                }
                catalog = list
                if case .ready = list.profile {
                    profileTask?.cancel()
                    profileTask = nil
                    if let pendingCopy {
                        self.pendingCopy = list.apps.first { $0.id == pendingCopy.id && !list.copyExists(for: $0) }
                        message = "工作资料已就绪"
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                catalog = nil
                if case ADBError.appUserChanged = error {
                    session.appUserChanged(on: device, refresh: false)
                }
                hasError = true
                message = success + " " + error.localizedDescription
            }
        }
    }

    func open(_ app: AndroidApp) async {
        guard canChange, let catalog, catalog.user == app.space.parent,
              let entry = catalog.apps.first(where: { $0.id == app.id && $0.space == app.space }),
              entry.canLaunch, !catalog.isUnavailable(entry) else { return }
        openingAppID = entry.id
        hasError = false
        message = ""
        defer { openingAppID = nil }
        let service = session.appService.scoped { [weak self] device in
            guard let self else { return false }
            return self.isConnected && self.device.id == device.id && !self.isReadOnly &&
                self.catalog?.user == entry.space.parent && !self.session.packageOperations.contains(device.id)
        }
        do {
            try await service.openApp(entry, on: device)
        } catch {
            guard isConnected, !Task.isCancelled, !isReadOnly else { return }
            if case ADBError.appUserChanged = error {
                session.appUserChanged(on: device)
            } else {
                hasError = true
                message = "无法打开「\(app.title)」：\(error.localizedDescription)"
            }
        }
    }

    func chooseAPK() {
        guard canChange, let user = catalog?.user, let window = NSApp.keyWindow ?? NSApp.mainWindow,
              window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "apk") ?? .data]
        panel.prompt = "选择安装包"
        panel.beginSheetModal(for: window) { [weak self, weak window] response in
            guard response == .OK, let url = panel.url else { return }
            // Allow AppKit to detach the picker before presenting confirmation.
            DispatchQueue.main.async {
                guard let self, let window, self.catalog?.user == user else { return }
                self.install(url, in: window)
            }
        }
    }

    func install(_ url: URL, in parent: NSWindow? = nil) {
        guard canChange, let user = catalog?.user else { return }
        guard url.isFileURL, url.pathExtension.lowercased() == "apk" else {
            hasError = true
            message = "请选择单个 APK 文件"
            return
        }
        guard let window = parent ?? NSApp.keyWindow ?? NSApp.mainWindow,
              window.isVisible, window.attachedSheet == nil else { return }
        let spec = Self.installSpec([url], on: device, user: user)
        weak var sheet: NSPanel?
        let panel = MCAlert.makePanel(for: spec) { action in
            guard let sheet, let owner = sheet.sheetParent else { return }
            owner.endSheet(sheet, returnCode: action == spec.defaultAction?.id ? .OK : .cancel)
        }
        sheet = panel
        window.beginSheet(panel) { [weak self] response in
            guard response == .OK, let self, self.canChange, self.catalog?.user == user else { return }
            self.submit(.install(url), user: user, progress: "正在安装，请留意手机上的确认提示…",
                        success: "已安装 \(url.lastPathComponent)")
        }
    }

    static func confirmInstall(_ files: [URL], on device: ADBDevice, user: Int) -> Bool {
        let spec = installSpec(files, on: device, user: user)
        return MCAlertPresenter.run(spec).actionID == spec.defaultAction?.id
    }

    private static func installSpec(_ files: [URL], on device: ADBDevice, user: Int) -> MCAlertSpec {
        let names = files.map(\.lastPathComponent).joined(separator: "、")
        return MCAlert.makeConfirmSpec(
            title: files.count > 1 ? "安装 \(files.count) 个 APK 到设备" : "安装 APK 到设备",
            subtitle: names,
            subtitleMonospaced: true,
            symbol: "shippingbox.fill",
            tone: .accent,
            details: [
                MCAlertDetailRow(label: "目标设备", value: device.deviceDisplayName, tag: device.transportBadge),
                MCAlertDetailRow(label: "连接地址", value: device.serial, monospaced: true),
                MCAlertDetailRow(label: "安装范围", value: "Android 用户 \(user) · 仅此用户")
            ],
            callout: MCAlertCallout(
                tone: .warning,
                text: "覆盖同包名应用会同步更新其他用户和分身使用的版本，运行中的应用可能退出。请只安装可信来源的 APK。"
            ),
            confirmTitle: "安装"
        )
    }

    func uninstall(_ app: AndroidApp) {
        guard canChange, let user = catalog?.user, app.canRemove, catalog?.isUnavailable(app) == false else { return }
        guard catalog?.requiresMuMuManager(app) == false else {
            configureProfile(for: app)
            return
        }
        let action = app.space.badge == nil ? "卸载应用" : "删除分身"
        guard MCAlert.confirm(
            title: "\(action)「\(app.title)」？",
            subtitle: app.packageName,
            subtitleMonospaced: true,
            symbol: "trash.fill",
            tone: .danger,
            details: [
                MCAlertDetailRow(label: "目标设备", value: device.deviceDisplayName, tag: device.transportBadge),
                MCAlertDetailRow(label: "连接地址", value: device.serial, monospaced: true),
                MCAlertDetailRow(label: "影响范围", value: "Android 用户 \(app.space.user)（含本地数据）")
            ],
            callout: MCAlertCallout(
                tone: .danger,
                text: "仅移除该用户的应用及其本地数据，此操作无法撤销。"
            ),
            confirmTitle: action,
            destructive: true
        ), canChange else { return }
        submit(.uninstall(app), user: user, progress: "正在移除 \(app.title)…", success: "已移除 \(app.title)")
    }

    func configureProfile(for app: AndroidApp? = nil) {
        guard canChange, let catalog else { return }
        let deviceDetails = [
            MCAlertDetailRow(label: "目标设备", value: device.deviceDisplayName, tag: device.transportBadge),
            MCAlertDetailRow(label: "连接地址", value: device.serial, monospaced: true),
            MCAlertDetailRow(label: "当前空间", value: "Android 用户 \(catalog.user)")
        ]
        switch catalog.profile {
        case .muMu:
            let selection = app.map { "选择「\($0.name)」" } ?? "选择应用"
            guard MCAlert.confirm(
                title: "打开 MuMu 应用分身",
                symbol: "square.on.square",
                tone: .accent,
                details: deviceDetails,
                message: "请在 MuMu 的分身工具里\(selection)，创建或删除分身。完成后回到这里按 ⌘R 刷新查看分身列表，并在投屏中操作。",
                confirmTitle: "在 MuMu 中打开"
            ), canChange else { return }
            submit(.openMuMuCloner, user: catalog.user, progress: "正在打开 MuMu 应用分身…",
                   success: "在 MuMu 中完成操作后，请按 ⌘R 刷新应用列表。")
        case .needsSetup:
            guard let helper = BundledHelper.current else {
                hasError = true
                message = "找不到 MetalCastHelper.apk，请检查应用资源"
                return
            }
            guard MCAlert.confirm(
                title: "设置应用分身",
                subtitle: "将安装并打开 MetalCast Helper",
                symbol: "person.2.badge.gearshape.fill",
                tone: .accent,
                details: deviceDetails,
                message: "请在手机上确认创建工作资料，辅助程序将成为新工作资料的管理员。分身需要单独登录，设置完成后回到此窗口确认要创建的分身。",
                callout: MCAlertCallout(
                    tone: .warning,
                    text: "移除工作资料将删除其中的所有分身应用与数据。"
                ),
                confirmTitle: "安装并打开辅助程序"
            ), canChange else { return }
            pendingCopy = app
            submit(.setUpProfile(helper.apk), user: catalog.user, progress: "正在准备辅助程序…",
                   success: "请在手机上完成工作资料设置。完成后会自动检测，也可按 ⌘R 刷新。")
        case .ready(let space):
            guard let app else {
                let installed = catalog.helperVersion
                let versionText = installed.map { "Helper 构建 \($0)" } ?? "无法确认 Helper 版本"
                let readyDetails = [
                    MCAlertDetailRow(label: "目标设备", value: device.deviceDisplayName, tag: device.transportBadge),
                    MCAlertDetailRow(label: "工作资料", value: "Android 用户 \(space.user)", tag: versionText)
                ]
                let guide = "在个人应用右侧的「…」菜单中选择「创建分身」。删除单个分身不会移除工作资料。"
                if let helper = BundledHelper.current, let installed, helper.version > installed {
                    if MCAlert.confirm(
                        title: "分身空间已就绪",
                        subtitle: "可更新辅助程序至构建 \(helper.version)",
                        symbol: "checkmark.seal.fill",
                        tone: .accent,
                        details: readyDetails,
                        message: guide,
                        callout: MCAlertCallout(
                            tone: .accent,
                            text: "系统会校验签名，所有空间共用新版本，分身数据会保留。"
                        ),
                        confirmTitle: "更新辅助程序",
                        cancelTitle: "稍后"
                    ), canChange {
                        submit(.updateHelper(helper.apk, target: space, version: helper.version), user: catalog.user,
                               progress: "正在更新辅助程序…", success: "辅助程序已更新")
                    }
                } else {
                    MCAlert.info(
                        title: "分身空间已就绪",
                        symbol: "checkmark.seal.fill",
                        tone: .accent,
                        details: readyDetails,
                        message: guide,
                        buttonTitle: "完成"
                    )
                }
                return
            }
            guard app.space == .personal(catalog.user), !app.isSystem, !app.isHelper, app.canLaunch,
                  !catalog.copyExists(for: app) else { return }
            guard MCAlert.confirm(
                title: "创建「\(app.name)」分身？",
                subtitle: app.packageName,
                subtitleMonospaced: true,
                symbol: "plus.square.on.square",
                tone: .accent,
                details: [
                    MCAlertDetailRow(label: "目标设备", value: device.deviceDisplayName, tag: device.transportBadge),
                    MCAlertDetailRow(label: "目标空间", value: "工作资料（用户 \(space.user)）")
                ],
                message: "将现有应用安装到工作资料，不复制个人数据和登录状态。两个空间共用应用版本。",
                confirmTitle: "创建分身"
            ), canChange else { return }
            pendingCopy = nil
            submit(.createCopy(app, target: space), user: catalog.user, progress: "正在创建分身…",
                   success: "已创建「\(app.name)」分身，可在投屏中单独登录使用。")
        case .blocked(let reason), .unavailable(_, let reason):
            MCAlert.info(title: "暂时无法创建分身", symbol: "exclamationmark.triangle.fill", tone: .warning, message: reason)
        }
    }

    func renameCopy(_ app: AndroidApp) {
        guard canUseCatalog, app.space.badge != nil else { return }
        guard let entered = MCAlert.prompt(
            title: "设置分身别名",
            subtitle: "\(app.name) · Android 用户 \(app.space.user)",
            symbol: "tag.fill",
            tone: .accent,
            message: "仅保存在这台 Mac 上，用于应用管理列表快速标识。",
            input: MCAlertInput(
                label: "显示名称",
                initialValue: session.copyAlias(for: app, on: device) ?? "",
                placeholder: "留空恢复原名称",
                maxLength: 40
            ),
            confirmTitle: "保存"
        ), canUseCatalog else { return }
        let alias = String(entered.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        session.setCopyAlias(alias.isEmpty ? nil : alias, for: app, on: device)
    }

    private func waitForProfile(user: Int) {
        profileTask?.cancel()
        profileTask = Task { [weak self] in
            for _ in 0..<30 {
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                guard let self, self.isConnected else { return }
                if !self.busy, (try? await self.session.profileReady(on: self.device, parent: user)) == true,
                   !Task.isCancelled, self.isConnected, !self.busy {
                    self.refresh(success: "工作资料已就绪")
                    return
                }
            }
            self?.message = "请在手机上完成设置后按 ⌘R 刷新"
        }
    }

    private func submit(_ change: AppPackageChange, user: Int, progress: String, success: String) {
        mutatingPackage = true
        hasError = false
        message = progress
        Task {
            do {
                guard isConnected else { throw ADBError.commandFailed("设备连接已变化") }
                try await session.changePackage(change, on: device, user: user)
                mutatingPackage = false
                guard isConnected else { return }
                if case .setUpProfile = change { waitForProfile(user: user) }
                refresh(success: success)
            } catch {
                mutatingPackage = false
                guard isConnected else { return }
                if case ADBError.appUserChanged = error {
                    catalog = nil
                    session.appUserChanged(on: device)
                    refresh(success: error.localizedDescription)
                    return
                }
                message = error.localizedDescription
                hasError = true
            }
        }
    }
}
