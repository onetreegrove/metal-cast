import AppKit
import MetalCastCore
import MetalKit
import MetalCastMedia
import SwiftUI

@main
struct MetalCastApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    init() {
        // Exercise the packaged renderer without opening a window or starting ADB.
        if CommandLine.arguments.contains("--check-renderer") {
            guard MTLCreateSystemDefaultDevice() != nil else { exit(77) }
            let view = MTKView(frame: CGRect(x: 0, y: 0, width: 64, height: 64))
            guard MetalRenderer(metalView: view) != nil else { exit(1) }
            print("Metal renderer ready")
            exit(0)
        }
    }

    var body: some Scene {
        MenuBarExtra {
            DeviceLauncherView(popover: appDelegate.controlCenter, openDeviceWindow: appDelegate.openDeviceWindow)
        } label: {
            MenuBarStatusLabel()
        }
        .menuBarExtraStyle(.window)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("关于 MetalCast") { PreferencesWindow.show(.about) }
                Button("检查更新…") { PreferencesWindow.checkForUpdates() }
            }
            CommandGroup(replacing: .appSettings) {
                Button("偏好设置…") { PreferencesWindow.show() }
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}

private struct MenuBarStatusLabel: View {
    @ObservedObject private var session = SessionManager.shared
    @ObservedObject private var coordinator = DeviceWorkspaceCoordinator.shared
    @ObservedObject private var updates = AppUpdateModel.shared

    var body: some View {
        let streamingCount = session.orderedSessions.filter(\.isStreaming).count
        let isRecording = session.orderedSessions.contains(where: \.isRecordingVideo)
        HStack(spacing: 3) {
            Image(systemName: isRecording ? "record.circle.fill" : (streamingCount > 0 ? "rectangle.on.rectangle.fill" : "rectangle.on.rectangle"))
            if !coordinator.openDeviceIDs.isEmpty {
                Text("\(coordinator.openDeviceIDs.count)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
            }
            if let release = updates.reminder {
                Image(systemName: "arrow.up.circle.fill")
                    .accessibilityLabel("有新版本 v\(release.version.rawValue)")
            }
        }
    }
}

/// These windows draw their own title bar. Never put a native title bar above their content.
class DialogWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    init(resizable: Bool = false) {
        let style: NSWindow.StyleMask = resizable ? [.resizable, .closable, .miniaturizable] : .borderless
        super.init(contentRect: .zero, styleMask: style, backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isRestorable = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        acceptsMouseMovedEvents = true
        isMovableByWindowBackground = true
    }

    func install<Content: View>(_ content: Content, size: NSSize? = nil) {
        let shape = RoundedRectangle(cornerRadius: MCRadius.dialog, style: .continuous)
        let framed = content
            .clipShape(shape)
            .overlay(shape.strokeBorder(MCTheme.border, lineWidth: 1))
        let host = NSHostingView(rootView: framed)
        if let size {
            host.sizingOptions = []
            setContentSize(size)
        }
        contentView = host
        if size == nil { setContentSize(host.fittingSize) }
    }

    override func performClose(_ sender: Any?) {
        guard attachedSheet == nil, delegate?.windowShouldClose?(self) != false else { return }
        close()
    }
}

final class DeviceDialogWindow: DialogWindow {
    let actions = DeviceWindowActions()
    private var isConfigured = false

    func configure(for destination: DeviceLauncherView.Destination, session: SessionManager,
                   onManageDevice: @escaping (ADBDevice) -> Void) {
        // A targeted entry may have been edited to point to another phone.
        if isConfigured {
            guard case .add(.some) = destination, actions.progress == nil else { return }
            actions.help = .hidden
        }
        isConfigured = true
        let dismiss: () -> Void = { [weak self] in self?.close() }
        switch destination {
        case .add(let target):
            title = "添加设备"
            let content = AddDeviceSheet(session: session, actions: actions, target: target,
                                         dismiss: dismiss, onManageDevice: onManageDevice)
                .task {
                    if target == nil { await session.scanWirelessDevices() }
                }
            install(content, size: AddDeviceSheet.windowSize)
        case .details(let device):
            title = "设备详情"
            let content = DeviceDetailsSheet(session: session, actions: actions, device: device,
                                             dismiss: dismiss, onManageDevice: onManageDevice)
            install(content)
        }
    }

    override func resignKey() {
        actions.help = .hidden
        super.resignKey()
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53, actions.help != .hidden {
            actions.help = .hidden
            return
        }
        super.sendEvent(event)
    }

    override func close() {
        actions.close()
        super.close()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor let controlCenter = MenuBarPopover()
    private var isCompletingTermination = false
    private var deviceWindows: [String: DeviceDialogWindow] = [:]
    private var windowObservers: [NSObjectProtocol] = []
    private var pendingPolicySync: DispatchWorkItem?

    deinit {
        for observer in windowObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(SessionManager.shared.keepMenuBarResident ? .accessory : .regular)
        AppAppearanceManager.shared.applyCurrentAppearance()
        applyDevelopmentAppIconIfNeeded()
        if ProcessInfo.processInfo.environment["METALCAST_OFFLINE_TESTS"] != "1" {
            AppUpdateModel.shared.start()
        }
        FilePanelCoordinator.shared.openWorkspaceFiles = { device in
            guard device.state == .device, device.transportId?.isEmpty == false else { return false }
            DeviceWorkspaceCoordinator.shared.openOrFocus(device: device, tab: .files, autoStart: false)
            return true
        }
        Task { await SessionManager.shared.startDeviceTrackingIfNeeded() }

        for name in [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didBecomeMainNotification,
            NSWindow.didDeminiaturizeNotification,
        ] {
            let observer = NotificationCenter.default.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                MainActor.assumeIsolated {
                    guard let self,
                          let window = notification.object as? NSWindow,
                          self.isUserWindow(window) else { return }
                    self.ensureRegularPolicy()
                }
            }
            windowObservers.append(observer)
        }

        let closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self,
                      let window = notification.object as? NSWindow,
                      self.isUserWindow(window) else { return }
                self.deviceWindows = self.deviceWindows.filter { $0.value !== window }
                self.schedulePolicySync(excluding: window)
            }
        }
        windowObservers.append(closeObserver)

        if CommandLine.arguments.contains("--preferences") {
            DispatchQueue.main.async { PreferencesWindow.show(.general) }
        } else {
            controlCenter.show()
        }
    }

    // MenuBarExtra is transient. Device windows must have no parent or sheet relationship to it.
    @MainActor
    func openDeviceWindow(_ destination: DeviceLauncherView.Destination) {
        ensureRegularPolicy()
        let existing = deviceWindows[destination.id]
        let window = existing ?? DeviceDialogWindow()
        window.configure(for: destination, session: .shared) { device in
            DeviceWorkspaceCoordinator.shared.openOrFocus(device: device, autoStart: true)
        }
        if existing == nil {
            window.center()
            deviceWindows[destination.id] = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    @MainActor
    func ensureRegularPolicy() {
        pendingPolicySync?.cancel()
        pendingPolicySync = nil
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
    }

    @MainActor
    func schedulePolicySync(excluding closingWindow: NSWindow? = nil) {
        pendingPolicySync?.cancel()
        let workItem = DispatchWorkItem { [weak self, weak closingWindow] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pendingPolicySync = nil
                guard !self.isCompletingTermination, NSApp.modalWindow == nil else { return }
                let keepResident = SessionManager.shared.keepMenuBarResident
                let targetPolicy: NSApplication.ActivationPolicy = (self.hasOpenUserWindow(excluding: closingWindow) || !keepResident) ? .regular : .accessory
                if NSApp.activationPolicy() != targetPolicy {
                    NSApp.setActivationPolicy(targetPolicy)
                }
            }
        }
        pendingPolicySync = workItem
        DispatchQueue.main.async(execute: workItem)
    }

    @MainActor
    private func isUserWindow(_ window: NSWindow) -> Bool {
        if window.windowController is DeviceWorkspaceWindowController {
            return true
        }
        if window is NSPanel || window.sheetParent != nil || !window.canBecomeMain || window.level != .normal {
            return false
        }
        let className = NSStringFromClass(type(of: window))
        if className.contains("StatusBar") || className.contains("Menu") {
            return false
        }
        return true
    }

    @MainActor
    private func hasOpenUserWindow(excluding excluded: NSWindow? = nil) -> Bool {
        NSApp.windows.contains { window in
            window !== excluded && isUserWindow(window) && (window.isVisible || window.isMiniaturized)
        }
    }

    @MainActor
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag, let miniaturized = sender.windows.first(where: { isUserWindow($0) && $0.isMiniaturized }) {
            ensureRegularPolicy()
            miniaturized.deminiaturize(nil)
            miniaturized.makeKeyAndOrderFront(nil)
        }
        controlCenter.show()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Keep running in background / menubar even if all windows are closed
        false
    }

    @MainActor
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isCompletingTermination else { return .terminateNow }

        if !SessionManager.shared.packageOperations.isEmpty {
            MCAlert.info(
                title: "正在安装或卸载应用",
                message: "请等手机返回操作结果后再退出 MetalCast。"
            )
            return .terminateCancel
        }
        if !FilePanelCoordinator.shared.hasActiveWork {
            if !SessionManager.shared.sessions.isEmpty || SessionManager.shared.hasPendingRecordings {
                isCompletingTermination = true
                Task { @MainActor in
                    await SessionManager.shared.stopAllAndAwaitCleanup(timeout: 2.0)
                    NSApp.reply(toApplicationShouldTerminate: true)
                }
                return .terminateLater
            }
            return .terminateNow
        }

        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate(ignoringOtherApps: true)

        guard MCAlert.confirm(
            title: "存在进行中的手机文件操作",
            message: "当前有活跃传输或正在提交的文件操作。退出将取消未开始的传输，并在 5 秒内尝试清理临时文件与保存清理账本。确认退出 MetalCast？",
            confirmTitle: "确认退出",
            cancelTitle: "继续等待",
            destructive: true
        ) else {
            schedulePolicySync()
            return .terminateCancel
        }

        isCompletingTermination = true
        Task { @MainActor in
            await SessionManager.shared.stopAllAndAwaitCleanup(timeout: 2.0)
            await ADBFileService.shared.prepareForAppTermination(timeout: 5.0)
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func applyDevelopmentAppIconIfNeeded() {
        guard Bundle.main.bundleURL.pathExtension != "app" else { return }

        let candidates: [String?] = [
            Bundle.main.resourcePath.map { "\($0)/AppIcon.icns" },
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("Resources/AppIcon.icns").path,
            URL(fileURLWithPath: #file)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Resources/AppIcon.icns").path,
        ]

        for path in candidates.compactMap({ $0 }) {
            if FileManager.default.fileExists(atPath: path),
               let icon = NSImage(contentsOfFile: path) {
                NSApp.applicationIconImage = icon
                return
            }
        }
    }
}
