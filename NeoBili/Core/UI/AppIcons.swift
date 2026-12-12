import SwiftUI
import UIKit

/// 自绘品牌风格操作图标（`Assets.xcassets` 矢量模板素材）。
enum AppCustomIcon: String, CaseIterable, Sendable {
    case like = "VideoActionLike"
    case likeOutline = "VideoActionLikeOutline"
    case dislike = "VideoActionDislike"
    case dislikeOutline = "VideoActionDislikeOutline"
    case coin = "VideoActionCoin"
    case favorite = "VideoActionFavorite"
    case share = "VideoActionShare"
    case shareOutline = "VideoActionShareOutline"
    case cache = "VideoActionCache"

    /// 32pt 画布四周留有约 3.5pt 安全边距（字形约占 78%），乘以 1.32 后与同字号 SF Symbol 视觉体量一致。
    static let opticalCanvasMultiplier: CGFloat = 1.32

    @MainActor private static var cacheStore: [String: UIImage] = [:]

    /// 按指定画布边长重绘并缓存模板矢量图。
    @MainActor static func uiImage(_ icon: Self, canvasSide: CGFloat) -> UIImage? {
        uiImage(named: icon.rawValue, canvasSide: canvasSide)
    }

    /// 按字体字号生成与同行 SF Symbol 视觉等大的模板图标。
    @MainActor static func uiImage(_ icon: Self, for font: UIFont) -> UIImage? {
        let side = (font.pointSize * opticalCanvasMultiplier * 2).rounded() / 2
        return uiImage(named: icon.rawValue, canvasSide: side)
    }

    /// 按系统动态字号样式生成菜单或工具栏使用的模板图标。
    @MainActor static func uiImage(
        _ icon: Self,
        textStyle: UIFont.TextStyle = .body,
        baseCanvasSide: CGFloat = 21
    ) -> UIImage? {
        let scaled = UIFontMetrics(forTextStyle: textStyle).scaledValue(for: baseCanvasSide)
        let clamped = min(max(baseCanvasSide * 0.85, scaled), baseCanvasSide * 1.35)
        return uiImage(named: icon.rawValue, canvasSide: clamped)
    }

    @MainActor static func uiImage(named name: String, canvasSide: CGFloat) -> UIImage? {
        let quantized = (max(8, canvasSide) * 2).rounded() / 2
        let key = "\(name)|\(quantized)"
        if let cached = cacheStore[key] { return cached }
        guard let source = UIImage(named: name) else { return nil }
        let size = CGSize(width: quantized, height: quantized)
        let rendered = UIGraphicsImageRenderer(size: size).image { _ in
            source.draw(in: CGRect(origin: .zero, size: size))
        }.withRenderingMode(.alwaysTemplate)
        cacheStore[key] = rendered
        return rendered
    }
}

/// 随系统动态字号自动缩放的自绘模板图标视图。
struct AppCustomIconView: View {
    let icon: AppCustomIcon
    @ScaledMetric private var side: CGFloat
    private let maxSide: CGFloat

    init(_ icon: AppCustomIcon, baseSide: CGFloat, relativeTo textStyle: Font.TextStyle, maxMultiplier: CGFloat = 1.36) {
        self.icon = icon
        self._side = ScaledMetric(wrappedValue: baseSide, relativeTo: textStyle)
        self.maxSide = baseSide * maxMultiplier
    }

    /// 与文字同行混排时使用：自动匹配对应字号样式下的视觉高度。
    init(_ icon: AppCustomIcon, matching textStyle: Font.TextStyle) {
        let basePoint = AppFont.baseSize(textStyle.uiTextStyle)
        let baseCanvas = (basePoint * AppCustomIcon.opticalCanvasMultiplier * 2).rounded() / 2
        self.init(icon, baseSide: baseCanvas, relativeTo: textStyle)
    }

    var body: some View {
        let clamped = min(side, maxSide)
        Image(icon.rawValue)
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: clamped, height: clamped)
    }
}

/// 全 App 统一图标词典：同一语义只对应唯一图标，实心与线条各司其职。
enum AppSymbol {
    // MARK: 导航与核心功能（实心用于标签栏/服务入口，线条用于空状态/操作菜单）
    static let homeFill = "house.fill"
    static let live = "play.tv"
    static let liveFill = "play.tv.fill"
    static let following = "person.2"
    static let followingFill = "person.2.fill"
    static let cache = "arrow.down.circle"
    static let cacheFill = "arrow.down.circle.fill"
    static let watchLater = "clock"
    static let watchLaterFill = "clock.fill"
    static let watchLaterRemove = "clock.badge.xmark"
    static let favorites = "star"
    static let favoritesFill = "star.fill"
    static let favoritesRemove = "star.slash"
    static let history = "arrow.counterclockwise.circle"
    static let historyFill = "arrow.counterclockwise.circle.fill"
    static let search = "magnifyingglass"

    // MARK: 媒体与互动
    /// 视频时长（与「稍后再看」的时钟区分开）。
    static let duration = "timer"
    static let videoPlaceholder = "play.rectangle"
    static let danmaku = "text.bubble"
    static let danmakuFill = "text.bubble.fill"
    static let comment = "bubble.left"
    /// 保存图片到系统相册（仅用于图片保存，不与视频缓存混用）。
    static let saveToPhotos = "arrow.down.to.line"

    // MARK: 用户与状态提示
    static let avatarPlaceholder = "person.crop.circle.fill"
    static let networkFailure = "wifi.slash"
    static let loadFailure = "exclamationmark.triangle"
    static let filteredEmpty = "rectangle.slash"
}
