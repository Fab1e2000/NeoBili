import SwiftUI
import UIKit

enum FollowButtonPhase: Hashable, Sendable {
    /// 登录态下关系尚未确认或入场预览占位：保持中性柔和玻璃，不闪主题色。
    case pending
    /// 关系加载失败，可点击重试。
    case retry
    /// 已确认未关注：主题色高亮玻璃胶囊，单击立即乐观关注。
    case notFollowing
    /// 已确认已关注：次级交互玻璃胶囊，点击弹出原生菜单二次确认取关。
    case following
}

@MainActor
private enum FollowHaptics {
    static func followTapped() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    static func unfollowConfirmed() {
        UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
    }
}

struct FollowCapsuleButton: View {
    @Environment(\.appThemeFillColor) private var themeFillColor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var glassNamespace

    @ScaledMetric(relativeTo: .subheadline) private var regularHeight: CGFloat = 34
    @ScaledMetric(relativeTo: .footnote) private var compactHeight: CGFloat = 28

    let phase: FollowButtonPhase
    var targetName: String = ""
    var compact = false
    var isBusy = false
    var onFollow: () -> Void = {}
    var onUnfollow: () -> Void = {}
    var onRetry: (() -> Void)? = nil

    private var capsuleHeight: CGFloat { compact ? compactHeight : regularHeight }
    private var horizontalPadding: CGFloat { compact ? 11 : 14 }
    private var minCapsuleWidth: CGFloat { compact ? 64 : 76 }
    private var isEmphasized: Bool { phase == .notFollowing }
    private var labelFont: Font {
        let weight: Font.Weight = isEmphasized ? .medium : .regular
        return compact ? .app(.footnote, weight: weight) : .app(.subheadline, weight: weight)
    }
    private var iconFont: Font {
        let weight: Font.Weight = isEmphasized ? .semibold : .medium
        return compact ? .app(.caption2, weight: weight) : .app(.caption, weight: weight)
    }
    private var morphAnimation: Animation? {
        reduceMotion ? nil : .snappy(duration: 0.28, extraBounce: 0)
    }

    var body: some View {
        GlassEffectContainer(spacing: 0) {
            control
        }
        .fixedSize(horizontal: true, vertical: true)
        .animation(morphAnimation, value: phase)
    }

    @ViewBuilder
    private var control: some View {
        if phase == .following {
            Menu {
                Button(role: .destructive) {
                    FollowHaptics.unfollowConfirmed()
                    onUnfollow()
                } label: {
                    Label(String(localized: "取消关注"), systemImage: "person.badge.minus")
                }
            } label: {
                capsuleLabel
                    .foregroundStyle(.secondary)
                    .glassEffect(.regular.interactive(), in: Capsule())
                    .contentShape(Capsule())
            }
            .menuOrder(.fixed)
            .disabled(isBusy)
            .glassEffectID("follow", in: glassNamespace)
            .accessibilityLabel(accessibilityTitle)
            .accessibilityAction(named: Text(unfollowAccessibilityTitle)) {
                onUnfollow()
            }
        } else {
            Button {
                switch phase {
                case .notFollowing:
                    FollowHaptics.followTapped()
                    onFollow()
                case .retry:
                    onRetry?()
                case .pending, .following:
                    break
                }
            } label: {
                capsuleLabel
            }
            .buttonStyle(FollowCapsuleGlassButtonStyle(phase: phase, themeFillColor: themeFillColor))
            .disabled(isBusy || phase == .pending || (phase == .retry && onRetry == nil))
            .glassEffectID("follow", in: glassNamespace)
            .accessibilityLabel(accessibilityTitle)
        }
    }

    private var capsuleLabel: some View {
        HStack(spacing: compact ? 3 : 4) {
            if phase == .pending {
                ProgressView()
                    .controlSize(.mini)
            } else {
                if let symbolName {
                    Image(systemName: symbolName)
                        .font(iconFont)
                        .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                }
                Text(titleText)
                    .font(labelFont)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, horizontalPadding)
        .frame(minWidth: minCapsuleWidth, minHeight: capsuleHeight, maxHeight: capsuleHeight)
    }

    private var symbolName: String? {
        switch phase {
        case .pending: nil
        case .retry: "arrow.clockwise"
        case .notFollowing: "plus"
        case .following: "checkmark"
        }
    }

    private var titleText: String {
        switch phase {
        case .pending: ""
        case .retry: String(localized: "重试")
        case .notFollowing: String(localized: "follow.action", defaultValue: "关注")
        case .following: String(localized: "已关注")
        }
    }

    private var unfollowAccessibilityTitle: String {
        targetName.isEmpty
            ? String(localized: "取消关注")
            : String(localized: "取消关注 \(targetName)")
    }

    private var accessibilityTitle: String {
        switch phase {
        case .pending:
            String(localized: "关注状态加载中")
        case .retry:
            String(localized: "关注状态尚未加载，请重试")
        case .notFollowing:
            targetName.isEmpty
                ? String(localized: "follow.action", defaultValue: "关注")
                : String(localized: "关注 \(targetName)")
        case .following:
            unfollowAccessibilityTitle
        }
    }
}

private struct FollowCapsuleGlassButtonStyle: ButtonStyle {
    let phase: FollowButtonPhase
    let themeFillColor: Color

    func makeBody(configuration: Configuration) -> some View {
        let foreground: AnyShapeStyle = switch phase {
        case .notFollowing: AnyShapeStyle(Color.white)
        case .following, .pending: AnyShapeStyle(.secondary)
        case .retry: AnyShapeStyle(.primary)
        }
        let glass: Glass = switch phase {
        case .notFollowing: .regular.tint(themeFillColor).interactive()
        case .retry, .following: .regular.interactive()
        case .pending: .regular
        }
        configuration.label
            .foregroundStyle(foreground)
            .glassEffect(glass, in: Capsule())
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}
