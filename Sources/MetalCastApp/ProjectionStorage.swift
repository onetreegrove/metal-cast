import Foundation
import MetalCastCore

/// Immutable input for a settings change. Includes offline references and never writes sampled targets.
struct ProjectionSnapshot: Equatable {
    var library: ProjectionLibrary
    var muMuSerials: Set<String> = []
    var links: [String: ProjectionLink] = [:]
    var protection: [String: Bool] = [:]
    var labels: [String: String] = [:]

    func protected(_ serial: String) -> Bool { protection[serial] ?? library.legacyProtection }

    func effective(_ serial: String, draft: ProjectionLink? = nil) -> ProjectionValues {
        library.resolve(draft ?? links[serial] ?? .init(), muMu: muMuSerials.contains(serial))
    }

    func profileID(_ serial: String) -> UUID? {
        library.selectedProfile(links[serial] ?? .init(), muMu: muMuSerials.contains(serial))?.id
    }

    func references(_ profile: ProjectionProfile, direct: Bool) -> [String] {
        labels.compactMap { serial, name in
            guard profileID(serial) == profile.id,
                  (links[serial]?.profileID == profile.id) == direct else { return nil }
            return name
        }.sorted()
    }

    mutating func delete(_ profile: ProjectionProfile, replacement: UUID?, freeze: Bool) -> Bool {
        guard library.profiles.contains(profile) else { return false }
        let others = library.profiles.filter { $0.id != profile.id }
        guard others.isEmpty ? replacement == nil : others.contains(where: { $0.id == replacement }) else { return false }
        for (serial, link) in links where link.profileID == profile.id {
            if freeze || others.isEmpty {
                links[serial] = ProjectionLink(custom: effective(serial))
            } else {
                links[serial]?.profileID = replacement
            }
        }
        if library.defaultProfileID == profile.id { library.defaultProfileID = replacement }
        if library.muMuDailyID == profile.id { library.muMuDailyID = nil }
        library.profiles.removeAll { $0.id == profile.id }
        return true
    }
}

extension MirrorPreferenceStore {
    static let libraryKey = "MetalCast.ProjectionLibrary.v3"
    static let legacyLibraryKey = "MetalCast.ProjectionLibrary.v2"
    static let backupKey = "MetalCast.ProjectionBackup.v1"
    static let recoveryPrefix = "MetalCast.ProjectionRecovery."
    static let protectionPrefix = "MetalCast.ProjectionProtection.v2."

    func library() -> ProjectionLibrary {
        let current = defaults.object(forKey: Self.libraryKey)
        guard let stored = current ?? defaults.object(forKey: Self.legacyLibraryKey) else { return migrateProfiles() }
        // Never overwrite a damaged library or silently enable input.
        guard let data = stored as? Data,
              var decoded = try? JSONDecoder().decode(ProjectionLibrary.self, from: data),
              Set(decoded.profiles.map(\.id)).count == decoded.profiles.count else {
            return ProjectionLibrary(legacyProtection: true, unreadable: true)
        }
        // Persist new IDs once in v3, leaving the original v2 app profiles intact.
        if decoded.upgradePresets() || current == nil {
            if let encoded = try? JSONEncoder().encode(decoded) {
                defaults.set(encoded, forKey: Self.libraryKey)
            }
        }
        return decoded
    }

    private func migrateProfiles() -> ProjectionLibrary {
        let all = defaults.dictionaryRepresentation()
        let stored = all.filter { key, _ in
            key.hasPrefix(Self.fullPrefix) ||
            (key.hasPrefix("MetalCast.Pref.") && !["appearanceMode", "keepMenuBarResident", "autoMuteAdditionalWindows",
                                                  "screenshotCopyOnly", "screenshotDirectoryPath"].contains(String(key.dropFirst("MetalCast.Pref.".count)))) ||
            key == "MetalCast.KeyMap.isEnabled" || key == "MetalCast.KeyMap.selectedPresetId"
        }
        let legacy = defaults.dictionary(forKey: Self.backupKey) ?? stored
        let full = legacyGlobalFull()
        var result = ProjectionLibrary(legacyProtection: full.readOnlyMode)
        let hasFull = legacy.keys.contains { $0.hasPrefix(Self.fullPrefix) } || full != MirrorLaunchOptions() ||
            legacy["MetalCast.Pref.selectedFps"] != nil
        if hasFull {
            var values = ProjectionValues.full(full)
            values.readOnly = false
            result.put(.init(name: "原默认设置", detail: "从旧版全局设置迁移", values: values))
        }
        result.restore()

        var updates = [String: Any]()
        let prefix = Self.fullPrefix + "device."
        for key in legacy.keys where key.hasPrefix(prefix) {
            let serial = String(key.dropFirst(prefix.count))
            let fullKey = deviceKey(serial)
            if let saved = (legacy[fullKey] as? Data).flatMap({ try? JSONDecoder().decode(MirrorLaunchOptions.self, from: $0) }) {
                var values = ProjectionValues.full(saved)
                values.readOnly = nil
                updates[fullKey] = try? JSONEncoder().encode(ProjectionLink(custom: values, legacy: true))
                if saved.readOnlyMode != full.readOnlyMode {
                    updates[Self.protectionPrefix + serial] = saved.readOnlyMode
                }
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

    func deviceKey(_ serial: String) -> String {
        Self.fullPrefix + "device." + serial
    }

    func deviceLink(_ serial: String) -> ProjectionLink {
        guard let stored = defaults.object(forKey: deviceKey(serial)) else { return .init() }
        guard let data = stored as? Data else { return .init(unreadable: true) }
        let decoder = JSONDecoder()
        if let link = try? decoder.decode(ProjectionLink.self, from: data) { return link }
        if let full = try? decoder.decode(MirrorLaunchOptions.self, from: data) {
            return .init(custom: .full(full), legacy: true)
        }
        return .init(unreadable: true)
    }

    func bindingIssue(for device: ADBDevice) -> String? {
        library().bindingIssue(deviceLink(device.serial), muMu: muMuDevices[device.id] != nil)
    }

    func saveLink(_ link: ProjectionLink, serial: String) {
        guard !link.unreadable,
              library().bindingIssue(deviceLink(serial), muMu: muMuDevices.values.contains(serial)) == nil else { return }
        let key = deviceKey(serial)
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

    func hasCustomOptions(for device: ADBDevice) -> Bool { !deviceLink(device.serial).isEmpty }
    func resetOptions(for device: ADBDevice) { saveLink(.init(), serial: device.serial) }

    func load(for device: ADBDevice?, ignoringOverrides: Bool = false) -> MirrorLaunchOptions {
        let library = library()
        let saved = device.map { deviceLink($0.serial) } ?? .init()
        let muMu = device.map { muMuDevices[$0.id] != nil } ?? false
        let link = ignoringOverrides && library.bindingIssue(saved, muMu: muMu) == nil ? ProjectionLink() : saved
        let values = library.resolve(link, muMu: muMu)
        return values.fullOptions(protected: device.map { protected($0.serial) } ?? false)
    }

    // Compatibility for callers that replace a complete v1 options snapshot.
    private func replaceDefault(_ values: ProjectionValues) {
        var next = library()
        guard next.unreadable != true else { return }
        var item = next.profile(nil) ?? ProjectionProfile(name: "默认方案", values: values)
        item.values = values
        if next.put(item), let data = try? JSONEncoder().encode(next) { defaults.set(data, forKey: Self.libraryKey) }
    }

    func save(_ options: MirrorLaunchOptions, for device: ADBDevice?) {
        guard let device else { replaceDefault(.full(options)); return }
        guard bindingIssue(for: device) == nil else { return }
        setProtection(options.readOnlyMode, serial: device.serial)
        var values = ProjectionValues.full(options)
        values.readOnly = false
        saveLink(.init(custom: values), serial: device.serial)
    }

    func snapshot() -> ProjectionSnapshot {
        var state = ProjectionSnapshot(library: library(), muMuSerials: Set(muMuDevices.values))
        let all = defaults.dictionaryRepresentation()
        let prefix = deviceKey("")
        for key in all.keys {
            if key.hasPrefix(prefix) {
                let serial = String(key.dropFirst(prefix.count))
                state.labels[serial] = serial
                state.links[serial] = deviceLink(serial)
            } else if key.hasPrefix(Self.protectionPrefix) {
                let serial = String(key.dropFirst(Self.protectionPrefix.count))
                state.protection[serial] = defaults.bool(forKey: key)
                state.labels[serial] = serial
            }
        }
        return state
    }

    func persist(_ state: ProjectionSnapshot, from old: ProjectionSnapshot) throws {
        guard old.library.unreadable != true, state.library.unreadable != true else {
            throw ADBError.commandFailed("投屏方案库无法读取，已保留原始配置")
        }
        let encoder = JSONEncoder()
        let libraryData = try encoder.encode(state.library)
        var changes: [(String, Data?)] = []
        for serial in Set(state.links.keys).union(old.links.keys) where state.links[serial] != old.links[serial] {
            let link = state.links[serial] ?? .init()
            if let issue = state.library.bindingIssue(link, muMu: state.muMuSerials.contains(serial)) {
                throw ADBError.commandFailed(issue)
            }
            changes.append((serial, link.isEmpty ? nil : try encoder.encode(link)))
        }
        for (serial, data) in changes {
            // Only an explicit, validated replacement may supersede a damaged binding.
            if let prior = old.links[serial],
               old.library.bindingIssue(prior, muMu: old.muMuSerials.contains(serial)) != nil,
               let raw = defaults.object(forKey: deviceKey(serial)) {
                let key = Self.recoveryPrefix + serial
                var copies = defaults.dictionary(forKey: key) ?? [:]
                copies[UUID().uuidString] = raw
                defaults.set(copies, forKey: key)
            }
            defaults.set(data, forKey: deviceKey(serial))
        }
        for (serial, allowed) in state.protection where old.protection[serial] != allowed {
            setProtection(allowed, serial: serial)
        }
        if state.library != old.library { defaults.set(libraryData, forKey: Self.libraryKey) }
    }
}
