import AppKit
import MetalCastCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class AppManagerWindowCoordinator: ObservableObject {
    static let shared = AppManagerWindowCoordinator()
    @Published private var windows: [String: AppManagerWindowController] = [:]

    var openDevices: [ADBDevice] {
        windows.values.map { $0.model.device }.sorted { $0.mirrorTitle < $1.mirrorTitle }
    }

    func refreshAfterInstall(on device: ADBDevice) {
        guard let model = windows[device.serial]?.model, model.device.id == device.id, model.isConnected else { return }
        model.cancelLoading()
        model.refresh()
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
            let model = AppManagerModel(device: device, session: session)
            let controller = AppManagerWindowController(model: model)
            controller.didClose = { [weak self, weak controller] in
                guard self?.windows[device.serial] === controller else { return }
                self?.windows[device.serial] = nil
            }
            windows[device.serial] = controller
            model.refresh(force: false)
        }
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
        model.cancelLoading()
        didClose?()
    }
}

@MainActor
final class AppManagerModel: ObservableObject {
    let device: ADBDevice
    let session: SessionManager
    private let generation: UInt64?
    private var loadTask: Task<Void, Never>?
    @Published private(set) var catalog: AndroidAppCatalog?
    @Published private(set) var loading = false
    @Published private(set) var mutatingPackage = false
    @Published private(set) var message = ""
    @Published private(set) var hasError = false
    @Published var allowPaste = false

    init(device: ADBDevice, session: SessionManager) {
        self.device = device
        self.session = session
        self.generation = session.generation
    }

    var isConnected: Bool { session.generation == generation && session.canManageApps(on: device) }
    var busy: Bool { loading || mutatingPackage }
    var canChange: Bool { isConnected && !busy && !session.packageOperations.contains(device.id) && catalog != nil }

    func cancelLoading() {
        loadTask?.cancel()
        loadTask = nil
        loading = false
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
                catalog = list
            } catch {
                guard !Task.isCancelled else { return }
                catalog = nil
                hasError = true
                message = success + " " + error.localizedDescription
            }
        }
    }

    func launch(_ app: AndroidApp) {
        guard canChange, app.canLaunch, session.canChooseApp(on: device) else { return }
        session.startOrFocus(device: device, projection: AppProjection(app: app, allowClipboardPaste: allowPaste))
        allowPaste = false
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
        let alert = NSAlert()
        alert.messageText = "安装「\(url.lastPathComponent)」？"
        alert.informativeText = "\(device.mirrorTitle) · \(device.serial) · Android 用户 \(user)\n如果已安装同包名应用，将尝试保留数据覆盖安装，运行中的应用可能会退出。请只安装可信来源的 APK。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "安装")
        guard alert.runModal() == .alertSecondButtonReturn, canChange else { return }
        submit(.install(url), user: user, progress: "正在安装，请留意手机上的确认提示…", success: "已安装 \(url.lastPathComponent)")
    }

    func uninstall(_ app: AndroidApp) {
        guard canChange, let user = catalog?.user, !app.isSystem else { return }
        let target = session.session(for: device, app: app)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "卸载「\(app.name)」？"
        let note = target == nil ? "" : "将先关闭此应用的投屏窗口。"
        alert.informativeText = "\(device.mirrorTitle) · \(device.serial) · Android 用户 \(user)\n\(app.id)\n\n\(note)将移除该用户的应用及其本地数据，此操作无法撤销。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: target == nil ? "卸载" : "停止投屏并卸载")
        alert.buttons.last?.hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn, canChange,
              session.session(for: device, app: app) === target else { return }
        submit(.uninstall(app), user: user, progress: "正在卸载 \(app.name)…", success: "已卸载 \(app.name)")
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
                catalog = nil
                refresh(success: success)
            } catch {
                mutatingPackage = false
                message = error.localizedDescription
                hasError = true
            }
        }
    }
}
