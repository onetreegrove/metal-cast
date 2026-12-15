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
        serviceType.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) == Self.tlsType
    }

    public var displayName: String {
        var clean = name
        if clean.hasPrefix("adb-") {
            clean = String(clean.dropFirst(4))
        }
        return clean.isEmpty ? ip : clean
    }

    private static let tlsType = "_adb-tls-connect._tcp"

    static func instanceName(_ value: String) -> String {
        let name = value.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        for suffix in [".\(tlsType).local", ".\(tlsType)"] where name.hasSuffix(suffix) {
            return String(name.dropLast(suffix.count))
        }
        return name
    }

    /// ADB may report a TLS service instance as the online serial instead of a socket address.
    public static func endpointForOnlineDevice(serial: String, pairedGuid: String?, services: [Self]) -> WirelessEndpoint? {
        if let direct = WirelessEndpoint(address: serial) { return direct }
        for identity in [serial, pairedGuid].compactMap({ $0 }).map(instanceName) where !identity.isEmpty {
            let matches = services.filter { $0.isTlsConnect && instanceName($0.name) == identity }
                .compactMap { WirelessEndpoint(address: $0.address) }
            if let first = matches.first { return matches.allSatisfy { $0 == first } ? first : nil }
        }
        return nil
    }

    /// Only fall back to IP when pairing did not provide an identity.
    public static func selectConnectCandidate(
        from devices: [DiscoveredWirelessDevice],
        pairedHostIP: String,
        pairedGuid: String?
    ) -> DiscoveredWirelessDevice? {
        let connectable = devices.filter { !$0.isPairing && WirelessEndpoint(address: $0.address) != nil }
        func unique(_ matches: [Self]) -> Self? {
            let tls = matches.filter(\.isTlsConnect)
            let candidates = tls.isEmpty ? matches : tls
            guard let first = candidates.first, candidates.allSatisfy({ $0.address == first.address }) else { return nil }
            return first
        }
        if let guid = pairedGuid.map(instanceName), !guid.isEmpty {
            return unique(connectable.filter { instanceName($0.name) == guid })
        }
        let normalizedHost = parseEndpoint(pairedHostIP).ip
        guard !normalizedHost.isEmpty else { return nil }
        return unique(connectable.filter { $0.ip == normalizedHost })
    }
}
