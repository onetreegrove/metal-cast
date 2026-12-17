import AppKit
import Combine
import CoreTransferable
import MetalCastCore
import UniformTypeIdentifiers

struct DesktopAppDrag: Transferable, Codable {
    let desktop: UUID
    let appID: String

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .json).visibility(.ownProcess)
    }
}

enum DesktopPanel { case launcher, overview, controls, notifications }
enum DesktopBackdrop: String, CaseIterable {
    case coast = "晴湾", dusk = "暮色", night = "深海"
}

/// Front to back. Geometry lives in the existing per-app, per-orientation preferences.
struct DesktopSessionWindow: Codable, Equatable {
    let appID: String
    let minimized: Bool
}

private struct DesktopSessionSnapshot: Codable {
    let frame: CGRect?
    let windows: [DesktopSessionWindow]
}

/// Each desktop gets its own transient event history.
@MainActor
final class DesktopWorkspace: ObservableObject {
    struct Event: Identifiable {
        let id = UUID()
        let date = Date()
        let title: String
        let detail: String
        let symbol: String
        var unread: Bool
    }

    let root: MirrorSession
    let owner: SessionManager
    let user: Int
    private let defaults: UserDefaults
    private let prefix: String
    private var observers = Set<AnyCancellable>()
    @Published private(set) var pinned: [String] {
        didSet { defaults.set(pinned, forKey: prefix + "pinned") }
    }
    @Published var backdrop: DesktopBackdrop {
        didSet { defaults.set(backdrop.rawValue, forKey: prefix + "backdrop") }
    }
    @Published var magnify: Bool {
        didSet { defaults.set(magnify, forKey: prefix + "magnify") }
    }
    @Published var showIcons: Bool {
        didSet { defaults.set(showIcons, forKey: prefix + "icons") }
    }
    @Published var quiet: Bool {
        didSet { defaults.set(quiet, forKey: prefix + "quiet") }
    }
    @Published var reopenWindows: Bool {
        didSet {
            defaults.set(reopenWindows, forKey: prefix + "reopenWindows")
            if !reopenWindows {
                pendingWindows.removeAll()
                defaults.removeObject(forKey: prefix + "session")
            }
        }
    }
    @Published private(set) var isRestoring = false
    private(set) var pendingWindows: [DesktopSessionWindow] = []
    private var savedDesktopFrame: CGRect?
    @Published private(set) var events: [Event] = []
    @Published private(set) var badges: [String: Int] = [:]
    @Published var phoneBadges = false {
        didSet {
            if !phoneBadges { badges = [:] }
        }
    }
    @Published private(set) var panel: DesktopPanel?
    var controller: MirrorWindowController? { root.mirrorWindowController }
    var unread: Bool { !quiet && (events.contains(where: \.unread) || !badges.isEmpty) }

    init(root: MirrorSession, owner: SessionManager, user: Int) {
        self.root = root
        self.owner = owner
        self.user = user
        let defaults = owner.preferences.defaults
        let prefix = "desktop.\(root.device.serial).user\(user)."
        self.defaults = defaults
        self.prefix = prefix
        pinned = defaults.stringArray(forKey: prefix + "pinned") ?? []
        backdrop = DesktopBackdrop(rawValue: defaults.string(forKey: prefix + "backdrop") ?? "") ?? .coast
        magnify = defaults.object(forKey: prefix + "magnify") as? Bool ?? true
        showIcons = defaults.object(forKey: prefix + "icons") as? Bool ?? true
        quiet = defaults.bool(forKey: prefix + "quiet")
        reopenWindows = defaults.object(forKey: prefix + "reopenWindows") as? Bool ?? true
        if reopenWindows, let data = defaults.data(forKey: prefix + "session"),
           let session = try? JSONDecoder().decode(DesktopSessionSnapshot.self, from: data) {
            var seen = Set<String>()
            pendingWindows = session.windows.filter { seen.insert($0.appID).inserted }
            savedDesktopFrame = session.frame
        }
        // Both the active pane and the shared catalog can change outside the desktop.
        root.objectWillChange.merge(with: owner.objectWillChange)
            .sink { [weak self] in self?.objectWillChange.send() }.store(in: &observers)
        record("远程桌面已连接", root.device.mirrorTitle, symbol: "desktopcomputer", notify: false)
    }

    func record(_ title: String, _ detail: String, symbol: String, notify: Bool = true) {
        events.insert(Event(title: title, detail: detail, symbol: symbol,
                            unread: notify && !quiet && panel != .notifications), at: 0)
        if events.count > 40 { events.removeLast() }
    }

    func clear(_ id: UUID? = nil) {
        events.removeAll { id == nil || $0.id == id }
    }

    func toggle(_ next: DesktopPanel) {
        guard root.isCurrent, root.isStreaming else { return }
        if panel == next { dismiss(); return }
        if next == .notifications {
            events = events.map { var event = $0; event.unread = false; return event }
        }
        panel = next
        controller?.displayPanel(next, workspace: self)
    }

    func dismiss() {
        guard panel != nil else { return }
        panel = nil
        controller?.displayPanel(nil, workspace: self)
    }

    func windowShape(for app: AndroidApp) -> DesktopWindowShape {
        guard app.space == .personal(user),
              let raw = defaults.string(forKey: prefix + "shape." + app.id) else { return .automatic }
        return DesktopWindowShape(rawValue: raw) ?? .automatic
    }

    func setWindowShape(_ shape: DesktopWindowShape, for app: AndroidApp) {
        guard app.space == .personal(user), shape != windowShape(for: app) else { return }
        objectWillChange.send()
        let key = prefix + "shape." + app.id
        if shape == .automatic { defaults.removeObject(forKey: key) }
        else { defaults.set(shape.rawValue, forKey: key) }
        if let pane = pane(for: app) { root.canvas?.changeShape(shape, for: pane) }
    }

    private func placementKey(for app: AndroidApp, aspect: CGFloat?) -> String {
        let layout = aspect.map { $0 < 1 ? "portrait" : "landscape" } ?? "free"
        return prefix + "placement." + layout + "." + app.id
    }

    func windowPlacement(for app: AndroidApp, aspect: CGFloat?) -> DesktopWindowPlacement? {
        guard app.space == .personal(user),
              let data = defaults.data(forKey: placementKey(for: app, aspect: aspect)),
              let placement = try? JSONDecoder().decode(DesktopWindowPlacement.self, from: data),
              placement.isValid else { return nil }
        return placement
    }

    func savePlacement(_ placement: DesktopWindowPlacement, for app: AndroidApp, aspect: CGFloat?) {
        guard app.space == .personal(user), placement.isValid,
              let data = try? JSONEncoder().encode(placement) else { return }
        defaults.set(data, forKey: placementKey(for: app, aspect: aspect))
    }

    func pin(_ app: AndroidApp) {
        guard app.space == .personal(user), app.canLaunch else { return }
        if pinned.contains(app.id) { pinned.removeAll { $0 == app.id } }
        else { pinned.append(app.id) }
    }

    func drag(_ app: AndroidApp) -> DesktopAppDrag {
        DesktopAppDrag(desktop: root.id, appID: app.id)
    }

    /// Only resolve a drop against this desktop's current personal app catalog.
    func drop(_ item: DesktopAppDrag?, beside target: String? = nil, after: Bool = false) -> Bool {
        guard let item, root.isCurrent, item.desktop == root.id,
              apps.contains(where: { $0.id == item.appID }) else { return false }
        if target == item.appID && pinned.contains(item.appID) { return true }
        var order = pinned.filter { $0 != item.appID }
        if let target, let index = order.firstIndex(of: target) {
            order.insert(item.appID, at: index + (after ? 1 : 0))
        } else {
            order.append(item.appID)
        }
        pinned = order
        return true
    }

    func movePin(_ id: String, by delta: Int) {
        guard let index = pinned.firstIndex(of: id), pinned.indices.contains(index + delta) else { return }
        pinned.swapAt(index, index + delta)
    }

    var apps: [AndroidApp] { owner.cachedCatalog(for: root.device)?.desktopApps(user: user) ?? [] }

    /// Never resolve a saved ID against another Android user, or show one window twice.
    var dockApps: [AndroidApp] {
        let running = root.desktopPanes.compactMap { $0.projection?.app }
        let available = running + apps
        let favorites = pinned.compactMap { id in available.first { $0.id == id } }
        return favorites + running.filter { !pinned.contains($0.id) }
    }

    func pane(for app: AndroidApp) -> MirrorSession? {
        root.desktopPanes.first { $0.projection?.app.id == app.id }
    }

    /// The Dock's task is cancelled when the switch is turned off or the desktop is closed.
    func watchBadges() async {
        guard phoneBadges else { return }
        do {
            if apps.isEmpty { _ = try await owner.catalog(for: root.device, refresh: false) }
            while root.isCurrent && phoneBadges && !Task.isCancelled {
                let values = try await owner.appService.desktopBadges(on: root.device, user: user)
                guard !Task.isCancelled, phoneBadges, root.isCurrent else { return }
                let allowed = Set(apps.map(\.packageName))
                let next = values.filter { allowed.contains($0.key) }
                if badges != next { badges = next }
                try await Task.sleep(for: .seconds(20))
            }
        } catch {
            guard !Task.isCancelled, root.isCurrent, phoneBadges else { return }
            phoneBadges = false
            if case ADBError.appUserChanged = error {
                owner.appUserChanged(on: root.device, refresh: false)
            } else {
                record("手机通知角标已关闭", "设备未能提供通知数量，请检查连接或系统支持。", symbol: "bell.slash")
            }
        }
    }

    /// A manual launch supersedes a queued restore, even if the user closes
    /// that window again before the rest of the desktop has finished loading.
    func cancelPendingOpen(_ app: AndroidApp) {
        pendingWindows.removeAll { $0.appID == app.id }
    }

    /// Fit the host before creating any panes so even the first encoder
    /// receives the intended resolution. A previously attached screen may be gone.
    func restoreDesktopFrame(in window: NSWindow) {
        guard !pendingWindows.isEmpty, var frame = savedDesktopFrame,
              frame.width >= window.minSize.width, frame.height >= window.minSize.height else { return }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(center) } ?? NSScreen.main
        if let area = screen?.visibleFrame {
            frame.size.width = min(area.width, frame.width)
            frame.size.height = min(area.height, frame.height)
            frame.origin.x = max(area.minX, min(frame.minX, area.maxX - frame.width))
            frame.origin.y = max(area.minY, min(frame.minY, area.maxY - frame.height))
        }
        window.setFrame(frame, display: false)
    }

    func saveSession(_ windows: [DesktopSessionWindow]) {
        guard reopenWindows else { return }
        // If the host closes during catalog lookup or startup, keep the tail.
        let session = DesktopSessionSnapshot(frame: controller?.window?.frame, windows: windows + pendingWindows)
        let key = prefix + "session"
        if session.windows.isEmpty { defaults.removeObject(forKey: key) }
        else if let data = try? JSONEncoder().encode(session) { defaults.set(data, forKey: key) }
    }

    /// Refresh once for the Dock and the saved session. Start the front window
    /// first and wait for its encoder before requesting the next virtual display.
    func resumeSession() async {
        let restoring = !pendingWindows.isEmpty
        guard root.isCurrent, restoring || (!pinned.isEmpty && apps.isEmpty) else { return }
        if restoring { isRestoring = true }
        defer { if restoring { isRestoring = false } }
        do {
            let catalog = try await owner.catalog(for: root.device, refresh: restoring)
            guard root.isCurrent, !Task.isCancelled, catalog.user == user, restoring else { return }
        } catch {
            guard !Task.isCancelled, root.isCurrent else { return }
            record(restoring ? "未能恢复桌面" : "未能载入程序坞", error.localizedDescription, symbol: "exclamationmark.triangle")
            return
        }
        var unavailable = 0
        while !pendingWindows.isEmpty, root.canControl, !Task.isCancelled {
            let window = pendingWindows.removeFirst()
            guard let app = apps.first(where: { $0.id == window.appID }) else {
                unavailable += 1
                continue
            }
            guard !root.desktopPackages.contains(app.packageName) else { continue }
            guard root.openDesktopApp(app, restoring: window), let pane = pane(for: app) else {
                unavailable += 1
                continue
            }
            for await phase in pane.$phase.values {
                if phase != .starting { break }
            }
        }
        if unavailable > 0, root.isCurrent, !Task.isCancelled {
            record("已跳过 \(unavailable) 个窗口", "应用已移除或当前无法启动。", symbol: "exclamationmark.triangle")
        }
    }

    func open(_ app: AndroidApp) {
        if root.openDesktopApp(app) {
            dismiss()
        } else {
            root.showDesktopFailure("无法打开「\(app.name)」，请刷新应用列表后重试。")
        }
    }

    func focus(_ pane: MirrorSession) {
        dismiss()
        pane.activateDesktopPane()
    }

    func manageApps() {
        dismiss()
        AppManagerWindowCoordinator.shared.openOrFocus(root.device)
    }

    func manageFiles() {
        dismiss()
        FilePanelCoordinator.shared.openOrFocus(device: root.device)
    }
}
