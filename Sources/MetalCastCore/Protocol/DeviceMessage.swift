import Foundation

public enum DeviceMessage: Sendable {
    case clipboard(text: String)
    case ackClipboard(sequence: UInt64)
    case desktopNetwork(sequence: UInt32, bitrate: Int32)
    case desktopInput(sequence: UInt32, arrived: Int64, injected: Int64)
    case desktopDirect(port: UInt16, peer: Data)
    case unknown(type: UInt8)

    public static func parse(from data: Data) -> (message: DeviceMessage?, bytesConsumed: Int) {
        guard !data.isEmpty else { return (nil, 0) }

        let type = data[0]
        switch type {
        case 0: // DEVICE_MSG_TYPE_CLIPBOARD
            guard data.count >= 5 else { return (nil, 0) }
            let length = data.subdata(in: 1..<5).withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }
            let totalNeeded = 5 + Int(length)
            guard data.count >= totalNeeded else { return (nil, 0) }

            let textData = data.subdata(in: 5..<totalNeeded)
            let text = String(data: textData, encoding: .utf8) ?? ""
            return (.clipboard(text: text), totalNeeded)

        case 1: // DEVICE_MSG_TYPE_ACK_CLIPBOARD
            guard data.count >= 9 else { return (nil, 0) }
            let seq = data.subdata(in: 1..<9).withUnsafeBytes { $0.load(as: UInt64.self).bigEndian }
            return (.ackClipboard(sequence: seq), 9)

        case 0x84: // MetalCast desktop network v1
            guard data.count >= 9 else { return (nil, 0) }
            return data.withUnsafeBytes { bytes in
                let sequence = bytes.loadUnaligned(fromByteOffset: 1, as: UInt32.self).bigEndian
                let rate = bytes.loadUnaligned(fromByteOffset: 5, as: Int32.self).bigEndian
                return (.desktopNetwork(sequence: sequence, bitrate: rate), 9)
            }

        case 0x85:
            guard data.count >= 21 else { return (nil, 0) }
            return data.withUnsafeBytes { bytes in
                let sequence = bytes.loadUnaligned(fromByteOffset: 1, as: UInt32.self).bigEndian
                let arrived = bytes.loadUnaligned(fromByteOffset: 5, as: Int64.self).bigEndian
                let injected = bytes.loadUnaligned(fromByteOffset: 13, as: Int64.self).bigEndian
                return (.desktopInput(sequence: sequence, arrived: arrived, injected: injected), 21)
            }
        case 0x86:
            guard data.count >= 68 else { return (nil, 0) }
            let port = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 1, as: UInt16.self).bigEndian }
            return (.desktopDirect(port: port, peer: Data(data[3..<68])), 68)
        default:
            return (.unknown(type: type), 1)
        }
    }
}
