import Foundation
import MetalCastCore

enum InitialSize: Equatable, Codable, Hashable, Sendable {
    case remembered, adaptive, width(Int)
}
enum InitialWindowMode: String, CaseIterable, Codable, Sendable {
    case remembered = "记忆上次"
    case workspace = "工作台模式"
    case compact = "精简模式"
    case immersive = "沉浸模式"
}

enum InitialPosition: String, CaseIterable, Codable, Sendable { case remembered = "记忆上次", center = "居中" }
enum InitialDock: String, CaseIterable, Codable, Sendable { case remembered = "记忆上次", right = "右侧", bottom = "底部" }
enum InitialToolbar: String, CaseIterable, Codable, Sendable { case remembered = "记忆上次", shown = "展开", hidden = "收起" }

struct WindowDefaults: Equatable, Codable, Sendable {
    var mode: InitialWindowMode = .remembered
    var size: InitialSize = .remembered
    var position: InitialPosition = .remembered
    var dock: InitialDock = .remembered
    var toolbar: InitialToolbar = .remembered
}

// Older launch snapshots have a layout but no mode.
extension WindowDefaults {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = try c.decodeIfPresent(InitialWindowMode.self, forKey: .mode) ?? .remembered
        size = try c.decode(InitialSize.self, forKey: .size)
        position = try c.decode(InitialPosition.self, forKey: .position)
        dock = try c.decode(InitialDock.self, forKey: .dock)
        toolbar = try c.decode(InitialToolbar.self, forKey: .toolbar)
    }
}

/// Profiles have every field of full-device mirroring. A local patch uses the
/// same schema where nil means inherit. In particular false, 0 and equal values are explicit.
struct ProjectionValues: Codable, Equatable, Sendable {
    var edge: UInt16?
    var fps: UInt16?
    var bitrate: UInt32?
    var codec: String?
    var top: Bool?
    var windowMode: InitialWindowMode?
    var window: InitialSize?
    var position: InitialPosition?
    var dock: InitialDock?
    var toolbar: InitialToolbar?
    var right: MirrorRightClickAction?
    var invert: Bool?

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
                case let option as MirrorRightClickAction: return option.title
                case let option as MirrorCaptureOrientation: return option.title
                case let option as MirrorAudioSource: return option.title
                case let option as InitialWindowMode: return option.rawValue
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
        .init("置顶", \.top), .init("初始窗口模式", \.windowMode), .init("窗口大小", \.window), .init("位置", \.position),
        .init("工具栏位置", \.dock), .init("工具栏显示", \.toolbar),
        .init("右键", \.right), .init("滚轮", \.invert),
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

    static let base = full(.init())

    static func full(_ options: MirrorLaunchOptions) -> Self {
        let layout = options.layout ?? .init()
        return Self(edge: options.selectedResolution, fps: options.selectedFps, bitrate: options.selectedBitrate,
                    codec: options.selectedCodec, top: options.alwaysOnTop, windowMode: layout.mode,
                    window: layout.size, position: layout.position,
                    dock: layout.dock, toolbar: layout.toolbar, right: options.rightClickAction, invert: options.invertScroll,
                    orientation: options.captureOrientation, readOnly: options.readOnlyMode, sync: options.clipboardSyncEnabled,
                    keyMap: options.keyMapEnabled, preset: options.presetID, audio: options.isAudioEnabled,
                    audioSource: options.audioSource, duplicate: options.audioDuplicate, volume: options.audioVolume,
                    screenOff: options.screenOffOnStart, awake: options.stayAwake, powerOff: options.powerOffOnClose,
                    touches: options.showTouches)
    }

    var layout: WindowDefaults? {
        let result = WindowDefaults(mode: windowMode ?? .remembered, size: window ?? .remembered,
                                    position: position ?? .remembered, dock: dock ?? .remembered, toolbar: toolbar ?? .remembered)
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

    var validationError: String? {
        if let edge, edge != 0 && (!(256...8192).contains(edge) || edge % 2 != 0) { return "编码长边应为 256–8192 的偶数，或 0 表示不限。" }
        if let fps, fps > 240 { return "帧率应为 0–240。" }
        if let bitrate, !(100_000...200_000_000).contains(bitrate) { return "码率应为 0.1–200 Mbps。" }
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
    // Unset means automatic. Explicitly following the global star is a user choice.
    var followsGlobal: Bool?
    var custom = ProjectionValues()
    var legacy = false
    // Runtime marker only. An absent record follows defaults, an unreadable record never does.
    var unreadable = false
    private enum CodingKeys: CodingKey { case profileID, followsGlobal, custom, legacy }
    var isEmpty: Bool { !unreadable && profileID == nil && followsGlobal != true && custom == ProjectionValues() }
}

struct ProjectionProfile: Identifiable, Codable, Equatable {
    var id = UUID()
    var mode: String = "full"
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
    var defaultProfileID: UUID?
    var muMuDailyID: UUID?
    private static let currentPresetVersion = 2
    private var presetVersion = Self.currentPresetVersion
    // Pre-v2 global read-only applied to unknown devices.
    var legacyProtection = false
    var unreadable: Bool?

    private enum CodingKeys: String, CodingKey {
        case profiles, defaults, legacyProtection, unreadable, presetVersion, muMuDailyID
    }

    init(profiles: [ProjectionProfile] = [], defaultProfileID: UUID? = nil,
         legacyProtection: Bool = false, unreadable: Bool? = nil) {
        self.profiles = profiles
        self.defaultProfileID = defaultProfileID
        self.legacyProtection = legacyProtection
        self.unreadable = unreadable
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let all = try c.decode([ProjectionProfile].self, forKey: .profiles)
        profiles = all.filter { $0.mode == "full" }
        // dev encoded `[ProjectionMode: UUID]` as a flat alternating JSON array
        // `["app", "<uuid>", "full", "<uuid>"]`, while v3 writes `{"full": "<uuid>"}`.
        if try !c.contains(.defaults) || c.decodeNil(forKey: .defaults) {
            defaultProfileID = nil
        } else if let map = try? c.decode([String: UUID].self, forKey: .defaults) {
            defaultProfileID = map["full"]
        } else if let pairs = try? c.decode([String].self, forKey: .defaults), pairs.count.isMultiple(of: 2) {
            var found: UUID?
            var i = 0
            while i + 1 < pairs.count {
                if pairs[i] == "full" {
                    guard let id = UUID(uuidString: pairs[i + 1]) else {
                        throw DecodingError.dataCorruptedError(
                            forKey: .defaults, in: c, debugDescription: "Invalid UUID for full default profile."
                        )
                    }
                    found = id
                    break
                }
                i += 2
            }
            defaultProfileID = found
        } else {
            throw DecodingError.dataCorruptedError(
                forKey: .defaults,
                in: c,
                debugDescription: "Expected defaults as a dictionary or alternating key/value array."
            )
        }
        legacyProtection = try c.decodeIfPresent(Bool.self, forKey: .legacyProtection) ?? false
        unreadable = try c.decodeIfPresent(Bool.self, forKey: .unreadable)
        presetVersion = try c.decodeIfPresent(Int.self, forKey: .presetVersion) ?? 0
        muMuDailyID = try c.decodeIfPresent(UUID.self, forKey: .muMuDailyID)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(profiles, forKey: .profiles)
        try c.encode(presetVersion, forKey: .presetVersion)
        try c.encodeIfPresent(muMuDailyID, forKey: .muMuDailyID)
        let map = defaultProfileID.map { ["full": $0] } ?? [:]
        try c.encode(map, forKey: .defaults)
        try c.encode(legacyProtection, forKey: .legacyProtection)
        try c.encodeIfPresent(unreadable, forKey: .unreadable)
    }

    func profile(_ id: UUID?) -> ProjectionProfile? {
        profiles.first { $0.id == (id ?? defaultProfileID) }
    }

    func selectedProfile(_ link: ProjectionLink, muMu: Bool) -> ProjectionProfile? {
        if link.unreadable { return nil }
        if let id = link.profileID { return profile(id) }
        if muMu, link.followsGlobal != true, let id = muMuDailyID { return profile(id) }
        return profile(nil)
    }

    func bindingIssue(_ link: ProjectionLink, muMu: Bool = false) -> String? {
        if unreadable == true { return "投屏方案库无法读取，已保留原始配置并启用只读。" }
        if link.unreadable { return "设备配置无法读取，当前仅可只读投屏。请重新选择方案或恢复跟随。" }
        let automatic = muMu && link.followsGlobal != true ? muMuDailyID : nil
        let requested = link.profileID ?? automatic ?? defaultProfileID
        if (requested != nil || !profiles.isEmpty) && profile(requested) == nil {
            return "关联的投屏方案不存在，当前仅可只读投屏。请重新选择方案。"
        }
        return nil
    }

    func resolve(_ link: ProjectionLink, muMu: Bool = false) -> ProjectionValues {
        let selected = selectedProfile(link, muMu: muMu)
        var values = ProjectionValues.base.merging(selected?.values ?? .init()).merging(link.custom)
        // Apply this last, even when an old override explicitly requested control.
        if bindingIssue(link, muMu: muMu) != nil { values.readOnly = true }
        return values
    }

    func uniqueName(_ proposed: String) -> String {
        let taken = Set(profiles.map { $0.name.lowercased() })
        var name = proposed
        var i = 2
        while taken.contains(name.lowercased()) { name = "\(proposed) \(i)"; i += 1 }
        return name
    }

    @discardableResult
    mutating func put(_ input: ProjectionProfile) -> Bool {
        var profile = input
        profile.mode = "full"
        profile.name = input.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !profile.name.isEmpty, profile.values.validationError == nil,
              !profiles.contains(where: { $0.id != profile.id &&
                  $0.name.caseInsensitiveCompare(profile.name) == .orderedSame }) else { return false }
        let base = ProjectionValues.base
        guard !ProjectionValues.fields.contains(where: { $0.present(profile.values) && !$0.present(base) }) else { return false }
        profile.values = base.merging(profile.values)
        if let i = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[i] = profile
        } else { profiles.append(profile) }
        if defaultProfileID == nil { defaultProfileID = profile.id }
        return true
    }

    private static let muMuDailyName = "MuMu 日常"
    private static func muMuPresets() -> [ProjectionProfile] {
        let daily = ProjectionValues.full(MirrorLaunchOptions().muMuBudget)
        let multiple = daily.merging(.init(edge: 1280, fps: 15, bitrate: 2_000_000, audio: false))
        return [
            .init(name: muMuDailyName, detail: "原分辨率 · 开启音频", values: daily),
            .init(name: "MuMu 多开", detail: "多窗口 · 关闭音频", values: multiple)
        ]
    }

    // Only offer new presets once. Keep empty libraries, custom names and device links intact.
    mutating func upgradePresets() -> Bool {
        guard presetVersion < Self.currentPresetVersion, unreadable != true else { return false }
        if presetVersion == 0, !profiles.isEmpty {
            for preset in Self.muMuPresets() where !profiles.contains(where: {
                $0.name.caseInsensitiveCompare(preset.name) == .orderedSame
            }) {
                profiles.append(preset)
                if preset.name == Self.muMuDailyName { muMuDailyID = preset.id }
            }
        } else if presetVersion == 1, let daily = Self.muMuPresets().first {
            // v1 had no preset identity. Avoid adopting unrelated same-name custom profiles.
            muMuDailyID = profiles.first { $0.name == daily.name && $0.detail == daily.detail }?.id
        }
        presetVersion = Self.currentPresetVersion
        return true
    }

    static func initial() -> [ProjectionProfile] {
        let base = ProjectionValues.base
        func plan(_ name: String, _ detail: String, _ patch: ProjectionValues) -> ProjectionProfile {
            .init(name: name, detail: detail, values: base.merging(patch))
        }
        return [
            plan("日常使用", "日常浏览与操作", .init(edge: 0, fps: 60, bitrate: 16_000_000)),
            plan("高清游戏", "高帧率 · 启动息屏", .init(fps: 120, bitrate: 32_000_000, codec: "h265", screenOff: true)),
            plan("低带宽", "无线网络 · 关闭音频", .init(edge: 1280, fps: 30, bitrate: 6_000_000, audio: false))
        ] + muMuPresets()
    }

    mutating func restore() {
        for var item in Self.initial() {
            let daily = item.name == Self.muMuDailyName && muMuDailyID == nil
            if let existing = profiles.first(where: { saved in
                let suffix = saved.name.dropFirst(item.name.count + 1)
                let restored = saved.name.hasPrefix(item.name + " ") && Int(suffix) != nil
                return ProjectionValues.base.merging(saved.values) == item.values && saved.detail == item.detail && (saved.name == item.name || restored)
            }) {
                if daily { muMuDailyID = existing.id }
                continue
            }
            item.name = uniqueName(item.name)
            if put(item), daily { muMuDailyID = item.id }
        }
    }
}
