import AppKit
import Combine
import MetalCastCore
import Testing
@testable import MetalCastApp

#if DEBUG
extension AppProjectionSmokeTests {
    /// Run only via scripts/desktop-stress.py. It owns the test transport and
    /// the network profile. No synthetic RTT, frame or resource inputs here.
    @Test("Live multi-window Wi-Fi endurance", .enabled(if: ProcessInfo.processInfo.environment["METALCAST_STRESS_DIR"] != nil))
    func liveDesktopStress() async throws {
        _ = NSApplication.shared
        let env = ProcessInfo.processInfo.environment
        let dir = URL(fileURLWithPath: try #require(env["METALCAST_STRESS_DIR"]))
        let serial = try #require(env["METALCAST_STRESS_SERIAL"])
        let plan = try JSONDecoder().decode([StressStage].self, from: Data(contentsOf: dir.appendingPathComponent("plan.json")))
        try #require(serial.hasPrefix("127.0.0.1:") && !plan.isEmpty && env["METALCAST_MOCK_RENDERER"] == nil)
        let suite = "MetalCast.Stress.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = SessionManager(defaults: defaults) { await $0.launch(presentWindow: false, powerOn: false) }
        manager.useLegacyScrcpy = legacy
        await manager.refreshDevices(includeWirelessScan: false)
        let device = try #require(manager.devices.first { $0.serial == serial && $0.state == .device })
        let transport = try #require(device.transportId)
        let apps = try await manager.catalog(for: device, refresh: true).desktopApps()
        let settings = try #require(apps.first { $0.packageName == "com.android.settings" && $0.isSystem })
        let clock = try #require(apps.first { $0.packageName == "com.android.deskclock" && $0.isSystem })
        let packages = Set([settings.packageName, clock.packageName])
        let before = try await displays(device)
        try #require(before.main != nil && before.used.isDisjoint(with: packages))
        let trace = try StressTrace(dir)
        defer { trace.close() }
        func wait(_ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(30)
            while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
            try #require(condition(), "Timed out during stress setup \(manager.failures)")
        }
        do {
            try #require(manager.startDesktop(on: device, configuration: .init(longEdge: 1600, mode: .windows)))
            let root = try #require(manager.desktop(for: device))
            try await wait { root.canControl }
            let canvas = try #require(root.canvas)
            root.mirrorWindowController?.window?.setContentSize(.init(width: 1100, height: 692))
            try #require(root.openDesktopApp(settings))
            try await wait { root.activePane?.canControl == true }
            let front = try #require(root.activePane)
            // Exercise retirement before the constant-load observation window.
            for _ in 0..<2 {
                try #require(root.openDesktopApp(clock))
                try await wait { root.activePane?.projection?.app.id == clock.id && root.activePane?.canControl == true }
                let temporary = try #require(root.activePane)
                temporary.requestUserStop()
                await temporary.cleanupTask?.value
            }
            try #require(root.openDesktopApp(clock))
            try await wait { root.activePane?.projection?.app.id == clock.id && root.activePane?.canControl == true }
            let back = try #require(root.activePane)
            canvas.tile()
            canvas.activate(front)
            let network = root.desktopNetwork
            try await wait {
                network.link.rtt != nil && network.confirmedRate(for: front.id) != nil &&
                network.confirmedRate(for: back.id) != nil && back.desktopEncoder.requested == .background
            }
            try await verifyDisplays([front, back], transport: transport)
            let display = try #require(front.displayID)
            let second = try #require(back.displayID)
            let current = try await displays(device)
            try #require(display != second && display > 0 && second > 0 && current.main == before.main)
            try #require(current.displayIDs[settings.packageName] == display && current.displayIDs[clock.packageName] == second)
            let view = try #require(canvas.pane(for: front)?.video)
            trace.lastTimeouts = network.link.timeouts
            let probe = network.$link.dropFirst().sink { trace.capture($0) }
            defer { probe.cancel() }
            // Keep an initial reference for each virtual screen. A quiet clock
            // may not produce any additional frames for up to a minute.
            try await wait { front.frameProgress.decoded != nil && back.frameProgress.decoded != nil }
            var bytes = front.receivedVideo
            var baseline = ContinuousClock.now
            var step = 0
            var maxGap = 0.0
            for phase in plan {
                try trace.enter(phase.name)
                let start = ContinuousClock.now
                var sample = 0
                while sample < phase.seconds {
                    try Task.checkCancellation()
                    try #require(front.isCurrent && back.isCurrent && root.desktopChildren.count == 2 &&
                                 front.displayID == display && back.displayID == second)
                    let now = ContinuousClock.now
                    let rect = view.bounds
                    // Only scroll the dedicated Settings list. No taps or keyboard events.
                    if front.canControl && front.foregroundApp?.packageName == settings.packageName {
                        view.inputController.handleScroll(at: CGPoint(x: rect.midX, y: rect.height * 0.67),
                            in: rect.size, deltaX: 0, deltaY: (step / 20) % 2 == 0 ? -12 : 12, hasPreciseDeltas: true)
                    }
                    step += 1
                    if let last = front.frameProgress.decoded { maxGap = max(maxGap, seconds(last.duration(to: now))) }
                    if now >= start + .seconds(sample + 1) {
                        let elapsed = seconds(baseline.duration(to: now))
                        let received = front.receivedVideo
                        let resources = try #require(DesktopUsage.read())
                        try trace.log(front: front, back: back, network: network, usage: resources,
                                      fps: Double(received.frames - bytes.frames) / elapsed,
                                      mbps: Double(received.bytes - bytes.bytes) * 8e-6 / elapsed,
                                      gap: maxGap, monitor: manager.desktopResources)
                        bytes = received
                        maxGap = 0
                        sample += 1
                        baseline = now
                    }
                    try await Task.sleep(for: .milliseconds(40))
                }
            }
            try trace.enter("cleanup")
            #expect(root.desktopPanes.count == 2 && front.canControl && back.canControl)
            #expect(manager.desktopResources.overdue().isEmpty)
            #expect(manager.desktopResources.warning == nil)
            root.requestUserStop()
            await root.cleanupTask?.value
            try await Task.sleep(for: .seconds(2))
            let after = try await displays(device)
            #expect(after.main == before.main && after.used.isDisjoint(with: packages))
            #expect(manager.sessions.isEmpty)
        } catch {
            try? trace.enter("cleanup")
            await manager.stopAllAndAwaitCleanup(timeout: 20)
            throw error
        }
    }
}

private struct StressStage: Decodable {
    let name: String
    let seconds: Int
}

private func seconds(_ duration: Duration) -> Double {
    let value = duration.components
    return Double(value.seconds) + Double(value.attoseconds) / 1e18
}

@MainActor
private final class StressTrace {
    let directory: URL
    let file: FileHandle
    let probes: FileHandle
    var phase = "setup"
    var start = ContinuousClock.now
    var lastTimeouts = 0

    init(_ directory: URL) throws {
        self.directory = directory
        func csv(_ name: String, _ header: String) throws -> FileHandle {
            let url = directory.appendingPathComponent(name)
            try Data((header + "\n").utf8).write(to: url, options: .withoutOverwriting)
            let file = try FileHandle(forWritingTo: url)
            try file.seekToEnd()
            return file
        }
        file = try csv("samples.csv", "sec,phase,percent,front_bps,back_bps,video_mbps,video_fps,decode_fps,back_mbps,decode_ms,gap_ms,rss_mib,fd,threads,limited,warning,trend_samples")
        probes = try csv("probes.csv", "sec,phase,rtt_ms,jitter_ms,percent,timeout")
    }

    func enter(_ name: String) throws {
        phase = name
        try name.write(to: directory.appendingPathComponent("phase"), atomically: true, encoding: .utf8)
    }

    func capture(_ link: DesktopLink) {
        let timeout = link.timeouts > lastTimeouts
        lastTimeouts = link.timeouts
        guard link.rtt != nil || timeout else { return }
        let line = "\(seconds(start.duration(to: .now))),\(phase),\(link.rtt.map { String($0) } ?? ""),\(link.jitter),\(link.percent),\(timeout ? 1 : 0)\n"
        do { try probes.write(contentsOf: Data(line.utf8)) } catch { Issue.record(error) }
    }

    func log(front: MirrorSession, back: MirrorSession, network: DesktopNetwork, usage: DesktopUsage,
             fps: Double, mbps: Double, gap: Double, monitor: DesktopResources) throws {
        let state = front.liveTelemetry
        let rate = network.confirmedRate(for: front.id) ?? 0
        let other = network.confirmedRate(for: back.id) ?? 0
        let line = "\(seconds(start.duration(to: .now))),\(phase),\(network.effectivePercent),\(rate),\(other)," +
            "\(mbps),\(fps),\(state.fps),\(back.liveTelemetry.bitrateMbps),\(state.decodeLatencyMs),\(gap * 1000)," +
            "\(usage.residentMiB),\(usage.descriptors),\(usage.threads),\(network.link.limitFrames ? 1 : 0),\(monitor.warning == nil ? 0 : 1),\(monitor.trendSamples)\n"
        try file.write(contentsOf: Data(line.utf8))
    }

    func close() {
        try? file.close()
        try? probes.close()
    }
}
#endif
