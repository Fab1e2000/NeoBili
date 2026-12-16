import CoreGraphics
import Foundation
import Observation

/// 应用内悬浮小窗的四角停靠位置。
enum MiniPlayerCorner: String, CaseIterable, Equatable, Sendable {
    case topLeading
    case topTrailing
    case bottomLeading
    case bottomTrailing

    static let storageKey = "neobili.floatingMiniPlayerCorner"
    static let defaultCorner: MiniPlayerCorner = .bottomTrailing

    static func load(from defaults: UserDefaults = .standard) -> MiniPlayerCorner {
        guard let raw = defaults.string(forKey: storageKey),
              let corner = MiniPlayerCorner(rawValue: raw) else {
            return defaultCorner
        }
        return corner
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.storageKey)
    }
}

/// 应用内悬浮小窗的尺寸档位（双击切换，持久化记忆）。
enum MiniPlayerSizePreset: String, CaseIterable, Equatable, Sendable {
    case standard
    case large

    static let storageKey = "neobili.floatingMiniPlayerSize"
    static let defaultSize: MiniPlayerSizePreset = .standard

    var toggled: MiniPlayerSizePreset {
        switch self {
        case .standard: .large
        case .large: .standard
        }
    }

    static func load(from defaults: UserDefaults = .standard) -> MiniPlayerSizePreset {
        guard let raw = defaults.string(forKey: storageKey),
              let preset = MiniPlayerSizePreset(rawValue: raw) else {
            return defaultSize
        }
        return preset
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.storageKey)
    }
}

/// 跨视图共享的浮窗停靠角落、尺寸档位与实时位置状态：
/// `FloatingMiniPlayerView` 拖动落位或双击缩放后即时更新，`VideoPagePresenter` 读取同一布局保证原生 `.zoom` 动画精准对齐。
@MainActor
@Observable
final class FloatingMiniPlayerPositionStore {
    var corner: MiniPlayerCorner {
        didSet { corner.save(to: defaults) }
    }

    var sizePreset: MiniPlayerSizePreset {
        didSet { sizePreset.save(to: defaults) }
    }

    /// 供触摸穿透层判断当前浮窗命中区域的窗口坐标矩形。
    @ObservationIgnored var currentHitRect: CGRect = .zero

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.corner = MiniPlayerCorner.load(from: defaults)
        self.sizePreset = MiniPlayerSizePreset.load(from: defaults)
    }

    func toggleSize() {
        sizePreset = sizePreset.toggled
    }
}

/// 纯值几何计算：保证悬浮小窗与视频页 `.zoom` 定位锚点在横屏、竖屏、投屏与任意角落像素级一致。
enum FloatingMiniPlayerLayout {
    static let cornerRadius: CGFloat = 16
    static let horizontalMargin: CGFloat = 12
    static let verticalMargin: CGFloat = 12
    static let defaultBottomTabBarClearance: CGFloat = 64

    static func size(
        forAspectRatio aspectRatio: Double?,
        isCasting: Bool,
        sizePreset: MiniPlayerSizePreset = .standard
    ) -> CGSize {
        if isCasting {
            return sizePreset == .large
                ? CGSize(width: 264, height: 148)
                : CGSize(width: 196, height: 110)
        }
        let ratio: Double
        if let aspectRatio, aspectRatio.isFinite, aspectRatio > 0.2, aspectRatio < 5 {
            ratio = aspectRatio
        } else {
            ratio = 16.0 / 9.0
        }
        if ratio >= 1.15 {
            let width: CGFloat = sizePreset == .large ? 284 : 196
            let minH: CGFloat = sizePreset == .large ? 140 : 96
            let maxH: CGFloat = sizePreset == .large ? 198 : 136
            let height = min(max((width / CGFloat(ratio)).rounded(), minH), maxH)
            return CGSize(width: width, height: height)
        } else if ratio <= 0.85 {
            let width: CGFloat = sizePreset == .large ? 162 : 114
            let minH: CGFloat = sizePreset == .large ? 228 : 160
            let maxH: CGFloat = sizePreset == .large ? 292 : 204
            let height = min(max((width / CGFloat(ratio)).rounded(), minH), maxH)
            return CGSize(width: width, height: height)
        } else {
            let side: CGFloat = sizePreset == .large ? 208 : 144
            return CGSize(width: side, height: side)
        }
    }

    static func fittedSize(_ size: CGSize, within boundsSize: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0, boundsSize.width > 0, boundsSize.height > 0 else {
            return size
        }
        let widthScale = boundsSize.width / size.width
        let heightScale = boundsSize.height / size.height
        let scale = min(1, min(widthScale, heightScale))
        guard scale < 1 else { return size }
        return CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
    }

    static func safeBounds(
        in containerSize: CGSize,
        safeAreaTop: CGFloat,
        safeAreaBottom: CGFloat,
        bottomClearance: CGFloat = defaultBottomTabBarClearance
    ) -> CGRect {
        let top = safeAreaTop + verticalMargin
        let bottomInset = max(safeAreaBottom, 16) + bottomClearance + verticalMargin
        let width = max(containerSize.width - horizontalMargin * 2, 120)
        let height = max(containerSize.height - top - bottomInset, 120)
        return CGRect(x: horizontalMargin, y: top, width: width, height: height)
    }

    static func frame(
        for corner: MiniPlayerCorner,
        in containerSize: CGSize,
        safeAreaTop: CGFloat,
        safeAreaBottom: CGFloat,
        aspectRatio: Double?,
        isCasting: Bool,
        sizePreset: MiniPlayerSizePreset = .standard,
        bottomClearance: CGFloat = defaultBottomTabBarClearance
    ) -> CGRect {
        let bounds = safeBounds(
            in: containerSize,
            safeAreaTop: safeAreaTop,
            safeAreaBottom: safeAreaBottom,
            bottomClearance: bottomClearance
        )
        let rawSize = size(forAspectRatio: aspectRatio, isCasting: isCasting, sizePreset: sizePreset)
        let cardSize = fittedSize(rawSize, within: bounds.size)
        let x: CGFloat = switch corner {
        case .topLeading, .bottomLeading: bounds.minX
        case .topTrailing, .bottomTrailing: max(bounds.minX, bounds.maxX - cardSize.width)
        }
        let y: CGFloat = switch corner {
        case .topLeading, .topTrailing: bounds.minY
        case .bottomLeading, .bottomTrailing: max(bounds.minY, bounds.maxY - cardSize.height)
        }
        return CGRect(origin: CGPoint(x: x, y: y), size: cardSize)
    }

    static func nearestCorner(to predictedCenter: CGPoint, in safeBounds: CGRect) -> MiniPlayerCorner {
        let isLeft = predictedCenter.x < safeBounds.midX
        let isTop = predictedCenter.y < safeBounds.midY
        switch (isLeft, isTop) {
        case (true, true): return .topLeading
        case (false, true): return .topTrailing
        case (true, false): return .bottomLeading
        case (false, false): return .bottomTrailing
        }
    }

    static func clampedCenter(_ point: CGPoint, cardSize: CGSize, in safeBounds: CGRect) -> CGPoint {
        let minX = safeBounds.minX + cardSize.width / 2
        let maxX = max(minX, safeBounds.maxX - cardSize.width / 2)
        let minY = safeBounds.minY + cardSize.height / 2
        let maxY = max(minY, safeBounds.maxY - cardSize.height / 2)
        return CGPoint(
            x: min(max(point.x, minX), maxX),
            y: min(max(point.y, minY), maxY)
        )
    }
}
