import Foundation
import MetalCastCore

extension VideoEncoders {
    static let noCompatibleCodec = "设备未提供 H.264 或 H.265 视频编码器，无法投屏。"

    func notice(for requested: String) -> String? {
        guard let codec = resolved(requested) else { return Self.noCompatibleCodec }
        if requested == "auto" || codec == requested { return nil }
        return "设备未提供 \(Self.name(requested)) 编码器，本次使用 \(Self.name(codec))。"
    }

    static func name(_ codec: String) -> String { codec == "auto" ? "自动" : codec == "h265" ? "H.265" : "H.264" }
}

enum VideoEncoderFailure: Equatable {
    case missing, configuration, resources, encoding

    var fallbackNotice: String {
        switch self {
        case .missing: return "H.265 编码器不可用，已改用 H.264。"
        case .configuration: return "设备不接受当前 H.265 参数，已改用 H.264。"
        case .resources: return "H.265 编码资源不足，已改用 H.264。"
        case .encoding: return "H.265 编码启动失败，已改用 H.264。"
        }
    }

    func message(codec: String) -> String {
        let label = VideoEncoders.name(codec)
        switch self {
        case .missing: return "设备未提供可用的 \(label) 视频编码器，请切换编码格式。"
        case .configuration: return "设备不接受当前 \(label) 编码参数，请降低分辨率、帧率或码率。"
        case .resources: return "设备的 \(label) 编码资源不足，请先关闭其他投屏窗口再试。"
        case .encoding: return "设备的 \(label) 视频编码失败，请尝试其他编码格式或画质。"
        }
    }

    /// Keep only evidence from the server's video path. An audio failure and a printed
    /// encoder inventory can share one pipe read without indicating a video error.
    static func classify(_ output: String) -> Self? {
        var result: Self?
        var audioTrace = false
        for line in output.lowercased().split(whereSeparator: \.isNewline) {
            if line.contains("--video-encoder=") || line.contains("list of video encoders") { continue }
            let video = line.contains("video/") || line.contains("video encoder") ||
                line.contains("capture/encoding error") || line.contains("video encoding") ||
                line.contains("surfaceencoder")
            // A MediaCodec exception in the following stack trace can belong to audio.
            if line.contains("[server]") || video { audioTrace = false }
            if line.contains("audio") { audioTrace = true }
            guard !audioTrace, video || line.contains("mediacodec"),
                  line.contains("error") || line.contains("exception") || line.contains("failed") ||
                  line.contains("could not") || line.contains("not found") || line.contains("no video encoder")
            else { continue }
            if line.contains("insufficient") || line.contains("resource_busy") || line.contains("reclaimed") ||
                line.contains("error 0x44c") || line.contains("error 0x44d") {
                return .resources
            }
            if line.contains("name_not_found") || line.contains("could not create default video encoder") ||
                line.contains("video encoder not found") || line.contains("no video encoder") {
                result = .missing
            } else if line.contains("illegalargumentexception") || line.contains("configure failed") ||
                        line.contains("unsupported") || line.contains("bad_value") || line.contains("0xffffffea") {
                if result != .missing { result = .configuration }
            } else if result == nil && (line.contains("encoder") || line.contains("codecexception") ||
                                         line.contains("encoding error")) {
                result = .encoding
            }
        }
        return result
    }
}

/// scrcpy may split lines across reads and retry a rejected configuration itself.
/// Only use these messages if startup actually fails, never after the first frame.
struct ServerStartupLog {
    private var text = ""
    mutating func append(_ fragment: String) {
        text = String((text + fragment).suffix(16_384))
    }

    var appLaunchFailed: Bool {
        text.contains("No known display id to start app") || text.contains("No app found for package") ||
            text.contains("Cannot create launch intent")
    }

    var videoFailure: VideoEncoderFailure? {
        appLaunchFailed ? nil : VideoEncoderFailure.classify(text)
    }
}
