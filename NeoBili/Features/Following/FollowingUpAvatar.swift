import NeoBiliDomain
import SwiftUI

/// 头像条与「全部关注」共用的圆形头像：选中描主题色环，未读标红点，开播标 LIVE。
struct FollowingUpAvatar: View {
    @Environment(\.appThemeColor) private var themeColor
    let item: FollowingSelection
    var selected = false
    var size: CGFloat = 52

    var body: some View {
        let showsUnreadDot = item.up?.hasUpdate == true && item.up?.liveRoomID == nil
        let showsLiveBadge = item.up?.liveRoomID != nil

        ZStack {
            if let up = item.up {
                BiliImage(url: up.secureAvatarURL, targetSize: CGSize(width: size, height: size))
                    .aspectRatio(contentMode: .fill)
                    .id(up.mid)
            } else {
                // 品牌头像按 60pt 绘制，再等比缩放到当前尺寸。
                AllDynamicsAvatar().frame(width: 60, height: 60).scaleEffect(size / 60)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay { Circle().strokeBorder(.primary.opacity(0.08), lineWidth: 0.5) }
        // 选中环画在头像外侧并留一圈间隙，不压住头像本身。
        .padding(3)
        .overlay {
            if selected { Circle().strokeBorder(themeColor, lineWidth: 2) }
        }
        // 用真实透明镂空在头像与选中环上挖出徽章外缘间隙，滚动经过半透明玻璃栏时不留黑边或灰圈。
        .overlay(alignment: .topTrailing) {
            if showsUnreadDot {
                Circle()
                    .fill(.black)
                    .frame(width: 10, height: 10)
                    .overlay { Circle().stroke(.black, lineWidth: 3) }
                    .offset(x: -3, y: 3)
                    .blendMode(.destinationOut)
            }
        }
        .overlay(alignment: .bottom) {
            if showsLiveBadge {
                liveBadgeLabel
                    .hidden()
                    .background {
                        Capsule()
                            .fill(.black)
                            .overlay { Capsule().stroke(.black, lineWidth: 3) }
                    }
                    .offset(y: 3)
                    .blendMode(.destinationOut)
            }
        }
        .compositingGroup()
        .overlay(alignment: .topTrailing) {
            if showsUnreadDot {
                Circle()
                    .fill(AppTheme.liveColor)
                    .frame(width: 10, height: 10)
                    .offset(x: -3, y: 3)
            }
        }
        .overlay(alignment: .bottom) {
            if showsLiveBadge {
                liveBadgeLabel
                    .foregroundStyle(.white)
                    .background(AppTheme.liveColor, in: Capsule())
                    .offset(y: 3)
            }
        }
        .accessibilityHidden(true)
    }

    private var liveBadgeLabel: some View {
        Text("LIVE")
            .font(Font(AppFont.uiFont(ofSize: 9, weight: .heavy)))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
    }
}

/// 「全部动态」使用的代码原生品牌头像：三条轨道与节点表示多个 UP
/// 共同组成一条动态流，不依赖额外位图资源。
struct AllDynamicsAvatar: View {
    @Environment(\.appThemeFillColor) private var themeFillColor
    var body: some View {
        ZStack {
            Circle()
                .fill(
                    LinearGradient(
                        colors: [themeFillColor, themeFillColor.opacity(0.72)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            ZStack {
                orbit(width: 40, height: 17, rotation: 24)
                orbit(width: 40, height: 17, rotation: -24)
                orbit(width: 20, height: 39, rotation: 0)

                Circle()
                    .fill(.white)
                    .frame(width: 7, height: 7)

                Circle()
                    .fill(.white)
                    .frame(width: 5, height: 5)
                    .offset(x: 17, y: -7)

                Circle()
                    .fill(.white.opacity(0.9))
                    .frame(width: 4, height: 4)
                    .offset(x: -14, y: 11)
            }
        }
    }

    private func orbit(width: CGFloat, height: CGFloat, rotation: Double) -> some View {
        Ellipse()
            .stroke(.white.opacity(0.82), lineWidth: 1.6)
            .frame(width: width, height: height)
            .rotationEffect(.degrees(rotation))
    }
}

#Preview("关注头像") {
    HStack(spacing: 16) {
        FollowingUpAvatar(item: .all, selected: true)
        FollowingUpAvatar(item: .up(FollowedUp(mid: 1, uname: "示例 UP 主", face: "", hasUpdate: true)))
        FollowingUpAvatar(item: .up(FollowedUp(mid: 2, uname: "示例 UP 主", face: "", hasUpdate: false, liveRoomID: 1)))
    }
    .padding()
    .background(Color(uiColor: .systemGroupedBackground))
}
