import SwiftUI
import UIKit

/// 专供 UIKit 原生 `.zoom` 转场使用的独立容器层：与 `UICollectionViewCell.contentView` 隔离，
/// 并在放回原父视图或重新进入窗口时自动重置可能残留的位移/缩放/透明度，避免列表滚动后出现白洞、
/// 卡片错位或冷启动首次退出后卡片短暂消失。
final class VideoZoomSourceContainerView: UIView {
    fileprivate(set) var wasUsedAsZoomSource = false
    weak var homeSuperview: UIView?
    private var hasScheduledDeferredRestore = false

    var isDisplacedFromHome: Bool {
        guard let homeSuperview else { return false }
        if superview !== homeSuperview { return true }
        if transform != .identity || !CATransform3DIsIdentity(layer.transform) { return true }
        if layer.anchorPoint != CGPoint(x: 0.5, y: 0.5) || layer.zPosition != 0 { return true }
        if bounds != homeSuperview.bounds || frame != homeSuperview.bounds { return true }
        if alpha < 0.99 || layer.opacity < 0.99 || isHidden || layer.isHidden { return true }
        for child in subviews {
            if child.transform != .identity || !CATransform3DIsIdentity(child.layer.transform) { return true }
            if child.bounds != bounds || child.frame != bounds { return true }
            if child.alpha < 0.99 || child.layer.opacity < 0.99 || child.isHidden || child.layer.isHidden { return true }
        }
        return false
    }

    func restoreGeometryIfAtHome() {
        restoreToHome(reattachIfNeeded: false)
    }

    func restoreToHome(reattachIfNeeded: Bool) {
        guard let homeSuperview else { return }
        if superview !== homeSuperview {
            guard reattachIfNeeded else { return }
        }
        let needsReset = reattachIfNeeded || isDisplacedFromHome
            || homeSuperview.transform != .identity
            || !CATransform3DIsIdentity(homeSuperview.layer.transform)
        guard needsReset else { return }

        UIView.performWithoutAnimation {
            if superview !== homeSuperview {
                homeSuperview.addSubview(self)
            }
            if homeSuperview.transform != .identity { homeSuperview.transform = .identity }
            if !CATransform3DIsIdentity(homeSuperview.layer.transform) {
                homeSuperview.layer.transform = CATransform3DIdentity
            }
            layer.removeAllAnimations()
            if layer.anchorPoint != CGPoint(x: 0.5, y: 0.5) {
                layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            }
            if layer.zPosition != 0 { layer.zPosition = 0 }
            if transform != .identity { transform = .identity }
            if !CATransform3DIsIdentity(layer.transform) { layer.transform = CATransform3DIdentity }
            let targetBounds = homeSuperview.bounds
            if bounds != targetBounds { bounds = targetBounds }
            let targetCenter = CGPoint(x: targetBounds.midX, y: targetBounds.midY)
            if center != targetCenter { center = targetCenter }
            if frame != targetBounds { frame = targetBounds }
            if alpha < 1 { alpha = 1 }
            if layer.opacity < 1 { layer.opacity = 1 }
            if isHidden { isHidden = false }
            if layer.isHidden { layer.isHidden = false }

            for child in subviews {
                child.layer.removeAllAnimations()
                if child.layer.anchorPoint != CGPoint(x: 0.5, y: 0.5) {
                    child.layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
                }
                if child.layer.zPosition != 0 { child.layer.zPosition = 0 }
                if child.transform != .identity { child.transform = .identity }
                if !CATransform3DIsIdentity(child.layer.transform) {
                    child.layer.transform = CATransform3DIdentity
                }
                if child.bounds != bounds { child.bounds = bounds }
                let childCenter = CGPoint(x: bounds.midX, y: bounds.midY)
                if child.center != childCenter { child.center = childCenter }
                if child.frame != bounds { child.frame = bounds }
                if child.alpha < 1 { child.alpha = 1 }
                if child.layer.opacity < 1 { child.layer.opacity = 1 }
                if child.isHidden { child.isHidden = false }
                if child.layer.isHidden { child.layer.isHidden = false }
            }
        }
    }

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        guard superview === homeSuperview else { return }
        restoreGeometryIfAtHome()
        // UIKit 原生 .zoom 在把源视图放回原父视图后，可能紧接着再写回旧 center/transform；
        // 在下一轮主线程事件复核一次，消除放回后残留的位移或重叠。
        guard !hasScheduledDeferredRestore else { return }
        hasScheduledDeferredRestore = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.hasScheduledDeferredRestore = false
            self.restoreGeometryIfAtHome()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            restoreGeometryIfAtHome()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if superview === homeSuperview, isDisplacedFromHome {
            restoreGeometryIfAtHome()
        }
    }
}

/// 登记当前宿主下所有可作为原生 UIKit zoom 转场起止点的视图（弱引用，不干扰布局与命中测试）。
@MainActor
final class VideoZoomSourceRegistry {
    private struct WeakBox {
        weak var view: UIView?
    }

    private struct WeakContainerBox {
        weak var container: VideoZoomSourceContainerView?
    }

    private var entries: [String: WeakBox] = [:]
    private var containers: [ObjectIdentifier: WeakContainerBox] = [:]
    /// 由导航宿主注入的权威转场状态探针（如 `navigationController?.transitionCoordinator != nil`）。
    var isTransitionInProgress: (() -> Bool)?

    var isTransitionActive: Bool {
        isTransitionInProgress?() ?? false
    }

    func register(_ view: UIView, for id: String) {
        guard !id.isEmpty else { return }
        if let container = view as? VideoZoomSourceContainerView {
            containers[ObjectIdentifier(container)] = WeakContainerBox(container: container)
            entries[id] = WeakBox(view: container)
            return
        }
        // 已登记外层隔离容器时，绝不允许其内部的 SwiftUI 锚点/宿主视图将其降级覆写。
        if let existing = entries[id]?.view as? VideoZoomSourceContainerView,
           view.isDescendant(of: existing) {
            return
        }
        entries[id] = WeakBox(view: view)
    }

    func unregister(_ view: UIView, for id: String) {
        guard !id.isEmpty, entries[id]?.view === view else { return }
        entries.removeValue(forKey: id)
    }

    func registeredView(for id: String) -> UIView? {
        guard !id.isEmpty else { return nil }
        return entries[id]?.view
    }

    func sourceView(for id: String) -> UIView? {
        guard !id.isEmpty, let view = entries[id]?.view else { return nil }
        (view as? VideoZoomSourceContainerView)?.restoreGeometryIfAtHome()
        guard view.window != nil, !view.isHidden, view.alpha >= 0.01,
              view.bounds.width > 0.5, view.bounds.height > 0.5 else {
            return nil
        }
        (view as? VideoZoomSourceContainerView)?.wasUsedAsZoomSource = true
        return view
    }

    func restoreAllSourceGeometries(excluding excludedView: UIView? = nil, reattachIfNeeded: Bool = false) {
        var staleContainerIDs: [ObjectIdentifier] = []
        for (key, box) in containers {
            guard let container = box.container else {
                staleContainerIDs.append(key)
                continue
            }
            if container === excludedView { continue }
            container.restoreToHome(reattachIfNeeded: reattachIfNeeded)
        }
        for key in staleContainerIDs {
            containers.removeValue(forKey: key)
        }

        for box in entries.values {
            guard let view = box.view, view !== excludedView else { continue }
            if let container = view as? VideoZoomSourceContainerView {
                container.restoreToHome(reattachIfNeeded: reattachIfNeeded)
            } else if reattachIfNeeded, view.window != nil {
                if view.isHidden { view.isHidden = false }
                if view.layer.isHidden { view.layer.isHidden = false }
                if view.alpha < 0.01 { view.alpha = 1 }
                if view.layer.opacity < 0.01 { view.layer.opacity = 1 }
            }
        }
    }
}

/// 透明只读探针：仅记录当前触摸在宿主视图内的精确起手位置与手指数，
/// 永不进入 recognized、不取消也不延迟任何触摸或系统手势。
final class VideoZoomTouchProbe: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private(set) var lastSingleTouchStart: CGPoint?
    private(set) var activeTouchCount = 0

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        requiresExclusiveTouchType = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        let allTouches = event.allTouches?.filter { $0.phase != .ended && $0.phase != .cancelled } ?? touches
        activeTouchCount = allTouches.count
        if activeTouchCount == 1, let touch = touches.first {
            lastSingleTouchStart = touch.location(in: view)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        let remaining = event.allTouches?.filter { $0.phase != .ended && $0.phase != .cancelled }.count ?? 0
        activeTouchCount = remaining
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        let remaining = event.allTouches?.filter { $0.phase != .ended && $0.phase != .cancelled }.count ?? 0
        activeTouchCount = remaining
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }
}

/// 供 UIKit 官方 `UIViewController.Transition.ZoomOptions.interactiveDismissShouldBegin` 使用的准入策略。
/// 不劫持任何系统手势代理，彻底避免与系统缩放手势的内部状态机冲突。
@MainActor
final class VideoZoomDismissPolicy {
    /// 视频区前缘返回带宽度：在通用左缘死区（30pt）基础上加宽 40%（42pt）。
    static let defaultLeadingReturnWidth: CGFloat = CGFloat(LeftEdgeTapDeadZone.defaultWidth) * 1.4

    weak var videoRegionView: UIView?
    var isDismissBlocked = false
    var leadingReturnWidth: CGFloat = defaultLeadingReturnWidth

    func shouldBeginDismiss(
        location: CGPoint,
        startLocation: CGPoint?,
        velocity: CGVector,
        willBegin: Bool,
        activeTouchCount: Int,
        in hostView: UIView
    ) -> Bool {
        guard !isDismissBlocked else { return false }

        let anchorPoint = startLocation ?? location
        let isRightToLeft = hostView.effectiveUserInterfaceLayoutDirection == .rightToLeft

        if let videoView = videoRegionView,
           videoView.window != nil,
           !videoView.isHidden,
           videoView.alpha >= 0.01,
           !videoView.bounds.isEmpty {
            let videoFrame = videoView.convert(videoView.bounds, to: hostView)
            if videoFrame.contains(anchorPoint) {
                return Self.allowsVideoRegionDismiss(
                    anchorPoint: anchorPoint,
                    videoFrame: videoFrame,
                    leadingReturnWidth: leadingReturnWidth,
                    velocity: velocity,
                    willBegin: willBegin,
                    activeTouchCount: activeTouchCount,
                    isInsideSlider: Self.isPointInsideSlider(anchorPoint, in: hostView),
                    isRightToLeft: isRightToLeft
                )
            }
        }

        // 内容区：若系统默认条件已允许，仅拦截明显偏纵向的拖动（留给列表滚动与下拉刷新）。
        guard willBegin else { return false }
        return Self.allowsContentRegionDismiss(
            anchorPoint: anchorPoint,
            hostBounds: hostView.bounds,
            velocity: velocity,
            isRightToLeft: isRightToLeft
        )
    }

    static func allowsVideoRegionDismiss(
        anchorPoint: CGPoint,
        videoFrame: CGRect,
        leadingReturnWidth: CGFloat,
        velocity: CGVector,
        willBegin: Bool,
        activeTouchCount: Int,
        isInsideSlider: Bool,
        isRightToLeft: Bool = false
    ) -> Bool {
        guard willBegin, leadingReturnWidth > 0, activeTouchCount <= 1, !isInsideSlider else { return false }
        guard isInLeadingBand(point: anchorPoint, rect: videoFrame, width: leadingReturnWidth, isRightToLeft: isRightToLeft) else {
            return false
        }
        return isLeadingReturnDirection(velocity: velocity, isRightToLeft: isRightToLeft)
    }

    static func allowsContentRegionDismiss(
        anchorPoint: CGPoint,
        hostBounds: CGRect,
        velocity: CGVector,
        isRightToLeft: Bool = false
    ) -> Bool {
        let speed = hypot(velocity.dx, velocity.dy)
        guard speed > 1 else { return true }
        let forward = isRightToLeft ? -velocity.dx : velocity.dx
        // 贴着最左缘起手时放宽容错，适配单手弧线划动；其余位置要求横向分量占优。
        if isInLeadingBand(point: anchorPoint, rect: hostBounds, width: CGFloat(LeftEdgeTapDeadZone.defaultWidth), isRightToLeft: isRightToLeft) {
            return forward > 0 && abs(velocity.dx) >= abs(velocity.dy) * 0.5
        }
        return abs(velocity.dx) >= abs(velocity.dy)
    }

    static func isInLeadingBand(point: CGPoint, rect: CGRect, width: CGFloat, isRightToLeft: Bool = false) -> Bool {
        guard width > 0, rect.contains(point), !rect.isEmpty else { return false }
        if isRightToLeft {
            return point.x >= rect.maxX - width
        }
        return point.x <= rect.minX + width
    }

    static func isLeadingReturnDirection(velocity: CGVector, isRightToLeft: Bool = false) -> Bool {
        let speed = hypot(velocity.dx, velocity.dy)
        // 极少数场景（如边缘手势刚开始）速度可能尚未积累，交给系统默认判定。
        guard speed > 1 else { return true }
        let forward = isRightToLeft ? -velocity.dx : velocity.dx
        // 允许单手大拇指右滑带轻微上下弧度（约 ±55° 内），避免起手瞬间误杀。
        return forward > 0 && abs(velocity.dx) >= abs(velocity.dy) * 0.65
    }

    private static func isPointInsideSlider(_ point: CGPoint, in hostView: UIView) -> Bool {
        var current = hostView.hitTest(point, with: nil)
        while let view = current {
            if view is UISlider { return true }
            current = view.superview
        }
        return false
    }
}

/// 在视频区背景中声明视频画面的边界与准入状态，供外层原生 zoom 转场策略查询。
struct VideoZoomRegionAnchor: UIViewRepresentable {
    var isBlocked: Bool
    var leadingReturnWidth: CGFloat
    @Environment(\.videoZoomDismissPolicy) private var policy

    func makeUIView(context: Context) -> AnchorView { AnchorView() }

    func updateUIView(_ view: AnchorView, context: Context) {
        view.policy = policy
        view.isBlocked = isBlocked
        view.leadingReturnWidth = leadingReturnWidth
        view.sync()
    }

    static func dismantleUIView(_ view: AnchorView, coordinator: ()) {
        view.detach()
    }

    final class AnchorView: UIView {
        weak var policy: VideoZoomDismissPolicy?
        var isBlocked = false
        var leadingReturnWidth: CGFloat = 0

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
            backgroundColor = .clear
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { detach() } else { sync() }
        }

        func sync() {
            guard window != nil, let policy else { return }
            policy.videoRegionView = self
            policy.isDismissBlocked = isBlocked
            policy.leadingReturnWidth = leadingReturnWidth
        }

        func detach() {
            if policy?.videoRegionView === self {
                policy?.videoRegionView = nil
            }
        }
    }
}

extension EnvironmentValues {
    @Entry var videoZoomSources: VideoZoomSourceRegistry?
    @Entry var videoZoomDismissPolicy: VideoZoomDismissPolicy?
    /// 外部原生单元格（如首页 `PersistentFeedHostingCell`）已提供 `VideoZoomSourceContainerView` 时为 `true`，
    /// 避免在内部再套一层嵌套 `UIHostingController`。
    @Entry var hasExternalZoomSourceContainer = false
}
