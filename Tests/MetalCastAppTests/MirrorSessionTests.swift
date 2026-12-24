import AppKit
import MetalCastCore
import Testing
@testable import MetalCastApp

@MainActor
@Suite("Independent mirror windows")
struct MirrorSessionTests {
    private let a = ADBDevice(serial: "USB-A", state: .device, model: "Phone", transportId: "1")
    private let b = ADBDevice(serial: "192.0.2.3:5555", state: .device, model: "Phone", transportId: "2")

    private func waitForRemoval(_ session: MirrorSession, from manager: SessionManager) async throws {
        for _ in 0..<100 where manager.session(for: session.device) != nil {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        try #require(manager.session(for: session.device) == nil)
    }

    @Test("Reservations are synchronous, late callbacks cannot stop a replacement or a peer")
    func isolatedLaunches() async throws {
        var launches: [UUID] = []
        let manager = SessionManager { mirror in
            launches.append(mirror.id)
            try? await Task.sleep(nanoseconds: 10_000_000_000)
        }
        manager.applyDeviceList([a, b], generation: 1)
        manager.startOrFocus(device: a)
        manager.startOrFocus(device: a)
        manager.startOrFocus(device: b)
        let first = try #require(manager.session(for: a))
        let second = try #require(manager.session(for: b))
        #expect(!first.initiallyMuted && second.initiallyMuted)
        #expect(first.device.mirrorTitle != second.device.mirrorTitle)
        #expect(manager.selectedSession === first)
        manager.selectedDevice = b
        #expect(manager.selectedSession === second)
        for _ in 0..<100 where launches.count < 2 { try await Task.sleep(nanoseconds: 5_000_000) }
        #expect(Set(launches) == [first.id, second.id])
        #expect(launches.count == 2)

        first.stop(failure: "timeout")
        first.stop()
        manager.startOrFocus(device: a)
        #expect(manager.session(for: a) === first)
        try await waitForRemoval(first, from: manager)
        #expect(manager.failures[a.id] == "timeout")
        #expect(second.isCurrent)
        manager.startOrFocus(device: a)
        let next = try #require(manager.session(for: a))
        #expect(next.id != first.id)
        manager.didFinish(first, failure: "late")
        #expect(manager.session(for: a) === next)
        #expect(manager.failures[a.id] == nil)
        await manager.stopAllAndAwaitCleanup()
        #expect(manager.sessions.isEmpty)
        manager.startOrFocus(device: a)
        #expect(manager.sessions.isEmpty)
    }

    @Test("Replacement transports and stale tracker snapshots do not retarget windows")
    func staleBindings() async throws {
        let manager = SessionManager { _ in }
        manager.applyDeviceList([a, b], generation: 7)
        manager.startOrFocus(device: a)
        manager.startOrFocus(device: b)
        let first = try #require(manager.session(for: a))
        let second = try #require(manager.session(for: b))
        let reconnected = ADBDevice(serial: a.serial, state: .device, transportId: "3")
        manager.applyDeviceList([reconnected, b], generation: 7)
        #expect(!first.isCurrent && second.isCurrent)
        try await waitForRemoval(first, from: manager)
        #expect(manager.session(for: reconnected) == nil)
        manager.startOrFocus(device: a)
        #expect(manager.session(for: a) == nil)
        manager.startOrFocus(device: reconnected)
        let replacement = try #require(manager.session(for: reconnected))
        manager.applyDeviceList([], generation: 6)
        #expect(replacement.isCurrent && second.isCurrent)
        manager.applyDeviceList([reconnected, b], generation: 8)
        #expect(!replacement.isCurrent && !second.isCurrent)
        await manager.stopAllAndAwaitCleanup()
    }

    @Test("Per-device settings inherit old defaults, remain independent and stop only the affected mirror")
    func deviceSettings() async throws {
        let suite = "MetalCast.Tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(60, forKey: "MetalCast.Pref.selectedFps")
        defaults.set(false, forKey: "MetalCast.Pref.isAudioEnabled")
        let manager = SessionManager(defaults: defaults) { _ in }
        manager.applyDeviceList([a, b], generation: 1)
        #expect(manager.options.selectedFps == 60 && !manager.options.isAudioEnabled)
        manager.options.selectedFps = 120
        manager.options.presetID = "a.json"
        manager.startOrFocus(device: a)
        let first = try #require(manager.selectedSession)
        manager.options.selectedFps = 30
        #expect(first.options.selectedFps == 120)
        manager.selectedDevice = b
        #expect(manager.options.selectedFps == 60 && manager.options.presetID != "a.json")
        manager.startOrFocus(device: b)
        let second = try #require(manager.selectedSession)
        manager.options.readOnlyMode = true
        #expect(first.isCurrent && !second.isCurrent)
        try await waitForRemoval(second, from: manager)
        manager.startOrFocus(device: b)
        let readOnly = try #require(manager.selectedSession)
        #expect(readOnly.options.readOnlyMode && !readOnly.options.clipboardAllowed)
        manager.selectedDevice = a
        #expect(manager.options.selectedFps == 30 && manager.options.presetID == "a.json")
        manager.options.clipboardSyncEnabled = false
        #expect(!first.isCurrent && readOnly.isCurrent)
        await manager.stopAllAndAwaitCleanup()
    }

    @Test("Refocusing the same mirror starts a fresh clipboard session in both directions")
    func clipboardRefocus() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let clipboard = ClipboardManager(pasteboard: board)
        defer { clipboard.setOwner(nil) }
        let id = UUID()
        var sent: [String] = []
        clipboard.setOwner(id) { sent.append($0) }
        let previous = clipboard.lease.current
        clipboard.setOwner(nil)
        let inactive = clipboard.lease.current
        board.clearContents()
        board.setString("copied in background", forType: .string)
        clipboard.setOwner(id) { sent.append($0) }
        clipboard.checkMacClipboard()
        #expect(sent.isEmpty)
        for stale in [previous, inactive] {
            clipboard.handleDeviceClipboard("stale", from: id, version: stale)
        }
        #expect(board.string(forType: .string) == "copied in background")
        clipboard.handleDeviceClipboard("new from phone", from: id, version: clipboard.lease.current)
        #expect(board.string(forType: .string) == "new from phone")
        clipboard.checkMacClipboard()
        #expect(sent.isEmpty)
        board.clearContents()
        board.setString("new from Mac", forType: .string)
        clipboard.checkMacClipboard()
        #expect(sent == ["new from Mac"])
    }

    @Test("Clipboard handoff ignores previous content, background devices and delayed events")
    func clipboardHandoff() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let clipboard = ClipboardManager(pasteboard: board)
        defer { clipboard.setOwner(nil) }
        let first = UUID(), second = UUID()
        var toA: [String] = [], toB: [String] = []
        clipboard.setOwner(first) { toA.append($0) }
        let version = clipboard.lease.current
        board.clearContents()
        board.setString("from Mac", forType: .string)
        clipboard.checkMacClipboard()
        #expect(toA == ["from Mac"])
        clipboard.handleDeviceClipboard("from A", from: first, version: version)
        clipboard.setOwner(second) { toB.append($0) }
        clipboard.checkMacClipboard()
        #expect(toB.isEmpty)
        clipboard.handleDeviceClipboard("background A", from: first, version: clipboard.lease.current)
        #expect(board.string(forType: .string) == "from A")
        clipboard.setOwner(first) { toA.append($0) }
        clipboard.handleDeviceClipboard("stale A", from: first, version: version)
        #expect(board.string(forType: .string) == "from A")
        clipboard.setOwner(nil)
        clipboard.handleDeviceClipboard("inactive", from: first, version: clipboard.lease.current)
        #expect(board.string(forType: .string) == "from A")
    }
}
