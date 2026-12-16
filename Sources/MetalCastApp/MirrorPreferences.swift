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
        case .light: return "浅色 Aqua"
        case .dark: return "暗色 DarkAqua"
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

/// Chosen for one launch only. Never persist a clipboard grant or silently reopen an app.
struct AppProjection: Equatable, Sendable {
    enum Screen: Sendable { case virtual, muMuVirtual, muMuNative }

    let app: AndroidApp
    var allowClipboardPaste = false
    var screen: Screen = .virtual
    var restartDisplay: Int?
    /// One-shot quality override for this single app window launch (memory-only, never persisted).
    var oneShotQuality: AppMirrorOptions?

    mutating func prepareForReconnect() {
        allowClipboardPaste = false
        oneShotQuality = nil
        restartDisplay = nil
    }
}

enum AppWindowClosePolicy: String, Codable, CaseIterable, Sendable {
    case mirrorOnly, stopApp, ask

    var title: String {
        switch self {
        case .mirrorOnly: return "仅停止投屏"
        case .stopApp: return "同时关闭应用"
        case .ask: return "每次询问"
        }
    }
}

/// Separate per-device & global-default configuration for Application Mirroring windows.
/// Kept completely isolated from full-device `MirrorLaunchOptions` so changing app quality
/// never mutates full-device settings or audio/privacy permissions.
struct AppMirrorOptions: Codable, Equatable, Sendable {
    var selectedResolution: UInt16 = 720
    var selectedFps: UInt16 = 30
    var selectedBitrate: UInt32 = 8_000_000
    var selectedCodec = "h264"
    var preferMuMuNativeDisplay = true

    // Keep existing v1 preferences decodable, including custom quality and display source.
    var savedClosePolicy: AppWindowClosePolicy?
    var closePolicy: AppWindowClosePolicy {
        get { savedClosePolicy ?? .mirrorOnly }
        set { savedClosePolicy = newValue == .mirrorOnly ? nil : newValue }
    }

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

    var shortSummary: String {
        let res = selectedResolution == 0 ? "原生原画" : "\(selectedResolution)P"
        let fps = selectedFps == 0 ? "自适应帧率" : "\(selectedFps) fps"
        let mbps = "\(selectedBitrate / 1_000_000) Mbps"
        return "\(res) · \(fps) · \(mbps) · \(VideoEncoders.name(selectedCodec))"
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
        let res = selectedResolution == 0 ? "原生原画" : "最长边 \(selectedResolution) px"
        let fps = selectedFps == 0 ? "自适应帧率" : "\(selectedFps) fps"
        let mbps = "\(selectedBitrate / 1_000_000) Mbps"
        return "\(res) · \(fps) · \(mbps) · \(VideoEncoders.name(selectedCodec))"
    }

    func applyingAppOptions(_ appOptions: AppMirrorOptions) -> Self {
        var result = self
        result.selectedResolution = appOptions.selectedResolution
        result.selectedFps = appOptions.selectedFps
        result.selectedBitrate = appOptions.selectedBitrate
        result.selectedCodec = appOptions.selectedCodec
        return result
    }

    func forAppDisplay() -> Self {
        var result = self
        result.isAudioEnabled = false
        result.alwaysOnTop = false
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

    static let keepMenuBarResidentKey = "MetalCast.Pref.keepMenuBarResident"
    static let autoMuteAdditionalWindowsKey = "MetalCast.Pref.autoMuteAdditionalWindows"

    private func key(_ device: ADBDevice?) -> String {
        let prefix = "MetalCast.MirrorOptions.v1."
        return prefix + (device.map { "device." + $0.serial } ?? "default")
    }

    private func appKey(_ device: ADBDevice?) -> String {
        let prefix = "MetalCast.AppMirrorOptions.v1."
        return prefix + (device.map { "device." + $0.serial } ?? "default")
    }

    var keepMenuBarResident: Bool {
        get { defaults.object(forKey: Self.keepMenuBarResidentKey) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Self.keepMenuBarResidentKey) }
    }

    var autoMuteAdditionalWindows: Bool {
        get { defaults.object(forKey: Self.autoMuteAdditionalWindowsKey) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Self.autoMuteAdditionalWindowsKey) }
    }

    func hasCustomOptions(for device: ADBDevice) -> Bool {
        defaults.data(forKey: key(device)) != nil
    }

    func hasCustomAppOptions(for device: ADBDevice) -> Bool {
        defaults.data(forKey: appKey(device)) != nil
    }

    var hasGlobalDefaultAppOptions: Bool {
        defaults.data(forKey: appKey(nil)) != nil
    }

    func resolveAppOptions(for device: ADBDevice, oneShot: AppMirrorOptions?) -> AppMirrorOptions {
        if let oneShot {
            return oneShot
        }
        return loadAppOptions(for: device)
    }

    func resetOptions(for device: ADBDevice) {
        defaults.removeObject(forKey: key(device))
    }

    func resetAppOptions(for device: ADBDevice) {
        defaults.removeObject(forKey: appKey(device))
    }

    func save(_ options: MirrorLaunchOptions, for device: ADBDevice?) {
        if let data = try? JSONEncoder().encode(options) {
            defaults.set(data, forKey: key(device))
        }
    }

    func saveAppOptions(_ options: AppMirrorOptions, for device: ADBDevice?) {
        if let data = try? JSONEncoder().encode(options) {
            defaults.set(data, forKey: appKey(device))
        }
    }

    func loadAppOptions(for device: ADBDevice?) -> AppMirrorOptions {
        if let data = defaults.data(forKey: appKey(device)),
           let options = try? JSONDecoder().decode(AppMirrorOptions.self, from: data) {
            return options
        }
        if device != nil {
            return loadAppOptions(for: nil)
        }
        return AppMirrorOptions()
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
