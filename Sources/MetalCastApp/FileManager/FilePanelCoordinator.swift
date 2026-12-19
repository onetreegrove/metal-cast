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
        if let existing = models[device.id] { return existing }
        let model = FileManagerViewModel(device: device)
        models[device.id] = model
        return model
    }

    func discardDisconnectedDevices(_ devices: [ADBDevice]) {
        let online = Set(devices.filter { $0.state == .device }.map(\.id))
        models = models.filter { online.contains($0.key) || $0.value.hasActiveOrCommittingWork }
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
