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

    /// 通过侧边过盈快捷展开时的一次性缩放起点矩形（使用一次即清空，不覆盖持久停靠记忆）。
    @ObservationIgnored var transientExpandSourceFrame: CGRect?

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

/// 拖动悬浮小窗时底部居中关闭区域的几何与命中判定参数。
struct MiniPlayerCloseZoneLayout: Equatable, Sendable {
    /// 胶囊可见中心点。
    let capsuleCenter: CGPoint
    /// 胶囊尺寸（已按屏幕宽度约束）。
    let capsuleSize: CGSize
    /// 拖动期间允许小窗中心移动的范围（底边延伸至关闭区，便于把小窗拖入胶囊）。
    let dragBounds: CGRect
    /// 进入关闭激活态的手指命中区。
    let enterHitRect: CGRect
    /// 已激活后维持关闭态的手指滞回区（略大于进入区，防止在边界来回抖动）。
    let exitHitRect: CGRect

    var capsuleFrame: CGRect {
        CGRect(
            x: capsuleCenter.x - capsuleSize.width / 2,
            y: capsuleCenter.y - capsuleSize.height / 2,
            width: capsuleSize.width,
            height: capsuleSize.height
        )
    }

    func nextArmedState(for fingerPoint: CGPoint, currentlyArmed: Bool) -> Bool {
        currentlyArmed ? exitHitRect.contains(fingerPoint) : enterHitRect.contains(fingerPoint)
    }
}

/// 左右侧边缘过盈拉拽（快捷回到视频页）的实时几何采样结果。
struct MiniPlayerEdgeExpandSample: Equatable, Sendable {
    let edge: MiniPlayerHorizontalEdge
    /// 过盈深度归一化比例（0...1）。
    let overdragProgress: CGFloat
    /// 液态贴边状态下小窗卡片的中心横坐标（部分收进屏幕边缘）。
    let tuckedCenterX: CGFloat
    /// 小窗仍在屏幕内可见的凸出宽度（用于精准对齐液态颈部圆弧与展开图标）。
    let visibleWidth: CGFloat
}

/// 纯值几何计算：保证悬浮小窗与视频页 `.zoom` 定位锚点在横屏、竖屏、投屏与任意角落像素级一致。
enum FloatingMiniPlayerLayout {
    static let cornerRadius: CGFloat = 16
    static let horizontalMargin: CGFloat = 12
    static let verticalMargin: CGFloat = 12
    static let defaultBottomTabBarClearance: CGFloat = 64
    static let closeCapsuleHeight: CGFloat = 44
    static let defaultCloseCapsuleSize = CGSize(width: 164, height: closeCapsuleHeight)
    /// 左右边缘过盈蓄力触发回到视频页的保持时长（秒）。
    static let edgeExpandHoldDuration: TimeInterval = 0.25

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

    static func closeZoneLayout(
        in containerSize: CGSize,
        safeAreaTop: CGFloat,
        safeAreaBottom: CGFloat,
        keyboardOverlap: CGFloat = 0,
        capsuleSize: CGSize = defaultCloseCapsuleSize,
        bottomClearance: CGFloat = defaultBottomTabBarClearance
    ) -> MiniPlayerCloseZoneLayout {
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
        let maxCapsuleWidth = max(containerSize.width - horizontalMargin * 2, 112)
        let fittedWidth = min(max(capsuleSize.width, 112), maxCapsuleWidth)
        let fittedHeight = max(capsuleSize.height, closeCapsuleHeight)
        let fittedSize = CGSize(width: fittedWidth, height: fittedHeight)

        let minCenterY = safeAreaTop + verticalMargin + fittedHeight / 2
        let hasKeyboard = keyboardOverlap > 0.5
        // 常规态放置在底部标签栏上方（与 safeBounds 底边对齐，不与标签栏重叠）；
        // 键盘弹出时自动避让，悬浮在键盘正上方。
        let bottomY: CGFloat = hasKeyboard
            ? min(activeBounds.maxY, containerSize.height - keyboardOverlap - verticalMargin)
            : baseBounds.maxY
        let capsuleCenterY = max(minCenterY, bottomY - fittedHeight / 2)
        let capsuleCenter = CGPoint(x: containerSize.width / 2, y: capsuleCenterY)
        let capsuleTop = capsuleCenterY - fittedHeight / 2
        let capsuleBottom = capsuleCenterY + fittedHeight / 2

        let enterHalfWidth = min(fittedWidth / 2 + 16, containerSize.width * 0.30)
        let enterTop = max(safeAreaTop + verticalMargin, capsuleTop - 16)
        let enterBottom: CGFloat = hasKeyboard
            ? min(containerSize.height, capsuleBottom + 24)
            : containerSize.height
        let enterHitRect = CGRect(
            x: capsuleCenter.x - enterHalfWidth,
            y: enterTop,
            width: enterHalfWidth * 2,
            height: max(enterBottom - enterTop, fittedHeight)
        )

        let exitHalfWidth = min(enterHalfWidth + 12, containerSize.width * 0.35)
        let exitTop = max(safeAreaTop + verticalMargin, enterTop - 12)
        let exitBottom: CGFloat = hasKeyboard
            ? min(containerSize.height, enterBottom + 14)
            : containerSize.height
        let exitHitRect = CGRect(
            x: capsuleCenter.x - exitHalfWidth,
            y: exitTop,
            width: exitHalfWidth * 2,
            height: max(exitBottom - exitTop, fittedHeight)
        )

        let dragBottom: CGFloat = if hasKeyboard {
            max(baseBounds.minY + 80, containerSize.height - keyboardOverlap)
        } else {
            max(baseBounds.minY + 80, min(containerSize.height - max(safeAreaBottom, 8), baseBounds.maxY + 36))
        }
        let dragBounds = CGRect(
            x: baseBounds.minX,
            y: baseBounds.minY,
            width: baseBounds.width,
            height: max(dragBottom - baseBounds.minY, 80)
        )

        return MiniPlayerCloseZoneLayout(
            capsuleCenter: capsuleCenter,
            capsuleSize: fittedSize,
            dragBounds: dragBounds,
            enterHitRect: enterHitRect,
            exitHitRect: exitHitRect
        )
    }

    static func armedCardScale(for cardSize: CGSize) -> CGFloat {
        let longestSide = max(cardSize.width, cardSize.height)
        guard longestSide > 1 else { return 0.78 }
        return min(0.80, max(0.64, 160 / longestSide))
    }

    static func magneticCardCenter(
        for rawCenter: CGPoint,
        toward targetCenter: CGPoint,
        containerSize: CGSize,
        cardSize: CGSize,
        scale: CGFloat
    ) -> CGPoint {
        let pullX = max(-16, min(16, (rawCenter.x - targetCenter.x) * 0.18))
        let pullY = max(-16, min(16, (rawCenter.y - targetCenter.y) * 0.18))
        let scaledHalfHeight = (cardSize.height * scale) / 2
        let maxCenterY = containerSize.height - scaledHalfHeight + 16
        return CGPoint(
            x: targetCenter.x + pullX,
            y: min(targetCenter.y + pullY, maxCenterY)
        )
    }

    /// 判断拖动是否进入左右屏幕边缘的「过盈」触发区，并返回液态贴边所需的收进位置与可见宽度。
    static func edgeExpandSample(
        rawCenter: CGPoint,
        fingerPoint: CGPoint,
        cardSize: CGSize,
        in containerSize: CGSize,
        dragBounds: CGRect,
        activeEdge: MiniPlayerHorizontalEdge?,
        isArmed: Bool
    ) -> MiniPlayerEdgeExpandSample? {
        guard containerSize.width > 0, cardSize.width > 1, cardSize.height > 1 else { return nil }
        let normalMinCenterX = dragBounds.minX + cardSize.width / 2
        let normalMaxCenterX = max(normalMinCenterX, dragBounds.maxX - cardSize.width / 2)

        let leadingOvershoot = normalMinCenterX - rawCenter.x
        let trailingOvershoot = rawCenter.x - normalMaxCenterX

        let candidateEdge: MiniPlayerHorizontalEdge
        let overshoot: CGFloat
        let nearBezel: Bool

        if leadingOvershoot >= trailingOvershoot {
            candidateEdge = .leading
            overshoot = leadingOvershoot
            nearBezel = fingerPoint.x <= (activeEdge == .leading ? 30 : 26)
        } else {
            candidateEdge = .trailing
            overshoot = trailingOvershoot
            nearBezel = fingerPoint.x >= containerSize.width - (activeEdge == .trailing ? 30 : 26)
        }

        let isMaintaining = activeEdge == candidateEdge
        let isTriggered: Bool = if isMaintaining {
            overshoot >= 8 || (overshoot >= 2 && nearBezel)
        } else {
            overshoot >= 24 || (overshoot >= 12 && nearBezel)
        }
        guard isTriggered else { return nil }

        let progress = min(max((overshoot - 8) / 48, 0.25), 1.0)
        var tuckDepth = cardSize.width * (0.14 + 0.08 * progress)
        if isArmed {
            // 蓄满确认时向外轻回一点，配合确认振动给出就绪反馈。
            tuckDepth = max(cardSize.width * 0.10, tuckDepth - 6)
        }
        let visibleWidth = max(min(cardSize.width, 48), cardSize.width - tuckDepth)
        let tuckedCenterX: CGFloat = switch candidateEdge {
        case .leading: cardSize.width / 2 - tuckDepth
        case .trailing: containerSize.width - cardSize.width / 2 + tuckDepth
        }
        return MiniPlayerEdgeExpandSample(
            edge: candidateEdge,
            overdragProgress: progress,
            tuckedCenterX: tuckedCenterX,
            visibleWidth: visibleWidth
        )
    }
}
