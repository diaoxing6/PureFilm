import AVFoundation

enum FlashChoice: String, CaseIterable, Identifiable, Sendable {
    case off, auto, on

    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: return "关闭"
        case .auto: return "自动"
        case .on: return "开启"
        }
    }
    var symbol: String {
        switch self {
        case .off: return "bolt.slash"
        case .auto: return "bolt.badge.automatic"
        case .on: return "bolt.fill"
        }
    }

    var mode: AVCaptureDevice.FlashMode {
        switch self {
        case .off: return .off
        case .auto: return .auto
        case .on: return .on
        }
    }
}
