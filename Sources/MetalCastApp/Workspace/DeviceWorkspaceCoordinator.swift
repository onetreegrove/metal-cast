import AppKit
import MetalCastCore
import SwiftUI

public enum DeviceInspectorTab: String, CaseIterable, Identifiable, Hashable {
    case control
    case tasks
    case apps
    case files
    case settings

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .control: return "控制"
        case .tasks: return "任务"
        case .apps: return "应用"
        case .files: return "文件"
        case .settings: return "设置"
        }
    }
}

/// Manages one integrated workspace window per connected Android device.
/// Opening a workspace collapses the compact launcher window into the menu bar popover;
/// closing the last workspace optionally brings the launcher back.
@MainActor
public final class DeviceWorkspaceCoordinator: ObservableObject {
    public static let shared = DeviceWorkspaceCoordinator()

    @Published private(set) var openDeviceIDs: [ADBDevice.ID] = []
    private var controllers: [ADBDevice.ID: DeviceWorkspaceWindowController] = [:]
    private var snapshotsBySerial: [String: NSImage] = [:]

    var hideLauncher: (() -> Void)?
    var showLauncher: (() -> Void)?

    var hasOpenWindows: Bool { !controllers.isEmpty }

    var openControllers: [DeviceWorkspaceWindowController] {
        openDeviceIDs.compactMap { controllers[$0] }
    }

    func controller(for device: ADBDevice) -> DeviceWorkspaceWindowController? {
        controllers[device.id]
    }

    func isOpen(device: ADBDevice) -> Bool {
        controllers[device.id] != nil
    }

    func lastFrameSnapshot(for serial: String) -> NSImage? {
        snapshotsBySerial[serial]
    }

    func storeLastFrameSnapshot(_ image: NSImage, for serial: String) {
        snapshotsBySerial[serial] = image
    }

    func openOrFocus(
        device: ADBDevice,
        tab: DeviceInspectorTab? = nil,
        autoStart: Bool = false
    ) {
        let session = SessionManager.shared
        guard device.state == .device else { return }
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }

        let isNew: Bool
        let controller: DeviceWorkspaceWindowController
        if let existing = controllers[device.id] {
            controller = existing
            isNew = false
        } else {
            let existingFrames = openControllers.compactMap { $0.window?.frame }
            let created = DeviceWorkspaceWindowController(
                device: device,
                session: session,
                coordinator: self
            )
            created.onDidClose = { [weak self] closedID in
                self?.handleClosed(deviceID: closedID)
            }
            controllers[device.id] = created
            openDeviceIDs.append(device.id)
            created.avoidOverlap(with: existingFrames)
            controller = created
            isNew = true
        }

        if let tab {
            controller.state.activeTab = tab
            if controller.state.isInspectorCollapsed {
                controller.setInspectorCollapsed(false)
            }
        }

        controller.showAndFocus()

        if isNew {
            hideLauncher?()
        }

        if autoStart, session.session(for: device) == nil {
            session.startOrFocus(device: device)
        } else if let active = session.session(for: device) {
            controller.bind(session: active)
        }
    }

    /// Ensures a workspace exists for a session initiated directly from `SessionManager`.
    func ensureWorkspace(for device: ADBDevice) -> DeviceWorkspaceWindowController? {
        guard device.state == .device else { return nil }
        if let existing = controllers[device.id] {
            return existing
        }
        let session = SessionManager.shared
        let existingFrames = openControllers.compactMap { $0.window?.frame }
        let created = DeviceWorkspaceWindowController(
            device: device,
            session: session,
            coordinator: self
        )
        created.onDidClose = { [weak self] closedID in
            self?.handleClosed(deviceID: closedID)
        }
        controllers[device.id] = created
        openDeviceIDs.append(device.id)
        created.avoidOverlap(with: existingFrames)
        created.showAndFocus()
        hideLauncher?()
        return created
    }

    func focus(device: ADBDevice) {
        controllers[device.id]?.showAndFocus()
    }

    func closeAll() {
        for controller in Array(controllers.values) {
            controller.forceClose()
        }
    }

    func syncConnectedDevices(_ devices: [ADBDevice]) {
        let onlineMap = Dictionary(uniqueKeysWithValues: devices.filter { $0.state == .device }.map { ($0.id, $0) })
        for (id, controller) in Array(controllers) {
            if let fresh = onlineMap[id] {
                controller.updateDevice(fresh)
            } else {
                controller.markDisconnected()
            }
        }
    }

    private func handleClosed(deviceID: ADBDevice.ID) {
        controllers.removeValue(forKey: deviceID)
        openDeviceIDs.removeAll { $0 == deviceID }
        if controllers.isEmpty && SessionManager.shared.returnToLauncherOnLastClose {
            showLauncher?()
        }
    }
}
