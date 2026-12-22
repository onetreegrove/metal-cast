import Foundation
import MetalCastCore

enum MirrorLayoutKey {
    static let originX = "MetalCast.MirrorWindow.OriginX"
    static let originY = "MetalCast.MirrorWindow.OriginY"
    static let videoHeight = "MetalCast.MirrorWindow.VideoHeight"
    static let toolbarPosition = "MetalCast.MirrorWindow.ToolbarPosition"
    static let toolbarHidden = "MetalCast.MirrorWindow.ToolbarHidden"
    static let width = "MetalCast.MirrorCapsuleWidth"
    static let collapsed = "MetalCast.MirrorCapsuleCollapsed"
    static let taskDrawerOpen = "MetalCast.MirrorWindow.TaskDrawerOpen"
    static let taskDrawerWidth = "MetalCast.MirrorWindow.TaskDrawerWidth"
    static let pinnedApps = "MetalCast.MirrorWindow.PinnedApps"
    static let windowMode = "MetalCast.Workspace.windowMode"
    static let videoLengths = "MetalCast.Workspace.videoLengths"
    static let all = [videoLengths, windowMode, originX, originY, videoHeight, toolbarPosition, toolbarHidden, width, collapsed, taskDrawerOpen, taskDrawerWidth, pinnedApps,
                      "MetalCast.Workspace.inspectorWidth", "MetalCast.Workspace.inspectorCollapsed",
                      "MetalCast.Workspace.originX", "MetalCast.Workspace.originY", "MetalCast.Workspace.phoneWidth"]

    static func keys(_ serial: String) -> [String] {
        all.map { $0 + "." + serial }
    }
}

struct ProjectionCleanupItem: Identifiable, Equatable {
    let id: String
    let title: String
    let detail: String
    let snapshot: NSDictionary
}

struct ProjectionCleanupPlan {
    var items: [ProjectionCleanupItem] = []
    var skipped = Set<String>()
}

/// Only enumerate our own per-device preferences. Never delete by matching a serial prefix.
extension MirrorPreferenceStore {
    static let aliasPrefix = "MetalCast.CopyAlias."
    private static let devicePrefixes = [fullPrefix + "device.", protectionPrefix]

    private static func aliasSerial(_ key: String) -> String? {
        guard key.hasPrefix(aliasPrefix),
              let match = key.dropFirst(aliasPrefix.count).wholeMatch(of: #/(.+)\.u\d+:.+/#) else { return nil }
        return String(match.1)
    }

    func projectionIndex() -> Set<String> {
        var result: Set<String> = []
        for key in defaults.dictionaryRepresentation().keys {
            if let prefix = Self.devicePrefixes.first(where: { key.hasPrefix($0) }) {
                let serial = String(key.dropFirst(prefix.count))
                if !serial.isEmpty { result.insert(serial) }
            } else if let serial = Self.aliasSerial(key) {
                result.insert(serial)
            } else if let prefix = MirrorLayoutKey.all.first(where: { key.hasPrefix($0 + ".") }) {
                let suffix = String(key.dropFirst(prefix.count + 1))
                if !suffix.isEmpty, !suffix.contains(".app.") {
                    result.insert(suffix)
                }
            }
        }
        return result
    }

    func removeCopyAlias(id: String, serial: String) {
        defaults.removeObject(forKey: Self.aliasPrefix + serial + "." + id)
    }

    func deviceKeys(serial: String) -> [String] {
        var keys = Self.devicePrefixes.map { $0 + serial } + MirrorLayoutKey.keys(serial)
        for key in defaults.dictionaryRepresentation().keys where Self.aliasSerial(key) == serial {
            keys.append(key)
        }
        return keys
    }

    func snapshot(keys: [String]) -> NSDictionary {
        var values = [String: Any]()
        for key in keys { values[key] = defaults.object(forKey: key) }
        return values as NSDictionary
    }
}

extension SessionManager {
    private func protectedSerials(_ connected: [ADBDevice]) -> Set<String> {
        var serials = Set((devices + connected).map(\.serial))
        serials.formUnion(sessions.values.map { $0.device.serial })
        for (address, usb) in wirelessAliases where serials.contains(address) || serials.contains(usb) {
            serials.formUnion([address, usb])
        }
        return serials
    }

    func scanProjectionSettings(only selected: Set<String>? = nil) async throws -> ProjectionCleanupPlan {
        let expected = generation
        let serials = preferences.projectionIndex()
        var plan = ProjectionCleanupPlan()
        if serials.isEmpty { return plan }
        let connected = try await appService.getDevices(requireCompleteList: true)
        let protected = protectedSerials(connected)
        for serial in serials.sorted() where selected?.contains(serial) != false {
            try Task.checkCancellation()
            guard !protected.contains(serial) else { continue }
            let keys = preferences.deviceKeys(serial: serial)
            plan.items.append(.init(
                id: serial,
                title: serial,
                detail: "未连接 · 投屏设置、窗口布局及分身别名记录",
                snapshot: preferences.snapshot(keys: keys)
            ))
        }
        try Task.checkCancellation()
        guard generation == expected else { throw ADBError.commandFailed("设备连接已变化，请重新扫描") }
        return plan
    }

    func cleanProjectionSettings(_ chosen: [ProjectionCleanupItem]) async throws -> Int {
        guard !chosen.isEmpty else { return 0 }
        let expected = generation
        let fresh = try await scanProjectionSettings(only: Set(chosen.map(\.id)))
        let connected = try await appService.getDevices(requireCompleteList: true)
        try Task.checkCancellation()
        guard generation == expected else { return 0 }
        let protected = protectedSerials(connected)
        let safe = fresh.items.filter { item in
            chosen.contains(item) && !protected.contains(item.id) &&
                preferences.snapshot(keys: preferences.deviceKeys(serial: item.id)) == item.snapshot
        }
        for item in safe {
            for key in preferences.deviceKeys(serial: item.id) {
                preferences.defaults.removeObject(forKey: key)
            }
        }
        if !safe.isEmpty { objectWillChange.send() }
        return safe.count
    }
}
