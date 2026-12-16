import Foundation
import MetalCastCore

public enum MirrorAudioSource: String, CaseIterable, Codable, Sendable {
    case output
    case mic

    public var title: String {
        switch self {
        case .output: return "系统媒体"
        case .mic: return "手机麦克风"
        }
    }
}

public enum MirrorRightClickAction: String, CaseIterable, Codable, Sendable {
    case back
    case home
    case ignore

    public var title: String {
        switch self {
        case .back: return "返回"
        case .home: return "主屏幕"
        case .ignore: return "不拦截"
        }
    }
}

public enum MirrorCaptureOrientation: String, CaseIterable, Codable, Sendable {
    case auto
    case portrait
    case landscape90
    case landscape270

    public var title: String {
        switch self {
        case .auto: return "自动"
        case .portrait: return "竖屏 0°"
        case .landscape90: return "横屏 90°"
        case .landscape270: return "横屏 270°"
        }
    }

    public var serverArg: String? {
        switch self {
        case .auto: return nil
        case .portrait: return "@0"
        case .landscape90: return "@90"
        case .landscape270: return "@270"
        }
    }
}

extension ADBDevice {
    var mirrorTitle: String {
        let transport = isWifi ? "Wi-Fi" : "USB"
        let tag = transportId.map { "#\($0)" } ?? serial
        return "\(model ?? "Android") · \(transport) \(tag)"
    }
}

/// Chosen for one launch only. Never persist a clipboard grant or silently reopen an app.
struct AppProjection: Equatable, Sendable {
    enum Screen: Sendable { case virtual, muMuVirtual, muMuNative }

    let app: AndroidApp
    var allowClipboardPaste = false
    var screen: Screen = .virtual
    var restartDisplay: Int?
}

/// Value snapshot. Only explicitly live settings are applied to an existing server.
struct MirrorLaunchOptions: Codable, Equatable, Sendable {
    var selectedResolution: UInt16 = 0
    var selectedFps: UInt16 = 0
    var selectedBitrate: UInt32 = 16_000_000
    var selectedCodec = "h264"
    var isAudioEnabled = true
    var screenOffOnStart = false
    var stayAwake = true
    var alwaysOnTop = false
    var audioVolume: Float = 1
    var audioSource = MirrorAudioSource.output
    var audioDuplicate = false
    var clipboardSyncEnabled = true
    var powerOffOnClose = false
    var showTouches = false
    var readOnlyMode = false
    var captureOrientation = MirrorCaptureOrientation.auto
    var rightClickAction = MirrorRightClickAction.back
    var invertScroll = false
    var keyMapEnabled = true
    var presetID = "gameforpeace.json"

    var clipboardAllowed: Bool { !readOnlyMode && clipboardSyncEnabled }

    func forAppDisplay() -> Self {
        var result = self
        result.isAudioEnabled = false
        result.clipboardSyncEnabled = false
        result.stayAwake = false
        result.screenOffOnStart = false
        result.powerOffOnClose = false
        result.showTouches = false
        result.captureOrientation = .auto
        result.keyMapEnabled = false
        if result.rightClickAction == .home { result.rightClickAction = .back }
        return result
    }
}

struct MirrorPreferenceStore {
    let defaults: UserDefaults
    private func key(_ device: ADBDevice?) -> String {
        let prefix = "MetalCast.MirrorOptions.v1."
        return prefix + (device.map { "device." + $0.serial } ?? "default")
    }

    func save(_ options: MirrorLaunchOptions, for device: ADBDevice?) {
        if let data = try? JSONEncoder().encode(options) {
            defaults.set(data, forKey: key(device))
        }
    }

    func load(for device: ADBDevice?) -> MirrorLaunchOptions {
        if let data = defaults.data(forKey: key(device)),
           let options = try? JSONDecoder().decode(MirrorLaunchOptions.self, from: data) {
            return options
        }
        if device != nil { return load(for: nil) }

        // Read pre-multi-window preferences until the user saves a new default.
        var value = MirrorLaunchOptions()
        func setting<T>(_ name: String, _ fallback: T) -> T {
            (defaults.object(forKey: "MetalCast.Pref." + name) as? T) ?? fallback
        }
        value.selectedResolution = UInt16(clamping: setting("selectedResolution", 0))
        value.selectedFps = UInt16(clamping: setting("selectedFps", 0))
        value.selectedBitrate = UInt32(clamping: setting("selectedBitrate", 16_000_000))
        value.selectedCodec = setting("selectedCodec", "h264") == "h265" ? "h265" : "h264"
        value.audioVolume = max(0, min(1, defaults.float(forKey: "MetalCast.Pref.audioVolume")))
        if defaults.object(forKey: "MetalCast.Pref.audioVolume") == nil { value.audioVolume = 1 }
        value.audioSource = MirrorAudioSource(rawValue: setting("audioSource", "")) ?? .output
        value.captureOrientation = MirrorCaptureOrientation(rawValue: setting("captureOrientation", "")) ?? .auto
        value.rightClickAction = MirrorRightClickAction(rawValue: setting("rightClickAction", "")) ?? .back
        value.isAudioEnabled = setting("isAudioEnabled", value.isAudioEnabled)
        value.screenOffOnStart = setting("screenOffOnStart", value.screenOffOnStart)
        value.stayAwake = setting("stayAwake", value.stayAwake)
        value.alwaysOnTop = setting("alwaysOnTop", value.alwaysOnTop)
        value.audioDuplicate = setting("audioDuplicate", value.audioDuplicate)
        value.clipboardSyncEnabled = setting("clipboardSyncEnabled", value.clipboardSyncEnabled)
        value.powerOffOnClose = setting("powerOffOnClose", value.powerOffOnClose)
        value.showTouches = setting("showTouches", value.showTouches)
        value.readOnlyMode = setting("readOnlyMode", value.readOnlyMode)
        value.invertScroll = setting("invertScroll", value.invertScroll)
        value.keyMapEnabled = defaults.object(forKey: "MetalCast.KeyMap.isEnabled") as? Bool ?? true
        if let preset = defaults.string(forKey: "MetalCast.KeyMap.selectedPresetId") {
            if preset == "none" { value.keyMapEnabled = false }
            else { value.presetID = preset }
        }
        return value
    }
}
