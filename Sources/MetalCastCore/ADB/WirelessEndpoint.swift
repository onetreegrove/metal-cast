import Foundation
import Network

public struct WirelessEndpoint: Equatable, Sendable {
    public let ip: String
    public let port: Int

    public init?(ip: String, port: Int) {
        guard let host = Self.normalizedHost(ip), (1...65535).contains(port) else { return nil }
        self.ip = host
        self.port = port
    }

    /// A complete host:port. IPv6 must be bracketed when it carries a port.
    public init?(address: String) {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let separator = text.lastIndex(of: ":"),
              let port = Self.normalizedPort(String(text[text.index(after: separator)...])) else { return nil }
        let host = String(text[..<separator])
        guard !host.contains(":") || (host.hasPrefix("[") && host.hasSuffix("]")) else { return nil }
        self.init(ip: host, port: port)
    }

    static func normalizedHost(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: { $0.isWhitespace || $0.isNewline }), !text.utf8.contains(0) else { return nil }
        let bracketed = text.hasPrefix("[") && text.hasSuffix("]")
        let host = bracketed ? String(text.dropFirst().dropLast()) : text
        if bracketed || host.contains(":") {
            let parts = host.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false)
            guard let address = parts.first, IPv6Address(String(address)) != nil else { return nil }
            if parts.count == 2 {
                let zone = parts[1]
                guard !zone.isEmpty, zone.allSatisfy({ $0.isLetter || $0.isNumber || "-_.".contains($0) }) else { return nil }
            }
            return host
        }
        let labels = host.components(separatedBy: ".")
        for label in labels {
            guard !label.isEmpty, label.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { return nil }
        }
        if labels.count == 4, labels.allSatisfy({ $0.allSatisfy(\.isNumber) }), IPv4Address(host) == nil { return nil }
        return host
    }

    static func normalizedPort(_ raw: String) -> Int? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.allSatisfy({ (48...57).contains($0) }), let port = Int(text), (1...65535).contains(port) else { return nil }
        return port
    }
}

/// While editing the host, keep its text intact so a typed port isn't split after the first digit.
/// The port field always displays the effective port; editing it commits the split first.
public struct WirelessEndpointInput {
    public var host: String
    private var separatePort: String

    public init(host: String, port: String) {
        self.host = host
        separatePort = port
    }

    public var port: String {
        get { WirelessEndpoint(address: host).map { String($0.port) } ?? separatePort }
        set {
            finishEditingHost()
            separatePort = newValue
        }
    }

    public var endpoint: WirelessEndpoint? {
        if let embedded = WirelessEndpoint(address: host) { return embedded }
        guard let port = WirelessEndpoint.normalizedPort(separatePort) else { return nil }
        return WirelessEndpoint(ip: host, port: port)
    }

    public mutating func finishEditingHost() {
        guard let embedded = WirelessEndpoint(address: host) else { return }
        host = embedded.ip
        separatePort = String(embedded.port)
    }
}
