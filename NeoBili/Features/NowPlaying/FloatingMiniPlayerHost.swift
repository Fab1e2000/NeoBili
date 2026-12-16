import SwiftUI
import UIKit

/// 将应用内悬浮小窗挂载在主 `UIWindow` 最顶层的触摸穿透宿主：
/// - 浮窗卡片之外的触摸全部穿透给下层列表、标签栏、「我的」页面或弹层；
/// - 仅一份单一实例，切换 Tab 或打开「我的」页面时浮窗不会闪烁重建。
@MainActor
final class FloatingMiniPlayerWindowController {
    static let fadeInDuration: TimeInterval = VideoPageAnimation.contentDuration

    private weak var hostWindow: UIWindow?
    private var overlayView: PassthroughOverlayView?
    private var hostingController: UIHostingController<AnyView>?
    private var isMountedState = false
    private var isVisuallyActiveState = false
    private var fadeInWorkItem: DispatchWorkItem?

    func attach(
        to window: UIWindow,
        store: NowPlayingStore,
        castSession: CastSessionModel,
        positionStore: FloatingMiniPlayerPositionStore,
        pipCoordinator: SystemPiPCoordinator
    ) {
        let rootView = AnyView(
            FloatingMiniPlayerView(
                store: store,
                castSession: castSession,
                positionStore: positionStore,
                pipCoordinator: pipCoordinator,
                onHitRectChange: { [weak self] rect in
                    self?.overlayView?.hitRect = rect
                },
                onVisibilityChange: { [weak self] mounted, visuallyActive in
                    self?.updateVisibility(mounted: mounted, visuallyActive: visuallyActive)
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
            }
            return
        }

        detach()
        hostWindow = window

        let container = PassthroughOverlayView(frame: window.bounds)
        container.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.backgroundColor = .clear
        container.alpha = 0

        let host = UIHostingController(rootView: rootView)
        host.view.backgroundColor = .clear
        host.view.frame = container.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(host.view)

        window.addSubview(container)
        overlayView = container
        hostingController = host
    }

    func updateVisibility(mounted: Bool, visuallyActive: Bool) {
        let wasMounted = isMountedState
        let wasVisuallyActive = isVisuallyActiveState
        guard mounted != wasMounted || visuallyActive != wasVisuallyActive else { return }

        isMountedState = mounted
        isVisuallyActiveState = visuallyActive
        fadeInWorkItem?.cancel()
        fadeInWorkItem = nil

        guard let overlayView else { return }
        guard visuallyActive else {
            overlayView.layer.removeAllAnimations()
            overlayView.alpha = 0
            return
        }

        bringToFrontIfNeeded()

        if !wasMounted, !UIAccessibility.isReduceMotionEnabled {
            overlayView.layer.removeAllAnimations()
            overlayView.alpha = 0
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
                }
            }
            fadeInWorkItem = work
            // 等一帧让 PlayerSurface 完成挂载并提交 alpha=0 的初始帧，再对整张浮窗做原生 CoreAnimation 淡入。
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(16), execute: work)
        } else {
            overlayView.layer.removeAllAnimations()
            overlayView.alpha = 1
        }
    }

    func bringToFrontIfNeeded() {
        let raise: @MainActor () -> Void = { [weak self] in
            guard let self, let window = self.hostWindow, let overlayView = self.overlayView,
                  overlayView.superview === window else { return }
            if window.subviews.last !== overlayView {
                window.bringSubviewToFront(overlayView)
            }
        }
        raise()
        DispatchQueue.main.async(execute: raise)
    }

    func detach() {
        fadeInWorkItem?.cancel()
        fadeInWorkItem = nil
        isMountedState = false
        isVisuallyActiveState = false
        overlayView?.removeFromSuperview()
        overlayView = nil
        hostingController = nil
        hostWindow = nil
    }

    private final class PassthroughOverlayView: UIView {
        var hitRect: CGRect = .zero

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard !hitRect.isEmpty, hitRect.insetBy(dx: -6, dy: -6).contains(point) else {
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
