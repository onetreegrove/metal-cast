import Foundation

/// Matches scripts/version.sh. CFBundleShortVersionString alone drops the RC suffix.
struct MetalCastVersion: RawRepresentable, Codable, Comparable, Sendable {
    let rawValue: String
    private let major: Int
    private let minor: Int
    private let patch: Int
    private let candidate: Int?

    init?(rawValue: String) {
        guard let match = rawValue.wholeMatch(of: #/([1-9][0-9]{0,3})\.(0|[1-9][0-9]?)\.(0|[1-9][0-9]?)(?:-rc\.([1-9][0-9]{0,2}))?/#),
              let major = Int(match.1), let minor = Int(match.2), let patch = Int(match.3) else { return nil }
        let candidate = match.4.flatMap { Int($0) }
        guard (candidate ?? 0) <= 255 else { return nil }
        self.rawValue = rawValue
        self.major = major
        self.minor = minor
        self.patch = patch
        self.candidate = candidate
    }

    var isCandidate: Bool { candidate != nil }

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.major, lhs.minor, lhs.patch, lhs.candidate ?? Int.max) <
        (rhs.major, rhs.minor, rhs.patch, rhs.candidate ?? Int.max)
    }
}

struct MetalCastBuild {
    let version: MetalCastVersion?
    let revision: String

    static let current: Self = {
        var info = Bundle.main.infoDictionary ?? [:]
        #if DEBUG
        // swift run has no Info.plist. Never read a checkout for an installed app.
        if Bundle.main.bundleURL.pathExtension != "app" {
            let directory = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
            info["MetalCastReleaseVersion"] = try? String(contentsOf: directory.appendingPathComponent("VERSION"),
                                                        encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        #endif
        return Self(info: info)
    }()

    init(info: [String: Any]) {
        version = (info["MetalCastReleaseVersion"] as? String).flatMap(MetalCastVersion.init(rawValue:))
        let sha = info["MetalCastRevision"] as? String ?? ""
        revision = sha.count == 40 && sha.allSatisfy(\.isHexDigit) ? String(sha.prefix(7)) : "本地构建"
    }
}

enum UpdateChannel: String, CaseIterable, Codable {
    case stable, includingCandidates
    var title: String { self == .stable ? "仅正式版" : "正式版和预发布版" }
}

struct AppRelease: Equatable, Codable, Sendable {
    let version: MetalCastVersion
    let notes: String

    // Never use a URL supplied by a release body or an attachment.
    var page: URL { GitHubReleases.history.appendingPathComponent("tag/v\(version.rawValue)") }
}

enum UpdateError: LocalizedError {
    case rateLimited, unavailable, invalidResponse

    var errorDescription: String? {
        switch self {
        case .rateLimited: return "GitHub 暂时限制了请求，请稍后再试。"
        case .unavailable: return "无法访问 GitHub 发布页，请稍后再试。"
        case .invalidResponse: return "无法读取发布信息，请稍后重试或查看 GitHub 发布页。"
        }
    }
}

enum GitHubReleases {
    static let project = URL(string: "https://github.com/onetreegrove/metal-cast")!
    static let history = project.appendingPathComponent("releases")

    private struct Entry: Decodable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
        let body: String?
    }

    private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static var request: URLRequest {
        let url = URL(string: "https://api.github.com/repos/onetreegrove/metal-cast/releases?per_page=100")!
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.setValue("MetalCast", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        return request
    }

    static func fetch(_ channel: UpdateChannel) async throws -> AppRelease? {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config, delegate: RejectRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        return try latest(in: data, response: response, channel: channel)
    }

    static func latest(in data: Data, response: URLResponse, channel: UpdateChannel) throws -> AppRelease? {
        guard let http = response as? HTTPURLResponse, http.url == request.url else { throw UpdateError.invalidResponse }
        switch http.statusCode {
        case 403, 429: throw UpdateError.rateLimited
        case 200: break
        default: throw UpdateError.unavailable
        }
        guard data.count <= 8 * 1024 * 1024,
              let entries = try? JSONDecoder().decode([Entry].self, from: data) else { throw UpdateError.invalidResponse }
        var newest: (MetalCastVersion, Entry)?
        for entry in entries where !entry.draft && entry.tag_name.hasPrefix("v") {
            guard let version = MetalCastVersion(rawValue: String(entry.tag_name.dropFirst())),
                  !entry.prerelease || version.isCandidate,
                  channel == .includingCandidates || !version.isCandidate else { continue }
            if let newest, newest.0 >= version { continue }
            newest = (version, entry)
        }
        guard let (version, entry) = newest else { return nil }
        return AppRelease(version: version, notes: plainNotes(entry.body ?? ""))
    }

    /// Notes are displayed as inert text, including any Markdown links.
    static func plainNotes(_ input: String) -> String {
        String(input.prefix(32_768))
            .replacingOccurrences(of: #"(?m)^#{1,6} +"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"!?\[([^\]\n]+)\]\([^\)\n]+\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"(?m)^- "#, with: "• ", options: .regularExpression)
            .replacingOccurrences(of: "**", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
