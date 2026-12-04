import Foundation

public struct DiscoveredWirelessDevice: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let serviceType: String
    public let address: String

    public init(id: String, name: String, serviceType: String, address: String) {
        self.id = id
        self.name = name
        self.serviceType = serviceType
        self.address = address
    }

    public static func parseEndpoint(_ address: String) -> (ip: String, port: Int?) {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("[") {
            if let closeBracket = trimmed.firstIndex(of: "]") {
                let host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<closeBracket])
                let afterBracket = trimmed.index(after: closeBracket)
                if afterBracket < trimmed.endIndex, trimmed[afterBracket] == ":" {
                    let portStr = String(trimmed[trimmed.index(after: afterBracket)...])
                    return (host, Int(portStr))
                }
                return (host, nil)
            }
        }
        if let lastColon = trimmed.lastIndex(of: ":"),
           trimmed.firstIndex(of: ":") == lastColon {
            let host = String(trimmed[..<lastColon])
            let port = Int(trimmed[trimmed.index(after: lastColon)...])
            return (host, port)
        }
        return (trimmed, nil)
    }

    public var ip: String {
        Self.parseEndpoint(address).ip
    }

    public var port: Int {
        Self.parseEndpoint(address).port ?? 5555
    }

    public var isPairing: Bool {
        serviceType.contains("pairing")
    }

    public var isTlsConnect: Bool {
        serviceType.contains("tls-connect")
    }

    public var displayName: String {
        var clean = name
        if clean.hasPrefix("adb-") {
            clean = String(clean.dropFirst(4))
        }
        return clean.isEmpty ? ip : clean
    }

    /// Picks the best connectable mDNS service matching a just-paired device (preferring GUID, then host IP).
    public static func selectConnectCandidate(
        from devices: [DiscoveredWirelessDevice],
        pairedHostIP: String,
        pairedGuid: String?
    ) -> DiscoveredWirelessDevice? {
        let connectable = devices.filter { !$0.isPairing }
        if let guid = pairedGuid, !guid.isEmpty {
            let guidMatches = connectable.filter { $0.name == guid || $0.name.contains(guid) }
            if let tls = guidMatches.first(where: { $0.isTlsConnect }) {
                return tls
            }
            if let first = guidMatches.first {
                return first
            }
        }

        let normalizedHost = parseEndpoint(pairedHostIP).ip
        guard !normalizedHost.isEmpty else { return nil }
        let hostMatches = connectable.filter { $0.ip == normalizedHost }
        if let tls = hostMatches.first(where: { $0.isTlsConnect }) {
            return tls
        }
        return hostMatches.first
    }
}
