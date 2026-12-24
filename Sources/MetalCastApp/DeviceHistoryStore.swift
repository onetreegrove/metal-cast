import Foundation
import MetalCastCore

/// One key per ADB serial, so a cleanup snapshot also covers history-only devices.
struct DeviceHistoryStore {
    static let prefix = "MetalCast.DeviceHistory.v1."
    let defaults: UserDefaults

    struct Record: Codable, Equatable {
        let model: String?
        let lastOnline: Date
    }

    func record(for serial: String) -> Record? {
        guard let data = defaults.data(forKey: Self.prefix + serial) else { return nil }
        return try? JSONDecoder().decode(Record.self, from: data)
    }

    // Persist on entry and departure. Repeated tracker snapshots need no writes.
    func update(from previous: [ADBDevice], to current: [ADBDevice], now: Date = Date()) {
        let before = previous.filter { $0.state == .device }
        let after = current.filter { $0.state == .device }
        let online = Set(after.map(\.serial))
        let changed = after.filter { device in
            !before.contains { $0.id == device.id && $0.model == device.model }
        }
        for device in changed + before.filter({ !online.contains($0.serial) }) {
            let model = device.model ?? record(for: device.serial)?.model
            let record = Record(model: model, lastOnline: now)
            if let data = try? JSONEncoder().encode(record) {
                defaults.set(data, forKey: Self.prefix + device.serial)
            }
        }
    }
}
