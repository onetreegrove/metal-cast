import Foundation
import MetalCastCore

/// nil means inherit, while 0 explicitly selects native size or adaptive FPS.
/// An explicit false can override a device that allows manual paste.
struct AppMirrorOverrides: Codable, Equatable, Sendable {
    var resolution: UInt16?
    var fps: UInt16?
    var bitrate: UInt32?
    var codec: String?
    var nativeDisplay: Bool?
    var closePolicy: AppWindowClosePolicy?
    var allowClipboardPaste: Bool?

    var isEmpty: Bool { self == Self() }

    mutating func applyPreset(_ preset: MirrorQualityPreset) {
        guard let p = preset.parameters else { return }
        resolution = p.resolution
        fps = p.fps
        bitrate = p.bitrate
        codec = p.codec
    }

    func applying(to base: AppMirrorOptions) -> AppMirrorOptions {
        var result = base
        result.selectedResolution = resolution ?? base.selectedResolution
        result.selectedFps = fps ?? base.selectedFps
        result.selectedBitrate = bitrate ?? base.selectedBitrate
        result.selectedCodec = codec ?? base.selectedCodec
        if let nativeDisplay { result.preferMuMuNativeDisplay = nativeDisplay }
        if let closePolicy { result.closePolicy = closePolicy }
        if let allowClipboardPaste { result.allowClipboardPaste = allowClipboardPaste }
        return result
    }
}

struct SavedAppSettings: Codable, Equatable {
    let space: AppSpace
    let profileSerial: UInt64?
    let name: String
    let overrides: AppMirrorOverrides
}

extension MirrorPreferenceStore {
    static let instancesPrefix = "MetalCast.AppOverrides.v1."

    func records(for serial: String) -> [String: Data] {
        defaults.dictionary(forKey: Self.instancesPrefix + serial) as? [String: Data] ?? [:]
    }

    func savedSettings(for app: AndroidApp, on device: ADBDevice) -> SavedAppSettings? {
        guard let data = records(for: device.serial)[app.id],
              let record = try? JSONDecoder().decode(SavedAppSettings.self, from: data),
              record.space == app.space else { return nil }
        return record
    }

    func saveOverrides(_ changes: AppMirrorOverrides, for app: AndroidApp, on device: ADBDevice,
                       profileSerial: UInt64? = nil) {
        let serial = profileSerial ?? savedSettings(for: app, on: device)?.profileSerial
        let entry = SavedAppSettings(space: app.space, profileSerial: serial, name: app.name, overrides: changes)
        guard let data = try? JSONEncoder().encode(entry) else { return }
        writeRecord(changes.isEmpty ? nil : data, id: app.id, serial: device.serial)
    }

    func replacedProfiles(on device: ADBDevice, serials: [Int: UInt64]) -> Set<String> {
        guard !serials.isEmpty else { return [] }
        return Set(records(for: device.serial).compactMap { id, data in
            guard let saved = try? JSONDecoder().decode(SavedAppSettings.self, from: data),
                  let previous = saved.profileSerial, let current = serials[saved.space.user],
                  previous != current else { return nil }
            return id
        })
    }

    func writeRecord(_ data: Data?, id: String, serial: String) {
        let key = Self.instancesPrefix + serial
        var entries = records(for: serial)
        guard entries[id] != data else { return }
        entries[id] = data
        if entries.isEmpty { defaults.removeObject(forKey: key) }
        else { defaults.set(entries, forKey: key) }
    }

    func resolveAppOptions(for device: ADBDevice, app: AndroidApp) -> AppMirrorOptions {
        let changes = savedSettings(for: app, on: device)?.overrides ?? AppMirrorOverrides()
        return changes.applying(to: loadAppOptions(for: device))
    }
}

extension SessionManager {
    func overrides(for app: AndroidApp, on device: ADBDevice) -> AppMirrorOverrides {
        preferences.savedSettings(for: app, on: device)?.overrides ?? AppMirrorOverrides()
    }

    func appOptions(for device: ADBDevice, app: AndroidApp) -> AppMirrorOptions {
        preferences.resolveAppOptions(for: device, app: app)
    }

    @discardableResult
    func saveOverrides(_ changes: AppMirrorOverrides, for app: AndroidApp, on device: ADBDevice,
                       expectedGeneration: UInt64?) -> Bool {
        guard generation == expectedGeneration, canManageApps(on: device),
              !packageOperations.contains(device.id), let catalog = cachedCatalog(for: device),
              catalog.user == app.space.parent, !catalog.isUnavailable(app),
              let current = catalog.apps.first(where: { $0.id == app.id && $0.space == app.space }),
              current.canLaunch, current.versionCode == app.versionCode else { return false }
        preferences.saveOverrides(changes, for: current, on: device, profileSerial: catalog.profileSerials[app.space.user])
        objectWillChange.send()
        if let mirror = session(for: device, app: current) {
            mirror.applyAppInput(appOptions(for: device, app: current).allowClipboardPaste)
            mirror.objectWillChange.send()
        }
        return true
    }
}
