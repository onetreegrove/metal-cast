import Foundation

public enum KeyMapPresetSource: String, Hashable, Sendable {
    case builtin
    case custom

    public var badgeTitle: String {
        switch self {
        case .builtin: return "内置"
        case .custom: return "JSON"
        }
    }
}

public struct KeyMapPreset: Identifiable, Hashable, Sendable {
    public var id: String { fileName }
    public let fileName: String
    public let displayName: String
    public let shortTitle: String
    public let filePath: String
    public let source: KeyMapPresetSource
    public let keysCount: Int
    public let switchKeyLabel: String?
    public let summary: String

    public init(
        fileName: String,
        displayName: String,
        shortTitle: String,
        filePath: String,
        source: KeyMapPresetSource,
        keysCount: Int,
        switchKeyLabel: String?,
        summary: String
    ) {
        self.fileName = fileName
        self.displayName = displayName
        self.shortTitle = shortTitle
        self.filePath = filePath
        self.source = source
        self.keysCount = keysCount
        self.switchKeyLabel = switchKeyLabel
        self.summary = summary
    }
}

@MainActor
public final class KeyMapManager: ObservableObject {
    public static let shared = KeyMapManager()

    private enum PrefKey {
        static let isEnabled = "MetalCast.KeyMap.isEnabled"
        static let selectedPresetId = "MetalCast.KeyMap.selectedPresetId"
        static let pinnedPresetIds = "MetalCast.KeyMap.pinnedPresetIds"
    }

    @Published public var availablePresets: [KeyMapPreset] = []
    @Published public private(set) var loadErrors: [String] = []
    @Published public private(set) var revision = 0
    @Published public var isEnabled: Bool = true {
        didSet {
            guard !isRestoringState else { return }
            UserDefaults.standard.set(isEnabled, forKey: PrefKey.isEnabled)
        }
    }
    @Published public var selectedPresetId: String = "gameforpeace.json" {
        didSet {
            guard !isRestoringState else { return }
            UserDefaults.standard.set(selectedPresetId, forKey: PrefKey.selectedPresetId)
        }
    }
    @Published public var pinnedPresetIds: [String] = [] {
        didSet {
            guard !isRestoringState else { return }
            UserDefaults.standard.set(pinnedPresetIds, forKey: PrefKey.pinnedPresetIds)
        }
    }

    private var profileCache: [String: KeyMapProfile] = [:]
    private var isRestoringState = false

    private init() {
        restoreState()
        refreshPresets()
    }

    private func restoreState() {
        isRestoringState = true
        defer { isRestoringState = false }

        let defaults = UserDefaults.standard
        if defaults.object(forKey: PrefKey.isEnabled) != nil {
            isEnabled = defaults.bool(forKey: PrefKey.isEnabled)
        } else {
            isEnabled = true
        }

        if let storedId = defaults.string(forKey: PrefKey.selectedPresetId), !storedId.isEmpty {
            if storedId == "none" {
                isEnabled = false
                selectedPresetId = "gameforpeace.json"
            } else {
                selectedPresetId = storedId
            }
        } else {
            selectedPresetId = "gameforpeace.json"
        }

        if let storedPins = defaults.stringArray(forKey: PrefKey.pinnedPresetIds) {
            pinnedPresetIds = storedPins
        } else if defaults.object(forKey: PrefKey.pinnedPresetIds) == nil {
            pinnedPresetIds = ["gameforpeace.json", "tiktok.json"]
        } else {
            pinnedPresetIds = []
        }
    }

    public var selectedPreset: KeyMapPreset? {
        availablePresets.first(where: { $0.id == selectedPresetId }) ?? availablePresets.first
    }

    public var activePreset: KeyMapPreset? {
        guard isEnabled else { return nil }
        return selectedPreset
    }

    public var activeProfile: KeyMapProfile? {
        guard let preset = activePreset else { return nil }
        return loadProfile(from: preset.filePath)
    }

    public var pinnedPresets: [KeyMapPreset] {
        pinnedPresetIds.compactMap { id in
            availablePresets.first(where: { $0.id == id })
        }
    }

    public func isPinned(_ presetId: String) -> Bool {
        pinnedPresetIds.contains(presetId)
    }

    public func togglePin(_ presetId: String) {
        if let idx = pinnedPresetIds.firstIndex(of: presetId) {
            pinnedPresetIds.remove(at: idx)
        } else {
            pinnedPresetIds.append(presetId)
        }
    }

    public func selectPreset(_ presetId: String, autoEnable: Bool = true) {
        selectedPresetId = presetId
        if autoEnable && !isEnabled {
            isEnabled = true
        }
    }

    public func refreshPresets() {
        profileCache.removeAll()
        loadErrors.removeAll()
        defer { revision &+= 1 }
        var presets: [KeyMapPreset] = []
        var seenFileNames = Set<String>()

        for (dir, source) in resolveSearchDirectories() {
            guard FileManager.default.fileExists(atPath: dir) else { continue }
            do {
                let files = try FileManager.default.contentsOfDirectory(atPath: dir)
                for file in files where file.hasSuffix(".json") {
                    guard !seenFileNames.contains(file) else { continue }
                    seenFileNames.insert(file)

                    let fullPath = (dir as NSString).appendingPathComponent(file)
                    let displayName = friendlyName(for: file)
                    let shortTitle = extractShortTitle(from: displayName)
                    guard let profile = loadProfile(from: fullPath) else { continue }
                    let meta = extractProfileMetadata(from: profile)

                    presets.append(
                        KeyMapPreset(
                            fileName: file,
                            displayName: displayName,
                            shortTitle: shortTitle,
                            filePath: fullPath,
                            source: source,
                            keysCount: meta.keysCount,
                            switchKeyLabel: meta.switchKeyLabel,
                            summary: meta.summary
                        )
                    )
                }
            } catch {
                print("⚠️ [KeyMapManager] 读取目录失败 \(dir): \(error.localizedDescription)")
            }
        }

        presets.sort { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        self.availablePresets = presets

        if !presets.isEmpty && !presets.contains(where: { $0.id == selectedPresetId }) {
            selectedPresetId = presets[0].id
        }
    }

    public func loadProfile(from path: String) -> KeyMapProfile? {
        if let cached = profileCache[path] {
            return cached
        }

        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let decoder = JSONDecoder()
            let profile = try decoder.decode(KeyMapProfile.self, from: data)
            profileCache[path] = profile
            print("🎮 [KeyMapManager] 成功加载按键映射配置: \(path)")
            return profile
        } catch {
            let reason: String
            if case DecodingError.dataCorrupted(let context) = error { reason = context.debugDescription }
            else { reason = error.localizedDescription }
            let message = "\(URL(fileURLWithPath: path).lastPathComponent) · \(reason)"
            if !loadErrors.contains(message) { loadErrors.append(message) }
            print("❌ [KeyMapManager] 解析配置失败 \(path): \(error)")
            return nil
        }
    }

    private func friendlyName(for fileName: String) -> String {
        switch fileName.lowercased() {
        case "gameforpeace.json":
            return "和平精英 / PUBG Mobile"
        case "tiktok.json":
            return "抖音 / TikTok 短视频 (滑动/点赞)"
        case "identityv.json":
            return "第五人格 / Identity V"
        case "frag.json":
            return "FRAG Pro Shooter 射击"
        case "test.json":
            return "按键调试预设 (测试多点/拖拽)"
        default:
            return (fileName as NSString).deletingPathExtension
        }
    }

    private func extractShortTitle(from displayName: String) -> String {
        let strippedAscii = displayName.replacingOccurrences(
            of: #"\s*\([^)]*\)"#,
            with: "",
            options: .regularExpression
        )
        let strippedCJK = strippedAscii.replacingOccurrences(
            of: #"\s*（[^）]*）"#,
            with: "",
            options: .regularExpression
        )
        let primary = strippedCJK.split(separator: "/").first.map {
            String($0).trimmingCharacters(in: .whitespacesAndNewlines)
        } ?? strippedCJK.trimmingCharacters(in: .whitespacesAndNewlines)
        return primary.isEmpty ? displayName : primary
    }

    private func formatKeyToken(_ rawKey: String?) -> String? {
        guard let rawKey = rawKey?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawKey.isEmpty else { return nil }
        switch rawKey {
        case "Key_QuoteLeft": return "~"
        case "RightButton": return "右键"
        case "LeftButton": return "左键"
        case "MiddleButton": return "中键"
        case "Key_Space": return "Space"
        case "Key_Up": return "↑"
        case "Key_Down": return "↓"
        case "Key_Left": return "←"
        case "Key_Right": return "→"
        case "Key_Escape": return "Esc"
        case "Key_Tab": return "Tab"
        case "Key_Return": return "Enter"
        case "Key_Alt": return "Alt"
        case "Key_Control": return "Ctrl"
        case "Key_Shift": return "Shift"
        case "Key_Equal": return "="
        default:
            if rawKey.hasPrefix("Key_") {
                return String(rawKey.dropFirst(4))
            }
            return rawKey
        }
    }

    private func extractProfileMetadata(from profile: KeyMapProfile?) -> (keysCount: Int, switchKeyLabel: String?, summary: String) {
        guard let profile else {
            return (0, nil, "JSON 解析失败，请检查格式")
        }

        var count = 0
        var hasSteerWheel = false
        var steerSummary = "WASD 摇杆"
        var commentParts: [String] = []
        var seenComments = Set<String>()

        for node in profile.keyMapNodes {
            if node.type == .steerWheel {
                count += 4
                if !hasSteerWheel {
                    hasSteerWheel = true
                    let up = formatKeyToken(node.upKey) ?? "W"
                    let left = formatKeyToken(node.leftKey) ?? "A"
                    let down = formatKeyToken(node.downKey) ?? "S"
                    let right = formatKeyToken(node.rightKey) ?? "D"
                    steerSummary = (up == "W" && left == "A" && down == "S" && right == "D")
                        ? "WASD 摇杆"
                        : "\(up)\(left)\(down)\(right) 摇杆"
                }
            } else {
                count += 1
                if let rawComment = node.comment?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !rawComment.isEmpty {
                    let keyPrefix = formatKeyToken(node.key).map { "\($0) " } ?? ""
                    let concise = keyPrefix + rawComment
                    if !seenComments.contains(rawComment) {
                        seenComments.insert(rawComment)
                        commentParts.append(concise)
                    }
                }
            }
        }

        let switchLabel: String?
        if let mouseMap = profile.mouseMoveMap {
            count += 1
            if let smallEyes = mouseMap.smallEyes {
                count += 1
                let eyeTitle = smallEyes.comment?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "小眼睛"
                let eyeKey = formatKeyToken(smallEyes.key).map { "\($0) " } ?? ""
                if !seenComments.contains(eyeTitle) {
                    seenComments.insert(eyeTitle)
                    commentParts.insert("\(eyeKey)\(eyeTitle)", at: 0)
                }
            }
            switchLabel = formatKeyToken(profile.switchKey)
        } else {
            switchLabel = nil
        }

        var summaryParts: [String] = []
        if hasSteerWheel {
            summaryParts.append(steerSummary)
        }
        for part in commentParts where summaryParts.count < 5 {
            summaryParts.append(part)
        }
        let summary = summaryParts.isEmpty ? "自定义键鼠映射配置" : summaryParts.joined(separator: " · ")

        return (count, switchLabel, summary)
    }

    private func resolveSearchDirectories() -> [(path: String, source: KeyMapPresetSource)] {
        var dirs: [(path: String, source: KeyMapPresetSource)] = []

        // 1. User Application Support folder: ~/Library/Application Support/MetalCast/keymap
        if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let userKeymapDir = appSupport.appendingPathComponent("MetalCast/keymap").path
            if !FileManager.default.fileExists(atPath: userKeymapDir) {
                try? FileManager.default.createDirectory(atPath: userKeymapDir, withIntermediateDirectories: true)
            }
            dirs.append((userKeymapDir, .custom))
        }

        // 2. Main App Bundle Resources
        if let resPath = Bundle.main.resourcePath {
            dirs.append(((resPath as NSString).appendingPathComponent("keymap"), .builtin))
        }
        let bundleKeymap = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/keymap").path
        dirs.append((bundleKeymap, .builtin))

        // 3. Development local path
        let sourceRelative = URL(fileURLWithPath: #file)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/keymap").path
        dirs.append((sourceRelative, .builtin))

        return dirs
    }
}
