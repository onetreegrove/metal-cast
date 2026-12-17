import Foundation
import MetalCastCore

struct ProjectionTarget: Hashable {
    let serial: String
    let mode: ProjectionMode
    var appID: String?

    var device: Self { Self(serial: serial, mode: mode) }
}

/// Immutable input for a settings change. Includes offline references, never
/// infers an installed app from recents, and never writes sampled targets.
struct ProjectionSnapshot: Equatable {
    var library: ProjectionLibrary
    var links: [ProjectionTarget: ProjectionLink] = [:]
    var protection: [String: Bool] = [:]
    var labels: [ProjectionTarget: String] = [:]
    var records: [ProjectionTarget: SavedAppSettings] = [:]

    func protected(_ serial: String) -> Bool { protection[serial] ?? library.legacyProtection }

    func effective(_ target: ProjectionTarget, draft: ProjectionLink? = nil) -> ProjectionValues {
        let link = draft ?? links[target] ?? .init()
        let parent = target.appID == nil ? nil : library.resolve(.app, links[target.device] ?? .init())
        return library.resolve(target.mode, link, parent: parent)
    }

    func profileID(_ target: ProjectionTarget) -> UUID? {
        links[target]?.profileID ?? links[target.device]?.profileID ?? library.defaults[target.mode]
    }

    func references(_ profile: ProjectionProfile, direct: Bool) -> [String] {
        labels.compactMap { target, name in
            guard target.mode == profile.mode, profileID(target) == profile.id,
                  (links[target]?.profileID == profile.id) == direct else { return nil }
            return name
        }.sorted()
    }

    /// Only direct links are rewritten. Compute frozen values before replacing
    /// the default so an app can never accidentally absorb a device patch.
    mutating func delete(_ profile: ProjectionProfile, replacement: UUID?, freeze: Bool) -> Bool {
        let mode = profile.mode
        guard library.profiles.contains(profile) else { return false }
        let others = library.list(mode).filter { $0.id != profile.id }
        guard others.isEmpty ? replacement == nil : others.contains(where: { $0.id == replacement }) else { return false }
        for (target, link) in links where link.profileID == profile.id && target.mode == mode {
            if freeze || others.isEmpty {
                links[target] = ProjectionLink(custom: effective(target))
            } else {
                links[target]?.profileID = replacement
            }
        }
        if library.defaults[mode] == profile.id { library.defaults[mode] = replacement }
        library.profiles.removeAll { $0.id == profile.id }
        return true
    }
}

extension MirrorPreferenceStore {
    static let libraryKey = "MetalCast.ProjectionLibrary.v2"
    static let backupKey = "MetalCast.ProjectionBackup.v1"
    static let protectionPrefix = "MetalCast.ProjectionProtection.v2."

    func library() -> ProjectionLibrary {
        if let data = defaults.data(forKey: Self.libraryKey) {
            guard let decoded = try? JSONDecoder().decode(ProjectionLibrary.self, from: data) else {
                // An unreadable library must not silently enable input or be
                // replaced by an empty one the next time an editor saves.
                return ProjectionLibrary(legacyProtection: true, unreadable: true)
            }
            return decoded
        }
        return migrateProfiles()
    }

    private func migrateProfiles() -> ProjectionLibrary {
        let all = defaults.dictionaryRepresentation()
        let stored = all.filter { key, _ in
            key.hasPrefix(Self.fullPrefix) || key.hasPrefix(Self.appPrefix) || key.hasPrefix(Self.instancesPrefix) ||
            (key.hasPrefix("MetalCast.Pref.") && !["appearanceMode", "keepMenuBarResident", "autoMuteAdditionalWindows",
                                                  "screenshotCopyOnly", "screenshotDirectoryPath"].contains(String(key.dropFirst("MetalCast.Pref.".count)))) ||
            key == "MetalCast.KeyMap.isEnabled" || key == "MetalCast.KeyMap.selectedPresetId"
        }
        // A previous startup may have stopped after converting only some keys.
        let legacy = defaults.dictionary(forKey: Self.backupKey) ?? stored
        let full = legacyGlobalFull()
        let oldApp = defaults.data(forKey: appKey(nil)).flatMap { try? JSONDecoder().decode(AppMirrorOptions.self, from: $0) }
        var result = ProjectionLibrary(legacyProtection: full.readOnlyMode)
        let hasFull = legacy.keys.contains { $0.hasPrefix(Self.fullPrefix) } || full != MirrorLaunchOptions() ||
            legacy["MetalCast.Pref.selectedFps"] != nil
        if hasFull {
            var values = ProjectionValues.full(full)
            values.readOnly = false
            result.put(.init(mode: .full, name: "原整机设置", detail: "从旧版全局设置迁移", values: values))
        }
        if hasFull || oldApp != nil || legacy.keys.contains(where: { $0.hasPrefix(Self.instancesPrefix) || $0.hasPrefix(Self.appPrefix) }) {
            var values = ProjectionValues.app(oldApp ?? .init())
            values.right = full.rightClickAction == .home ? .back : full.rightClickAction
            values.invert = full.invertScroll
            result.put(.init(mode: .app, name: "原应用设置", detail: "从旧版全局设置迁移", values: values))
        }
        for mode in ProjectionMode.allCases { result.restore(mode) }

        // Stage every conversion before changing the active keys. v1 instance
        // records stay readable in place until the user edits that instance.
        var updates = [String: Any]()
        var serials = Set<String>()
        for prefix in [Self.fullPrefix + "device.", Self.appPrefix + "device."] {
            for key in legacy.keys where key.hasPrefix(prefix) { serials.insert(String(key.dropFirst(prefix.count))) }
        }
        for serial in serials {
            let fullKey = deviceKey(serial, .full)
            let appKey = deviceKey(serial, .app)
            let saved = (legacy[fullKey] as? Data).flatMap { try? JSONDecoder().decode(MirrorLaunchOptions.self, from: $0) }
            let app = (legacy[appKey] as? Data).flatMap { try? JSONDecoder().decode(AppMirrorOptions.self, from: $0) }
            if let saved {
                var values = ProjectionValues.full(saved)
                values.readOnly = nil
                updates[fullKey] = try? JSONEncoder().encode(ProjectionLink(custom: values, legacy: true))
                if saved.readOnlyMode != full.readOnlyMode {
                    updates[Self.protectionPrefix + serial] = saved.readOnlyMode
                }
            }
            if app != nil || (saved != nil && legacy[appKey] == nil) {
                var patch = app.map(ProjectionValues.app) ?? ProjectionValues()
                if let saved {
                    patch.right = saved.rightClickAction == .home ? .back : saved.rightClickAction
                    patch.invert = saved.invertScroll
                } else {
                    patch.right = nil
                    patch.invert = nil
                }
                updates[appKey] = try? JSONEncoder().encode(ProjectionLink(custom: patch, legacy: true))
            }
        }
        guard let data = try? JSONEncoder().encode(result) else { return result }
        if !legacy.isEmpty && defaults.object(forKey: Self.backupKey) == nil {
            defaults.set(legacy, forKey: Self.backupKey)
        }
        for (key, value) in updates { defaults.set(value, forKey: key) }
        defaults.set(data, forKey: Self.libraryKey)
        return result
    }

    func deviceKey(_ serial: String, _ mode: ProjectionMode) -> String {
        (mode == .full ? Self.fullPrefix : Self.appPrefix) + "device." + serial
    }

    func deviceLink(_ serial: String, _ mode: ProjectionMode) -> ProjectionLink {
        guard let data = defaults.data(forKey: deviceKey(serial, mode)) else { return .init() }
        let decoder = JSONDecoder()
        if let link = try? decoder.decode(ProjectionLink.self, from: data) { return link }
        if mode == .app, let app = try? decoder.decode(AppMirrorOptions.self, from: data) {
            return .init(custom: .app(app), legacy: true)
        }
        if mode == .full, let full = try? decoder.decode(MirrorLaunchOptions.self, from: data) {
            return .init(custom: .full(full), legacy: true)
        }
        return .init()
    }

    func saveLink(_ link: ProjectionLink, serial: String, mode: ProjectionMode) {
        let key = deviceKey(serial, mode)
        if link.isEmpty { defaults.removeObject(forKey: key) }
        else if let data = try? JSONEncoder().encode(link) { defaults.set(data, forKey: key) }
    }

    func protected(_ serial: String) -> Bool {
        let library = library()
        if library.unreadable == true { return true }
        return defaults.object(forKey: Self.protectionPrefix + serial) as? Bool ?? library.legacyProtection
    }

    func setProtection(_ enabled: Bool, serial: String) {
        let key = Self.protectionPrefix + serial
        if enabled == library().legacyProtection { defaults.removeObject(forKey: key) }
        else { defaults.set(enabled, forKey: key) }
    }

    func hasCustomOptions(for device: ADBDevice) -> Bool { !deviceLink(device.serial, .full).isEmpty }
    func hasCustomAppOptions(for device: ADBDevice) -> Bool { !deviceLink(device.serial, .app).isEmpty }
    var hasGlobalDefaultAppOptions: Bool { library().defaults[.app] != nil }
    func resetOptions(for device: ADBDevice) { saveLink(.init(), serial: device.serial, mode: .full) }
    func resetAppOptions(for device: ADBDevice) { saveLink(.init(), serial: device.serial, mode: .app) }

    func load(for device: ADBDevice?) -> MirrorLaunchOptions {
        let library = library()
        let values = library.resolve(.full, device.map { deviceLink($0.serial, .full) } ?? .init())
        return values.fullOptions(protected: device.map { protected($0.serial) } ?? false)
    }

    func loadAppOptions(for device: ADBDevice?) -> AppMirrorOptions {
        let library = library()
        return library.resolve(.app, device.map { deviceLink($0.serial, .app) } ?? .init()).appOptions
    }

    // Compatibility for callers that replace a complete v1 options snapshot.
    private func replaceDefault(_ mode: ProjectionMode, _ values: ProjectionValues) {
        var next = library()
        guard next.unreadable != true else { return }
        var item = next.profile(mode, nil) ?? ProjectionProfile(mode: mode, name: "默认方案", values: values)
        item.values = values
        if next.put(item), let data = try? JSONEncoder().encode(next) { defaults.set(data, forKey: Self.libraryKey) }
    }

    func save(_ options: MirrorLaunchOptions, for device: ADBDevice?) {
        guard let device else { replaceDefault(.full, .full(options)); return }
        _ = library()
        setProtection(options.readOnlyMode, serial: device.serial)
        var values = ProjectionValues.full(options)
        values.readOnly = false
        saveLink(.init(custom: values), serial: device.serial, mode: .full)
    }

    func saveAppOptions(_ options: AppMirrorOptions, for device: ADBDevice?) {
        guard let device else { replaceDefault(.app, .app(options)); return }
        _ = library()
        saveLink(.init(custom: .app(options)), serial: device.serial, mode: .app)
    }

    func snapshot() -> ProjectionSnapshot {
        var state = ProjectionSnapshot(library: library())
        let all = defaults.dictionaryRepresentation()
        for key in all.keys {
            for mode in ProjectionMode.allCases {
                let prefix = deviceKey("", mode)
                guard key.hasPrefix(prefix) else { continue }
                let serial = String(key.dropFirst(prefix.count))
                let target = ProjectionTarget(serial: serial, mode: mode)
                state.labels[target] = serial
                state.links[target] = deviceLink(serial, mode)
            }
            if key.hasPrefix(Self.protectionPrefix) {
                let serial = String(key.dropFirst(Self.protectionPrefix.count))
                state.protection[serial] = defaults.bool(forKey: key)
                for mode in ProjectionMode.allCases { state.labels[.init(serial: serial, mode: mode)] = serial }
            } else if key.hasPrefix(Self.instancesPrefix) {
                let serial = String(key.dropFirst(Self.instancesPrefix.count))
                for (id, data) in records(for: serial) {
                    guard let record = try? JSONDecoder().decode(SavedAppSettings.self, from: data) else { continue }
                    let target = ProjectionTarget(serial: serial, mode: .app, appID: id)
                    state.records[target] = record
                    state.labels[target.device] = serial
                    state.labels[target] = "\(record.name) · \(serial) · \(id)"
                    state.links[target] = record.overrides.binding
                }
            }
        }
        return state
    }

    /// Stage encoded records, including offline apps and their identity proofs.
    /// Write references before removing a profile so a partial update stays usable.
    func persist(_ state: ProjectionSnapshot, from old: ProjectionSnapshot) throws {
        guard old.library.unreadable != true, state.library.unreadable != true else {
            throw ADBError.commandFailed("投屏方案库无法读取，已保留原始配置")
        }
        let encoder = JSONEncoder()
        let libraryData = try encoder.encode(state.library)
        var changes: [(ProjectionTarget, Data?)] = []
        for target in Set(state.links.keys).union(old.links.keys) where state.links[target] != old.links[target] {
            let link = state.links[target] ?? .init()
            if target.appID != nil {
                guard let record = state.records[target] else { throw ADBError.commandFailed("应用身份已变化") }
                let saved = SavedAppSettings(space: record.space, profileSerial: record.profileSerial,
                                             name: record.name, overrides: .init(link: link))
                changes.append((target, link.isEmpty ? nil : try encoder.encode(saved)))
            } else {
                changes.append((target, link.isEmpty ? nil : try encoder.encode(link)))
            }
        }
        for (target, data) in changes {
            if let id = target.appID { writeRecord(data, id: id, serial: target.serial) }
            else { defaults.set(data, forKey: deviceKey(target.serial, target.mode)) }
        }
        for (serial, allowed) in state.protection where old.protection[serial] != allowed {
            setProtection(allowed, serial: serial)
        }
        if state.library != old.library { defaults.set(libraryData, forKey: Self.libraryKey) }
    }
}
