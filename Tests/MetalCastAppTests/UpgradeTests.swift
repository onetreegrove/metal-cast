import Foundation
import MetalCastCore
import Testing
@testable import MetalCastApp

@MainActor
struct UpgradeTests {
    @Test("Upgrade keymaps, legacy options, script library and a pre-digest ledger on an isolated copy")
    func isolatedUpgrade() async throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let name = "MetalCast.UpgradeTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? fm.removeItem(at: temp)
        }

        let prior = temp.appendingPathComponent("prior")
        let live = temp.appendingPathComponent("MetalCast")
        let maps = "keymap"
        let scripts = "autoclick"
        let file = "file-transfer-ledger.json"
        try fm.createDirectory(at: prior, withIntermediateDirectories: true)
        // All five shipped JSON files are unchanged since v1.1.0.
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/keymap")
        try fm.copyItem(at: source, to: prior.appendingPathComponent(maps))
        let customName = "my-preset.json"
        try fm.copyItem(at: source.appendingPathComponent("test.json"),
                        to: prior.appendingPathComponent(maps).appendingPathComponent(customName))

        let doc = AutoScriptDocument(name: "旧脚本", task: ClickTask(steps: [.key(code: 4)]))
        try ScriptStore(directory: prior.appendingPathComponent(scripts)).save(doc)
        let entry = ADBLedgerEntry(taskId: UUID(), endpoint: try ADBServerEndpoint(port: 5037), serial: "test",
                                   transportId: "7", serverGeneration: 1, targetParentPhysicalPath: "/sdcard",
                                   tempDirName: ".metalcast-tmp-\(UUID())", finalTargetName: "old", state: .committing)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let bytes = try encoder.encode(ADBLedgerFile(entries: [entry]))
        try bytes.write(to: prior.appendingPathComponent(file))
        let device = ADBDevice(serial: "test", state: .device, transportId: "7")
        let store = MirrorPreferenceStore(defaults: defaults)
        let old = try JSONEncoder().encode(MirrorLaunchOptions(selectedFps: 45, readOnlyMode: true))
        let original = [store.key(device): old]
        defaults.setPersistentDomain(original, forName: name)
        try fm.copyItem(at: prior, to: live)

        let manager = KeyMapManager(searchDirectories: [(live.appendingPathComponent(maps).path, .custom),
                                                         (source.path, .builtin)])
        #expect(manager.loadErrors.isEmpty && manager.availablePresets.count == 6)
        #expect(manager.availablePresets.allSatisfy { $0.source == .custom })
        #expect(manager.availablePresets.contains { $0.fileName == customName })
        let options = store.load(for: device)
        #expect(options.readOnlyMode && options.selectedFps == 45)
        #expect(MirrorPreferenceStore(defaults: defaults).load(for: device).readOnlyMode)
        let lifted = try ScriptStore(directory: live.appendingPathComponent(scripts)).load()
        #expect(lifted.errors.isEmpty && lifted.documents.map(\.id) == [doc.id])
        let ledger = ADBLedgerStore(fileURL: live.appendingPathComponent(file))
        let pending = try #require(await ledger.entry(id: entry.id))
        #expect(pending.state == .pendingConfirmation && pending.uploadIdentity == nil)

        // Roll back only into a separate directory. Preserve new work and the
        // original bytes, including the old .committing state.
        let rollback = temp.appendingPathComponent("rollback")
        try fm.copyItem(at: prior, to: rollback)
        defaults.setPersistentDomain(original, forName: name)
        #expect(defaults.data(forKey: store.key(device)) == old)
        #expect(try Data(contentsOf: rollback.appendingPathComponent(file)) == bytes)
        #expect(try Data(contentsOf: live.appendingPathComponent(file)) != bytes)
        for folder in [maps, scripts] {
            for item in try fm.contentsOfDirectory(atPath: prior.appendingPathComponent(folder).path) {
                let path = "\(folder)/\(item)"
                #expect(fm.contentsEqual(atPath: live.appendingPathComponent(path).path,
                                         andPath: rollback.appendingPathComponent(path).path))
            }
        }
    }
}
