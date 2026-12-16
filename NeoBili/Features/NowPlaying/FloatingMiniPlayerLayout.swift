import CoreGraphics
import Foundation
import Observation

/// 应用内悬浮小窗吸附的左右屏幕边缘。
enum MiniPlayerHorizontalEdge: String, CaseIterable, Equatable, Sendable {
    case leading
    case trailing

    static let storageKey = "neobili.floatingMiniPlayerEdge"
    static let defaultEdge: MiniPlayerHorizontalEdge = .trailing

    static func load(from defaults: UserDefaults = .standard) -> MiniPlayerHorizontalEdge {
        if let raw = defaults.string(forKey: storageKey),
           let edge = MiniPlayerHorizontalEdge(rawValue: raw) {
            return edge
        }
        // 兼容旧版四角存储，首次升级不丢失用户原来的左右偏好。
        switch MiniPlayerCorner.load(from: defaults) {
        case .topLeading, .bottomLeading: return .leading
        case .topTrailing, .bottomTrailing: return .trailing
        }
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.storageKey)
    }
}

/// 应用内悬浮小窗的四角停靠位置（保留用于兼容既有设置与测试）。
enum MiniPlayerCorner: String, CaseIterable, Equatable, Sendable {
    case topLeading
    case topTrailing
    case bottomLeading
    case bottomTrailing

    static let storageKey = "neobili.floatingMiniPlayerCorner"
    static let defaultCorner: MiniPlayerCorner = .bottomTrailing

    var horizontalEdge: MiniPlayerHorizontalEdge {
        switch self {
        case .topLeading, .bottomLeading: .leading
        case .topTrailing, .bottomTrailing: .trailing
        }
    }

    var defaultVerticalRatio: CGFloat {
        switch self {
        case .topLeading, .topTrailing: 0
        case .bottomLeading, .bottomTrailing: 1
        }
    }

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

/// 跨视图共享的浮窗停靠位置（左右吸附 + 上下自由高度）、尺寸档位与实时键盘避让状态：
/// `FloatingMiniPlayerView` 拖动落位或双击缩放后即时更新，`VideoPagePresenter` 读取同一布局保证原生 `.zoom` 动画精准对齐。
@MainActor
@Observable
final class FloatingMiniPlayerPositionStore {
    static let verticalRatioStorageKey = "neobili.floatingMiniPlayerVerticalRatio"

    var edge: MiniPlayerHorizontalEdge {
        didSet {
            edge.save(to: defaults)
            corner.save(to: defaults)
        }
    }

    /// 归一化纵向停靠比例（0 = 顶边，1 = 底边），与屏幕高度和尺寸档位解耦。
    var verticalRatio: CGFloat {
        didSet {
            let clamped = min(max(verticalRatio, 0), 1)
            if clamped != verticalRatio {
                verticalRatio = clamped
                return
            }
            defaults.set(Double(clamped), forKey: Self.verticalRatioStorageKey)
            corner.save(to: defaults)
        }
    }

    var corner: MiniPlayerCorner {
        get {
            let isTop = verticalRatio < 0.5
            switch (edge, isTop) {
            case (.leading, true): return .topLeading
            case (.trailing, true): return .topTrailing
            case (.leading, false): return .bottomLeading
            case (.trailing, false): return .bottomTrailing
            }
        }
        set {
            edge = newValue.horizontalEdge
            verticalRatio = newValue.defaultVerticalRatio
        }
    }

    var sizePreset: MiniPlayerSizePreset {
        didSet { sizePreset.save(to: defaults) }
    }

    /// 当前输入法键盘在宿主窗口底部占用的高度（pt）；为 0 表示键盘未弹出。
    var keyboardOverlap: CGFloat = 0

    /// 供触摸穿透层判断当前浮窗命中区域的窗口坐标矩形。
    @ObservationIgnored var currentHitRect: CGRect = .zero

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.edge = MiniPlayerHorizontalEdge.load(from: defaults)
        if defaults.object(forKey: Self.verticalRatioStorageKey) != nil {
            let stored = CGFloat(defaults.double(forKey: Self.verticalRatioStorageKey))
            self.verticalRatio = min(max(stored, 0), 1)
        } else {
            self.verticalRatio = MiniPlayerCorner.load(from: defaults).defaultVerticalRatio
        }
        self.sizePreset = MiniPlayerSizePreset.load(from: defaults)
    }

    func toggleSize() {
        sizePreset = sizePreset.toggled
    }

    func updateDock(edge newEdge: MiniPlayerHorizontalEdge, verticalRatio newRatio: CGFloat) {
        edge = newEdge
        verticalRatio = min(max(newRatio, 0), 1)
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

    static func keyboardAdjustedBounds(
        safeBounds: CGRect,
        in containerSize: CGSize,
        keyboardOverlap: CGFloat
    ) -> CGRect {
        guard keyboardOverlap > 0 else { return safeBounds }
        let keyboardMaxY = containerSize.height - keyboardOverlap - verticalMargin
        let effectiveMaxY = min(safeBounds.maxY, keyboardMaxY)
        let height = max(effectiveMaxY - safeBounds.minY, 80)
        return CGRect(x: safeBounds.minX, y: safeBounds.minY, width: safeBounds.width, height: height)
    }

    static func frame(
        edge: MiniPlayerHorizontalEdge,
        verticalRatio: CGFloat,
        in containerSize: CGSize,
        safeAreaTop: CGFloat,
        safeAreaBottom: CGFloat,
        aspectRatio: Double?,
        isCasting: Bool,
        sizePreset: MiniPlayerSizePreset = .standard,
        keyboardOverlap: CGFloat = 0,
        bottomClearance: CGFloat = defaultBottomTabBarClearance
    ) -> CGRect {
        let baseBounds = safeBounds(
            in: containerSize,
            safeAreaTop: safeAreaTop,
            safeAreaBottom: safeAreaBottom,
            bottomClearance: bottomClearance
        )
        let activeBounds = keyboardAdjustedBounds(
            safeBounds: baseBounds,
            in: containerSize,
            keyboardOverlap: keyboardOverlap
        )
        let rawSize = size(forAspectRatio: aspectRatio, isCasting: isCasting, sizePreset: sizePreset)
        let cardSize = fittedSize(rawSize, within: activeBounds.size)

        let x: CGFloat = switch edge {
        case .leading: baseBounds.minX
        case .trailing: max(baseBounds.minX, baseBounds.maxX - cardSize.width)
        }

        // 先按正常安全区计算用户偏好的自然纵坐标；只有会与弹出键盘重叠时才向上避让，
        // 避免停靠在屏幕上半区的小窗随键盘弹出而无故跳动。
        let clampedRatio = min(max(verticalRatio, 0), 1)
        let normalTravel = max(baseBounds.height - cardSize.height, 0)
        let naturalY = baseBounds.minY + normalTravel * clampedRatio
        let keyboardMaxY = max(activeBounds.minY, activeBounds.maxY - cardSize.height)
        let effectiveY = min(max(naturalY, activeBounds.minY), keyboardMaxY)

        return CGRect(origin: CGPoint(x: x, y: effectiveY), size: cardSize)
    }

    static func frame(
        for corner: MiniPlayerCorner,
        in containerSize: CGSize,
        safeAreaTop: CGFloat,
        safeAreaBottom: CGFloat,
        aspectRatio: Double?,
        isCasting: Bool,
        sizePreset: MiniPlayerSizePreset = .standard,
        keyboardOverlap: CGFloat = 0,
        bottomClearance: CGFloat = defaultBottomTabBarClearance
    ) -> CGRect {
        frame(
            edge: corner.horizontalEdge,
            verticalRatio: corner.defaultVerticalRatio,
            in: containerSize,
            safeAreaTop: safeAreaTop,
            safeAreaBottom: safeAreaBottom,
            aspectRatio: aspectRatio,
            isCasting: isCasting,
            sizePreset: sizePreset,
            keyboardOverlap: keyboardOverlap,
            bottomClearance: bottomClearance
        )
    }

    /// 松手后吸附到较近的左右屏幕边缘，纵向保留用户拖到的自由高度（靠近顶/底极窄边界时轻吸对齐）。
    static func dockedPosition(
        for predictedCenter: CGPoint,
        cardSize: CGSize,
        in baseBounds: CGRect,
        activeBounds: CGRect
    ) -> (edge: MiniPlayerHorizontalEdge, verticalRatio: CGFloat) {
        let edge: MiniPlayerHorizontalEdge = predictedCenter.x < baseBounds.midX ? .leading : .trailing
        let clamped = clampedCenter(predictedCenter, cardSize: cardSize, in: activeBounds)
        let topY = clamped.y - cardSize.height / 2
        let travel = max(baseBounds.height - cardSize.height, 0)
        guard travel > 1 else {
            return (edge, 1)
        }
        let rawRatio = min(max((topY - baseBounds.minY) / travel, 0), 1)
        let snappedRatio: CGFloat
        if rawRatio < 0.025 {
            snappedRatio = 0
        } else if rawRatio > 0.975 {
            snappedRatio = 1
        } else {
            snappedRatio = rawRatio
        }
        return (edge, snappedRatio)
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
