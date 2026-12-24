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
    let lastOnline: Date?
    let detail: String
    let snapshot: NSDictionary
}

struct ProjectionCleanupPlan {
    var items: [ProjectionCleanupItem] = []

    func filtered(days: Int, now: Date = Date()) -> [ProjectionCleanupItem] {
        guard days > 0 else { return items }
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        return items.filter { item in
            guard let lastOnline = item.lastOnline else { return false }
            return lastOnline < cutoff
        }
    }
}

/// Only enumerate our own per-device preferences. Never delete by matching a serial prefix.
extension MirrorPreferenceStore {
    static let aliasPrefix = "MetalCast.CopyAlias."
    private static let devicePrefixes = [fullPrefix + "device.", protectionPrefix, recoveryPrefix, DeviceHistoryStore.prefix]

    private static func aliasSerial(_ key: String) -> String? {
        guard key.hasPrefix(aliasPrefix),
              let match = key.dropFirst(aliasPrefix.count).wholeMatch(of: #/(.+)\.u\d+:.+/#) else { return nil }
        return String(match.1)
    }

    func projectionIndex() -> Set<String> {
        Set(projectionRecords().keys)
    }

    func projectionRecords() -> [String: [String: Any]] {
        var result: [String: [String: Any]] = [:]
        for (key, value) in defaults.dictionaryRepresentation() {
            if let prefix = Self.devicePrefixes.first(where: { key.hasPrefix($0) }) {
                let serial = String(key.dropFirst(prefix.count))
                if !serial.isEmpty { result[serial, default: [:]][key] = value }
            } else if let serial = Self.aliasSerial(key) {
                result[serial, default: [:]][key] = value
            } else if let prefix = MirrorLayoutKey.all.first(where: { key.hasPrefix($0 + ".") }) {
                let suffix = String(key.dropFirst(prefix.count + 1))
                if !suffix.isEmpty, !suffix.contains(".app.") {
                    result[suffix, default: [:]][key] = value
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

    func cleanupDetail(serial: String, values: [String: Any]) -> String {
        var parts: [String] = []
        if values[deviceKey(serial)] != nil { parts.append("投屏设置") }
        if values[Self.recoveryPrefix + serial] != nil { parts.append("异常配置备份") }
        if values[Self.protectionPrefix + serial] != nil { parts.append("只读设置") }
        if MirrorLayoutKey.all.contains(where: { $0 != MirrorLayoutKey.pinnedApps && values[$0 + "." + serial] != nil }) {
            parts.append("窗口布局")
        }
        if values[MirrorLayoutKey.pinnedApps + "." + serial] != nil { parts.append("置顶应用") }
        if values.keys.contains(where: { $0.hasPrefix(Self.aliasPrefix) }) { parts.append("分身别名") }
        if values[DeviceHistoryStore.prefix + serial] != nil { parts.append("设备历史") }
        return parts.joined(separator: " · ")
    }
}

extension SessionManager {
    func scanProjectionSettings(only selected: Set<String>? = nil) async throws -> ProjectionCleanupPlan {
        let expected = generation
        let records = preferences.projectionRecords()
        var plan = ProjectionCleanupPlan()
        if records.isEmpty { return plan }
        let connected = try await appService.getDevices(requireCompleteList: true)
        let protected = protectedSerials(connected)
        for (serial, values) in records where selected?.contains(serial) != false {
            try Task.checkCancellation()
            guard !protected.contains(serial) else { continue }
            let history = deviceHistory.record(for: serial)
            plan.items.append(.init(
                id: serial,
                title: history?.model ?? serial,
                lastOnline: history?.lastOnline,
                detail: preferences.cleanupDetail(serial: serial, values: values),
                snapshot: values as NSDictionary
            ))
        }
        plan.items.sort {
            if $0.lastOnline == $1.lastOnline { return $0.id < $1.id }
            return ($0.lastOnline ?? .distantFuture) < ($1.lastOnline ?? .distantFuture)
        }
        try Task.checkCancellation()
        guard generation == expected else { throw ADBError.commandFailed("设备连接已变化，请重新扫描") }
        return plan
    }

    func cleanProjectionSettings(_ chosen: [ProjectionCleanupItem]) async throws -> Int {
        guard !chosen.isEmpty else { return 0 }
        guard canStartCleanup else { throw ADBError.commandFailed("设备正在连接或清理，请稍后重试") }
        cleanupOperation = .history
        defer { cleanupOperation = nil }
        let expected = generation
        let fresh = try await scanProjectionSettings(only: Set(chosen.map(\.id)))
        let connected = try await appService.getDevices(requireCompleteList: true)
        try Task.checkCancellation()
        guard generation == expected else { return 0 }
        let protected = protectedSerials(connected)
        let records = preferences.projectionRecords()
        let safe = fresh.items.filter { item in
            guard chosen.contains(item), !protected.contains(item.id), let values = records[item.id] else { return false }
            return values as NSDictionary == item.snapshot
        }
        for item in safe {
            for case let key as String in item.snapshot.allKeys {
                preferences.defaults.removeObject(forKey: key)
            }
        }
        if !safe.isEmpty { objectWillChange.send() }
        return safe.count
    }
}
