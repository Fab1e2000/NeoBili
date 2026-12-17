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
    private var closeZoneView: FloatingMiniCloseZoneView?
    private var hostingController: UIHostingController<AnyView>?
    private var isMountedState = false
    private var isVisuallyActiveState = false
    private var fadeInWorkItem: DispatchWorkItem?
    private var pendingDragCloseWorkItem: DispatchWorkItem?
    private var keyboardObservers: [NSObjectProtocol] = []
    private var windowSublayersObservation: NSKeyValueObservation?

    /// 拖动状态（仅在 UIKit 层更新，绝不触发 SwiftUI 刷新）。
    private var isDragging = false
    private var isCloseZoneArmed = false
    private var isClosingByDrag = false
    private var dragStartCenter: CGPoint = .zero
    private var lastMagneticTarget: CGPoint = .zero
    private var lastDisarmTimestamp: CFTimeInterval = 0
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
            if self?.isDragging == true {
                self?.syncCloseZonePosition(animated: false)
            }
        }

        let card = FloatingMiniCardContainerView(cornerRadius: FloatingMiniPlayerLayout.cornerRadius)
        let host = UIHostingController(rootView: rootView)
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        host.view.frame = card.clipView.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        card.installContentView(host.view)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleCardPan(_:)))
        pan.minimumNumberOfTouches = 1
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = true
        pan.delaysTouchesBegan = false
        card.addGestureRecognizer(pan)

        let closeZone = FloatingMiniCloseZoneView()

        container.cardView = card
        container.addSubview(card)
        // 关闭胶囊位于小窗卡片上方，保证拖入磁吸态时「松手关闭 / 松手收起」文字始终清晰可见。
        container.addSubview(closeZone)
        window.addSubview(container)

        overlayView = container
        cardContainerView = card
        closeZoneView = closeZone
        hostingController = host

        syncCardLayout(animated: false)
    }

    func updateVisibility(mounted: Bool, visuallyActive: Bool) {
        let wasMounted = isMountedState
        let wasVisuallyActive = isVisuallyActiveState
        guard mounted != wasMounted || visuallyActive != wasVisuallyActive else { return }

        isMountedState = mounted
        isVisuallyActiveState = visuallyActive
        overlayView?.isCardInteractive = visuallyActive && !isClosingByDrag
        fadeInWorkItem?.cancel()
        fadeInWorkItem = nil

        guard let overlayView else { return }
        guard visuallyActive else {
            cancelPendingDragClose()
            isDragging = false
            isCloseZoneArmed = false
            closeZoneView?.setVisible(false, animated: false)
            cardContainerView?.layer.removeAllAnimations()
            cardContainerView?.transform = .identity
            cardContainerView?.alpha = 1
            cardContainerView?.setDimmed(false)
            overlayView.layer.removeAllAnimations()
            overlayView.alpha = 0
            return
        }

        if !wasMounted, !isClosingByDrag {
            cardContainerView?.alpha = 1
            cardContainerView?.setDimmed(false)
            syncCardLayout(animated: false)
        }
        bringToFrontIfNeeded()

        guard !isClosingByDrag else { return }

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
        cancelPendingDragClose()
        positionStore?.keyboardOverlap = 0
        positionStore = nil
        store = nil
        castSession = nil
        dragDismissControlsHandler = nil
        isDragging = false
        isCloseZoneArmed = false
        fadeInWorkItem?.cancel()
        fadeInWorkItem = nil
        isMountedState = false
        isVisuallyActiveState = false
        overlayView?.removeFromSuperview()
        overlayView = nil
        cardContainerView = nil
        closeZoneView = nil
        hostingController = nil
        hostWindow = nil
    }

    private func cancelPendingDragClose() {
        pendingDragCloseWorkItem?.cancel()
        pendingDragCloseWorkItem = nil
        isClosingByDrag = false
    }

    // MARK: - 原生布局与拖动

    private struct LayoutGeometry {
        let containerSize: CGSize
        let baseBounds: CGRect
        let activeBounds: CGRect
        let targetFrame: CGRect
        let closeZone: MiniPlayerCloseZoneLayout
    }

    private func currentGeometry() -> LayoutGeometry? {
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
        let maxCapsuleWidth = max(fullSize.width - FloatingMiniPlayerLayout.horizontalMargin * 2, 112)
        let preferredCapsuleSize = closeZoneView?.preferredSize(isCasting: isCasting, maxWidth: maxCapsuleWidth)
            ?? FloatingMiniPlayerLayout.defaultCloseCapsuleSize
        let closeZone = FloatingMiniPlayerLayout.closeZoneLayout(
            in: fullSize,
            safeAreaTop: safeTop,
            safeAreaBottom: safeBottom,
            keyboardOverlap: positionStore.keyboardOverlap,
            capsuleSize: preferredCapsuleSize
        )
        return LayoutGeometry(
            containerSize: fullSize,
            baseBounds: baseBounds,
            activeBounds: activeBounds,
            targetFrame: targetFrame,
            closeZone: closeZone
        )
    }

    private func syncCardLayout(animated: Bool, duration: TimeInterval? = nil) {
        guard !isDragging, !isClosingByDrag, let card = cardContainerView, let geometry = currentGeometry() else { return }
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

    private func syncCloseZonePosition(animated: Bool, duration: TimeInterval = 0.25) {
        guard let closeZoneView, let geometry = currentGeometry() else { return }
        let targetBounds = CGRect(origin: .zero, size: geometry.closeZone.capsuleSize)
        let targetCenter = geometry.closeZone.capsuleCenter
        let apply: () -> Void = {
            closeZoneView.bounds = targetBounds
            closeZoneView.center = targetCenter
            closeZoneView.layoutIfNeeded()
        }
        if animated, !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(
                withDuration: duration,
                delay: 0,
                options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState],
                animations: apply
            )
        } else {
            UIView.performWithoutAnimation(apply)
        }
    }

    @objc private func handleCardPan(_ gesture: UIPanGestureRecognizer) {
        guard let overlayView else { return }
        let translation = gesture.translation(in: overlayView)
        let fingerPoint = gesture.location(in: overlayView)

        switch gesture.state {
        case .began:
            handleDragBegan(translation: translation, fingerPoint: fingerPoint)
        case .changed:
            handleDragChanged(translation: translation, fingerPoint: fingerPoint)
        case .ended:
            handleDragEnded(velocity: gesture.velocity(in: overlayView), isCancelled: false)
        case .cancelled, .failed:
            handleDragEnded(velocity: gesture.velocity(in: overlayView), isCancelled: true)
        default:
            break
        }
    }

    func handleDragBegan(translation: CGPoint, fingerPoint _: CGPoint) {
        guard !isClosingByDrag, let card = cardContainerView, let geometry = currentGeometry() else {
            return
        }
        isDragging = true
        isCloseZoneArmed = false
        lastDisarmTimestamp = 0
        lastMagneticTarget = .zero

        // 若在弹簧飞行途中被再次抓住，从当前视觉位置平滑接管，绝不跳帧。
        if let presentationCenter = card.layer.presentation()?.position {
            card.layer.removeAllAnimations()
            card.center = presentationCenter
        } else {
            card.layer.removeAllAnimations()
        }
        dragStartCenter = card.center
        dragDismissControlsHandler?()

        let isCasting = castSession?.isCastModeActive == true
        if let closeZoneView {
            closeZoneView.applyStyle(isCasting: isCasting, isArmed: false, animated: false)
            syncCloseZonePosition(animated: false)
            closeZoneView.setVisible(true, animated: !UIAccessibility.isReduceMotionEnabled)
        }

        if UIAccessibility.isReduceMotionEnabled {
            card.transform = CGAffineTransform(scaleX: 1.03, y: 1.03)
            card.setDimmed(false)
        } else {
            UIView.animate(
                withDuration: 0.16,
                delay: 0,
                options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]
            ) {
                card.transform = CGAffineTransform(scaleX: 1.03, y: 1.03)
                card.setDimmed(false)
            }
        }
        let rawCenter = CGPoint(x: dragStartCenter.x + translation.x, y: dragStartCenter.y + translation.y)
        card.center = FloatingMiniPlayerLayout.clampedCenter(
            rawCenter,
            cardSize: card.bounds.size,
            in: geometry.closeZone.dragBounds
        )
    }

    func handleDragChanged(translation: CGPoint, fingerPoint: CGPoint) {
        guard isDragging, !isClosingByDrag, let card = cardContainerView, let geometry = currentGeometry() else {
            return
        }
        let rawCenter = CGPoint(x: dragStartCenter.x + translation.x, y: dragStartCenter.y + translation.y)
        let clampedDragCenter = FloatingMiniPlayerLayout.clampedCenter(
            rawCenter,
            cardSize: card.bounds.size,
            in: geometry.closeZone.dragBounds
        )
        let nextArmed = geometry.closeZone.nextArmedState(
            for: fingerPoint,
            currentlyArmed: isCloseZoneArmed
        )
        let isCasting = castSession?.isCastModeActive == true
        let reduceMotion = UIAccessibility.isReduceMotionEnabled

        if nextArmed != isCloseZoneArmed {
            isCloseZoneArmed = nextArmed
            closeZoneView?.applyStyle(isCasting: isCasting, isArmed: nextArmed, animated: !reduceMotion)

            if nextArmed {
                AppHaptics.tap()
                let armedScale = FloatingMiniPlayerLayout.armedCardScale(for: card.bounds.size)
                let magneticCenter = FloatingMiniPlayerLayout.magneticCardCenter(
                    for: rawCenter,
                    toward: geometry.closeZone.capsuleCenter,
                    containerSize: geometry.containerSize,
                    cardSize: card.bounds.size,
                    scale: armedScale
                )
                lastMagneticTarget = magneticCenter
                if let presentationCenter = card.layer.presentation()?.position {
                    card.layer.removeAnimation(forKey: "position")
                    card.center = presentationCenter
                }
                let applyArmed: () -> Void = {
                    card.center = magneticCenter
                    card.transform = CGAffineTransform(scaleX: armedScale, y: armedScale)
                    card.setDimmed(true)
                }
                if reduceMotion {
                    applyArmed()
                } else {
                    UIView.animate(
                        withDuration: 0.28,
                        delay: 0,
                        usingSpringWithDamping: 0.82,
                        initialSpringVelocity: 0,
                        options: [.allowUserInteraction, .beginFromCurrentState],
                        animations: applyArmed
                    )
                }
            } else {
                lastDisarmTimestamp = CACurrentMediaTime()
                if let presentationCenter = card.layer.presentation()?.position {
                    card.layer.removeAnimation(forKey: "position")
                    card.center = presentationCenter
                }
                let applyDisarmed: () -> Void = {
                    card.center = clampedDragCenter
                    card.transform = CGAffineTransform(scaleX: 1.03, y: 1.03)
                    card.setDimmed(false)
                }
                if reduceMotion {
                    applyDisarmed()
                } else {
                    UIView.animate(
                        withDuration: 0.22,
                        delay: 0,
                        usingSpringWithDamping: 0.84,
                        initialSpringVelocity: 0,
                        options: [.allowUserInteraction, .beginFromCurrentState],
                        animations: applyDisarmed
                    )
                }
            }
            return
        }

        if nextArmed {
            let armedScale = FloatingMiniPlayerLayout.armedCardScale(for: card.bounds.size)
            let magneticCenter = FloatingMiniPlayerLayout.magneticCardCenter(
                for: rawCenter,
                toward: geometry.closeZone.capsuleCenter,
                containerSize: geometry.containerSize,
                cardSize: card.bounds.size,
                scale: armedScale
            )
            if hypot(magneticCenter.x - lastMagneticTarget.x, magneticCenter.y - lastMagneticTarget.y) > 0.5 {
                lastMagneticTarget = magneticCenter
                if reduceMotion {
                    card.center = magneticCenter
                } else {
                    UIView.animate(
                        withDuration: 0.14,
                        delay: 0,
                        options: [.allowUserInteraction, .beginFromCurrentState, .curveEaseOut]
                    ) {
                        card.center = magneticCenter
                    }
                }
            }
        } else {
            if !reduceMotion, CACurrentMediaTime() - lastDisarmTimestamp < 0.20 {
                UIView.animate(
                    withDuration: 0.08,
                    delay: 0,
                    options: [.allowUserInteraction, .beginFromCurrentState, .curveEaseOut]
                ) {
                    card.center = clampedDragCenter
                }
            } else {
                card.center = clampedDragCenter
            }
        }
    }

    func handleDragEnded(velocity: CGPoint, isCancelled: Bool) {
        guard isDragging, let card = cardContainerView, let positionStore, let geometry = currentGeometry() else {
            return
        }

        let wasArmed = isCloseZoneArmed
        isDragging = false
        isCloseZoneArmed = false
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        closeZoneView?.setVisible(false, animated: !reduceMotion)

        if wasArmed, !isCancelled {
            // 拖入底部关闭区并正常松手：不覆盖先前记忆的停靠位置，向胶囊缩没淡出后执行关闭。
            isClosingByDrag = true
            overlayView?.isCardInteractive = false
            let capsuleCenter = geometry.closeZone.capsuleCenter
            let performClose: @MainActor () -> Void = { [weak self] in
                guard let self, self.isClosingByDrag else { return }
                self.pendingDragCloseWorkItem = nil
                self.isClosingByDrag = false
                if self.castSession?.isCastModeActive == true {
                    self.store?.dismissCastMiniPlayer()
                } else {
                    self.store?.close()
                }
            }

            if reduceMotion {
                card.alpha = 0
                performClose()
            } else {
                UIView.animate(
                    withDuration: 0.18,
                    delay: 0,
                    options: [.curveEaseIn, .beginFromCurrentState]
                ) {
                    card.center = capsuleCenter
                    card.transform = CGAffineTransform(scaleX: 0.28, y: 0.28)
                    card.alpha = 0
                }
                let work = DispatchWorkItem {
                    MainActor.assumeIsolated {
                        performClose()
                    }
                }
                pendingDragCloseWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
            }
            return
        }

        if wasArmed, isCancelled {
            // 拖入关闭区期间被系统中断：不关闭，也不覆盖原有停靠记忆，平滑弹回原停靠位置。
            let targetFrame = geometry.targetFrame
            let targetCenter = CGPoint(x: targetFrame.midX, y: targetFrame.midY)
            positionStore.currentHitRect = targetFrame
            let restore: () -> Void = {
                card.center = targetCenter
                card.transform = .identity
                card.alpha = 1
                card.setDimmed(false)
            }
            if reduceMotion {
                restore()
            } else {
                UIView.animate(
                    withDuration: 0.36,
                    delay: 0,
                    usingSpringWithDamping: 0.84,
                    initialSpringVelocity: 0,
                    options: [.allowUserInteraction, .beginFromCurrentState],
                    animations: restore
                )
            }
            return
        }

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

        let finalFrame = currentGeometry()?.targetFrame ?? geometry.targetFrame
        let targetCenter = CGPoint(x: finalFrame.midX, y: finalFrame.midY)
        positionStore.currentHitRect = finalFrame

        let dx = targetCenter.x - card.center.x
        let dy = targetCenter.y - card.center.y
        let distance = hypot(dx, dy)
        let speed = hypot(velocity.x, velocity.y)
        let initialVelocity: CGFloat = distance > 1 ? min(speed / distance, 18) : 0

        let applyDock: () -> Void = {
            card.center = targetCenter
            card.transform = .identity
            card.alpha = 1
            card.setDimmed(false)
        }
        if reduceMotion {
            applyDock()
        } else {
            UIView.animate(
                withDuration: 0.42,
                delay: 0,
                usingSpringWithDamping: 0.82,
                initialSpringVelocity: initialVelocity,
                options: [.allowUserInteraction, .beginFromCurrentState],
                animations: applyDock
            )
        }
    }

    /// 供测试验证当前关闭区状态与文案。
    var closeZoneTestingState: (isVisible: Bool, isArmed: Bool, title: String?, center: CGPoint) {
        (
            closeZoneView?.isVisibleState ?? false,
            isCloseZoneArmed,
            closeZoneView?.currentTitle,
            closeZoneView?.center ?? .zero
        )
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
        if isDragging {
            syncCloseZonePosition(animated: duration > 0, duration: duration)
        } else {
            syncCardLayout(animated: duration > 0, duration: duration)
        }
    }

    // MARK: - 容器视图

    private final class FloatingMiniCardContainerView: UIView {
        let clipView = UIView()
        private let dimOverlayView = UIView()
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

            dimOverlayView.backgroundColor = .black
            dimOverlayView.alpha = 0
            dimOverlayView.isUserInteractionEnabled = false
            dimOverlayView.frame = clipView.bounds
            dimOverlayView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            clipView.addSubview(dimOverlayView)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        func installContentView(_ contentView: UIView) {
            clipView.insertSubview(contentView, belowSubview: dimOverlayView)
        }

        func setDimmed(_ dimmed: Bool) {
            dimOverlayView.alpha = dimmed ? 0.36 : 0
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if clipView.frame != bounds {
                clipView.frame = bounds
            }
            if dimOverlayView.frame != clipView.bounds {
                dimOverlayView.frame = clipView.bounds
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

    private final class FloatingMiniCloseZoneView: UIView {
        private let effectView: UIVisualEffectView
        private let iconView = UIImageView()
        private let titleLabel = UILabel()
        private let contentStack = UIStackView()
        private var isArmed = false
        private var isCasting = false
        private(set) var isVisibleState = false

        var currentTitle: String? { titleLabel.text }

        private static let titleFont = UIFont.systemFont(ofSize: 14, weight: .semibold)
        private static let iconConfig = UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)

        override init(frame: CGRect) {
            let glass = Self.makeGlassEffect(isArmed: false)
            self.effectView = UIVisualEffectView(effect: glass)
            super.init(frame: frame)

            // 固定深色毛玻璃外观与纯白前景，无论浅色或深色页面都保持高对比度，且激活态不会出现字体黑变白跳变。
            overrideUserInterfaceStyle = .dark
            isUserInteractionEnabled = false
            accessibilityElementsHidden = true
            accessibilityIdentifier = "miniPlayer.dragCloseZone"
            alpha = 0
            transform = Self.hiddenTransform

            effectView.translatesAutoresizingMaskIntoConstraints = false
            effectView.cornerConfiguration = .capsule()
            addSubview(effectView)

            iconView.image = UIImage(systemName: "xmark", withConfiguration: Self.iconConfig)
            iconView.contentMode = .scaleAspectFit
            iconView.tintColor = .white
            iconView.setContentHuggingPriority(.required, for: .horizontal)
            iconView.setContentCompressionResistancePriority(.required, for: .horizontal)

            titleLabel.font = Self.titleFont
            titleLabel.textColor = .white
            titleLabel.textAlignment = .center
            titleLabel.lineBreakMode = .byTruncatingTail
            titleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

            contentStack.axis = .horizontal
            contentStack.alignment = .center
            contentStack.spacing = 7
            contentStack.translatesAutoresizingMaskIntoConstraints = false
            contentStack.addArrangedSubview(iconView)
            contentStack.addArrangedSubview(titleLabel)
            effectView.contentView.addSubview(contentStack)

            NSLayoutConstraint.activate([
                effectView.leadingAnchor.constraint(equalTo: leadingAnchor),
                effectView.trailingAnchor.constraint(equalTo: trailingAnchor),
                effectView.topAnchor.constraint(equalTo: topAnchor),
                effectView.bottomAnchor.constraint(equalTo: bottomAnchor),
                contentStack.centerXAnchor.constraint(equalTo: effectView.contentView.centerXAnchor),
                contentStack.centerYAnchor.constraint(equalTo: effectView.contentView.centerYAnchor),
                contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: effectView.contentView.leadingAnchor, constant: 16),
                contentStack.trailingAnchor.constraint(lessThanOrEqualTo: effectView.contentView.trailingAnchor, constant: -16),
            ])

            applyStyle(isCasting: false, isArmed: false, animated: false)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        private static var hiddenTransform: CGAffineTransform {
            CGAffineTransform(translationX: 0, y: 22).scaledBy(x: 0.92, y: 0.92)
        }

        private static func title(isCasting: Bool, isArmed: Bool) -> String {
            switch (isCasting, isArmed) {
            case (false, false): String(localized: "拖至此处关闭")
            case (false, true): String(localized: "松手关闭")
            case (true, false): String(localized: "拖至此处收起")
            case (true, true): String(localized: "松手收起")
            }
        }

        /// 取常态与激活态两段文案的较宽值作为稳定胶囊宽度，避免进入「松手关闭」时胶囊横向收缩。
        func preferredSize(isCasting: Bool, maxWidth: CGFloat) -> CGSize {
            let idleText = Self.title(isCasting: isCasting, isArmed: false) as NSString
            let armedText = Self.title(isCasting: isCasting, isArmed: true) as NSString
            let attributes: [NSAttributedString.Key: Any] = [.font: Self.titleFont]
            let textWidth = max(
                ceil(idleText.size(withAttributes: attributes).width),
                ceil(armedText.size(withAttributes: attributes).width)
            )
            // 图标 16pt + 间距 7pt + 左右各 20pt 内边距
            let idealWidth = textWidth + 16 + 7 + 40
            let width = min(max(idealWidth, 132), max(maxWidth, 132))
            return CGSize(width: width, height: FloatingMiniPlayerLayout.closeCapsuleHeight)
        }

        private static func makeGlassEffect(isArmed: Bool) -> UIGlassEffect {
            let glass = UIGlassEffect(style: .regular)
            glass.tintColor = isArmed
                ? .systemRed
                : UIColor.black.withAlphaComponent(0.32)
            return glass
        }

        func applyStyle(isCasting: Bool, isArmed: Bool, animated: Bool) {
            let previousTitle = titleLabel.text
            self.isCasting = isCasting
            self.isArmed = isArmed
            let nextTitle = Self.title(isCasting: isCasting, isArmed: isArmed)
            let glass = Self.makeGlassEffect(isArmed: isArmed)
            let nextTransform: CGAffineTransform = isVisibleState
                ? (isArmed ? CGAffineTransform(scaleX: 1.08, y: 1.08) : .identity)
                : Self.hiddenTransform

            let updateContent: () -> Void = {
                self.effectView.effect = glass
                self.iconView.tintColor = .white
                self.titleLabel.textColor = .white
                self.transform = nextTransform
            }

            if animated {
                if previousTitle != nextTitle {
                    UIView.transition(
                        with: titleLabel,
                        duration: 0.14,
                        options: [.transitionCrossDissolve, .allowUserInteraction]
                    ) {
                        self.titleLabel.textColor = .white
                        self.titleLabel.text = nextTitle
                    }
                }
                UIView.animate(
                    withDuration: 0.26,
                    delay: 0,
                    usingSpringWithDamping: 0.78,
                    initialSpringVelocity: 0,
                    options: [.allowUserInteraction, .beginFromCurrentState],
                    animations: updateContent
                )
            } else {
                titleLabel.textColor = .white
                titleLabel.text = nextTitle
                updateContent()
            }
        }

        func setVisible(_ visible: Bool, animated: Bool) {
            isVisibleState = visible
            let targetAlpha: CGFloat = visible ? 1 : 0
            let targetTransform: CGAffineTransform = visible
                ? (isArmed ? CGAffineTransform(scaleX: 1.08, y: 1.08) : .identity)
                : Self.hiddenTransform

            if animated {
                if visible {
                    UIView.animate(
                        withDuration: 0.28,
                        delay: 0,
                        usingSpringWithDamping: 0.84,
                        initialSpringVelocity: 0,
                        options: [.allowUserInteraction, .beginFromCurrentState]
                    ) {
                        self.alpha = targetAlpha
                        self.transform = targetTransform
                    }
                } else {
                    UIView.animate(
                        withDuration: 0.18,
                        delay: 0,
                        options: [.curveEaseIn, .allowUserInteraction, .beginFromCurrentState]
                    ) {
                        self.alpha = targetAlpha
                        self.transform = targetTransform
                    }
                }
            } else {
                layer.removeAllAnimations()
                alpha = targetAlpha
                transform = targetTransform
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
