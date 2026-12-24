import AppKit
import MetalCastCore
import SwiftUI
import Testing
@testable import MetalCastApp

@MainActor
@Suite("Reusable projection profiles and per-field inheritance")
struct ProjectionProfileTests {
    let a = ADBDevice(serial: "A", state: .device, transportId: "8")
    let b = ADBDevice(serial: "B", state: .device, transportId: "9")

    private func isolated(_ test: (MirrorPreferenceStore) async throws -> Void) async throws {
        let name = "MetalCast.ProfileTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try await test(MirrorPreferenceStore(defaults: defaults))
    }

    @Test("Device overrides preserve explicit zero, false and equal values across profile edits")
    func resolution() async throws {
        try await isolated { store in
            let initial = store.library()
            var daily = try #require(initial.profile(nil))
            store.saveLink(.init(custom: .init(fps: 30, top: true, invert: false)), serial: a.serial)
            let fixed = ProjectionLink(profileID: daily.id, custom: .init(edge: 0, fps: daily.values.fps, invert: false))
            store.saveLink(fixed, serial: b.serial)
            let optsA = store.load(for: a)
            #expect(optsA.selectedFps == 30 && optsA.alwaysOnTop && !optsA.invertScroll)
            let optsB = store.load(for: b)
            #expect(optsB.selectedFps == 60 && optsB.selectedResolution == 0 && !optsB.alwaysOnTop)

            let old = store.snapshot()
            var next = old
            daily.name = "新名字"
            daily.values.fps = 90
            daily.values.invert = true
            daily.values.bitrate = 3_500_000
            #expect(next.library.put(daily) == true)
            try store.persist(next, from: old)

            let reopened = MirrorPreferenceStore(defaults: store.defaults)
            let resultB = reopened.load(for: b)
            #expect(resultB.selectedFps == 60 && !resultB.invertScroll && resultB.selectedBitrate == 3_500_000)
            #expect(reopened.load(for: a).selectedFps == 30)
            #expect(reopened.library().profile(fixed.profileID)?.name == "新名字")

            store.saveLink(.init(), serial: a.serial)
            #expect(store.load(for: a).selectedFps == 90)
            #expect(store.load(for: b).selectedFps == 60)
        }
    }

    @Test("Deleting a default replaces or freezes only direct links", arguments: [true, false])
    func deletion(freeze: Bool) async throws {
        try await isolated { store in
            let library = store.library()
            let oldDefault = try #require(library.profile(nil))
            let other = try #require(library.profiles.first { $0.name == "低带宽" })
            store.saveLink(.init(profileID: oldDefault.id, custom: .init(fps: 10)), serial: a.serial)
            let old = store.snapshot()
            #expect(old.references(oldDefault, direct: true).count == 1)
            var next = old
            #expect(next.delete(oldDefault, replacement: other.id, freeze: freeze) == true)
            try store.persist(next, from: old)
            #expect(store.load(for: a).selectedFps == 10)
            #expect(store.deviceLink(a.serial).profileID == (freeze ? nil : other.id))
            #expect(store.load(for: b).selectedFps == 30)
            #expect(store.library().defaultProfileID == other.id)
        }
    }

    @Test("The last profile may be removed permanently. Restoring copies is explicit and idempotent")
    func emptyLibrary() async throws {
        try await isolated { store in
            let old = store.snapshot()
            var state = old
            for item in old.library.profiles {
                let replacement = state.library.profiles.first { $0.id != item.id }
                #expect(state.delete(item, replacement: replacement?.id, freeze: true) == true)
            }
            try store.persist(state, from: old)
            var library = store.library()
            #expect(library.profiles.isEmpty && library.defaultProfileID == nil)
            #expect(store.load(for: nil) == MirrorLaunchOptions())
            let item = ProjectionProfile(name: "日常使用", values: .init(fps: 23))
            #expect(library.put(item) == true)
            #expect(library.put(.init(name: " 日常使用 ", values: .init())) == false)
            #expect(library.profile(nil)?.id == item.id)
            library.restore()
            let restored = library
            library.restore()
            #expect(library == restored)
            #expect(library.profiles.count == ProjectionLibrary.initial().count + 1)
            #expect(library.profile(nil)?.values.fps == 23)
        }
    }

    @Test("MuMu presets use the runtime limits and leave the global default alone")
    func muMuPresets() async throws {
        try await isolated { store in
            let library = store.library()
            #expect(library.profile(nil)?.name == "日常使用")
            let daily = try #require(library.profiles.first { $0.name == "MuMu 日常" })
            let multiple = try #require(library.profiles.first { $0.name == "MuMu 多开" })
            #expect(daily.values.fullOptions() == MirrorLaunchOptions().muMuBudget)
            #expect(daily.values.edge == 0 && daily.values.audio == true)
            #expect(multiple.values.edge == 1280 && multiple.values.fps == 15)
            #expect(multiple.values.bitrate == 2_000_000 && multiple.values.audio == false)
            for preset in [daily, multiple] {
                let options = preset.values.fullOptions()
                #expect(options == options.muMuBudget)
                #expect(options.selectedCodec == "h264" && preset.values.windowMode == .remembered)
                store.saveLink(.init(profileID: preset.id), serial: a.serial)
                #expect(store.load(for: a) == options)
                #expect(store.load(for: b).selectedFps == 60)
            }
        }
    }

    @Test("Existing libraries get only missing MuMu presets once, even after deletion")
    func upgradeMuMuPresets() async throws {
        try await isolated { store in
            let id = UUID()
            let old = """
            {"profiles":[{"id":"\(id)","mode":"full","name":"MuMu 日常","detail":"自定义","values":{"fps":20}}],"defaults":{"full":"\(id)"}}
            """
            store.defaults.set(Data(old.utf8), forKey: MirrorPreferenceStore.libraryKey)
            store.saveLink(.init(profileID: id, custom: .init(top: true)), serial: a.serial)
            let state = store.snapshot()
            #expect(state.library.muMuDailyID == nil)
            #expect(state.library.profiles.map(\.name) == ["MuMu 日常", "MuMu 多开"])
            #expect(state.library.defaultProfileID == id && state.links[a.serial]?.profileID == id)
            #expect(state.effective(a.serial).fps == 20 && state.effective(a.serial).top == true)
            #expect(store.snapshot() == state)
            var next = state
            let multiple = try #require(next.library.profiles.last)
            #expect(next.delete(multiple, replacement: id, freeze: false) == true)
            try store.persist(next, from: state)
            #expect(store.snapshot() == next)

            store.defaults.set(Data(#"{"profiles":[]}"#.utf8), forKey: MirrorPreferenceStore.libraryKey)
            #expect(store.library().profiles.isEmpty)
        }
    }

    @Test("MuMu follows its own default until the user picks a profile or the global star")
    func muMuSelection() async throws {
        try await isolated { store in
            let session = SessionManager(defaults: store.defaults) { _ in }
            let library = store.library()
            let dailyID = try #require(library.muMuDailyID)
            let multiple = try #require(library.profiles.first { $0.name == "MuMu 多开" })
            session.applyDeviceList([a, b], generation: 1)
            session.recognizeMuMu(a)
            #expect(session.options.selectedFps == 30)
            #expect(store.deviceLink(a.serial).isEmpty)
            #expect(session.projectionSnapshot().profileID(a.serial) == dailyID)
            #expect(session.preferences.load(for: b).selectedFps == 60)
            #expect(session.globalDefaultFullOptions.selectedFps == 60)

            session.options.alwaysOnTop = true
            session.applyDeviceList([a, b], generation: 2)
            #expect(session.options.selectedFps == 60)
            session.recognizeMuMu(a)
            #expect(session.options.alwaysOnTop && session.options.selectedFps == 30)
            store.saveLink(.init(profileID: multiple.id, custom: .init(fps: 12)), serial: a.serial)
            session.applyDeviceList([a, b], generation: 3)
            session.recognizeMuMu(a)
            #expect(session.options.selectedFps == 12 && !session.options.isAudioEnabled)
            #expect(session.projectionSnapshot().profileID(a.serial) == multiple.id)
            store.saveLink(.init(followsGlobal: true), serial: a.serial)
            session.applyDeviceList([a, b], generation: 4)
            session.recognizeMuMu(a)
            #expect(session.options.selectedFps == 60)
            #expect(session.projectionSnapshot().profileID(a.serial) == library.defaultProfileID)
            #expect(session.updateFullOptions(nil, for: a) { _ in true })
            #expect(session.options.selectedFps == 30)
            await session.stopAllAndAwaitCleanup()
        }
    }

    @Test("Existing daily profiles retain their identity on rename and fall back safely on deletion")
    func muMuDailyMigration() async throws {
        try await isolated { store in
            var library = store.library()
            let id = try #require(library.muMuDailyID)
            library.muMuDailyID = nil
            var data = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(library)) as? [String: Any])
            data["presetVersion"] = 1
            store.defaults.set(try JSONSerialization.data(withJSONObject: data), forKey: MirrorPreferenceStore.libraryKey)
            let old = store.snapshot()
            #expect(old.library.muMuDailyID == id)
            var next = old
            next.muMuSerials = [a.serial]
            var daily = try #require(next.library.profile(id))
            daily.name = "模拟器默认"
            daily.values.fps = 22
            #expect(next.library.put(daily) == true)
            #expect(next.effective(a.serial).fps == 22)
            #expect(next.delete(daily, replacement: library.defaultProfileID, freeze: false) == true)
            #expect(next.effective(a.serial).fps == 60)
            next.library.restore()
            #expect(next.effective(a.serial).fps == 30)
        }
    }

    @Test("Old snapshots keep explicit privacy choices and legacy device protection")
    func migration() async throws {
        try await isolated { store in
            var full = MirrorLaunchOptions(selectedResolution: 1080, selectedFps: 45, readOnlyMode: true,
                                           rightClickAction: .ignore, invertScroll: true)
            let encoder = JSONEncoder()
            let old = try encoder.encode(full)
            store.defaults.set(old, forKey: store.key(nil))
            full.readOnlyMode = false
            full.selectedResolution = 720
            full.rightClickAction = .home
            store.defaults.set(try encoder.encode(full), forKey: store.key(a))
            let migrated = store.library()
            #expect(store.defaults.dictionary(forKey: MirrorPreferenceStore.backupKey)?[store.key(nil)] as? Data == old)
            #expect(!store.protected(a.serial) && store.protected(b.serial))
            #expect(store.load(for: a).selectedResolution == 720)
            #expect(store.load(for: b).selectedResolution == 1080)
            #expect(store.deviceLink(a.serial).legacy)
            #expect(store.deviceLink(a.serial).custom.fps == 45)
            #expect(migrated == store.library())
        }
    }

    @Test("Profile changes update live input, preserve launch parameters and recheck affected windows after confirmation")
    func running() async throws {
        try await isolated { store in
            let session = SessionManager(defaults: store.defaults) { _ in }
            session.applyDeviceList([a, b], generation: 1)
            session.startOrFocus(device: a)
            session.startOrFocus(device: b)
            let active = try #require(session.session(for: a))
            let peer = try #require(session.session(for: b))

            let old = session.projectionSnapshot()
            var state = old
            var plan = try #require(state.library.profile(nil))
            plan.values.invert = true
            plan.values.fps = 22
            #expect(state.library.put(plan) == true)
            #expect(session.commitProjection(state, from: old) { $0.stops.isEmpty })
            #expect(active.options.selectedFps == 60)

            let base = session.projectionSnapshot()
            var readonly = base
            var full = try #require(readonly.library.profile(nil))
            full.values.readOnly = true
            #expect(readonly.library.put(full) == true)
            #expect(!session.commitProjection(readonly, from: base) { _ in false })
            #expect(active.isCurrent && peer.isCurrent && !store.load(for: b).readOnlyMode)
            #expect(session.commitProjection(readonly, from: base) { Set($0.stops.keys) == [active.id, peer.id] })
            #expect(!active.isCurrent && !peer.isCurrent)

            let current = session.projectionSnapshot()
            var protected = current
            protected.protection[a.serial] = true
            let refused = session.commitProjection(protected, from: current) { _ in
                store.saveLink(.init(custom: .init(fps: 19)), serial: a.serial)
                return true
            }
            #expect(!refused && !store.protected(a.serial))
            await session.stopAllAndAwaitCleanup()
        }
    }

    @Test("Catalog search, sorting and direct reference filters scale beyond a handful of profiles")
    func catalog() throws {
        var library = ProjectionLibrary()
        library.restore()
        for i in 1...40 { #expect(library.put(.init(name: "自建 \(i)", values: .init(fps: UInt16(i)))) == true) }
        var filter = ProfileFilter()
        filter.query = "30 fps"
        #expect(filter.results(library, counts: [:]).contains { $0.name == "自建 30" })
        filter.query = "H.265"
        #expect(filter.results(library, counts: [:]).map(\.name) == ["高清游戏"])
        filter.query = ""
        filter.sort(.fps)
        let rows = filter.results(library, counts: [:])
        #expect(rows.first?.id == library.defaultProfileID && rows[1].values.fps == 1)
        filter.sort(.fps)
        #expect(filter.results(library, counts: [:])[1].values.fps == 120)
        filter.sort(.fps)
        #expect(filter.column == nil)
        filter.usage = .used
        #expect(filter.results(library, counts: [rows[2].id: 2]) == [rows[2]])
    }

    @Test func initialWindowModeInheritanceAndLegacyLayouts() async throws {
        let old = Data(#"{"size":{"adaptive":{}},"position":"居中","dock":"底部","toolbar":"收起"}"#.utf8)
        let layout = try JSONDecoder().decode(WindowDefaults.self, from: old)
        #expect(layout == WindowDefaults(size: .adaptive, position: .center, dock: .bottom, toolbar: .hidden))
        try await isolated { store in
            let snapshot = store.snapshot()
            var next = snapshot
            var profile = try #require(next.library.profile(nil))
            profile.values.windowMode = .immersive
            #expect(next.library.put(profile) == true)
            next.links[a.serial] = .init(custom: .init(windowMode: .remembered))
            try store.persist(next, from: snapshot)
            #expect(store.load(for: b).layout?.mode == .immersive)
            #expect(store.snapshot().effective(a.serial).windowMode == .remembered)
            store.resetOptions(for: a)
            #expect(store.load(for: a).layout?.mode == .immersive)
        }
    }

    @Test("All full-device profile fields round-trip and validate boundaries")
    func fields() throws {
        let layout = WindowDefaults(mode: .immersive, size: .width(360), position: .center, dock: .bottom, toolbar: .hidden)
        let full = MirrorLaunchOptions(selectedResolution: 1440, selectedFps: 90, selectedCodec: "auto",
            screenOffOnStart: true, audioVolume: 0.75, audioSource: .mic, powerOffOnClose: true,
            showTouches: true, captureOrientation: .landscape270, keyMapEnabled: false, layout: layout)
        #expect(ProjectionValues.full(full).fullOptions() == full)
        #expect(ProjectionValues(edge: 333).validationError != nil)
        #expect(ProjectionValues(fps: 300).validationError != nil)
        #expect(ProjectionValues(edge: 0, fps: 0).validationError == nil)
        #expect(Set(ProjectionValues.fields.map(\.path)).count == ProjectionValues.fields.count)
    }
}

extension ProjectionProfileTests {
    @Test("Catalog and device editor fit compact and wide windows without saving anything",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_MOCK_RENDERER"] == "1"))
    func layout() async throws {
        _ = NSApplication.shared
        try await isolated { store in
            let session = SessionManager(defaults: store.defaults) { _ in }
            session.applyDeviceList([a], generation: 1)
            let appearance = AppAppearanceManager(defaults: store.defaults)
            let navigation = PreferencesNavigation(.globalDefaults)
            let root = PreferencesView(navigation: navigation, session: session, appearance: appearance)
            let state = store.snapshot()
            for (label, content, size) in [
                ("library", AnyView(root), NSSize(width: 974, height: 626)),
                ("compact", AnyView(root), NSSize(width: 680, height: 380)),
                ("device", AnyView(DeviceSettingsView(session: session, device: a,
                    showingScopeSheet: .constant(false), guardEdits: ProjectionEditGuard())), NSSize(width: 680, height: 500)),
                ("fields", AnyView(ProjectionFieldsView(base: .base, patch: .constant(.init()), source: "方案")),
                 NSSize(width: 505, height: 400))
            ] {
                let rect = NSRect(origin: .zero, size: size)
                let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                defer { window.close() }
                let controller = NSHostingController(rootView: content.foregroundStyle(MCTheme.textPrimary).background(MCTheme.windowBackground))
                window.contentViewController = controller
                window.setContentSize(size)
                await Task.yield()
                controller.view.layoutSubtreeIfNeeded()
                #expect(controller.sizeThatFits(in: size) == size, "\(label)")
            }
            #expect(store.snapshot() == state)
            await session.stopAllAndAwaitCleanup()
        }
    }
}

extension ProjectionProfileTests {
    @Test("A damaged library never grants control or overwrites its original data")
    func brokenLibrary() async throws {
        try await isolated { store in
            let data = Data("incomplete".utf8)
            store.defaults.set(data, forKey: MirrorPreferenceStore.libraryKey)
            let session = SessionManager(defaults: store.defaults) { _ in }
            session.applyDeviceList([a], generation: 1)
            let state = session.projectionSnapshot()
            #expect(session.options.readOnlyMode)
            var edit = state
            edit.library.restore()
            #expect(!session.commitProjection(edit, from: state) { _ in true })
            #expect(store.defaults.data(forKey: MirrorPreferenceStore.libraryKey) == data)
            await session.stopAllAndAwaitCleanup()
        }
    }

    @Test("Migrating v2 library to v3 preserves the original v2 payload")
    func preservesLegacyV2Library() async throws {
        try await isolated { store in
            let fullID = UUID()
            let appID = UUID()
            // Real dev v2 payloads encoded `[ProjectionMode: UUID]` as an alternating array.
            let v2 = """
            {"profiles":[{"id":"\(fullID.uuidString)","mode":"full","name":"全屏方案","detail":"","values":{"edge":0,"fps":60,"bitrate":16000000,"codec":"h264"}},{"id":"\(appID.uuidString)","mode":"app","name":"应用方案","detail":"","values":{"edge":720,"fps":30,"bitrate":8000000,"codec":"h264"}}],"defaults":["app","\(appID.uuidString)","full","\(fullID.uuidString)"],"legacyProtection":false}
            """
            let raw = Data(v2.utf8)
            store.defaults.set(raw, forKey: MirrorPreferenceStore.legacyLibraryKey)
            var loaded = store.library()
            #expect(loaded.profiles.first?.id == fullID)
            #expect(loaded.profiles.dropFirst().map(\.name) == ["MuMu 日常", "MuMu 多开"])
            #expect(loaded.defaultProfileID == fullID)
            #expect(store.defaults.data(forKey: MirrorPreferenceStore.legacyLibraryKey) == raw)
            #expect(store.defaults.data(forKey: MirrorPreferenceStore.libraryKey) != nil)
            loaded.put(.init(name: "新增整机方案", values: .base))
            let session = SessionManager(defaults: store.defaults) { _ in }
            let old = session.projectionSnapshot()
            var next = old
            next.library = loaded
            #expect(session.commitProjection(next, from: old) { _ in true })
            #expect(store.defaults.data(forKey: MirrorPreferenceStore.legacyLibraryKey) == raw)
            await session.stopAllAndAwaitCleanup()
        }
    }

    @Test("Close gate vetoes the window close only while an editor has a pending draft",
          .enabled(if: ProcessInfo.processInfo.environment["METALCAST_MOCK_RENDERER"] == "1"))
    func closeGate() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let original = window.delegate
        let gate = ProjectionCloseGate.Gate()
        let edits = ProjectionEditGuard()
        edits.shouldLeave = { false }
        gate.edits = edits
        window.contentView?.addSubview(gate)
        #expect(window.delegate?.windowShouldClose?(window) == false)
        edits.shouldLeave = nil
        #expect(window.delegate?.windowShouldClose?(window) == true)
        gate.removeFromSuperview()
        #expect(window.delegate === original)
    }
}

extension ProjectionProfileTests {
    @Test("An unreadable per-device binding or missing profile cannot grant control")
    func damagedProjectionBinding() async throws {
        try await isolated { store in
            let original = store.snapshot()
            var setup = original
            let profile = ProjectionProfile(name: "只读测试", values: .init(readOnly: true))
            let inserted = setup.library.put(profile)
            try #require(inserted)
            setup.links[a.serial] = .init(profileID: profile.id)
            try store.persist(setup, from: original)
            try #require(store.load(for: a).readOnlyMode)
            let raw = try #require(store.defaults.data(forKey: store.deviceKey(a.serial)))
            let broken = Data(raw.dropLast(3))
            store.defaults.set(broken, forKey: store.deviceKey(a.serial))
            #expect(store.load(for: a).readOnlyMode)
            #expect(!store.load(for: a).clipboardAllowed)
            #expect(store.snapshot().effective(a.serial).readOnly == true)
            #expect(!store.load(for: b).readOnlyMode)
            store.save(MirrorLaunchOptions(), for: a)
            #expect(store.defaults.data(forKey: store.deviceKey(a.serial)) == broken)

            store.defaults.set(raw, forKey: store.deviceKey(a.serial))
            store.defaults.set(try JSONEncoder().encode(original.library), forKey: MirrorPreferenceStore.libraryKey)
            #expect(store.load(for: a).readOnlyMode)
            #expect(store.snapshot().effective(a.serial).readOnly == true)
            let session = SessionManager(defaults: store.defaults) { _ in }
            session.applyDeviceList([a, b], generation: 1)
            #expect(session.isReadOnly(a))
            #expect(!session.isReadOnly(b))
            await session.stopAllAndAwaitCleanup()
        }
    }
}

extension ProjectionProfileTests {
    @Test("A broken binding stops only its running session and requires an explicit replacement")
    func recoverBinding() async throws {
        try await isolated { store in
            let manager = SessionManager(defaults: store.defaults) { _ in }
            manager.applyDeviceList([a, b], generation: 1)
            manager.selectedDevice = a
            manager.startOrFocus(device: a)
            manager.startOrFocus(device: b)
            let active = try #require(manager.session(for: a))
            let other = try #require(manager.session(for: b))
            let bad = Data("invalid".utf8)
            store.defaults.set(bad, forKey: store.deviceKey(a.serial))
            manager.refreshProjectionSettings()
            #expect(!active.isCurrent && other.isCurrent)
            #expect(manager.options.readOnlyMode && !manager.options.clipboardAllowed)
            manager.options.readOnlyMode = false
            #expect(manager.options.readOnlyMode)
            #expect(!manager.updateFullOptions(nil, for: a) { _ in true })
            #expect(store.defaults.data(forKey: store.deviceKey(a.serial)) == bad)

            let before = manager.projectionSnapshot()
            var unrelated = before
            unrelated.links[b.serial] = .init(custom: .init(fps: 24))
            try #require(manager.commitProjection(unrelated, from: before) { _ in true })
            #expect(store.defaults.data(forKey: store.deviceKey(a.serial)) == bad)
            let current = manager.projectionSnapshot()
            var repaired = current
            repaired.links[a.serial] = .init(profileID: current.library.defaultProfileID)
            #expect(!manager.commitProjection(repaired, from: current) { _ in false })
            #expect(manager.isReadOnly(a))
            #expect(manager.commitProjection(repaired, from: current) { _ in true })
            #expect(!manager.isReadOnly(a) && other.isCurrent)
            let backupKey = MirrorPreferenceStore.recoveryPrefix + a.serial
            let backups = try #require(store.defaults.dictionary(forKey: backupKey))
            #expect(backups.count == 1 && backups.values.first as? Data == bad)
            #expect(store.deviceKeys(serial: a.serial).contains(backupKey))
            await manager.stopAllAndAwaitCleanup()
        }
    }

    @Test("A missing profile cannot be overridden by explicit control, and a valid repair keeps device protection")
    func missingProfileProtection() async throws {
        try await isolated { store in
            let link = ProjectionLink(profileID: UUID(), custom: .init(readOnly: false, sync: true))
            store.saveLink(link, serial: a.serial)
            #expect(store.load(for: a).readOnlyMode)
            #expect(store.load(for: a, ignoringOverrides: true).readOnlyMode)
            #expect(!store.load(for: a).clipboardAllowed)
            #expect(store.bindingIssue(for: a) != nil)
            store.setProtection(true, serial: a.serial)
            let old = store.snapshot()
            var invalid = old
            invalid.links[a.serial]?.custom.fps = 15
            #expect(throws: ADBError.self) { try store.persist(invalid, from: old) }
            #expect(store.deviceLink(a.serial) == link)
            var repaired = old
            repaired.links[a.serial] = .init()
            try store.persist(repaired, from: old)
            #expect(store.bindingIssue(for: a) == nil)
            #expect(store.load(for: a).readOnlyMode && store.protected(a.serial))
        }
    }

    @Test("Dangling automatic and default IDs protect only devices relying on them")
    func missingInheritedProfiles() async throws {
        try await isolated { store in
            var library = store.library()
            let explicit = ProjectionLink(profileID: library.defaultProfileID)
            library.muMuDailyID = UUID()
            #expect(library.resolve(.init(), muMu: true).readOnly == true)
            #expect(library.resolve(.init(followsGlobal: true), muMu: true).readOnly == false)
            library.defaultProfileID = UUID()
            #expect(library.resolve(.init()).readOnly == true)
            #expect(library.resolve(explicit).readOnly == false)
            library.defaultProfileID = nil
            #expect(library.resolve(.init()).readOnly == true)
            #expect(ProjectionLibrary().resolve(.init()).readOnly == false)
        }
    }

    @Test("Unexpected storage types and partial library data are preserved, never treated as new settings")
    func invalidStoredTypes() async throws {
        try await isolated { store in
            _ = store.library()
            store.defaults.set("invalid", forKey: store.deviceKey(a.serial))
            #expect(store.load(for: a).readOnlyMode)
            #expect(store.defaults.string(forKey: store.deviceKey(a.serial)) == "invalid")
            store.defaults.set("invalid", forKey: MirrorPreferenceStore.libraryKey)
            #expect(store.load(for: b).readOnlyMode)
            #expect(store.defaults.string(forKey: MirrorPreferenceStore.libraryKey) == "invalid")
            let incomplete = Data("{}".utf8)
            store.defaults.set(incomplete, forKey: MirrorPreferenceStore.libraryKey)
            #expect(store.load(for: b).readOnlyMode)
            #expect(store.defaults.data(forKey: MirrorPreferenceStore.libraryKey) == incomplete)
        }
    }
}
