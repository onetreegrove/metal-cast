import Foundation
import MetalCastCore

enum ProjectionMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case full, app
    var id: Self { self }
    var title: String { self == .full ? "整机投屏" : "应用投屏" }
}

enum ScreenSource: String, Codable, CaseIterable, Sendable {
    case automatic = "自动", virtual = "虚拟屏", native = "MuMu 独立屏"
}

struct DisplaySize: Codable, Equatable, Hashable, Sendable {
    var width: Int
    var height: Int
    static let phone = Self(width: 720, height: 1280)
    static let hd = Self(width: 1080, height: 1920)
    static let physical = Self(width: 0, height: 0)
    var title: String { self == .physical ? "跟随物理屏" : "\(width) × \(height)" }
}

enum DisplayDirection: String, Codable, CaseIterable, Sendable {
    case original = "由尺寸决定", portrait = "竖屏", landscape = "横屏"
}

struct AppDisplaySettings: Codable, Equatable, Sendable {
    var source: ScreenSource = .automatic
    var size: DisplaySize = .phone
    var direction: DisplayDirection = .original
    var dpi = 300
    var longEdge: UInt16 = 1280

    static func legacy(_ preset: UInt16) -> Self {
        switch preset {
        case 720: return .init()
        case 1080: return .init(size: .hd, dpi: 420, longEdge: 1920)
        default: return .init(size: .physical, longEdge: 0)
        }
    }

    var oriented: DisplaySize {
        if (direction == .portrait && size.width > size.height) ||
            (direction == .landscape && size.height > size.width) {
            return DisplaySize(width: size.height, height: size.width)
        }
        return size
    }
}

enum InitialSize: Equatable, Codable, Hashable, Sendable {
    case remembered, adaptive, width(Int)
}
enum InitialPosition: String, CaseIterable, Codable, Sendable { case remembered = "记忆上次", center = "居中" }
enum InitialDock: String, CaseIterable, Codable, Sendable { case remembered = "记忆上次", right = "右侧", bottom = "底部" }
enum InitialToolbar: String, CaseIterable, Codable, Sendable { case remembered = "记忆上次", shown = "展开", hidden = "收起" }

struct WindowDefaults: Equatable, Codable, Sendable {
    var size: InitialSize = .remembered
    var position: InitialPosition = .remembered
    var dock: InitialDock = .remembered
    var toolbar: InitialToolbar = .remembered
}

/// Profiles have every field of their mode. A local patch uses the same schema
/// but nil means inherit. In particular false, 0 and equal values are explicit.
struct ProjectionValues: Codable, Equatable, Sendable {
    var edge: UInt16?
    var fps: UInt16?
    var bitrate: UInt32?
    var codec: String?
    var top: Bool?
    var window: InitialSize?
    var position: InitialPosition?
    var dock: InitialDock?
    var toolbar: InitialToolbar?
    var right: MirrorRightClickAction?
    var invert: Bool?

    var source: ScreenSource?
    var size: DisplaySize?
    var direction: DisplayDirection?
    var dpi: Int?
    var paste: Bool?
    var close: AppWindowClosePolicy?

    var orientation: MirrorCaptureOrientation?
    var readOnly: Bool?
    var sync: Bool?
    var keyMap: Bool?
    var preset: String?
    var audio: Bool?
    var audioSource: MirrorAudioSource?
    var duplicate: Bool?
    var volume: Float?
    var screenOff: Bool?
    var awake: Bool?
    var powerOff: Bool?
    var touches: Bool?

    // A single list drives merging, diff previews, legacy review and local reset.
    struct Field {
        let name: String
        let path: PartialKeyPath<ProjectionValues>
        let copy: (ProjectionValues, inout ProjectionValues) -> Void
        let differs: (ProjectionValues, ProjectionValues) -> Bool
        let present: (ProjectionValues) -> Bool
        let describe: (ProjectionValues) -> String

        init<T: Equatable>(_ name: String, _ key: WritableKeyPath<ProjectionValues, T?>) {
            self.name = name
            path = key
            copy = { $1[keyPath: key] = $0[keyPath: key] }
            differs = { $0[keyPath: key] != $1[keyPath: key] }
            present = { $0[keyPath: key] != nil }
            describe = { values in
                guard let value = values[keyPath: key] else { return "跟随" }
                switch value {
                case let toggle as Bool: return toggle ? "开启" : "关闭"
                case let size as DisplaySize: return size.title
                case let option as ScreenSource: return option.rawValue
                case let option as DisplayDirection: return option.rawValue
                case let option as MirrorRightClickAction: return option.title
                case let option as MirrorCaptureOrientation: return option.title
                case let option as AppWindowClosePolicy: return option.title
                case let option as MirrorAudioSource: return option.title
                case let option as InitialToolbar: return option.rawValue
                case let option as InitialDock: return option.rawValue
                case let option as InitialPosition: return option.rawValue
                case let option as InitialSize:
                    switch option {
                    case .remembered: return "记忆上次"
                    case .adaptive: return "自适应"
                    case .width(let points): return "\(points) pt"
                    }
                case let volume as Float: return "\(Int((volume * 100).rounded()))%"
                default: break
                }
                if key == \.fps { return values.fpsTitle }
                if key == \.edge { return values.edgeTitle }
                if key == \.bitrate { return values.rateTitle }
                if key == \.codec { return VideoEncoders.name(values.codec ?? "auto") }
                return String(describing: value)
            }
        }
    }

    static let fields: [Field] = [
        .init("编码长边", \.edge), .init("帧率", \.fps), .init("码率", \.bitrate), .init("编码", \.codec),
        .init("置顶", \.top), .init("窗口大小", \.window), .init("位置", \.position),
        .init("工具栏位置", \.dock), .init("工具栏显示", \.toolbar),
        .init("右键", \.right), .init("滚轮", \.invert), .init("屏幕来源", \.source),
        .init("尺寸", \.size), .init("方向", \.direction), .init("DPI", \.dpi),
        .init("中文输入与手动粘贴", \.paste), .init("关闭应用", \.close),
        .init("采集方向", \.orientation), .init("只读", \.readOnly), .init("双向剪贴板", \.sync),
        .init("键鼠映射", \.keyMap), .init("默认键位", \.preset), .init("音频", \.audio),
        .init("音频来源", \.audioSource), .init("手机发声", \.duplicate), .init("音量", \.volume),
        .init("启动息屏", \.screenOff), .init("保持唤醒", \.awake), .init("关窗息屏", \.powerOff),
        .init("触摸位置", \.touches)
    ]

    var count: Int { Self.fields.filter { $0.present(self) }.count }
    func merging(_ patch: Self) -> Self {
        var result = self
        for field in Self.fields where field.present(patch) { field.copy(patch, &result) }
        return result
    }

    func differing(from base: Self) -> Self {
        var result = Self()
        for field in Self.fields where field.differs(base, self) { field.copy(self, &result) }
        return result
    }

    static func base(_ mode: ProjectionMode) -> Self {
        mode == .full ? full(.init()) : app(.init())
    }

    static func full(_ options: MirrorLaunchOptions) -> Self {
        let layout = options.layout ?? .init()
        return Self(edge: options.selectedResolution, fps: options.selectedFps, bitrate: options.selectedBitrate,
                    codec: options.selectedCodec, top: options.alwaysOnTop, window: layout.size, position: layout.position,
                    dock: layout.dock, toolbar: layout.toolbar, right: options.rightClickAction, invert: options.invertScroll,
                    orientation: options.captureOrientation, readOnly: options.readOnlyMode, sync: options.clipboardSyncEnabled,
                    keyMap: options.keyMapEnabled, preset: options.presetID, audio: options.isAudioEnabled,
                    audioSource: options.audioSource, duplicate: options.audioDuplicate, volume: options.audioVolume,
                    screenOff: options.screenOffOnStart, awake: options.stayAwake, powerOff: options.powerOffOnClose,
                    touches: options.showTouches)
    }

    static func app(_ options: AppMirrorOptions) -> Self {
        let layout = options.layout ?? .init()
        let display = options.displaySettings
        return Self(edge: display.longEdge, fps: options.selectedFps, bitrate: options.selectedBitrate,
                    codec: options.selectedCodec, top: options.top ?? false, window: layout.size, position: layout.position,
                    dock: layout.dock, toolbar: layout.toolbar, right: options.right ?? .back, invert: options.invert ?? false,
                    source: options.preferMuMuNativeDisplay ? display.source : .virtual,
                    size: display.size, direction: display.direction, dpi: display.dpi,
                    paste: options.allowClipboardPaste, close: options.closePolicy)
    }

    var layout: WindowDefaults? {
        let result = WindowDefaults(size: window ?? .remembered, position: position ?? .remembered,
                                    dock: dock ?? .remembered, toolbar: toolbar ?? .remembered)
        return result == WindowDefaults() ? nil : result
    }

    func fullOptions(protected: Bool = false) -> MirrorLaunchOptions {
        MirrorLaunchOptions(selectedResolution: edge ?? 0, selectedFps: fps ?? 0, selectedBitrate: bitrate ?? 16_000_000,
            selectedCodec: codec ?? "h264", isAudioEnabled: audio ?? true, screenOffOnStart: screenOff ?? false,
            stayAwake: awake ?? true, alwaysOnTop: top ?? false, audioVolume: volume ?? 1,
            audioSource: audioSource ?? .output, audioDuplicate: duplicate ?? false,
            clipboardSyncEnabled: sync ?? true, powerOffOnClose: powerOff ?? false, showTouches: touches ?? false,
            readOnlyMode: protected || readOnly == true, captureOrientation: orientation ?? .auto,
            rightClickAction: right ?? .back, invertScroll: invert ?? false, keyMapEnabled: keyMap ?? true,
            presetID: preset ?? "gameforpeace.json", layout: layout)
    }

    var appOptions: AppMirrorOptions {
        let display = AppDisplaySettings(source: source ?? .automatic, size: size ?? .phone, direction: direction ?? .original,
                                         dpi: dpi ?? 300, longEdge: edge ?? 1280)
        let preset: UInt16 = display.size == .phone ? 720 : display.size == .hd ? 1080 : 0
        var options = AppMirrorOptions(selectedResolution: preset, selectedFps: fps ?? 30,
                                       selectedBitrate: bitrate ?? 8_000_000, selectedCodec: codec ?? "h264",
                                       preferMuMuNativeDisplay: source != .virtual)
        if paste == false { options.allowClipboardPaste = false }
        options.closePolicy = close ?? .mirrorOnly
        var legacy = AppDisplaySettings.legacy(preset)
        if source == .virtual { legacy.source = .virtual }
        options.display = legacy == display ? nil : display
        options.layout = layout
        options.top = top == true ? true : nil
        options.right = right == .back ? nil : right
        options.invert = invert == true ? true : nil
        return options
    }

    var validationError: String? {
        if let edge, edge != 0 && (!(256...8192).contains(edge) || edge % 2 != 0) { return "编码长边应为 256–8192 的偶数，或 0 表示不限。" }
        if let fps, fps > 240 { return "帧率应为 0–240。" }
        if let bitrate, !(100_000...200_000_000).contains(bitrate) { return "码率应为 0.1–200 Mbps。" }
        if let size, size != .physical, [size.width, size.height].contains(where: { !(320...8192).contains($0) || $0 % 2 != 0 }) {
            return "虚拟屏宽高应为 320–8192 的偶数。"
        }
        if let dpi, !(120...640).contains(dpi) { return "DPI 应为 120–640。" }
        if case let .width(width) = window, !(240...3840).contains(width) { return "窗口宽度应为 240–3840 pt。" }
        if let volume, !(0...1).contains(volume) { return "音量应为 0–100%。" }
        return nil
    }

    var edgeTitle: String { edge == 0 ? "不限" : "\(edge ?? 0) px" }
    var fpsTitle: String { fps == 0 ? "不限" : "\(fps ?? 0) fps" }
    var rateTitle: String { (Double(bitrate ?? 0) / 1_000_000).formatted(.number.precision(.fractionLength(0...3))) + " Mbps" }
    var summary: String { [edgeTitle, fpsTitle, rateTitle, VideoEncoders.name(codec ?? "h264")].joined(separator: " · ") }
}

struct ProjectionLink: Codable, Equatable, Sendable {
    var profileID: UUID?
    var custom = ProjectionValues()
    var legacy = false
    var isEmpty: Bool { profileID == nil && custom == ProjectionValues() }
}

struct ProjectionProfile: Identifiable, Codable, Equatable {
    var id = UUID()
    var mode: ProjectionMode
    var name: String
    var detail = ""
    var values: ProjectionValues

    func matches(_ query: String) -> Bool {
        let words = query.split(whereSeparator: \.isWhitespace)
        let text = "\(name) \(detail) \(values.summary)"
        return words.allSatisfy { text.localizedStandardContains(String($0)) }
    }
}

struct ProjectionLibrary: Codable, Equatable {
    var profiles: [ProjectionProfile] = []
    var defaults: [ProjectionMode: UUID] = [:]
    // Pre-v2 global read-only applied to both modes, including unknown devices.
    var legacyProtection = false
    var unreadable: Bool?

    func list(_ mode: ProjectionMode) -> [ProjectionProfile] { profiles.filter { $0.mode == mode } }
    func profile(_ mode: ProjectionMode, _ id: UUID?) -> ProjectionProfile? {
        profiles.first { $0.id == (id ?? defaults[mode]) && $0.mode == mode }
    }

    func resolve(_ mode: ProjectionMode, _ link: ProjectionLink, parent: ProjectionValues? = nil) -> ProjectionValues {
        let base = link.profileID == nil ? parent : nil
        let selected = profile(mode, link.profileID) ?? profile(mode, nil)
        return (base ?? ProjectionValues.base(mode).merging(selected?.values ?? .init())).merging(link.custom)
    }

    func uniqueName(_ proposed: String, mode: ProjectionMode) -> String {
        let taken = Set(list(mode).map { $0.name.lowercased() })
        var name = proposed
        var i = 2
        while taken.contains(name.lowercased()) { name = "\(proposed) \(i)"; i += 1 }
        return name
    }

    @discardableResult
    mutating func put(_ input: ProjectionProfile) -> Bool {
        var profile = input
        profile.name = input.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !profile.name.isEmpty, profile.values.validationError == nil,
              !profiles.contains(where: { $0.mode == profile.mode && $0.id != profile.id &&
                  $0.name.caseInsensitiveCompare(profile.name) == .orderedSame }) else { return false }
        let base = ProjectionValues.base(profile.mode)
        guard !ProjectionValues.fields.contains(where: { $0.present(profile.values) && !$0.present(base) }) else { return false }
        profile.values = base.merging(profile.values)
        if let i = profiles.firstIndex(where: { $0.id == profile.id }) {
            guard profiles[i].mode == profile.mode else { return false }
            profiles[i] = profile
        } else { profiles.append(profile) }
        if defaults[profile.mode] == nil { defaults[profile.mode] = profile.id }
        return true
    }

    static func initial(_ mode: ProjectionMode) -> [ProjectionProfile] {
        let base = ProjectionValues.base(mode)
        func plan(_ name: String, _ detail: String, _ patch: ProjectionValues) -> ProjectionProfile {
            .init(mode: mode, name: name, detail: detail, values: base.merging(patch))
        }
        let daily = plan("日常使用", "日常浏览与操作", .init(edge: mode == .app ? 1920 : 0, fps: 60, bitrate: 16_000_000))
        if mode == .full {
            return [daily, plan("高清游戏", "高帧率 · 启动息屏", .init(fps: 120, bitrate: 32_000_000, codec: "h265", screenOff: true)),
                    plan("低带宽", "无线网络 · 关闭音频", .init(edge: 1280, fps: 30, bitrate: 6_000_000, audio: false))]
        }
        return [daily, plan("游戏高清", "高帧率 · 横竖屏自适应", .init(edge: 0, fps: 120, bitrate: 32_000_000,
                        codec: "h265", window: .adaptive, toolbar: .hidden, size: .hd, dpi: 420, close: .ask)),
                plan("游戏挂机", "多窗口 · 低占用", .init(edge: 960, fps: 15, bitrate: 3_000_000, top: true,
                        window: .width(360), toolbar: .hidden, paste: false)),
                plan("办公聊天", "窗口置顶 · 关闭时停止应用", .init(fps: 30, top: true, close: .stopApp))]
    }

    mutating func restore(_ mode: ProjectionMode) {
        for var item in Self.initial(mode) {
            if list(mode).contains(where: { saved in
                let suffix = saved.name.dropFirst(item.name.count + 1)
                let restored = saved.name.hasPrefix(item.name + " ") && Int(suffix) != nil
                return saved.values == item.values && saved.detail == item.detail && (saved.name == item.name || restored)
            }) { continue }
            item.name = uniqueName(item.name, mode: mode)
            put(item)
        }
    }
}
