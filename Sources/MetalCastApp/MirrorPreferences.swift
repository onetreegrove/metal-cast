import Foundation

public enum MirrorAudioSource: String, CaseIterable, Sendable {
    case output
    case mic

    public var title: String {
        switch self {
        case .output: return "系统媒体"
        case .mic: return "手机麦克风"
        }
    }
}

public enum MirrorRightClickAction: String, CaseIterable, Sendable {
    case back
    case home
    case ignore

    public var title: String {
        switch self {
        case .back: return "返回"
        case .home: return "主屏幕"
        case .ignore: return "不拦截"
        }
    }
}

public enum MirrorCaptureOrientation: String, CaseIterable, Sendable {
    case auto
    case portrait
    case landscape90
    case landscape270

    public var title: String {
        switch self {
        case .auto: return "自动"
        case .portrait: return "竖屏 0°"
        case .landscape90: return "横屏 90°"
        case .landscape270: return "横屏 270°"
        }
    }

    public var serverArg: String? {
        switch self {
        case .auto: return nil
        case .portrait: return "@0"
        case .landscape90: return "@90"
        case .landscape270: return "@270"
        }
    }
}
