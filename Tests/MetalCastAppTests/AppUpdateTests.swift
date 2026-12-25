import AppKit
import SwiftUI
import Testing
@testable import MetalCastApp

@Suite("MetalCast release feed")
struct ReleaseFeedTests {
    @Test("Full build version and numeric ordering match the packaging script")
    func versions() throws {
        let ordered = ["1.1.0", "1.2.0-rc.1", "1.2.0-rc.2", "1.2.0-rc.10", "1.2.0-rc.255",
                       "1.2.0", "1.2.1", "1.10.0", "2.0.0", "10.0.0"]
        let versions = ordered.compactMap(MetalCastVersion.init(rawValue:))
        #expect(versions.reversed().sorted().map(\.rawValue) == ordered)
        for value in ["", "1.2", "01.2.0", "1.02.0", "1.2.00", "1.2.0-rc.0", "1.2.0-rc.01",
                      "1.2.0-rc.256", "1.2.0-beta.1", "1.2.0\n", "1.2.0/../anything", "1.100.0"] {
            #expect(MetalCastVersion(rawValue: value) == nil)
        }
        let build = MetalCastBuild(info: ["MetalCastReleaseVersion": "1.2.0-rc.10",
                                          "CFBundleShortVersionString": "1.2.0",
                                          "MetalCastRevision": String(repeating: "abcd", count: 10)])
        #expect(build.version?.rawValue == "1.2.0-rc.10")
        #expect(build.revision == "abcdabc")
        #expect(MetalCastBuild(info: [:]).version == nil)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(MetalCastVersion.self, from: Data(#""../../other""#.utf8))
        }
    }

    private func latest(_ json: String, channel: UpdateChannel = .stable, code: Int = 200,
                        url: URL? = nil) throws -> AppRelease? {
        let response = HTTPURLResponse(url: url ?? GitHubReleases.request.url!, statusCode: code,
                                       httpVersion: nil, headerFields: nil)!
        return try GitHubReleases.latest(in: Data(json.utf8), response: response, channel: channel)
    }

    @Test("Both channels ignore drafts, invalid tags, and remote download addresses")
    func releaseSelection() throws {
        let json = #"""
        [
          {"tag_name":"v9.0.0","draft":true,"prerelease":false},
          {"tag_name":"v8.0.0/../other","draft":false,"prerelease":false},
          {"tag_name":"v7.0.0","draft":false,"prerelease":true},
          {"tag_name":"v1.3.0-rc.10","draft":false,"prerelease":true,"body":null},
          {"tag_name":"v1.3.0-rc.2","draft":false,"prerelease":false},
          {"tag_name":"v1.2.0","draft":false,"prerelease":false,"html_url":"https://example.invalid",
           "body":"### 变化\n- [详情](file:///not-a-link) **已更新**"},
          {"tag_name":"v1.1.0","draft":false,"prerelease":false}
        ]
        """#
        let stable = try #require(try latest(json))
        #expect(stable.version.rawValue == "1.2.0")
        #expect(stable.notes == "变化\n• 详情 已更新")
        #expect(stable.page.absoluteString == "https://github.com/onetreegrove/metal-cast/releases/tag/v1.2.0")
        let preview = try #require(try latest(json, channel: .includingCandidates))
        #expect(preview.version.rawValue == "1.3.0-rc.10")
        #expect(preview.notes.isEmpty)
        #expect(try latest(#"[{"tag_name":"v2.0.0-rc.1","draft":false,"prerelease":true}]"#) == nil)
        #expect(try latest("[]") == nil)
    }

    @Test("Only anonymous, fixed GitHub requests and valid HTTP responses are accepted")
    func requestAndFailures() throws {
        let request = GitHubReleases.request
        #expect(request.url?.absoluteString == "https://api.github.com/repos/onetreegrove/metal-cast/releases?per_page=100")
        #expect(request.httpMethod == "GET")
        #expect(request.httpBody == nil)
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "MetalCast")
        #expect(request.timeoutInterval <= 20)
        for code in [403, 429] {
            #expect(throws: UpdateError.rateLimited) { try latest("[]", code: code) }
        }
        #expect(throws: UpdateError.unavailable) { try latest("[]", code: 503) }
        #expect(throws: UpdateError.invalidResponse) { try latest("[]", url: URL(string: "https://example.invalid")) }
        for text in ["Bad Gateway", "{}", "[{}]", "[null]"] {
            #expect(throws: UpdateError.invalidResponse) { try latest(text) }
        }
    }
}

@MainActor
@Suite("App updates and reminders")
struct AppUpdateTests {
    @MainActor private final class Fixture {
        let suite = "MetalCast.Updates.\(UUID())"
        lazy var defaults = UserDefaults(suiteName: suite)!
        var date = Date(timeIntervalSince1970: 1_800_000_000)
        var checks: [UpdateChannel] = []
        var error: Error?
        var latest: AppRelease? = release("1.2.0")

        func model(_ installed: String = "1.2.0-rc.1") -> AppUpdateModel {
            let build = MetalCastBuild(info: ["MetalCastReleaseVersion": installed])
            return AppUpdateModel(build: build, defaults: defaults, now: { self.date }) { channel in
                self.checks.append(channel)
                if let error = self.error { throw error }
                return self.latest
            }
        }

        func clean() { defaults.removePersistentDomain(forName: suite) }
    }

    private static func release(_ version: String) -> AppRelease {
        AppRelease(version: MetalCastVersion(rawValue: version)!, notes: "测试版本说明")
    }

    @Test("One launch check per 24 hours, even across relaunch, with a persisted release reminder")
    func automaticChecks() async {
        let f = Fixture()
        defer { f.clean() }
        let model = f.model()
        #expect(model.automatic && model.channel == .stable)
        #expect(model.request == nil)
        model.start()
        model.start()
        await model.request?.value
        #expect(f.checks == [.stable])
        #expect(model.reminder == f.latest)
        #expect(model.lastChecked == f.date)
        f.date.addTimeInterval(86_399)
        let restarted = f.model()
        restarted.start()
        #expect(restarted.request == nil)
        #expect(restarted.reminder == f.latest)
        f.date.addTimeInterval(1)
        let next = f.model()
        next.start()
        await next.request?.value
        #expect(f.checks == [.stable, .stable])
        #expect(next.lastChecked == f.date)
        #expect(f.model("1.2.0").reminder == nil)
        #expect(f.model("1.2.1").available == nil)
    }

    @Test("Remind later lasts until a successful check. Skips survive manual checks but are version-specific")
    func skipAndSnooze() async {
        let f = Fixture()
        defer { f.clean() }
        let model = f.model()
        model.start()
        await model.request?.value
        model.remindLater()
        let reopened = f.model()
        reopened.start()
        #expect(reopened.reminder == nil && reopened.isDeferred)
        reopened.checkNow()
        await reopened.request?.value
        #expect(reopened.reminder == f.latest && !reopened.isDeferred)
        reopened.setSkipped(true)
        let skipped = f.model()
        f.date.addTimeInterval(86_400)
        skipped.start()
        await skipped.request?.value
        #expect(skipped.isSkipped && skipped.reminder == nil)
        skipped.checkNow()
        await skipped.request?.value
        #expect(skipped.available == f.latest && skipped.reminder == nil)
        skipped.setSkipped(false)
        #expect(skipped.reminder == f.latest)
        skipped.setSkipped(true)
        f.latest = Self.release("1.2.1")
        skipped.checkNow()
        await skipped.request?.value
        #expect(skipped.reminder == f.latest && !skipped.isSkipped)
    }

    @Test("A resident menu bar app wakes at the daily deadline without reopening preferences")
    func residentChecks() async throws {
        let f = Fixture()
        defer { f.clean() }
        let first = f.model()
        first.checkNow()
        await first.request?.value
        first.remindLater()
        f.date.addTimeInterval(86_399.95)
        let resident = f.model()
        resident.start()
        #expect(resident.request == nil && resident.reminder == nil)
        f.date.addTimeInterval(1)
        let deadline = ContinuousClock.now + .seconds(3)
        while f.checks.count == 1 && .now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        await resident.request?.value
        #expect(f.checks == [.stable, .stable])
        #expect(resident.reminder == f.latest)
    }

    @Test("Opting out survives restart and still allows explicit checks and channel selection")
    func optOut() async {
        let f = Fixture()
        defer { f.clean() }
        let model = f.model()
        model.setAutomatic(false)
        model.start()
        model.setChannel(.includingCandidates)
        let restarted = f.model()
        restarted.start()
        #expect(!restarted.automatic && restarted.channel == .includingCandidates)
        #expect(restarted.request == nil && f.checks.isEmpty)
        f.latest = Self.release("1.2.0-rc.2")
        restarted.checkNow()
        await restarted.request?.value
        #expect(f.checks == [.includingCandidates])
        #expect(restarted.available == f.latest && restarted.reminder == nil)
        restarted.setChannel(.stable)
        #expect(restarted.available == nil && restarted.lastChecked == nil && restarted.request == nil)
        f.latest = Self.release("1.2.0")
        restarted.setAutomatic(true)
        await restarted.request?.value
        #expect(f.checks == [.includingCandidates, .stable])
        #expect(restarted.reminder == f.latest)
    }

    @Test("Failures are quiet in the background. Manual checks join an in-flight request and retain prior results")
    func failures() async {
        let f = Fixture()
        defer { f.clean() }
        let model = f.model()
        f.error = URLError(.notConnectedToInternet)
        model.start()
        await model.request?.value
        #expect(model.failure == nil && model.lastChecked == nil && !model.isChecking)
        let reopened = f.model()
        reopened.start()
        #expect(reopened.request == nil)
        reopened.checkNow()
        reopened.checkNow()
        await reopened.request?.value
        #expect(f.checks.count == 2 && reopened.failure != nil)
        f.error = nil
        reopened.checkNow()
        await reopened.request?.value
        #expect(reopened.failure == nil && reopened.reminder == f.latest)
        let previous = reopened.lastChecked
        f.date.addTimeInterval(86_400)
        f.error = UpdateError.rateLimited
        let next = f.model()
        next.start()
        next.checkNow()
        await next.request?.value
        #expect(f.checks.count == 4)
        #expect(next.failure == UpdateError.rateLimited.errorDescription)
        #expect(next.lastChecked == previous && next.reminder == f.latest)
    }

    @Test("Invalid local metadata or a newer installed version never prompts a downgrade")
    func neverDowngrade() async {
        let f = Fixture()
        defer { f.clean() }
        let unknown = f.model("unknown")
        unknown.start()
        unknown.checkNow()
        #expect(f.checks.isEmpty && unknown.failure != nil && unknown.request == nil)
        let newer = f.model("1.2.1-rc.1")
        newer.checkNow()
        await newer.request?.value
        #expect(newer.available == nil && newer.reminder == nil && newer.failure == nil)
    }

    @Test("Switching channels or turning off checks discards late background responses")
    func cancellation() async throws {
        let f = Fixture()
        defer { f.clean() }
        var pending: CheckedContinuation<AppRelease?, Never>?
        let model = AppUpdateModel(build: f.model().build, defaults: f.defaults, fetch: { channel in
            if channel == .includingCandidates { return Self.release("1.3.0-rc.1") }
            return await withCheckedContinuation { pending = $0 }
        })
        func waitForRequest() async throws -> CheckedContinuation<AppRelease?, Never> {
            let deadline = ContinuousClock.now + .seconds(3)
            while pending == nil && .now < deadline { await Task.yield() }
            defer { pending = nil }
            return try #require(pending)
        }
        model.start()
        let first = model.request
        let delayed = try await waitForRequest()
        model.setChannel(.includingCandidates)
        await model.request?.value
        delayed.resume(returning: f.latest)
        await first?.value
        #expect(model.reminder?.version.rawValue == "1.3.0-rc.1")
        model.setChannel(.stable)
        let second = model.request
        let delayedAgain = try await waitForRequest()
        model.setAutomatic(false)
        delayedAgain.resume(returning: f.latest)
        await second?.value
        #expect(!model.isChecking && model.available == nil && model.failure == nil)
    }

    @Test("About and update actions fit within the narrowest preference pane")
    func aboutLayout() async throws {
        _ = NSApplication.shared
        let f = Fixture()
        defer { f.clean() }
        let model = f.model()
        model.checkNow()
        await model.request?.value
        #expect(PreferencesTab.allCases.contains(.about))
        let host = NSHostingController(rootView: AboutMetalCastView(updates: model))
        let size = NSSize(width: 461, height: 900)
        for skipped in [false, true] {
            model.setSkipped(skipped)
            await Task.yield()
            let measured = host.sizeThatFits(in: size)
            #expect(measured.width <= size.width)
            #expect(measured.height > 200)
        }
    }
}
