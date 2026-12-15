import AppKit
import MetalCastCore

@MainActor
public final class FileManagerWindowCoordinator: ObservableObject {
    public static let shared = FileManagerWindowCoordinator()

    @Published public private(set) var openWindowKeys: Set<String> = []
    public private(set) var activeServiceTaskIds: Set<UUID> = []

    private var controllers: [String: FileManagerWindowController] = [:]
    private var observerTask: Task<Void, Never>?

    private init() {
        observerTask = Task { [weak self] in
            let stream = await ADBFileService.shared.events
            for await event in stream {
                guard let self, !Task.isCancelled else { break }
                if case .taskUpdated(let snap) = event {
                    if [.queued, .transferring, .committing].contains(snap.state) {
                        self.activeServiceTaskIds.insert(snap.id)
                    } else {
                        self.activeServiceTaskIds.remove(snap.id)
                    }
                }
            }
        }
    }

    deinit {
        observerTask?.cancel()
    }

    public func isWindowOpen(for device: ADBDevice) -> Bool {
        if openWindowKeys.contains(device.fileWindowKey) {
            return true
        }
        return controllers.values.contains { $0.viewModel.boundDevice.serial == device.serial }
    }

    public var hasActiveWork: Bool {
        !activeServiceTaskIds.isEmpty || controllers.values.contains { $0.viewModel.hasActiveOrCommittingWork }
    }

    public var openWindowDescriptors: [(key: String, title: String)] {
        controllers
            .map { (key: $0.key, title: $0.value.viewModel.windowTitle) }
            .sorted {
                if $0.title != $1.title {
                    return $0.title < $1.title
                }
                return $0.key < $1.key
            }
    }

    public func focusWindow(forKey key: String) {
        guard let controller = controllers[key], controller.window != nil else { return }
        focusController(controller)
    }

    private func focusController(_ controller: FileManagerWindowController) {
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        if let window = controller.window, window.isMiniaturized {
            window.deminiaturize(nil)
        }
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    public func openOrFocus(device: ADBDevice) {
        guard let model = focusOrCreate(device: device) else { return }
        Task { await model.openIfNeeded() }
    }

    public func uploadDroppedFiles(_ urls: [URL], to device: ADBDevice, canContinue: @escaping () -> Bool) async {
        guard canContinue(), let model = focusOrCreate(device: device) else { return }
        await model.openIfNeeded()
        guard canContinue(), model.boundDevice.id == device.id else { return }
        await model.uploadToDownloads(urls, canContinue: canContinue)
    }

    private func focusOrCreate(device: ADBDevice) -> FileManagerViewModel? {
        guard device.state == .device, device.transportId != nil else { return nil }
        let key = device.fileWindowKey

        // The same serial can reconnect with a new transport ID. A reused
        // transport ID must never cause a different serial's window to open.
        if let existing = controllers[key] ?? controllers.values.first(where: { $0.viewModel.boundDevice.serial == device.serial }) {
            existing.viewModel.updateReboundDevice(device)
            focusController(existing)
            return existing.viewModel
        }

        let viewModel = FileManagerViewModel(device: device, bindingKey: key, fileService: .shared)
        viewModel.onBindingKeyChanged = { [weak self] oldKey, newKey in
            self?.rebindWindowKey(from: oldKey, to: newKey)
        }
        let controller = FileManagerWindowController(viewModel: viewModel) { [weak self] closedKey in
            self?.controllers.removeValue(forKey: closedKey)
            self?.openWindowKeys.remove(closedKey)
        }
        controllers[key] = controller
        openWindowKeys.insert(key)

        focusController(controller)

        return viewModel
    }

    private func rebindWindowKey(from oldKey: String, to newKey: String) {
        guard oldKey != newKey, let controller = controllers.removeValue(forKey: oldKey) else { return }
        openWindowKeys.remove(oldKey)
        controllers[newKey] = controller
        openWindowKeys.insert(newKey)
    }
}
