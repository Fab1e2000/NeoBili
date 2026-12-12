import SwiftUI

enum CommentLayout {
    static let pageHorizontalInset: CGFloat = AppLayout.standardPageInset
    /// 每条评论上下的留白。评论之间没有分隔线，相邻两条靠两份留白分开。
    static let rowVerticalPadding: CGFloat = 12
    static let avatarSize: CGFloat = 32
    static let avatarTextSpacing: CGFloat = 10
    static let nameMessageSpacing: CGFloat = 4
    static let textVerticalSpacing: CGFloat = 5
    static let actionRowGap: CGFloat = 6
    static let replyBlockGap: CGFloat = 6
    static let replyCornerRadius: CGFloat = AppLayout.mediumCornerRadius
    static let replyHorizontalPadding: CGFloat = 12
    static let replyVerticalPadding: CGFloat = 10
    static let replySpacing: CGFloat = 6
    static let previewReplyLimit = 3
    /// 楼中楼预览单条回复最多显示行数，避免超长回复把列表撑变形。
    static let previewReplyMaxLines = 3
    /// 昵称与回复人名字的颜色强度（相对主文字色）。
    static let emphasisOpacity: Double = 0.8
    /// 时间、IP 属地与底部操作按钮的颜色强度（相对主文字色），深浅色下都保持足够对比。
    static let metadataOpacity: Double = 0.6
    /// 长评论收起时显示几行。想让收起状态更高或更矮，改这个数字即可。
    static let collapsedMessageLines = 6
    static let paginationFooterPadding: CGFloat = 16
}
