import UIKit

/// 克制的分级系统触感反馈。
@MainActor
enum AppHaptics {
    /// 轻击确认：单点点赞、投币、收藏等即时正向操作。
    static func tap() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    /// 轻选切换：选集 / 分P、画质、收藏夹勾选、投票选项、多选勾点。
    static func selection() {
        UISelectionFeedbackGenerator().selectionChanged()
    }

    /// 完成反馈：发表评论、发送弹幕、投票提交成功。
    static func success() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
}
