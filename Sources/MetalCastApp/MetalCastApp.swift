import AppKit
import MetalCastCore
import MetalKit
import MetalCastMedia
import SwiftUI

@main
struct MetalCastApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var preferences = PreferencesNavigation.shared
    @Environment(\.openWindow) private var openWindow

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
        Window("MetalCast 设备", id: AppDelegate.dashboardWindowID) {
            DeviceLauncherView(isPopover: false)
                .environmentObject(preferences)
                .onAppear {
                    appDelegate.registerDashboardOpener { [openWindow] in
                        openWindow(id: AppDelegate.dashboardWindowID)
                    }
                    appDelegate.ensureRegularPolicy()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 382, height: 556)
        .windowResizability(.contentMinSize)

        Settings {
            PreferencesView(navigation: preferences, session: .shared, appearance: .shared)
                .onAppear {
                    appDelegate.ensureRegularPolicy()
                    NSApp.activate(ignoringOtherApps: true)
                }
        }
        .defaultSize(width: 974, height: 626)
        .windowResizability(.contentSize)

        MenuBarExtra {
            DeviceLauncherView(
                isPopover: true,
                onOpenMainWindow: {
                    appDelegate.registerDashboardOpener { [openWindow] in
                        openWindow(id: AppDelegate.dashboardWindowID)
                    }
                    appDelegate.openDashboard()
                },
                onDismissPopover: {
                    appDelegate.dismissMenuBarPopover()
                }
            )
            .environmentObject(preferences)
        } label: {
            MenuBarStatusLabel()
        }
        .menuBarExtraStyle(.window)
    }
}

private struct MenuBarStatusLabel: View {
    @ObservedObject private var session = SessionManager.shared
    @ObservedObject private var coordinator = DeviceWorkspaceCoordinator.shared

    var body: some View {
        let streamingCount = session.orderedSessions.filter(\.isStreaming).count
        let isRecording = session.orderedSessions.contains(where: \.isRecordingVideo)
        HStack(spacing: 3) {
            Image(systemName: isRecording ? "record.circle.fill" : (streamingCount > 0 ? "rectangle.on.rectangle.fill" : "rectangle.on.rectangle"))
            if !coordinator.openDeviceIDs.isEmpty {
                Text("\(coordinator.openDeviceIDs.count)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    static let dashboardWindowID = "dashboard"

    private var isCompletingTermination = false
    private var openDashboardHandler: (@MainActor () -> Void)?
    private var windowObservers: [NSObjectProtocol] = []
    private var pendingPolicySync: DispatchWorkItem?

    deinit {
        for observer in windowObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        AppAppearanceManager.shared.applyCurrentAppearance()
        applyDevelopmentAppIconIfNeeded()
        _ = FilePanelCoordinator.shared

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
                self.schedulePolicySync(excluding: window)
            }
        }
        windowObservers.append(closeObserver)
    }

    @MainActor
    func registerDashboardOpener(_ handler: @escaping @MainActor () -> Void) {
        openDashboardHandler = handler
        FilePanelCoordinator.shared.openWorkspaceFiles = { device in
            guard device.state == .device, device.transportId?.isEmpty == false else { return false }
            DeviceWorkspaceCoordinator.shared.openOrFocus(device: device, tab: .files, autoStart: false)
            return true
        }
        DeviceWorkspaceCoordinator.shared.hideLauncher = { [weak self] in
            self?.hideDashboard()
        }
        DeviceWorkspaceCoordinator.shared.showLauncher = { [weak self] in
            self?.openDashboard()
        }
    }

    @MainActor
    func hideDashboard() {
        findDashboardWindow()?.orderOut(nil)
    }

    @MainActor
    func dismissMenuBarPopover() {
        for window in NSApp.windows where window.isVisible {
            let className = NSStringFromClass(type(of: window))
            if className.contains("MenuBarExtra") || className.contains("StatusBarWindow") {
                window.performClose(nil)
            }
        }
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
    func openDashboard() {
        ensureRegularPolicy()
        if let openDashboardHandler {
            openDashboardHandler()
        } else if let dashboard = findDashboardWindow() {
            if dashboard.isMiniaturized {
                dashboard.deminiaturize(nil)
            }
            dashboard.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)

        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let dashboard = self.findDashboardWindow() {
                    if dashboard.isMiniaturized {
                        dashboard.deminiaturize(nil)
                    }
                    dashboard.makeKeyAndOrderFront(nil)
                }
                NSApp.activate(ignoringOtherApps: true)
            }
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
    private func findDashboardWindow() -> NSWindow? {
        if let matchedByID = NSApp.windows.first(where: { $0.identifier?.rawValue == Self.dashboardWindowID }) {
            return matchedByID
        }
        return NSApp.windows.first { window in
            isUserWindow(window)
                && !(window.windowController is DeviceWorkspaceWindowController)
                && window.title == "MetalCast 设备"
        }
    }

    @MainActor
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if flag {
            ensureRegularPolicy()
            return true
        }

        if let miniaturized = NSApp.windows.first(where: { isUserWindow($0) && $0.isMiniaturized }) {
            ensureRegularPolicy()
            miniaturized.deminiaturize(nil)
            miniaturized.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return false
        }

        openDashboard()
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
            let alert = NSAlert()
            alert.messageText = "正在安装或卸载应用"
            alert.informativeText = "请等手机返回操作结果后再退出 MetalCast。"
            alert.runModal()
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

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "存在进行中的手机文件操作"
        alert.informativeText = "当前有活跃传输或正在提交的文件操作。退出将取消未开始的传输，并在 5 秒内尝试清理临时文件与保存清理账本。确认退出 MetalCast？"
        alert.addButton(withTitle: "继续等待")
        alert.addButton(withTitle: "确认退出")

        guard alert.runModal() == .alertSecondButtonReturn else {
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

/// SwiftUI Settings scene entry point shared by the sidebar, device settings and menu bar.
struct PreferencesLink<Label: View>: View {
    @ViewBuilder let label: () -> Label

    var body: some View {
        if #available(macOS 14, *) {
            SettingsLink(label: label)
        } else {
            Button {
                NSApp.setActivationPolicy(.regular)
                NSApp.activate(ignoringOtherApps: true)
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            } label: { label() }
        }
    }
}
