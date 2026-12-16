import Foundation

/// Only a successful scrcpy video listing is authoritative. Audio codecs and decoders
/// do not describe what the server can use to capture a display.
public struct VideoEncoders: Equatable, Sendable {
    public let h264: Bool
    public let h265: Bool

    public init(h264: Bool, h265: Bool) {
        self.h264 = h264
        self.h265 = h265
    }

    public init?(listing: String) {
        guard listing.contains("List of video encoders:") else { return nil }
        var codecs = Set<String>()
        for line in listing.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard let option = fields.first(where: { $0.hasPrefix("--video-codec=") }),
                  fields.contains(where: { $0.hasPrefix("--video-encoder=") && $0.count > "--video-encoder=".count }) else { continue }
            let codec = option.dropFirst("--video-codec=".count)
            if !codec.isEmpty { codecs.insert(codec.lowercased()) }
        }
        guard !codecs.isEmpty else { return nil }
        self.init(h264: codecs.contains("h264"), h265: codecs.contains("h265"))
    }

    public func resolved(_ requested: String) -> String? {
        if requested == "h265" && h265 { return "h265" }
        if h264 { return "h264" }
        return h265 ? "h265" : nil
    }
}
