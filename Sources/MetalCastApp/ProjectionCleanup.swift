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
    static let all = [originX, originY, videoHeight, toolbarPosition, toolbarHidden, width, collapsed]

    static func keys(_ serial: String, appID: String? = nil) -> [String] {
        let suffix = serial + (appID.map { ".app." + $0 } ?? "")
        return all.map { $0 + "." + suffix }
    }
}

struct ProjectionCleanupItem: Identifiable, Equatable {
    struct ID: Hashable {
        let serial: String
        let appID: String?
    }
    let id: ID
    let title: String
    let detail: String
    let transport: String?
    let snapshot: NSDictionary
    var isDevice: Bool { id.appID == nil }
}

struct ProjectionCleanupPlan {
    var items: [ProjectionCleanupItem] = []
    var skipped = Set<String>()
}

/// Only enumerate our own per-device preferences. Never infer an app's removal
/// from the filtered launcher list or delete by matching a serial prefix.
extension MirrorPreferenceStore {
    static let recentPrefix = "MetalCast.RecentApps."
    static let aliasPrefix = "MetalCast.CopyAlias."
    static let installationsPrefix = "MetalCast.MuMuInstallations."
    private static let devicePrefixes = [fullPrefix + "device.", appPrefix + "device.", protectionPrefix, instancesPrefix, recentPrefix]

    func projectionIndex() -> [String: Set<String>] {
        var result: [String: Set<String>] = [:]
        for key in defaults.dictionaryRepresentation().keys {
            if let prefix = Self.devicePrefixes.first(where: { key.hasPrefix($0) }) {
                let serial = String(key.dropFirst(prefix.count))
                guard !serial.isEmpty else { continue }
                var ids = result[serial] ?? []
                if prefix == Self.instancesPrefix { ids.formUnion(records(for: serial).keys) }
                if prefix == Self.recentPrefix { ids.formUnion(defaults.stringArray(forKey: key) ?? []) }
                result[serial] = ids
            } else if key.hasPrefix(Self.aliasPrefix) {
                // A copy alias can be saved even before its first projection.
                let suffix = key.dropFirst(Self.aliasPrefix.count)
                guard let match = suffix.wholeMatch(of: #/(.+)\.(u\d+:.+)/#),
                      ProjectionAppID(String(match.2)) != nil else { continue }
                result[String(match.1), default: []].insert(String(match.2))
            } else if let prefix = MirrorLayoutKey.all.first(where: { key.hasPrefix($0 + ".") }) {
                let suffix = String(key.dropFirst(prefix.count + 1))
                if let separator = suffix.range(of: ".app.") {
                    let serial = String(suffix[..<separator.lowerBound])
                    let id = String(suffix[separator.upperBound...])
                    if !serial.isEmpty { result[serial, default: []].insert(id) }
                } else if !suffix.isEmpty, result[suffix] == nil {
                    result[suffix] = []
                }
            }
        }
        return result
    }

    func removeProjectionApp(_ id: String, serial: String) {
        writeRecord(nil, id: id, serial: serial)
        let recentKey = Self.recentPrefix + serial
        if let recent = defaults.stringArray(forKey: recentKey), recent.contains(id) {
            let kept = recent.filter { $0 != id }
            if kept.isEmpty { defaults.removeObject(forKey: recentKey) }
            else { defaults.set(kept, forKey: recentKey) }
        }
        defaults.removeObject(forKey: Self.aliasPrefix + serial + "." + id)
        for key in MirrorLayoutKey.keys(serial, appID: id) { defaults.removeObject(forKey: key) }
    }

    func appKeys(serial: String, id: String) -> [String] {
        MirrorLayoutKey.keys(serial, appID: id) + [Self.instancesPrefix + serial, Self.recentPrefix + serial,
                                                  Self.aliasPrefix + serial + "." + id]
    }

    func deviceKeys(serial: String, ids: Set<String>) -> [String] {
        var keys = Self.devicePrefixes.map { $0 + serial } + [Self.installationsPrefix + serial]
        keys += MirrorLayoutKey.keys(serial)
        for id in ids {
            keys += MirrorLayoutKey.keys(serial, appID: id)
            keys.append(Self.aliasPrefix + serial + "." + id)
        }
        return keys
    }

    func snapshot(keys: [String]) -> NSDictionary {
        var values = [String: Any]()
        for key in keys { values[key] = defaults.object(forKey: key) }
        return values as NSDictionary
    }
}

private struct ProjectionAppID {
    let user: Int
    let package: String

    init?(_ id: String) {
        let pieces = id.split(separator: ":", omittingEmptySubsequences: false)
        if pieces.count == 2, pieces[0].first == "u", let n = Int(pieces[0].dropFirst()), n > 0 {
            user = n
        } else if pieces.count == 1 {
            user = 0
        } else { return nil }
        package = String(pieces.last!)
        guard AndroidApp(packageName: package, name: "", isSystem: false, space: .personal(user))?.id == id else { return nil }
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
        let index = preferences.projectionIndex()
        var plan = ProjectionCleanupPlan()
        if index.isEmpty { return plan }
        let connected = try await appService.getDevices(requireCompleteList: true)
        let protected = protectedSerials(connected)
        for serial in index.keys.sorted() where selected?.contains(serial) != false {
            try Task.checkCancellation()
            guard let ids = index[serial] else { continue }
            if !protected.contains(serial) {
                let keys = preferences.deviceKeys(serial: serial, ids: ids)
                plan.items.append(.init(id: .init(serial: serial, appID: nil), title: serial,
                                        detail: "未连接 · 整机与应用设置、窗口布局及 \(ids.count) 个应用的记录",
                                        transport: nil, snapshot: preferences.snapshot(keys: keys)))
                continue
            }
            guard !ids.isEmpty else { continue }
            let matching = connected.filter { $0.serial == serial }
            guard matching.count == 1, let device = matching.first, canManageApps(on: device),
                  !packageOperations.contains(device.id) else {
                plan.skipped.insert(serial)
                continue
            }
            let apps = Dictionary(uniqueKeysWithValues: ids.compactMap { id in ProjectionAppID(id).map { (id, $0) } })
            let byUser = Dictionary(grouping: apps.values, by: \.user).mapValues { Set($0.map(\.package)) }
            guard let inventory = try? await appService.projectionInventory(on: device, apps: byUser),
                  canManageApps(on: device), !packageOperations.contains(device.id) else {
                plan.skipped.insert(serial)
                continue
            }
            let records = preferences.records(for: serial)
            for id in apps.keys.sorted() {
                guard let app = apps[id], !sessions(for: device).contains(where: { $0.projection?.app.id == id }) else { continue }
                let saved = records[id].flatMap { try? JSONDecoder().decode(SavedAppSettings.self, from: $0) }
                if let saved, saved.space.parent != inventory.parent { continue }
                let missingUser = inventory.removedUsers.contains(app.user)
                if !missingUser {
                    guard let missing = inventory.missingPackages[app.user] else { plan.skipped.insert(serial); continue }
                    if !missing.contains(app.package) { continue }
                }
                let keys = preferences.appKeys(serial: serial, id: id)
                let reason = missingUser ? "用户已移除" : "已卸载"
                plan.items.append(.init(id: .init(serial: serial, appID: id), title: saved?.name ?? app.package,
                                        detail: "\(reason) · \(serial) · 用户 \(app.user) · \(app.package)",
                                        transport: device.id, snapshot: preferences.snapshot(keys: keys)))
            }
        }
        try Task.checkCancellation()
        guard generation == expected else { throw ADBError.commandFailed("设备连接已变化，请重新扫描") }
        return plan
    }

    // Check both ADB and the saved values again after the user confirms. Do not
    // remove a newer record or touch an instance which has started in the meantime.
    func cleanProjectionSettings(_ chosen: [ProjectionCleanupItem]) async throws -> Int {
        guard !chosen.isEmpty else { return 0 }
        let expected = generation
        let fresh = try await scanProjectionSettings(only: Set(chosen.map { $0.id.serial }))
        let connected = try await appService.getDevices(requireCompleteList: true)
        try Task.checkCancellation()
        guard generation == expected else { return 0 }
        let protected = protectedSerials(connected)
        let index = preferences.projectionIndex()
        let safe = fresh.items.filter { item in
            guard chosen.contains(item) else { return false }
            let serial = item.id.serial
            guard let id = item.id.appID else {
                return !protected.contains(serial) &&
                    preferences.snapshot(keys: preferences.deviceKeys(serial: serial, ids: index[serial] ?? [])) == item.snapshot
            }
            guard let device = connected.first(where: { $0.serial == serial && $0.id == item.transport }),
                  canManageApps(on: device),
                  !packageOperations.contains(device.id) else { return false }
            return !sessions(for: device).contains { $0.projection?.app.id == id } &&
                preferences.snapshot(keys: preferences.appKeys(serial: serial, id: id)) == item.snapshot
        }
        for item in safe {
            let serial = item.id.serial
            if let id = item.id.appID {
                preferences.removeProjectionApp(id, serial: serial)
            } else {
                for key in preferences.deviceKeys(serial: serial, ids: index[serial] ?? []) {
                    preferences.defaults.removeObject(forKey: key)
                }
            }
        }
        if !safe.isEmpty { objectWillChange.send() }
        return safe.count
    }
}
