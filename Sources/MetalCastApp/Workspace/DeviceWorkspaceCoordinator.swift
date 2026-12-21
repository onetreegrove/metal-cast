import AppKit
import CoreVideo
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
    private let snapshots: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 12
        cache.totalCostLimit = 16 * 1024 * 1024
        return cache
    }()
    private var snapshotRequests: [String: UUID] = [:]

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
        snapshots.object(forKey: serial as NSString)
    }

    func storePreview(_ frame: CVPixelBuffer, for serial: String, state: DeviceWorkspaceState) {
        let token = UUID()
        snapshotRequests[serial] = token
        nonisolated(unsafe) let buffer = frame
        WorkspaceImages.queue.async { [weak self, weak state] in
            let cg = WorkspaceImages.image(buffer, maxDimension: 640)
            DispatchQueue.main.async {
                guard let self, self.snapshotRequests[serial] == token else { return }
                self.snapshotRequests[serial] = nil
                guard let cg else { return }
                let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                self.snapshots.setObject(image, forKey: serial as NSString, cost: cg.bytesPerRow * cg.height)
                state?.lastFrameSnapshot = image
                for controller in self.controllers.values where controller.state.device.serial == serial {
                    controller.state.lastFrameSnapshot = image
                }
            }
        }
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
            _ = controller.switchTab(tab, expandIfCollapsed: true)
        }

        controller.showAndFocus()

        if isNew {
            hideLauncher?()
        }

        if autoStart, session.session(for: device) == nil {
            session.startOrFocus(device: device)
        } else if let active = session.session(for: device), active.isCurrent {
            controller.bind(session: active)
        }
    }

    /// Ensures a workspace exists for a session initiated directly from `SessionManager`.
    func ensureWorkspace(for device: ADBDevice, session: SessionManager,
                         presentWindow: Bool) -> DeviceWorkspaceWindowController? {
        guard device.state == .device else { return nil }
        if !presentWindow {
            // Headless diagnostics own their controller. Never register or present it.
            return DeviceWorkspaceWindowController(device: device, session: session, coordinator: self)
        }
        if let existing = controllers[device.id] { return existing }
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
