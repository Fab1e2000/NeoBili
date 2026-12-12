import SwiftUI

/// 「我的」与「UP 主个人主页」共用的等级、大会员与硬币胶囊徽章，统一造型与主题色响应。
struct ProfileIdentityBadge: View {
    enum Style {
        case level
        case vip
        case neutral
    }

    let text: String
    let style: Style
    @Environment(\.appThemeColor) private var themeColor

    var body: some View {
        Text(text)
            .font(.app(.caption2, weight: .semibold))
            .foregroundStyle(foregroundStyle)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(backgroundColor, in: Capsule())
    }

    private var foregroundStyle: AnyShapeStyle {
        switch style {
        case .level:
            AnyShapeStyle(themeColor)
        case .vip:
            AnyShapeStyle(Color.white)
        case .neutral:
            AnyShapeStyle(.secondary)
        }
    }

    private var backgroundColor: Color {
        switch style {
        case .level:
            themeColor.opacity(0.15)
        case .vip:
            themeColor
        case .neutral:
            Color(uiColor: .tertiarySystemFill)
        }
    }
}
