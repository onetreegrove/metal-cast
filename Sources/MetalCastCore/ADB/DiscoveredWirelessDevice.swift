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

    public var ip: String {
        if let lastColon = address.lastIndex(of: ":") {
            let rawHost = String(address[..<lastColon])
            if rawHost.hasPrefix("[") && rawHost.hasSuffix("]") && rawHost.count >= 2 {
                return String(rawHost.dropFirst().dropLast())
            }
            return rawHost
        }
        return address
    }

    public var port: Int {
        if let lastColon = address.lastIndex(of: ":") {
            return Int(address[address.index(after: lastColon)...]) ?? 5555
        }
        return 5555
    }

    public var isPairing: Bool {
        serviceType.contains("pairing")
    }

    public var displayName: String {
        var clean = name
        if clean.hasPrefix("adb-") {
            clean = String(clean.dropFirst(4))
        }
        return clean.isEmpty ? ip : clean
    }
}
