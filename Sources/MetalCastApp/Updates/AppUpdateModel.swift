import Foundation
import Combine

/// One checker for the entire app. Opening or closing a menu never starts a background request.
@MainActor
final class AppUpdateModel: ObservableObject {
    static let shared = AppUpdateModel()
    static let interval: TimeInterval = 24 * 60 * 60

    private enum Key {
        static let automatic = "updates.automatic"
        static let channel = "updates.channel"
        static let skipped = "updates.skipped"
        static let result = "updates.result"
        static let attempt = "updates.attempt"
    }

    // Keep a successful check across launches, including an unacknowledged reminder.
    private struct Result: Codable {
        let date: Date
        let channel: UpdateChannel
        let latest: AppRelease?
        var deferred = false
    }

    let build: MetalCastBuild
    private let defaults: UserDefaults
    private let now: () -> Date
    private let fetch: (UpdateChannel) async throws -> AppRelease?
    private var started = false
    private var manual = false
    private var wake: Task<Void, Never>?
    private(set) var request: Task<Void, Never>? {
        didSet { isChecking = request != nil }
    }
    @Published private(set) var isChecking = false
    @Published private(set) var automatic: Bool
    @Published private(set) var channel: UpdateChannel
    @Published private(set) var failure: String?
    @Published private var result: Result?
    @Published private var skipped: [String]

    init(build: MetalCastBuild = .current, defaults: UserDefaults = .standard,
         now: @escaping () -> Date = Date.init,
         fetch: @escaping (UpdateChannel) async throws -> AppRelease? = GitHubReleases.fetch) {
        self.build = build
        self.defaults = defaults
        self.now = now
        self.fetch = fetch
        automatic = defaults.object(forKey: Key.automatic) as? Bool ?? true
        let channel = UpdateChannel(rawValue: defaults.string(forKey: Key.channel) ?? "") ?? .stable
        self.channel = channel
        skipped = defaults.stringArray(forKey: Key.skipped) ?? []
        if let data = defaults.data(forKey: Key.result),
           let saved = try? JSONDecoder().decode(Result.self, from: data), saved.channel == channel {
            result = saved
        }
    }

    deinit {
        wake?.cancel()
        request?.cancel()
    }

    var lastChecked: Date? { result?.date }
    var available: AppRelease? {
        guard let current = build.version, let latest = result?.latest, latest.version > current,
              channel == .includingCandidates || !latest.version.isCandidate else { return nil }
        return latest
    }
    var isSkipped: Bool {
        guard let available else { return false }
        return skipped.contains(available.version.rawValue)
    }
    var isDeferred: Bool { result?.deferred == true }
    var reminder: AppRelease? {
        automatic && !isSkipped && !isDeferred ? available : nil
    }

    func setSkipped(_ value: Bool) {
        guard let tag = available?.version.rawValue else { return }
        skipped.removeAll { $0 == tag }
        if value { skipped.append(tag) }
        defaults.set(skipped, forKey: Key.skipped)
        result?.deferred = false
        saveResult()
    }

    func remindLater() {
        guard available != nil, !isSkipped else { return }
        result?.deferred = true
        saveResult()
    }

    private func saveResult() {
        if let result, let data = try? JSONEncoder().encode(result) {
            defaults.set(data, forKey: Key.result)
        }
    }

    func setAutomatic(_ enabled: Bool) {
        guard enabled != automatic else { return }
        automatic = enabled
        defaults.set(enabled, forKey: Key.automatic)
        if !enabled && !manual { cancelRequest() }
        schedule()
    }

    func setChannel(_ newChannel: UpdateChannel) {
        guard newChannel != channel else { return }
        cancelRequest()
        channel = newChannel
        defaults.set(newChannel.rawValue, forKey: Key.channel)
        defaults.removeObject(forKey: Key.attempt)
        defaults.removeObject(forKey: Key.result)
        result = nil
        failure = nil
        schedule()
    }

    func start() {
        guard !started else { return }
        started = true
        schedule()
    }

    private func cancelRequest() {
        guard let request else { return }
        // A cancelled automatic check should not delay the next opt-in by a day.
        defaults.removeObject(forKey: Key.attempt)
        request.cancel()
        self.request = nil
        manual = false
    }

    private func schedule() {
        wake?.cancel()
        wake = nil
        guard started, automatic, request == nil, build.version != nil else { return }
        let last = defaults.object(forKey: Key.attempt) as? Date
        let elapsed = last.map { now().timeIntervalSince($0) } ?? Self.interval
        guard elapsed >= 0, elapsed < Self.interval else {
            check(manually: false)
            return
        }
        wake = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(Self.interval - elapsed)) } catch { return }
            self?.schedule()
        }
    }

    func checkNow() {
        check(manually: true)
    }

    private func check(manually: Bool) {
        guard build.version != nil else {
            if manually { failure = "无法识别当前构建的版本，请查看 GitHub 发布页。" }
            return
        }
        // A manual check can take over a background check and surface any error.
        manual = manual || manually
        failure = nil
        guard request == nil else { return }
        wake?.cancel()
        wake = nil
        defaults.set(now(), forKey: Key.attempt)
        request = Task { [weak self, fetch, channel] in
            guard !Task.isCancelled else { return }
            do {
                let latest = try await fetch(channel)
                guard let self, !Task.isCancelled else { return }
                self.result = Result(date: self.now(), channel: channel, latest: latest)
                self.saveResult()
            } catch {
                guard let self, !Task.isCancelled else { return }
                if self.manual {
                    self.failure = (error as? UpdateError)?.errorDescription ?? "检查失败，请检查网络连接后重试。"
                }
            }
            self?.request = nil
            self?.manual = false
            self?.schedule()
        }
    }
}
