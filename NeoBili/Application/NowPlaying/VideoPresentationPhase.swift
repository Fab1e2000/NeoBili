import Foundation

/// 视频与直播呈现层级的统一有限状态机：
/// 将展开页、进场缩放、手势拖拽、退场交接、悬浮小窗与投屏独立浮窗收敛为互斥相位，
/// 杜绝散落布尔标志位在快速连续切换/中途取消时出现矛盾悬空状态。
enum VideoPresentationPhase: Equatable {
    case idle
    case enteringPage(fromMiniPlayer: Bool)
    case expanded(isInteracting: Bool, interactionPlayback: InlineVideoPlaybackPhase?)
    case dismissing(keepsMiniPlayer: Bool, playbackPhase: InlineVideoPlaybackPhase?, isInteracting: Bool)
    case miniPlayer
    case castDetached

    var isExpanded: Bool {
        switch self {
        case .enteringPage, .expanded:
            true
        case .idle, .dismissing, .miniPlayer, .castDetached:
            false
        }
    }

    var awaitsPageEntrance: Bool {
        self == .enteringPage(fromMiniPlayer: false)
    }

    var usesMiniPlayerZoomTransition: Bool {
        self == .enteringPage(fromMiniPlayer: true)
    }

    var isDismissing: Bool {
        if case .dismissing = self { return true }
        return false
    }

    var isInteracting: Bool {
        switch self {
        case .expanded(let isInteracting, _), .dismissing(_, _, let isInteracting):
            isInteracting
        default:
            false
        }
    }

    var dismissalPlaybackPhase: InlineVideoPlaybackPhase? {
        switch self {
        case .expanded(_, let phase):
            phase
        case .dismissing(_, let phase, _):
            phase
        default:
            nil
        }
    }

    var isMiniPlayerPresented: Bool {
        switch self {
        case .miniPlayer:
            true
        case .dismissing(let keepsMiniPlayer, _, _):
            keepsMiniPlayer
        case .idle, .enteringPage, .expanded, .castDetached:
            false
        }
    }

    var isCastMiniPlayerDismissed: Bool {
        self == .castDetached
    }
}
