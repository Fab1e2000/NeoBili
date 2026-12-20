import CoreGraphics

/// 横屏全屏使用安全区边距，竖屏全屏和详情页使用内嵌边距。
public enum PlayerChromeSettings {
    public enum Mode { case fullScreen, inline }

    public struct Values: Equatable {
        public let horizontalInset: CGFloat
        public let topInset: CGFloat
        public let bottomInset: CGFloat
        public let spacing: CGFloat
    }

    /// 48 pt 点击区域与 32 pt 玻璃按钮之间的单侧留白。
    public static let tapAreaMargin: CGFloat = 8

    public static func defaults(for mode: Mode) -> Values {
        switch mode {
        case .fullScreen: Values(horizontalInset: 16, topInset: 4, bottomInset: 4, spacing: 10)
        case .inline: Values(horizontalInset: 8, topInset: 0, bottomInset: 0, spacing: 8)
        }
    }

    public static func fullScreenHorizontalInset(_ values: Values, safeArea: CGFloat) -> CGFloat {
        max(values.horizontalInset, safeArea)
    }
}


public enum PlayerGestureSettings {
    public static let defaultLeft = 1.0 / 3.0
    public static let defaultRight = 2.0 / 3.0
    public static let reverseKey = "neobili.playerGesture.reverseVertical"
}
