import SwiftUI
import UIKit

/// 将应用内悬浮小窗挂载在主 `UIWindow` 最顶层的触摸穿透宿主：
/// - 浮窗卡片的定位、拖动、弹簧吸附、键盘避让与投影路径全部由 UIKit 原生驱动，
///   拖动全程零 SwiftUI 重建、零 `PlayerSurface` 刷新、零离屏投影重绘，彻底消除起拖卡顿；
/// - 浮窗卡片之外的触摸全部穿透给下层列表、标签栏、「我的」页面或弹层；
/// - 仅一份单一实例，切换 Tab 或打开「我的」页面时浮窗不会闪烁重建。
@MainActor
final class FloatingMiniPlayerWindowController: NSObject {
    static let fadeInDuration: TimeInterval = 0.15

    private weak var hostWindow: UIWindow?
    private weak var store: NowPlayingStore?
    private weak var castSession: CastSessionModel?
    private weak var positionStore: FloatingMiniPlayerPositionStore?
    private var overlayView: PassthroughOverlayView?
    private var cardContainerView: FloatingMiniCardContainerView?
    private var hostingController: UIHostingController<AnyView>?
    private var isMountedState = false
    private var isVisuallyActiveState = false
    private var fadeInWorkItem: DispatchWorkItem?
    private var keyboardObservers: [NSObjectProtocol] = []
    private var windowSublayersObservation: NSKeyValueObservation?

    /// 拖动状态（仅在 UIKit 层更新，绝不触发 SwiftUI 刷新）。
    private var isDragging = false
    private var dragStartCenter: CGPoint = .zero
    private var dragDismissControlsHandler: (() -> Void)?

    func attach(
        to window: UIWindow,
        store: NowPlayingStore,
        castSession: CastSessionModel,
        positionStore: FloatingMiniPlayerPositionStore,
        pipCoordinator: SystemPiPCoordinator
    ) {
        self.store = store
        self.castSession = castSession
        self.positionStore = positionStore

        let rootView = AnyView(
            FloatingMiniPlayerView(
                store: store,
                castSession: castSession,
                positionStore: positionStore,
                pipCoordinator: pipCoordinator,
                onVisibilityChange: { [weak self] mounted, visuallyActive in
                    self?.updateVisibility(mounted: mounted, visuallyActive: visuallyActive)
                },
                onLayoutInputsChange: { [weak self] animated in
                    self?.syncCardLayout(animated: animated)
                },
                onRegisterDragBeganHandler: { [weak self] handler in
                    self?.dragDismissControlsHandler = handler
                }
            )
        )

        if hostWindow === window, let overlayView, let hostingController {
            hostingController.rootView = rootView
            if overlayView.superview !== window {
                window.addSubview(overlayView)
            } else if window.subviews.last !== overlayView {
                window.bringSubviewToFront(overlayView)
            }
            if overlayView.frame != window.bounds {
                overlayView.frame = window.bounds
                syncCardLayout(animated: false)
            }
            return
        }

        detach()
        hostWindow = window
        self.store = store
        self.castSession = castSession
        self.positionStore = positionStore
        installKeyboardObservers()
        installWindowLayerObserver(for: window)

        let container = PassthroughOverlayView(frame: window.bounds)
        container.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.backgroundColor = .clear
        container.alpha = 0
        container.onLayoutBoundsChange = { [weak self] in
            self?.syncCardLayout(animated: false)
        }

        let card = FloatingMiniCardContainerView(cornerRadius: FloatingMiniPlayerLayout.cornerRadius)
        let host = UIHostingController(rootView: rootView)
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        host.view.frame = card.clipView.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        card.clipView.addSubview(host.view)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleCardPan(_:)))
        pan.minimumNumberOfTouches = 1
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = true
        pan.delaysTouchesBegan = false
        card.addGestureRecognizer(pan)

        container.cardView = card
        container.addSubview(card)
        window.addSubview(container)

        overlayView = container
        cardContainerView = card
        hostingController = host

        syncCardLayout(animated: false)
    }

    func updateVisibility(mounted: Bool, visuallyActive: Bool) {
        let wasMounted = isMountedState
        let wasVisuallyActive = isVisuallyActiveState
        guard mounted != wasMounted || visuallyActive != wasVisuallyActive else { return }

        isMountedState = mounted
        isVisuallyActiveState = visuallyActive
        overlayView?.isCardInteractive = visuallyActive
        fadeInWorkItem?.cancel()
        fadeInWorkItem = nil

        guard let overlayView else { return }
        guard visuallyActive else {
            if !mounted {
                isDragging = false
                cardContainerView?.layer.removeAllAnimations()
                cardContainerView?.transform = .identity
            }
            overlayView.layer.removeAllAnimations()
            overlayView.alpha = 0
            return
        }

        if !wasMounted {
            syncCardLayout(animated: false)
        }
        bringToFrontIfNeeded()

        if !wasMounted, !UIAccessibility.isReduceMotionEnabled {
            overlayView.layer.removeAllAnimations()
            overlayView.alpha = 0
            if !isDragging {
                cardContainerView?.layer.removeAllAnimations()
                cardContainerView?.transform = CGAffineTransform(scaleX: 0.94, y: 0.94)
            }
            let work = DispatchWorkItem { [weak self] in
                guard let self,
                      self.isMountedState,
                      self.isVisuallyActiveState,
                      let overlayView = self.overlayView else { return }
                self.fadeInWorkItem = nil
                UIView.animate(
                    withDuration: Self.fadeInDuration,
                    delay: 0,
                    options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]
                ) {
                    overlayView.alpha = 1
                    if !self.isDragging {
                        self.cardContainerView?.transform = .identity
                    }
                }
            }
            fadeInWorkItem = work
            // 下一帧立即淡入轻弹出现，既让 PlayerSurface 完成首帧绑定，又消除多余延迟。
            DispatchQueue.main.async(execute: work)
        } else {
            overlayView.layer.removeAllAnimations()
            overlayView.alpha = 1
            if !isDragging {
                cardContainerView?.transform = .identity
            }
        }
    }

    func bringToFrontIfNeeded() {
        let raise: @MainActor () -> Void = { [weak self] in
            self?.raiseOverlayToTopIfNeeded()
        }
        raise()
        DispatchQueue.main.async(execute: raise)
    }

    private func installWindowLayerObserver(for window: UIWindow) {
        windowSublayersObservation?.invalidate()
        windowSublayersObservation = window.layer.observe(\.sublayers, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.isMountedState else { return }
                self.raiseOverlayToTopIfNeeded()
            }
        }
    }

    private func raiseOverlayToTopIfNeeded() {
        guard let window = hostWindow,
              let overlayView,
              overlayView.superview === window,
              window.subviews.last !== overlayView else { return }
        window.bringSubviewToFront(overlayView)
    }

    func detach() {
        windowSublayersObservation?.invalidate()
        windowSublayersObservation = nil
        removeKeyboardObservers()
        positionStore?.keyboardOverlap = 0
        positionStore = nil
        store = nil
        castSession = nil
        dragDismissControlsHandler = nil
        isDragging = false
        fadeInWorkItem?.cancel()
        fadeInWorkItem = nil
        isMountedState = false
        isVisuallyActiveState = false
        overlayView?.removeFromSuperview()
        overlayView = nil
        cardContainerView = nil
        hostingController = nil
        hostWindow = nil
    }

    // MARK: - 原生布局与拖动

    private func currentGeometry() -> (baseBounds: CGRect, activeBounds: CGRect, targetFrame: CGRect)? {
        guard let window = hostWindow, let positionStore else { return nil }
        let fullSize = window.bounds.size
        guard fullSize.width > 0, fullSize.height > 0 else { return nil }
        let safeTop = window.safeAreaInsets.top
        let safeBottom = window.safeAreaInsets.bottom
        let isCasting = castSession?.isCastModeActive == true
        let aspectRatio = store?.miniPlayerAspectRatio
        let baseBounds = FloatingMiniPlayerLayout.safeBounds(
            in: fullSize,
            safeAreaTop: safeTop,
            safeAreaBottom: safeBottom
        )
        let activeBounds = FloatingMiniPlayerLayout.keyboardAdjustedBounds(
            safeBounds: baseBounds,
            in: fullSize,
            keyboardOverlap: positionStore.keyboardOverlap
        )
        let targetFrame = FloatingMiniPlayerLayout.frame(
            edge: positionStore.edge,
            verticalRatio: positionStore.verticalRatio,
            in: fullSize,
            safeAreaTop: safeTop,
            safeAreaBottom: safeBottom,
            aspectRatio: aspectRatio,
            isCasting: isCasting,
            sizePreset: positionStore.sizePreset,
            keyboardOverlap: positionStore.keyboardOverlap
        )
        return (baseBounds, activeBounds, targetFrame)
    }

    private func syncCardLayout(animated: Bool, duration: TimeInterval? = nil) {
        guard !isDragging, let card = cardContainerView, let geometry = currentGeometry() else { return }
        let targetFrame = geometry.targetFrame
        let targetBounds = CGRect(origin: .zero, size: targetFrame.size)
        let targetCenter = CGPoint(x: targetFrame.midX, y: targetFrame.midY)
        positionStore?.currentHitRect = targetFrame

        let sizeChanged = abs(card.bounds.width - targetBounds.width) > 0.5
            || abs(card.bounds.height - targetBounds.height) > 0.5
        let centerChanged = abs(card.center.x - targetCenter.x) > 0.5
            || abs(card.center.y - targetCenter.y) > 0.5
        guard sizeChanged || centerChanged else { return }

        let apply: () -> Void = {
            card.bounds = targetBounds
            card.center = targetCenter
            card.layoutIfNeeded()
        }

        if animated, !UIAccessibility.isReduceMotionEnabled, isVisuallyActiveState {
            if let duration {
                UIView.animate(
                    withDuration: duration,
                    delay: 0,
                    options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState],
                    animations: apply
                )
            } else {
                UIView.animate(
                    withDuration: 0.38,
                    delay: 0,
                    usingSpringWithDamping: 0.84,
                    initialSpringVelocity: 0,
                    options: [.allowUserInteraction, .beginFromCurrentState],
                    animations: apply
                )
            }
        } else {
            UIView.performWithoutAnimation(apply)
        }
    }

    @objc private func handleCardPan(_ gesture: UIPanGestureRecognizer) {
        guard let overlayView, let card = cardContainerView, let positionStore, let geometry = currentGeometry() else {
            return
        }

        switch gesture.state {
        case .began:
            isDragging = true
            // 若在弹簧飞行途中被再次抓住，从当前视觉位置平滑接管，绝不跳帧。
            if let presentationCenter = card.layer.presentation()?.position {
                card.layer.removeAllAnimations()
                card.center = presentationCenter
            } else {
                card.layer.removeAllAnimations()
            }
            dragStartCenter = card.center
            dragDismissControlsHandler?()
            UIView.animate(
                withDuration: 0.16,
                delay: 0,
                options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]
            ) {
                card.transform = CGAffineTransform(scaleX: 1.03, y: 1.03)
            }
            let translation = gesture.translation(in: overlayView)
            let rawCenter = CGPoint(x: dragStartCenter.x + translation.x, y: dragStartCenter.y + translation.y)
            card.center = FloatingMiniPlayerLayout.clampedCenter(
                rawCenter,
                cardSize: card.bounds.size,
                in: geometry.activeBounds
            )

        case .changed:
            let translation = gesture.translation(in: overlayView)
            let rawCenter = CGPoint(x: dragStartCenter.x + translation.x, y: dragStartCenter.y + translation.y)
            let clamped = FloatingMiniPlayerLayout.clampedCenter(
                rawCenter,
                cardSize: card.bounds.size,
                in: geometry.activeBounds
            )
            card.center = clamped

        case .ended, .cancelled, .failed:
            let velocity = gesture.velocity(in: overlayView)
            // 横向采用较灵敏的惯性投射便于轻甩跨边，纵向收敛惯性让松手停靠更精准。
            let projectedVerticalDelta = max(-180, min(180, velocity.y * 0.12))
            let projectedCenter = CGPoint(
                x: card.center.x + velocity.x * 0.18,
                y: card.center.y + projectedVerticalDelta
            )
            let docked = FloatingMiniPlayerLayout.dockedPosition(
                for: projectedCenter,
                cardSize: card.bounds.size,
                in: geometry.baseBounds,
                activeBounds: geometry.activeBounds
            )
            positionStore.updateDock(edge: docked.edge, verticalRatio: docked.verticalRatio)
            isDragging = false

            let finalFrame = currentGeometry()?.targetFrame ?? geometry.targetFrame
            let targetCenter = CGPoint(x: finalFrame.midX, y: finalFrame.midY)
            positionStore.currentHitRect = finalFrame

            let dx = targetCenter.x - card.center.x
            let dy = targetCenter.y - card.center.y
            let distance = hypot(dx, dy)
            let speed = hypot(velocity.x, velocity.y)
            let initialVelocity: CGFloat = distance > 1 ? min(speed / distance, 18) : 0

            UIView.animate(
                withDuration: 0.42,
                delay: 0,
                usingSpringWithDamping: 0.82,
                initialSpringVelocity: initialVelocity,
                options: [.allowUserInteraction, .beginFromCurrentState]
            ) {
                card.center = targetCenter
                card.transform = .identity
            }

        default:
            break
        }
    }

    // MARK: - 输入法键盘自动避让

    private func installKeyboardObservers() {
        removeKeyboardObservers()
        let center = NotificationCenter.default
        let willChange = center.addObserver(
            forName: UIResponder.keyboardWillChangeFrameNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let userInfo = notification.userInfo
            let endFrame = userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
            let duration = userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25
            MainActor.assumeIsolated {
                self?.handleKeyboardFrameChange(endFrame: endFrame, duration: duration)
            }
        }
        let willHide = center.addObserver(
            forName: UIResponder.keyboardWillHideNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let duration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25
            MainActor.assumeIsolated {
                self?.updateKeyboardOverlap(0, duration: duration)
            }
        }
        keyboardObservers = [willChange, willHide]
    }

    private func removeKeyboardObservers() {
        let center = NotificationCenter.default
        for token in keyboardObservers {
            center.removeObserver(token)
        }
        keyboardObservers.removeAll()
    }

    private func handleKeyboardFrameChange(endFrame: CGRect?, duration: Double) {
        guard let window = hostWindow, let endFrame else { return }
        let localEndFrame = window.convert(endFrame, from: nil)
        let intersection = window.bounds.intersection(localEndFrame)
        let overlap: CGFloat = (intersection.isNull || intersection.height <= 0.5)
            ? 0
            : max(0, window.bounds.maxY - intersection.minY)
        updateKeyboardOverlap(overlap, duration: duration)
    }

    private func updateKeyboardOverlap(_ overlap: CGFloat, duration: Double) {
        guard let positionStore else { return }
        guard abs(positionStore.keyboardOverlap - overlap) > 0.5 else { return }
        positionStore.keyboardOverlap = overlap
        syncCardLayout(animated: duration > 0, duration: duration)
    }

    // MARK: - 容器视图

    private final class FloatingMiniCardContainerView: UIView {
        let clipView = UIView()
        private let cornerRadius: CGFloat
        private var lastShadowBounds: CGRect = .zero

        init(cornerRadius: CGFloat) {
            self.cornerRadius = cornerRadius
            super.init(frame: .zero)
            backgroundColor = .clear
            layer.shadowColor = UIColor.black.cgColor
            layer.shadowOpacity = 0.32
            layer.shadowRadius = 14
            layer.shadowOffset = CGSize(width: 0, height: 6)

            clipView.backgroundColor = .clear
            clipView.clipsToBounds = true
            clipView.layer.cornerRadius = cornerRadius
            clipView.layer.cornerCurve = .continuous
            clipView.layer.borderWidth = 0.5
            clipView.layer.borderColor = UIColor.white.withAlphaComponent(0.22).cgColor
            clipView.frame = bounds
            clipView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(clipView)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if clipView.frame != bounds {
                clipView.frame = bounds
            }
            if lastShadowBounds != bounds {
                let previousPath = layer.shadowPath
                let nextPath = UIBezierPath(roundedRect: bounds, cornerRadius: cornerRadius).cgPath
                lastShadowBounds = bounds
                // 显式指定圆角投影路径，彻底避免 CoreAnimation 在视频图层上每帧离屏重算投影；
                // 尺寸动画期间让 shadowPath 跟随 bounds 同步过渡。
                if let previousPath,
                   let boundsAnimation = (layer.animation(forKey: "bounds.size") ?? layer.animation(forKey: "bounds"))?.copy() as? CABasicAnimation {
                    boundsAnimation.keyPath = "shadowPath"
                    boundsAnimation.fromValue = previousPath
                    boundsAnimation.toValue = nextPath
                    layer.add(boundsAnimation, forKey: "shadowPath")
                }
                layer.shadowPath = nextPath
            }
        }
    }

    private final class PassthroughOverlayView: UIView {
        weak var cardView: UIView?
        var isCardInteractive = false
        var onLayoutBoundsChange: (() -> Void)?
        private var lastBounds: CGRect = .zero

        override func layoutSubviews() {
            super.layoutSubviews()
            if lastBounds != bounds {
                lastBounds = bounds
                onLayoutBoundsChange?()
            }
        }

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard isCardInteractive, let cardView else { return nil }
            let hitFrame = (cardView.layer.presentation()?.frame ?? cardView.frame).insetBy(dx: -6, dy: -6)
            guard !hitFrame.isEmpty, hitFrame.contains(point) else {
                return nil
            }
            return super.hitTest(point, with: event)
        }
    }
}

/// 轻量窗口锚点：在根视图挂载后将悬浮小窗穿透层挂到主 `UIWindow`。
struct FloatingMiniPlayerHostAnchor: UIViewRepresentable {
    let controller: FloatingMiniPlayerWindowController
    let store: NowPlayingStore
    let castSession: CastSessionModel
    let positionStore: FloatingMiniPlayerPositionStore
    let pipCoordinator: SystemPiPCoordinator

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.onWindow = { [weak controller, weak store, weak castSession, weak positionStore, weak pipCoordinator] window in
            guard let controller, let store, let castSession, let positionStore, let pipCoordinator else { return }
            controller.attach(
                to: window,
                store: store,
                castSession: castSession,
                positionStore: positionStore,
                pipCoordinator: pipCoordinator
            )
        }
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        uiView.onWindow = { [weak controller, weak store, weak castSession, weak positionStore, weak pipCoordinator] window in
            guard let controller, let store, let castSession, let positionStore, let pipCoordinator else { return }
            controller.attach(
                to: window,
                store: store,
                castSession: castSession,
                positionStore: positionStore,
                pipCoordinator: pipCoordinator
            )
        }
        if let window = uiView.window {
            controller.attach(
                to: window,
                store: store,
                castSession: castSession,
                positionStore: positionStore,
                pipCoordinator: pipCoordinator
            )
        }
    }

    static func dismantleUIView(_ uiView: ProbeView, coordinator: ()) {
        uiView.onWindow = nil
    }

    final class ProbeView: UIView {
        var onWindow: ((UIWindow) -> Void)?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
            backgroundColor = .clear
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let window { onWindow?(window) }
        }
    }
}
