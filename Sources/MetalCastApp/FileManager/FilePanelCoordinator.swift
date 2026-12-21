import AppKit
import MetalCastCore

@MainActor
public final class FilePanelCoordinator: ObservableObject {
    public static let shared = FilePanelCoordinator()

    var openWorkspaceFiles: ((ADBDevice) -> Bool)?
    private var activeServiceTaskIds: Set<UUID> = []

    // Keep transfers, selections and pending confirmations alive across tab and device changes.
    private var models: [ADBDevice.ID: FileManagerViewModel] = [:]
    private var observerTask: Task<Void, Never>?

    init() {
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

    var hasActiveWork: Bool {
        !activeServiceTaskIds.isEmpty || models.values.contains { $0.hasActiveOrCommittingWork }
    }

    func model(for device: ADBDevice) -> FileManagerViewModel {
        if let existing = models[device.id] {
            existing.onIdle = nil
            return existing
        }
        let model = FileManagerViewModel(device: device)
        models[device.id] = model
        return model
    }

    func existingModel(for device: ADBDevice) -> FileManagerViewModel? { models[device.id] }

    func releaseModel(for device: ADBDevice) {
        let id = device.id
        guard let model = models[id] else { return }
        if model.hasActiveOrCommittingWork {
            model.onIdle = { [weak self, weak model] in
                guard let self, let model, self.models[id] === model else { return }
                self.models[id] = nil
            }
        } else {
            models[id] = nil
        }
    }

    func discardDisconnectedDevices(_ devices: [ADBDevice]) {
        let online = Set(devices.filter { $0.state == .device }.map(\.id))
        for device in models.values.map(\.boundDevice) where !online.contains(device.id) {
            releaseModel(for: device)
        }
    }

    func openOrFocus(device: ADBDevice) {
        guard device.state == .device, device.transportId?.isEmpty == false else { return }
        _ = openWorkspaceFiles?(device)
    }

    func uploadDroppedFiles(_ urls: [URL], to device: ADBDevice, canContinue: @escaping () -> Bool) async {
        guard canContinue(), device.state == .device, device.transportId?.isEmpty == false else { return }
        let model = model(for: device)
        openOrFocus(device: device)
        await model.openIfNeeded()
        guard canContinue() else { return }
        await model.uploadToDownloads(urls, canContinue: canContinue)
    }
}
