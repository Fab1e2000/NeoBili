import Foundation

/// 应用内悬浮小窗模式（自绘可拖拽浮窗）。
enum InAppMiniPlayerMode: Equatable, Sendable {
    case video
    case live
    case casting
}

/// 应用外系统画中画（PiP）关闭回调对应的语义动作。
enum SystemPiPCloseAction: Equatable, Sendable {
    case none
    case closeMediaSession
}

/// 统一管理「应用内悬浮小窗」与「应用外系统画中画」两套边界规则：
/// - 应用内退出播放页：由「应用内小窗」开关控制（仅播放中触发；投屏不受开关限制）；
/// - 切出应用：由「切出应用自动画中画」开关控制（视频页或应用内浮窗播放中均可无缝进系统画中画；暂停或投屏绝不弹）；
/// - 锁屏或关闭自动画中画切后台：保持后台纯音频播放。
enum PiPPolicy {
    static func inAppMiniPlayerMode(
        inAppEnabled: Bool,
        hasMedia: Bool,
        isPlaying: Bool,
        isLive: Bool,
        isCasting: Bool
    ) -> InAppMiniPlayerMode? {
        if isCasting {
            return .casting
        }
        guard inAppEnabled, hasMedia, isPlaying else { return nil }
        return isLive ? .live : .video
    }

    static func allowsAutomaticBackgroundPiP(
        autoBackgroundPiPEnabled: Bool,
        hasMedia: Bool,
        isPlaying: Bool,
        isCasting: Bool,
        isVisibleInApp: Bool
    ) -> Bool {
        guard !isCasting else { return false }
        return autoBackgroundPiPEnabled && hasMedia && isPlaying && isVisibleInApp
    }

    static func systemPiPCloseAction(
        wasRestoreRequested: Bool,
        wasProgrammaticStop: Bool,
        isScreenLocked: Bool,
        isPlaybackStillActive: Bool = false
    ) -> SystemPiPCloseAction {
        guard !wasRestoreRequested, !wasProgrammaticStop, !isScreenLocked, !isPlaybackStillActive else {
            return .none
        }
        return .closeMediaSession
    }
}
