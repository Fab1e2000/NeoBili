import CoreGraphics

/// 全应用统一的排版尺寸标尺：收拢页边距为两档、圆角为三档。
enum AppLayout {
    // MARK: - 左右页边距（2 档）

    /// 密集卡片流（推荐、直播、关注动态、全屏横向视频列表）页边距。
    static let compactPageInset: CGFloat = 8

    /// 常规内容页、分组头部及各类弹窗面板的标准页边距。
    static let standardPageInset: CGFloat = 16

    // MARK: - 连续圆角（3 档）

    /// 小圆角：卡片内嵌缩略图、评论配图、小标签。
    static let smallCornerRadius: CGFloat = 5

    /// 中圆角：视频卡片、动态卡片、功能入口块、提示卡片。
    static let mediumCornerRadius: CGFloat = 10

    /// 大圆角：视频/直播底部信息面板、悬浮输入框与迷你播放条。
    static let largeCornerRadius: CGFloat = 21
}
