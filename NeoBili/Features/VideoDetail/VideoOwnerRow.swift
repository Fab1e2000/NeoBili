import NeoBiliDomain
import SwiftUI

/// 简介顶部的 UP 主行，平铺在页面上，不再套灰色圆角底。
struct VideoOwnerRow: View {
    let owner: VideoOwner
    let avatarURL: URL?
    /// 粉丝数。名片还没回来时这一行不显示。
    let card: MemberCard?
    let followPhase: FollowButtonPhase
    var showsFollowButton = true
    var isFollowBusy = false
    var onFollow: () -> Void = {}
    var onUnfollow: () -> Void = {}
    var onRetryFollow: (() -> Void)? = nil
    /// 头像是进 UP 主空间页的入口。
    let onOpenSpace: () -> Void
    var isOffline = false
    /// 详情尚未返回前的预览态：展示已拿到的 UP 主头像与昵称，关注按钮保持柔和占位直至详情就绪。
    var isPreview = false

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onOpenSpace) {
                HStack(spacing: 10) {
                    BiliImage(url: avatarURL)
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 40, height: 40)
                        .clipShape(Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text(owner.name)
                            .font(.app(.subheadline, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if let subtitle {
                            Text(subtitle)
                                .font(.app(.caption))
                                .foregroundStyle(.primary.opacity(0.6))
                                .lineLimit(1)
                                .transition(.opacity)
                        }
                    }
                    .animation(.easeInOut(duration: VideoPageAnimation.contentDuration), value: subtitle)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isOffline || owner.mid <= 0)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(isOffline ? owner.name : "\(owner.name)的个人空间")
            .accessibilityValue(subtitle ?? "")
            .accessibilityIdentifier("video.owner.open")

            if !isOffline, showsFollowButton {
                followButton
                    .disabled(isPreview)
                    .opacity(isPreview ? 0.55 : 1)
                    .animation(.easeInOut(duration: VideoPageAnimation.contentDuration), value: isPreview)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var subtitle: String? {
        card?.follower.map { String(localized: "\($0.biliCountText)粉丝") }
    }

    private var followButton: some View {
        FollowCapsuleButton(
            phase: followPhase,
            targetName: owner.name,
            isBusy: isFollowBusy,
            onFollow: onFollow,
            onUnfollow: onUnfollow,
            onRetry: onRetryFollow
        )
        .accessibilityIdentifier("video.owner.follow")
    }
}
