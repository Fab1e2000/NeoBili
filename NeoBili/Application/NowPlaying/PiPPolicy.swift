import Foundation

/// 系统画中画的核心产品决策规则（纯值逻辑，便于单元测试全覆盖）：
/// - 应用内退出与切出应用统一由「小窗播放」总开关控制，仅播放中触发；
/// - 投屏期间在 App 内退出即展示占位小窗（不受总开关限制），切出 App 自动收起，点 × 不打断电视投屏；
/// - 锁屏与关闭开关时直接切后台保持纯音频播放。
enum PiPMode: Equatable, Sendable {
    case video
    case live
    case castingPlaceholder
}

enum PiPCloseAction: Equatable, Sendable {
    case none
    case closeMediaSession
    case dismissCastingPlaceholderOnly
}

enum PiPPolicy {
    /// 退出播放页（应用内返回）时应进入的小窗模式；返回 `nil` 表示不进入小窗（直接停止或关闭）。
    static func inAppDismissMode(
        miniPlayerEnabled: Bool,
        hasMedia: Bool,
        isPlaying: Bool,
        isLive: Bool,
        isCasting: Bool
    ) -> PiPMode? {
        if isCasting {
            return .castingPlaceholder
        }
        guard miniPlayerEnabled, hasMedia, isPlaying else { return nil }
        return isLive ? .live : .video
    }

    /// 停留在播放页时，是否允许系统在切出 App（回桌面/切微信）时自动拉起画中画。
    static func allowsAutomaticBackgroundPiP(
        miniPlayerEnabled: Bool,
        hasMedia: Bool,
        isExpanded: Bool,
        isPlaying: Bool,
        isCasting: Bool
    ) -> Bool {
        guard !isCasting else { return false }
        return miniPlayerEnabled && hasMedia && isExpanded && isPlaying
    }

    /// 处于应用外后台时，当前小窗是否需要自动收起（仅投屏占位小窗在切出 App 时自动收起）。
    static func shouldDismissOnAppBackground(activeMode: PiPMode?) -> Bool {
        activeMode == .castingPlaceholder
    }

    /// 用户点击系统画中画「×」关闭按钮后的语义动作。
    static func closeAction(
        activeMode: PiPMode?,
        wasRestoreRequested: Bool,
        wasProgrammaticStop: Bool,
        isScreenLocked: Bool
    ) -> PiPCloseAction {
        guard !wasRestoreRequested, !wasProgrammaticStop, !isScreenLocked else {
            return .none
        }
        switch activeMode {
        case .video, .live:
            return .closeMediaSession
        case .castingPlaceholder:
            return .dismissCastingPlaceholderOnly
        case nil:
            return .none
        }
    }
}
