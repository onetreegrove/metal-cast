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
final class AppManagerWindowCoordinator: ObservableObject {
    static let shared = AppManagerWindowCoordinator()
    @Published private var windows: [String: AppManagerWindowController] = [:]

    var openDevices: [ADBDevice] {
        windows.values.map { $0.model.device }.sorted { $0.mirrorTitle < $1.mirrorTitle }
    }

    func focus(_ device: ADBDevice) {
        guard let controller = windows[device.serial], let window = controller.window else { return }
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        controller.showWindow(nil)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func openOrFocus(_ device: ADBDevice) {
        let session = SessionManager.shared
        guard session.canManageApps(on: device) else { return }
        if let old = windows[device.serial], old.model.device.id != device.id || !old.model.isConnected {
            guard !old.model.mutatingPackage else { focus(old.model.device); return }
            old.close()
        }
        if windows[device.serial] == nil {
            let model = session.appManager(for: device)
            let controller = AppManagerWindowController(model: model)
            controller.didClose = { [weak self, weak controller] in
                guard self?.windows[device.serial] === controller else { return }
                self?.windows[device.serial] = nil
            }
            windows[device.serial] = controller
        }
        windows[device.serial]?.model.refresh()
        focus(device)
    }
}

@MainActor
final class AppManagerWindowController: NSWindowController, NSWindowDelegate {
    let model: AppManagerModel
    var didClose: (() -> Void)?

    init(model: AppManagerModel) {
        self.model = model
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 896, height: 594),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "应用管理 · \(model.device.mirrorTitle)"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: AppManagerView(model: model, session: model.session))
        window.contentMinSize = NSSize(width: 760, height: 470)
        window.center()
        window.setFrameAutosaveName("MetalCast.AppManager." + model.device.serial)
        super.init(window: window)
        window.delegate = self
    }

    required init?(coder: NSCoder) { fatalError() }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if model.mutatingPackage { NSSound.beep(); return false }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        // The inline manager may still be using this catalog or awaiting profile setup.
        didClose?()
    }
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
    @Published private(set) var loading = false
    @Published private(set) var mutatingPackage = false
    @Published private(set) var message = ""
    @Published private(set) var hasError = false
    // Authorization belongs to the requesting UI, even when both windows share the catalog.
    @Published var pasteGrant: UUID?
    var useMuMuScreen: Bool { session.appOptions(for: device).preferMuMuNativeDisplay }

    init(device: ADBDevice, session: SessionManager) {
        self.device = device
        self.session = session
        self.generation = session.generation
    }

    var isConnected: Bool { !invalidated && session.generation == generation && session.canManageApps(on: device) }
    var busy: Bool { loading || mutatingPackage }
    var canChange: Bool { isConnected && !busy && !session.packageOperations.contains(device.id) && catalog != nil }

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
        pasteGrant = nil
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
                    pasteGrant = nil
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
                pasteGrant = nil
                if case ADBError.appUserChanged = error {
                    session.appUserChanged(on: device, refresh: false)
                }
                hasError = true
                message = success + " " + error.localizedDescription
            }
        }
    }

    @discardableResult
    func launch(
        _ app: AndroidApp,
        oneShotQuality: AppMirrorOptions? = nil,
        screenOverride: AppProjection.Screen? = nil,
        requestID: UUID? = nil,
        allowPasteOverride: Bool? = nil,
        confirmSwitch: ((MirrorSession) -> Bool)? = nil
    ) -> Bool {
        guard canChange, let catalog,
              let selected = catalog.apps.first(where: { $0.id == app.id && $0.space == app.space }),
              !catalog.isUnavailable(selected), selected.canLaunch, session.canRequestApp(on: device) else { return false }
        let ownsGrant = requestID != nil && requestID == pasteGrant
        let grantPaste = allowPasteOverride ?? ownsGrant
        var projection = AppProjection(
            app: selected,
            allowClipboardPaste: grantPaste,
            oneShotQuality: oneShotQuality
        )
        if catalog.profile == .muMu {
            projection.screen = screenOverride ?? (useMuMuScreen ? .muMuNative : .muMuVirtual)
        }
        let accepted = session.requestAppProjection(projection, on: device) { full in
            let confirmed: Bool
            if let confirmSwitch {
                confirmed = confirmSwitch(full)
            } else {
                let alert = NSAlert()
                alert.messageText = "切换为应用投屏？"
                alert.informativeText = "将停止「\(device.mirrorTitle)」的整机投屏和连点、录制，打开「\(app.title)」的独立窗口。其他设备和文件传输不受影响。"
                alert.addButton(withTitle: "停止整机并投屏")
                alert.addButton(withTitle: "取消")
                confirmed = alert.runModal() == .alertFirstButtonReturn
            }
            return confirmed && canChange && self.catalog?.user == catalog.user &&
                self.catalog?.apps.contains(selected) == true && self.catalog?.isUnavailable(selected) == false &&
                (!ownsGrant || pasteGrant == requestID)
        }
        if accepted && ownsGrant { pasteGrant = nil }
        return accepted
    }

    func chooseAPK() {
        guard canChange else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "apk") ?? .data]
        panel.prompt = "选择安装包"
        if panel.runModal() == .OK, let url = panel.url { install(url) }
    }

    func install(_ url: URL) {
        guard canChange, let user = catalog?.user else { return }
        guard url.isFileURL, url.pathExtension.lowercased() == "apk" else {
            hasError = true
            message = "请选择单个 APK 文件"
            return
        }
        guard Self.confirmInstall([url], on: device, user: user), canChange, catalog?.user == user else { return }
        submit(.install(url), user: user, progress: "正在安装，请留意手机上的确认提示…", success: "已安装 \(url.lastPathComponent)")
    }

    static func confirmInstall(_ files: [URL], on device: ADBDevice, user: Int) -> Bool {
        let alert = NSAlert()
        let names = files.map(\.lastPathComponent).joined(separator: "、")
        alert.messageText = "安装「\(names)」？"
        alert.informativeText = "\(device.mirrorTitle) · \(device.serial) · Android 用户 \(user)\n只为此用户安装。覆盖同包名应用会同步更新其他用户和分身使用的版本，运行中的应用可能退出。请只安装可信来源的 APK。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "安装")
        return alert.runModal() == .alertSecondButtonReturn
    }

    func uninstall(_ app: AndroidApp) {
        guard canChange, let user = catalog?.user, app.canRemove, catalog?.isUnavailable(app) == false else { return }
        guard catalog?.requiresMuMuManager(app) == false else {
            configureProfile(for: app)
            return
        }
        let target = session.session(for: device, app: app)
        let action = app.space.badge == nil ? "卸载应用" : "删除分身"
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "\(action)「\(app.title)」？"
        let note = target == nil ? "" : "将先关闭此应用的投屏窗口。"
        alert.informativeText = "\(device.mirrorTitle) · \(device.serial) · Android 用户 \(app.space.user)\n\(app.packageName)\n\n\(note)仅移除该用户的应用及其本地数据，此操作无法撤销。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: target == nil ? action : "停止投屏并\(action)")
        alert.buttons.last?.hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn, canChange,
              session.session(for: device, app: app) === target else { return }
        submit(.uninstall(app), user: user, progress: "正在移除 \(app.title)…", success: "已移除 \(app.title)")
    }

    func configureProfile(for app: AndroidApp? = nil) {
        guard canChange, let catalog else { return }
        let alert = NSAlert()
        let target = "\(device.mirrorTitle) · \(device.serial) · 用户 \(catalog.user)"
        switch catalog.profile {
        case .muMu:
            alert.messageText = "打开 MuMu 应用分身"
            let selection = app.map { "选择「\($0.name)」" } ?? "选择应用"
            alert.informativeText = "\(target)\n\n请在 MuMu 的分身工具里\(selection)，创建或删除分身。完成后回到这里按 ⌘R 刷新，分别点击原应用和分身旁的「投屏」。"
            alert.addButton(withTitle: "取消")
            if session.canChooseApp(on: device), let manager = catalog.muMuCloner {
                alert.addButton(withTitle: "在 Mac 上操作")
                alert.addButton(withTitle: "仅在模拟器打开")
                let choice = alert.runModal()
                guard canChange else { return }
                if choice == .alertSecondButtonReturn {
                    launch(manager)
                    return
                }
                guard choice == .alertThirdButtonReturn else { return }
            } else {
                alert.addButton(withTitle: "在 MuMu 中打开")
                guard alert.runModal() == .alertSecondButtonReturn, canChange else { return }
            }
            submit(.openMuMuCloner, user: catalog.user, progress: "正在打开 MuMu 应用分身…",
                   success: "在 MuMu 中完成操作后，请按 ⌘R 刷新应用列表。")
        case .needsSetup:
            guard let helper = BundledHelper.current else {
                hasError = true
                message = "找不到 MetalCastHelper.apk，请检查应用资源"
                return
            }
            alert.messageText = "设置应用分身"
            alert.informativeText = "\(target)\n\n将安装并打开 MetalCast Helper。请在手机上确认创建工作资料，辅助程序将成为新工作资料的管理员。分身需要单独登录。移除工作资料将删除其中的所有数据。\n\n设置完成后，回到此窗口确认要创建的分身。"
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: "安装并打开辅助程序")
            guard alert.runModal() == .alertSecondButtonReturn, canChange else { return }
            pendingCopy = app
            submit(.setUpProfile(helper.apk), user: catalog.user, progress: "正在准备辅助程序…",
                   success: "请在手机上完成工作资料设置。完成后会自动检测，也可按 ⌘R 刷新。")
        case .ready(let space):
            guard let app else {
                alert.messageText = "分身空间已就绪"
                let installed = catalog.helperVersion
                let versionText = installed.map { "Helper 构建 \($0)" } ?? "无法确认 Helper 版本"
                alert.informativeText = "\(target)\n工作资料用户 \(space.user) · \(versionText)\n\n在个人应用右侧的「…」菜单中选择「创建分身」。删除单个分身不会移除工作资料。"
                if let helper = BundledHelper.current, let installed, helper.version > installed {
                    alert.informativeText += "\n\n可更新至构建 \(helper.version)。系统会校验签名，所有空间共用新版本，分身数据会保留。"
                    alert.addButton(withTitle: "稍后")
                    alert.addButton(withTitle: "更新辅助程序")
                    if alert.runModal() == .alertSecondButtonReturn, canChange {
                        submit(.updateHelper(helper.apk, target: space, version: helper.version), user: catalog.user,
                               progress: "正在更新辅助程序…", success: "辅助程序已更新")
                    }
                } else {
                    alert.runModal()
                }
                return
            }
            guard app.space == .personal(catalog.user), !app.isSystem, !app.isHelper, app.canLaunch,
                  !catalog.copyExists(for: app) else { return }
            alert.messageText = "创建「\(app.name)」分身？"
            alert.informativeText = "\(target)\n\(app.packageName)\n\n将现有应用安装到工作资料（用户 \(space.user)），不复制个人数据和登录状态。两个空间共用应用版本。"
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: "创建分身")
            guard alert.runModal() == .alertSecondButtonReturn, canChange else { return }
            pendingCopy = nil
            submit(.createCopy(app, target: space), user: catalog.user, progress: "正在创建分身…",
                   success: "已创建「\(app.name)」分身，可单独投屏并登录。")
        case .blocked(let reason), .unavailable(_, let reason):
            alert.messageText = "暂时无法创建分身"
            alert.informativeText = reason
            alert.runModal()
        }
    }

    func renameCopy(_ app: AndroidApp) {
        guard canChange, app.space.badge != nil else { return }
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        input.stringValue = session.copyAlias(for: app, on: device) ?? ""
        input.placeholderString = "留空恢复原名称"
        let alert = NSAlert()
        alert.messageText = "分身别名"
        alert.informativeText = "仅保存在这台 Mac 上，已打开的投屏窗口会同步更新。"
        alert.accessoryView = input
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = input
        guard alert.runModal() == .alertFirstButtonReturn, canChange else { return }
        let alias = String(input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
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
                    pasteGrant = nil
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
