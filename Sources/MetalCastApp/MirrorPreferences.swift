import AppKit
import Foundation
import MetalCastCore

public enum AppAppearanceMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "暗色"
        }
    }

    public var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

public enum MirrorQualityPreset: String, CaseIterable, Codable, Sendable, Identifiable {
    case multiWindow
    case balanced
    case smooth
    case custom

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .multiWindow: return "多窗省资源"
        case .balanced: return "均衡"
        case .smooth: return "流畅优先"
        case .custom: return "自定义"
        }
    }

    public var summary: String { summary(for: nil) }

    func summary(for encoders: VideoEncoders?) -> String {
        guard let params = parameters else { return "自定义编码与分辨率参数" }
        let size = params.resolution == 0 ? "原生原画" : "最长边 \(params.resolution) px"
        let codec: String
        if let encoders {
            codec = encoders.resolved(params.codec).map(VideoEncoders.name) ?? "无兼容编码器"
        } else {
            codec = VideoEncoders.name(params.codec)
        }
        return "\(size) · \(params.fps) fps · \(params.bitrate / 1_000_000) Mbps · \(codec)"
    }

    public static func matching(resolution: UInt16, fps: UInt16, bitrate: UInt32, codec: String) -> Self {
        let normalizedCodec = codec == "h265" ? "h265" : "h264"
        if resolution == 720 && fps == 30 && bitrate == 8_000_000 && normalizedCodec == "h264" {
            return .multiWindow
        }
        if resolution == 1080 && fps == 60 && bitrate == 16_000_000 && normalizedCodec == "h264" {
            return .balanced
        }
        if resolution == 0 && fps == 120 && bitrate == 32_000_000 && normalizedCodec == "h265" {
            return .smooth
        }
        return .custom
    }

    public var parameters: (resolution: UInt16, fps: UInt16, bitrate: UInt32, codec: String)? {
        switch self {
        case .multiWindow: return (720, 30, 8_000_000, "h264")
        case .balanced: return (1080, 60, 16_000_000, "h264")
        case .smooth: return (0, 120, 32_000_000, "h265")
        case .custom: return nil
        }
    }
}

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
    var layout: WindowDefaults?

    var clipboardAllowed: Bool { !readOnlyMode && clipboardSyncEnabled }

    var qualityPreset: MirrorQualityPreset {
        MirrorQualityPreset.matching(
            resolution: selectedResolution,
            fps: selectedFps,
            bitrate: selectedBitrate,
            codec: selectedCodec
        )
    }

    mutating func applyPreset(_ preset: MirrorQualityPreset) {
        guard let params = preset.parameters else { return }
        selectedResolution = params.resolution
        selectedFps = params.fps
        selectedBitrate = params.bitrate
        selectedCodec = params.codec
    }

    var videoShortSummary: String {
        let res = selectedResolution == 0 ? "不限长边" : "最长边 \(selectedResolution) px"
        let fps = selectedFps == 0 ? "自适应帧率" : "\(selectedFps) fps"
        let mbps = ProjectionValues(bitrate: selectedBitrate).rateTitle
        return "\(res) · \(fps) · \(mbps) · \(VideoEncoders.name(selectedCodec))"
    }
}

struct MirrorPreferenceStore {
    let defaults: UserDefaults
    // Device detection belongs to a live ADB transport. Only user choices go to disk.
    var muMuDevices: [ADBDevice.ID: String] = [:]

    static let keepMenuBarResidentKey = "MetalCast.Pref.keepMenuBarResident"
    static let autoMuteAdditionalWindowsKey = "MetalCast.Pref.autoMuteAdditionalWindows"
    static let returnToLauncherOnLastCloseKey = "MetalCast.Pref.returnToLauncherOnLastClose"

    static let fullPrefix = "MetalCast.MirrorOptions.v1."

    func key(_ device: ADBDevice?) -> String {
        Self.fullPrefix + (device.map { "device." + $0.serial } ?? "default")
    }

    var keepMenuBarResident: Bool {
        get { defaults.object(forKey: Self.keepMenuBarResidentKey) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Self.keepMenuBarResidentKey) }
    }

    var autoMuteAdditionalWindows: Bool {
        get { defaults.object(forKey: Self.autoMuteAdditionalWindowsKey) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Self.autoMuteAdditionalWindowsKey) }
    }

    var returnToLauncherOnLastClose: Bool {
        get { defaults.object(forKey: Self.returnToLauncherOnLastCloseKey) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Self.returnToLauncherOnLastCloseKey) }
    }

    func legacyGlobalFull() -> MirrorLaunchOptions {
        if let data = defaults.data(forKey: key(nil)),
           let options = try? JSONDecoder().decode(MirrorLaunchOptions.self, from: data) { return options }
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
