import NeoBiliDomain
import SwiftUI
import UIKit

extension View {
    /// 通过外层无导航栏 UIKit `UINavigationController` 以原生 `.zoom` 推入点播或直播页。
    ///
    /// 与 `fullScreenCover` 不同，导航栈原生 zoom 转场支持在取消回弹与入场动画中途随时打断，
    /// 消除两次退出手势之间的真空期；同时通过苹果官方 `interactiveDismissShouldBegin` 精确划分
    /// 视频区与内容区，不再篡改系统手势代理。
    func videoPagePresenter(isActive: @escaping () -> Bool = { true }, namespace: Namespace.ID) -> some View {
        VideoZoomNavigationHost(isActive: isActive, namespace: namespace, explicitHostID: nil, root: self)
            .ignoresSafeArea()
    }

    /// 为独立弹层（如动态详情、推荐页弹出的 UP 主页）挂接独立视频缩放容器，
    /// 并在生命周期内自动接管当前活跃的视频页呈现权，避免退回到底层主容器导致转场错位。
    func modalVideoPagePresenter() -> some View {
        modifier(ModalVideoPagePresenterModifier())
    }
}

private struct ModalVideoPagePresenterModifier: ViewModifier {
    @Environment(NowPlayingStore.self) private var nowPlaying
    @State private var presenterID = UUID()
    @Namespace private var videoTransition

    private var isActiveHost: Bool {
        nowPlaying.modalVideoPresenters.last == presenterID
    }

    func body(content: Content) -> some View {
        content
            .environment(\.videoTransitionNamespace, videoTransition)
            .background { Color.clear }
            .modifier(ModalVideoZoomHostWrapper(isActive: { isActiveHost }, namespace: videoTransition, hostID: presenterID))
            .interactiveDismissDisabled(nowPlaying.hasPresentedLayers(forHost: presenterID, isActiveHost: isActiveHost))
            .onAppear { nowPlaying.registerModalVideoPresenter(presenterID) }
            .onDisappear { nowPlaying.unregisterModalVideoPresenter(presenterID) }
    }
}

private struct ModalVideoZoomHostWrapper: ViewModifier {
    let isActive: () -> Bool
    let namespace: Namespace.ID
    let hostID: UUID

    func body(content: Content) -> some View {
        VideoZoomNavigationHost(isActive: isActive, namespace: namespace, explicitHostID: hostID, root: content)
            .ignoresSafeArea()
    }
}

private struct VideoZoomNavigationHost<Root: View>: View {
    let isActive: () -> Bool
    let namespace: Namespace.ID
    let explicitHostID: UUID?
    let root: Root

    @Environment(NowPlayingStore.self) private var nowPlaying
    @State private var zoomSources = VideoZoomSourceRegistry()
    @State private var generatedHostID = UUID()

    private var hostID: UUID { explicitHostID ?? generatedHostID }

    private var desiredLayers: [NowPlayingStore.VideoLayerDescriptor] {
        nowPlaying.presentedLayers(forHost: hostID, isActiveHost: isActive())
    }

    var body: some View {
        VideoZoomNavigationContainer(
            desiredLayers: desiredLayers,
            hostID: hostID,
            nowPlaying: nowPlaying,
            zoomSources: zoomSources,
            namespace: namespace,
            root: root
        )
    }
}

private struct VideoZoomNavigationContainer<Root: View>: UIViewControllerRepresentable {
    let desiredLayers: [NowPlayingStore.VideoLayerDescriptor]
    let hostID: UUID
    let nowPlaying: NowPlayingStore
    let zoomSources: VideoZoomSourceRegistry
    let namespace: Namespace.ID
    let root: Root

    func makeCoordinator() -> VideoZoomNavigationCoordinator {
        VideoZoomNavigationCoordinator(nowPlaying: nowPlaying, zoomSources: zoomSources, namespace: namespace, hostID: hostID)
    }

    func makeUIViewController(context: Context) -> VideoZoomNavigationController {
        let rootView = makeRootView(environment: context.environment)
        let rootController = UIHostingController(rootView: rootView)
        rootController.view.backgroundColor = .clear
        let nav = VideoZoomNavigationController(rootViewController: rootController)
        nav.setNavigationBarHidden(true, animated: false)
        nav.delegate = context.coordinator
        zoomSources.isTransitionInProgress = { [weak nav] in nav?.transitionCoordinator != nil }
        context.coordinator.rootController = rootController
        context.coordinator.navigationController = nav
        context.coordinator.update(
            environment: context.environment,
            desiredLayers: desiredLayers
        )
        return nav
    }

    func updateUIViewController(_ nav: VideoZoomNavigationController, context: Context) {
        context.coordinator.rootController?.rootView = makeRootView(environment: context.environment)
        context.coordinator.update(
            environment: context.environment,
            desiredLayers: desiredLayers
        )
    }

    static func dismantleUIViewController(_ nav: VideoZoomNavigationController, coordinator: VideoZoomNavigationCoordinator) {
        coordinator.handleHostDismantled()
    }

    private func makeRootView(environment: EnvironmentValues) -> AnyView {
        AnyView(
            root
                .toolbarVisibility(.hidden, for: .navigationBar)
                .environment(\.videoZoomSources, zoomSources)
                .environment(\.videoTransitionNamespace, namespace)
                .modifier(VideoPageEnvironmentBridge(source: environment, nowPlaying: nowPlaying))
        )
    }
}

final class VideoZoomNavigationController: UINavigationController {
    override init(rootViewController: UIViewController) {
        super.init(rootViewController: rootViewController)
        forceHideNavigationBar()
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isNavigationBarHidden: Bool {
        get { true }
        set { forceHideNavigationBar() }
    }

    override func setNavigationBarHidden(_ hidden: Bool, animated: Bool) {
        forceHideNavigationBar()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        forceHideNavigationBar()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        forceHideNavigationBar()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        forceHideNavigationBar()
    }

    private func forceHideNavigationBar() {
        if !super.isNavigationBarHidden {
            super.setNavigationBarHidden(true, animated: false)
        }
        if !navigationBar.isHidden {
            navigationBar.isHidden = true
        }
    }

    override var childForStatusBarHidden: UIViewController? { topViewController }
    override var childForStatusBarStyle: UIViewController? { topViewController }
    override var childForHomeIndicatorAutoHidden: UIViewController? { topViewController }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        OrientationLock.shared.supportedOrientations
    }
}

@MainActor
final class VideoZoomNavigationCoordinator: NSObject, UINavigationControllerDelegate {
    weak var navigationController: VideoZoomNavigationController?
    weak var rootController: UIHostingController<AnyView>?
    private weak var activeVideoController: VideoZoomPageController?
    /// 与应用内悬浮小窗位置、尺寸和圆角完全同步的原生 `.zoom` 定位锚点：
    /// 点击悬浮小窗恢复视频页时，原生缩放转场从浮窗所在角落矩形展开。
    private let miniPlayerZoomAnchorView: UIView = {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.backgroundColor = .clear
        view.clipsToBounds = true
        view.layer.cornerRadius = FloatingMiniPlayerLayout.cornerRadius
        view.layer.cornerCurve = .continuous
        return view
    }()
    /// 独立于 weak 控制器的生命周期标记：pop 动画进行中 `viewControllers.count` 已变为 1，
    /// 且动画结束瞬间控制器可能先于 `didShow` 的下一轮主线程回调析构，必须由值类型状态驱动收尾清理。
    private var hasActiveVideoSession = false

    private static let interactiveEarlyMiniPlayerDelay: TimeInterval = 0.13
    private static let programmaticEarlyMiniPlayerDelay: TimeInterval = 0.18

    private weak var nowPlaying: NowPlayingStore?
    private let zoomSources: VideoZoomSourceRegistry
    private let namespace: Namespace.ID
    private let hostID: UUID
    private var latestEnvironment = EnvironmentValues()
    private var desiredLayers: [NowPlayingStore.VideoLayerDescriptor] = []
    private var interactionGeneration = 0
    private var earlyMiniPlayerWorkItem: DispatchWorkItem?
    private var postSettlementRestoreWorkItem: DispatchWorkItem?

    init(nowPlaying: NowPlayingStore, zoomSources: VideoZoomSourceRegistry, namespace: Namespace.ID, hostID: UUID = UUID()) {
        self.nowPlaying = nowPlaying
        self.zoomSources = zoomSources
        self.namespace = namespace
        self.hostID = hostID
    }

    func handleHostDismantled() {
        cancelEarlyMiniPlayerReveal()
        cancelPostSettlementRestore()
        miniPlayerZoomAnchorView.removeFromSuperview()
        guard hasActiveVideoSession else { return }
        hasActiveVideoSession = false
        activeVideoController = nil
        if let nowPlaying, !nowPlaying.isExpanded {
            nowPlaying.finishDismissal()
        }
    }

    private func cancelEarlyMiniPlayerReveal() {
        earlyMiniPlayerWorkItem?.cancel()
        earlyMiniPlayerWorkItem = nil
    }

    private func cancelPostSettlementRestore() {
        postSettlementRestoreWorkItem?.cancel()
        postSettlementRestoreWorkItem = nil
    }

    /// UIKit 原生 `.zoom` 弹簧退场在约 150~200ms 时视觉已落回卡片，但 `didShow` 会等弹性尾迹完全归零（600ms+）。
    /// 确认会进入应用内小窗时，在视觉落位节点提前触发 `finishDismissal()` 交接小窗，消除多余等待空窗。
    private func scheduleEarlyMiniPlayerReveal(delay: TimeInterval) {
        cancelEarlyMiniPlayerReveal()
        guard let nowPlaying,
              nowPlaying.willEnterMiniPlayerOnDismiss,
              !nowPlaying.isExpanded,
              nowPlaying.isVideoPageDismissalInProgress else { return }
        let generation = interactionGeneration
        let work = DispatchWorkItem { [weak self, weak nowPlaying] in
            guard let self, let nowPlaying else { return }
            self.earlyMiniPlayerWorkItem = nil
            guard self.interactionGeneration == generation,
                  self.hasActiveVideoSession,
                  !nowPlaying.isExpanded,
                  nowPlaying.isVideoPageDismissalInProgress,
                  nowPlaying.willEnterMiniPlayerOnDismiss else { return }
            self.hasActiveVideoSession = false
            nowPlaying.finishDismissal()
        }
        earlyMiniPlayerWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func update(environment: EnvironmentValues, desiredLayers: [NowPlayingStore.VideoLayerDescriptor]) {
        latestEnvironment = environment
        self.desiredLayers = desiredLayers
        if let nav = navigationController {
            syncPresentationIfNeeded(in: nav)
        }
    }

    func syncPresentationIfNeeded(in nav: UINavigationController) {
        guard let root = rootController else { return }
        // 侧滑开始后 UIKit 会先移除栈顶，SwiftUI 此时仍可能要求展示原页。
        // 等手势决定去留，避免重建同一层并使原手势的结束回调失效。
        if let nowPlaying, let top = desiredLayers.last,
           top.id == nowPlaying.activeLayerID,
           nowPlaying.isVideoPageInteractionInProgress || nowPlaying.isVideoPageDismissalInProgress {
            return
        }
        let currentStack = nav.viewControllers.dropFirst().compactMap { $0 as? VideoZoomPageController }

        if desiredLayers.isEmpty {
            if let top = nav.topViewController,
               top !== root,
               !top.isMovingFromParent {
                for (index, vc) in currentStack.enumerated() {
                    vc.hasCommittedDismissal = true
                    if index < currentStack.count - 1 {
                        vc.isSuperseded = true
                    }
                }
                let animated = nav.viewIfLoaded?.window != nil
                nav.popToRootViewController(animated: animated)
                if let coordinator = nav.transitionCoordinator {
                    scheduleEarlyMiniPlayerReveal(delay: Self.programmaticEarlyMiniPlayerDelay)
                    coordinator.animate(alongsideTransition: nil) { [weak self, weak nav, weak root] _ in
                        guard let self, let nav, let root else { return }
                        self.scheduleSettlement(in: nav, expectedTop: root)
                    }
                } else {
                    scheduleSettlement(in: nav, expectedTop: root)
                }
            }
            return
        }

        for layer in desiredLayers {
            nowPlaying?.assignHost(hostID, toLayer: layer.id)
        }

        var matchedCount = 0
        let pairLimit = min(currentStack.count, desiredLayers.count)
        while matchedCount < pairLimit {
            let vc = currentStack[matchedCount]
            let desired = desiredLayers[matchedCount]
            let isTopDesired = matchedCount == desiredLayers.count - 1
            let matchesLive = !isTopDesired || (vc.isLive == desired.isLive && (!desired.isLive || vc.livePlayerID == desired.livePlayerID))
            guard vc.layerID == desired.id,
                  !vc.hasCommittedDismissal,
                  !vc.isSuperseded,
                  matchesLive else {
                break
            }
            matchedCount += 1
        }

        // 1. 栈已完全对齐（含顶层正在进行未提交的交互式退场手势，或底层从挂起态恢复活跃）。
        if matchedCount == currentStack.count && matchedCount == desiredLayers.count {
            if let top = currentStack.last, nowPlaying?.activeLayerID == top.layerID, nowPlaying?.isExpanded == true {
                activeVideoController = top
                hasActiveVideoSession = true
            }
            return
        }

        // 2. 目标栈是当前栈的严格前缀（如从视频 B 退回视频 A 所在的 UP 主主页）。
        if matchedCount == desiredLayers.count && currentStack.count > desiredLayers.count {
            let target: UIViewController = matchedCount > 0 ? currentStack[matchedCount - 1] : root
            if let top = nav.topViewController,
               top !== target,
               !top.isMovingFromParent {
                for index in matchedCount..<currentStack.count {
                    currentStack[index].hasCommittedDismissal = true
                    if index < currentStack.count - 1 {
                        currentStack[index].isSuperseded = true
                    }
                }
                let animated = nav.viewIfLoaded?.window != nil
                nav.popToViewController(target, animated: animated)
                if let coordinator = nav.transitionCoordinator {
                    scheduleEarlyMiniPlayerReveal(delay: Self.programmaticEarlyMiniPlayerDelay)
                    coordinator.animate(alongsideTransition: nil) { [weak self, weak nav, weak target] _ in
                        guard let self, let nav, let target else { return }
                        self.scheduleSettlement(in: nav, expectedTop: target)
                    }
                } else {
                    scheduleSettlement(in: nav, expectedTop: target)
                }
            }
            return
        }

        // 3. 在当前栈顶直接压入一层新视频页（从浏览层打开视频 A，或从 UP 主主页 zoom 打开视频 B）。
        if matchedCount == currentStack.count && desiredLayers.count == currentStack.count + 1 {
            let parentVC: UIViewController = currentStack.last ?? root
            let parentRegistry: VideoZoomSourceRegistry = currentStack.last?.childZoomSources ?? zoomSources
            guard let controller = makeVideoController(
                for: desiredLayers[matchedCount],
                parentVC: parentVC,
                parentRegistry: parentRegistry
            ) else { return }
            activeVideoController = controller
            hasActiveVideoSession = true
            nav.pushViewController(controller, animated: true)
            return
        }

        // 4. 中途打断退场动画或跨层替换：保留公共前缀，替换变化后缀。
        for index in matchedCount..<currentStack.count {
            currentStack[index].isSuperseded = true
        }
        let prefix = Array(currentStack.prefix(matchedCount))
        var parentVC: UIViewController = prefix.last ?? root
        var parentRegistry: VideoZoomSourceRegistry = prefix.last?.childZoomSources ?? zoomSources
        var suffix: [VideoZoomPageController] = []
        for index in matchedCount..<desiredLayers.count {
            guard let controller = makeVideoController(
                for: desiredLayers[index],
                parentVC: parentVC,
                parentRegistry: parentRegistry
            ) else { break }
            suffix.append(controller)
            parentVC = controller
            parentRegistry = controller.childZoomSources
        }
        let nextTop = suffix.last ?? prefix.last
        activeVideoController = nextTop
        hasActiveVideoSession = nowPlaying?.isExpanded == true && nextTop != nil
        nav.setViewControllers([root] + prefix + suffix, animated: true)
    }

    private func makeVideoController(
        for layer: NowPlayingStore.VideoLayerDescriptor,
        parentVC: UIViewController,
        parentRegistry: VideoZoomSourceRegistry
    ) -> VideoZoomPageController? {
        guard let nowPlaying else { return nil }
        cancelEarlyMiniPlayerReveal()
        cancelPostSettlementRestore()
        interactionGeneration += 1

        let dismissPolicy = VideoZoomDismissPolicy()
        let layoutActivity = VideoPageLayoutActivity()
        let childZoomSources = VideoZoomSourceRegistry()
        childZoomSources.isTransitionInProgress = { [weak nav = self.navigationController] in
            nav?.transitionCoordinator != nil
        }
        let content = makeVideoRootView(
            layerID: layer.id,
            isLive: layer.isLive,
            nowPlaying: nowPlaying,
            childZoomSources: childZoomSources,
            layoutActivity: layoutActivity,
            dismissPolicy: dismissPolicy,
            environment: latestEnvironment
        )

        let controller = VideoZoomPageController(
            layerID: layer.id,
            entrySourceID: layer.entrySourceID,
            isLive: layer.isLive,
            livePlayerID: layer.livePlayerID,
            childZoomSources: childZoomSources,
            parentZoomSources: parentRegistry,
            parentViewControllerForMiniAnchor: parentVC,
            rootView: content,
            dismissPolicy: dismissPolicy,
            layoutActivity: layoutActivity
        )
        controller.onDidAppear = { [weak self, weak controller, weak nowPlaying] in
            guard let self, let controller, let nowPlaying,
                  nowPlaying.activeLayerID == controller.layerID,
                  nowPlaying.isExpanded else { return }
            self.activeVideoController = controller
            self.hasActiveVideoSession = true
            (controller.parentZoomSources ?? self.zoomSources).restoreAllSourceGeometries(reattachIfNeeded: true)
            nowPlaying.videoPageDidAppear()
        }
        controller.onInteractivePopBegan = { [weak self, weak controller, weak nowPlaying] in
            guard let self, let controller, let nowPlaying,
                  nowPlaying.activeLayerID == controller.layerID else { return 0 }
            self.cancelEarlyMiniPlayerReveal()
            self.activeVideoController = controller
            self.hasActiveVideoSession = true
            self.interactionGeneration += 1
            nowPlaying.videoPageInteractionBegan()
            return self.interactionGeneration
        }
        controller.onInteractivePopCommitted = { [weak self, weak controller, weak nowPlaying] in
            guard let self, let controller, let nowPlaying,
                  nowPlaying.activeLayerID == controller.layerID else { return }
            self.activeVideoController = controller
            self.hasActiveVideoSession = true
            nowPlaying.dismissVideoPage()
            self.scheduleEarlyMiniPlayerReveal(delay: Self.interactiveEarlyMiniPlayerDelay)
        }
        controller.onInteractivePopEnded = { [weak self, weak controller, weak nowPlaying] generation, cancelled in
            // 若旧取消/退场动画收尾时已有更新一次手势或新 push 开始，不能覆盖新交互状态。
            guard let self, self.interactionGeneration == generation else { return }
            if cancelled {
                self.cancelEarlyMiniPlayerReveal()
                self.cancelPostSettlementRestore()
            }
            if let active = self.activeVideoController, let controller, active !== controller {
                return
            }
            nowPlaying?.videoPageInteractionEnded(cancelled: cancelled)
        }

        let options = UIViewController.Transition.ZoomOptions()
        options.interactiveDismissShouldBegin = { [weak controller, weak dismissPolicy] context in
            guard let controller, let dismissPolicy, let hostView = controller.viewIfLoaded else {
                return context.willBegin
            }
            return dismissPolicy.shouldBeginDismiss(
                location: context.location,
                startLocation: controller.touchProbe.lastSingleTouchStart,
                velocity: context.velocity,
                willBegin: context.willBegin,
                activeTouchCount: controller.touchProbe.activeTouchCount,
                in: hostView
            )
        }
        controller.preferredTransition = .zoom(options: options) { [weak self, weak controller] _ in
            self?.resolveZoomSourceView(for: controller)
        }

        return controller
    }

    private func miniPlayerAnchorContainer(for hostController: UIViewController?) -> UIView? {
        if let navView = navigationController?.view, navView.window != nil {
            return navView
        }
        if let hostView = (hostController ?? rootController)?.view {
            if let window = hostView.window {
                return window
            }
            if let superview = hostView.superview {
                return superview
            }
        }
        return nil
    }

    private func ensureMiniPlayerZoomAnchor(in hostController: UIViewController? = nil) -> UIView? {
        guard let container = miniPlayerAnchorContainer(for: hostController), let nowPlaying else { return nil }
        let safeTop = container.window?.safeAreaInsets.top ?? container.safeAreaInsets.top
        let safeBottom = container.window?.safeAreaInsets.bottom ?? container.safeAreaInsets.bottom
        let containerSize = container.window?.bounds.size ?? container.bounds.size
        let targetFrame: CGRect
        if let transientFrame = nowPlaying.miniPlayerPosition.transientExpandSourceFrame {
            nowPlaying.miniPlayerPosition.transientExpandSourceFrame = nil
            targetFrame = transientFrame
        } else {
            targetFrame = FloatingMiniPlayerLayout.frame(
                edge: nowPlaying.miniPlayerPosition.edge,
                verticalRatio: nowPlaying.miniPlayerPosition.verticalRatio,
                in: containerSize,
                safeAreaTop: safeTop,
                safeAreaBottom: safeBottom,
                aspectRatio: nowPlaying.miniPlayerAspectRatio,
                isCasting: nowPlaying.isCastingActive,
                sizePreset: nowPlaying.miniPlayerPosition.sizePreset,
                keyboardOverlap: nowPlaying.miniPlayerPosition.keyboardOverlap
            )
        }
        if miniPlayerZoomAnchorView.superview !== container {
            miniPlayerZoomAnchorView.removeFromSuperview()
            container.insertSubview(miniPlayerZoomAnchorView, at: 0)
        }
        let converted = container.window.map { container.convert(targetFrame, from: $0) } ?? targetFrame
        miniPlayerZoomAnchorView.frame = converted
        return miniPlayerZoomAnchorView
    }

    private func resolveZoomSourceView(for controller: VideoZoomPageController?) -> UIView? {
        let isEntering = controller?.isMovingToParent == true
        guard let controller else {
            return resolvedZoomSourceView(isEntering: isEntering)
        }
        guard let nowPlaying else { return nil }
        if isEntering, nowPlaying.usesMiniPlayerZoomTransition,
           let anchor = ensureMiniPlayerZoomAnchor(in: controller.parentViewControllerForMiniAnchor) {
            return anchor
        }
        let registry = controller.parentZoomSources ?? zoomSources
        if let view = registry.sourceView(for: controller.entrySourceID) {
            return view
        }
        let preferredID = nowPlaying.activeTransitionSourceID
        if preferredID != controller.entrySourceID, let view = registry.sourceView(for: preferredID) {
            return view
        }
        let fallbackID = nowPlaying.transitionSourceID
        if fallbackID != controller.entrySourceID, fallbackID != preferredID, let view = registry.sourceView(for: fallbackID) {
            return view
        }
        return nil
    }

    func resolvedZoomSourceView(isEntering: Bool) -> UIView? {
        guard let nowPlaying else { return nil }
        if isEntering {
            // 从悬浮小窗展开时迁移 zoom 起点到小窗所在角落矩形；从首页/列表点卡片进入保持原卡片缩放展开。
            if nowPlaying.usesMiniPlayerZoomTransition, let anchor = ensureMiniPlayerZoomAnchor() {
                return anchor
            }
        }
        // 退场始终 zoom 回原卡片；缩放落定后再由应用内悬浮小窗淡入接管。
        let preferredID = nowPlaying.activeTransitionSourceID
        if let view = zoomSources.sourceView(for: preferredID) {
            return view
        }
        let fallbackID = nowPlaying.transitionSourceID
        if fallbackID != preferredID, let view = zoomSources.sourceView(for: fallbackID) {
            return view
        }
        return nil
    }

    private func makeVideoRootView(
        layerID: UUID,
        isLive: Bool,
        nowPlaying: NowPlayingStore,
        childZoomSources: VideoZoomSourceRegistry,
        layoutActivity: VideoPageLayoutActivity,
        dismissPolicy: VideoZoomDismissPolicy,
        environment: EnvironmentValues
    ) -> AnyView {
        let base = Group {
            if isLive, let player = nowPlaying.livePlayer {
                LiveRoomView(player: player, keepsPlaybackOnDismiss: true, onReturn: nowPlaying.dismissVideoPage)
            } else {
                VideoPage(layerID: layerID, layoutActivity: layoutActivity)
            }
        }
        .appTheme()
        .appTextSize()
        .environment(\.videoTransitionNamespace, namespace)
        .environment(\.videoZoomSources, childZoomSources)
        .environment(\.videoZoomDismissPolicy, dismissPolicy)
        .modifier(VideoPageEnvironmentBridge(source: environment, nowPlaying: nowPlaying))
        return AnyView(base)
    }

    private func zoomRegistry(for viewController: UIViewController) -> VideoZoomSourceRegistry? {
        if viewController === rootController { return zoomSources }
        return (viewController as? VideoZoomPageController)?.childZoomSources
    }

    func navigationController(_ navigationController: UINavigationController,
                              willShow viewController: UIViewController,
                              animated: Bool) {
        if !navigationController.isNavigationBarHidden {
            navigationController.setNavigationBarHidden(true, animated: false)
        }
        let poppedVC = navigationController.transitionCoordinator?.viewController(forKey: .from) as? VideoZoomPageController
        guard viewController === rootController || poppedVC != nil,
              let targetRegistry = zoomRegistry(for: viewController) else { return }
        let activeTarget: UIView?
        if let poppedVC {
            activeTarget = targetRegistry.registeredView(for: poppedVC.entrySourceID)
        } else {
            activeTarget = nowPlaying.flatMap {
                targetRegistry.registeredView(for: $0.activeTransitionSourceID)
                    ?? targetRegistry.registeredView(for: $0.transitionSourceID)
            }
        }
        targetRegistry.restoreAllSourceGeometries(excluding: activeTarget, reattachIfNeeded: false)
        navigationController.transitionCoordinator?.animate(alongsideTransition: nil) { [weak self, weak navigationController, weak viewController] context in
            guard let self, let navigationController, let viewController else { return }
            if context.isCancelled {
                if navigationController.topViewController === viewController {
                    targetRegistry.restoreAllSourceGeometries(reattachIfNeeded: true)
                }
                return
            }
            targetRegistry.restoreAllSourceGeometries(reattachIfNeeded: true)
            if viewController === self.rootController || self.nowPlaying?.isExpanded == false {
                self.scheduleSettlement(in: navigationController, expectedTop: viewController)
            }
        }
    }

    func navigationController(_ navigationController: UINavigationController,
                              didShow viewController: UIViewController,
                              animated: Bool) {
        if navigationController.topViewController === viewController,
           navigationController.transitionCoordinator == nil {
            zoomRegistry(for: viewController)?.restoreAllSourceGeometries(reattachIfNeeded: true)
        }
        let landedOnSuspendedLayer: Bool = {
            guard let videoVC = viewController as? VideoZoomPageController else { return false }
            return nowPlaying?.activeLayerID != videoVC.layerID
        }()
        guard viewController === rootController || landedOnSuspendedLayer else { return }
        scheduleSettlement(in: navigationController, expectedTop: viewController)
    }

    private func scheduleSettlement(in navigationController: UINavigationController, expectedTop: UIViewController) {
        let generation = interactionGeneration
        // 与 NeoMusic 一致：被中途打断的缩放转场可能在新交互启动后才回调 didShow，
        // 放到下一轮主线程事件核对当前真实栈顶后再结算。
        DispatchQueue.main.async { [weak self, weak navigationController, weak expectedTop] in
            guard let self, let navigationController, let expectedTop else { return }
            guard navigationController.topViewController === expectedTop else { return }
            if let destination = navigationController.transitionCoordinator?.viewController(forKey: .to),
               destination !== expectedTop {
                return
            }
            self.zoomRegistry(for: expectedTop)?.restoreAllSourceGeometries(reattachIfNeeded: true)
            let shouldFinish = expectedTop === self.rootController || self.nowPlaying?.isExpanded == false
            if shouldFinish {
                self.cancelEarlyMiniPlayerReveal()
                let hadVideo = self.hasActiveVideoSession
                self.hasActiveVideoSession = false
                if expectedTop === self.rootController {
                    self.activeVideoController = nil
                }
                if hadVideo {
                    self.nowPlaying?.finishDismissal()
                }
            }
            self.syncPresentationIfNeeded(in: navigationController)

            // UIKit 流体 .zoom 弹簧偶尔会在 didShow 后的下一帧或尾迹收束时二次写回源视图几何；
            // 仅在无活跃转场且未发生新导航交互时补做一次轻复核，确保卡片绝不残留位移或重叠。
            self.cancelPostSettlementRestore()
            let sweep = DispatchWorkItem { [weak self, weak navigationController, weak expectedTop] in
                MainActor.assumeIsolated {
                    guard let self,
                          self.interactionGeneration == generation,
                          let navigationController,
                          let expectedTop,
                          navigationController.topViewController === expectedTop,
                          navigationController.transitionCoordinator == nil else { return }
                    self.postSettlementRestoreWorkItem = nil
                    self.zoomRegistry(for: expectedTop)?.restoreAllSourceGeometries(reattachIfNeeded: true)
                }
            }
            self.postSettlementRestoreWorkItem = sweep
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: sweep)
        }
    }
}

/// 承载视频页 / 直播间的 UIKit 托管控制器：直接挂接只读触摸起点探针与交互生命周期。
final class VideoZoomPageController: UIHostingController<AnyView> {
    let layerID: UUID
    let entrySourceID: String
    let isLive: Bool
    let livePlayerID: ObjectIdentifier?
    let childZoomSources: VideoZoomSourceRegistry
    weak var parentZoomSources: VideoZoomSourceRegistry?
    weak var parentViewControllerForMiniAnchor: UIViewController?
    let dismissPolicy: VideoZoomDismissPolicy
    let touchProbe = VideoZoomTouchProbe()
    private(set) var isResizing = false
    var hasCommittedDismissal = false
    var isSuperseded = false

    var onDidAppear: (() -> Void)?
    var onInteractivePopBegan: (() -> Int)?
    var onInteractivePopCommitted: (() -> Void)?
    var onInteractivePopEnded: ((Int, Bool) -> Void)?

    private var appearanceGeneration = 0

    init(
        layerID: UUID,
        entrySourceID: String,
        isLive: Bool,
        livePlayerID: ObjectIdentifier?,
        childZoomSources: VideoZoomSourceRegistry,
        parentZoomSources: VideoZoomSourceRegistry?,
        parentViewControllerForMiniAnchor: UIViewController?,
        rootView: AnyView,
        dismissPolicy: VideoZoomDismissPolicy,
        layoutActivity: VideoPageLayoutActivity
    ) {
        self.layerID = layerID
        self.entrySourceID = entrySourceID
        self.isLive = isLive
        self.livePlayerID = livePlayerID
        self.childZoomSources = childZoomSources
        self.parentZoomSources = parentZoomSources
        self.parentViewControllerForMiniAnchor = parentViewControllerForMiniAnchor
        self.dismissPolicy = dismissPolicy
        super.init(rootView: rootView)
        view.backgroundColor = .clear
        layoutActivity.hostController = self
        layoutActivity.isHostResizing = { [weak self] in self?.isResizing == true }
    }

    @MainActor required dynamic init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.addGestureRecognizer(touchProbe)
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        isResizing = true
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in
            self?.isResizing = false
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        appearanceGeneration += 1
        guard isMovingFromParent, !isSuperseded else { return }
        guard let coordinator = transitionCoordinator, coordinator.isInteractive else {
            if !hasCommittedDismissal {
                hasCommittedDismissal = true
                onInteractivePopCommitted?()
            }
            return
        }
        let generation = onInteractivePopBegan?() ?? 0
        coordinator.notifyWhenInteractionChanges { [weak self] context in
            guard let self, !self.isSuperseded, !context.isCancelled, !self.hasCommittedDismissal else { return }
            self.hasCommittedDismissal = true
            self.onInteractivePopCommitted?()
        }
        coordinator.animate(alongsideTransition: nil) { [weak self] context in
            if let self, !self.isSuperseded {
                if context.isCancelled {
                    self.hasCommittedDismissal = false
                } else if !self.hasCommittedDismissal {
                    self.hasCommittedDismissal = true
                    self.onInteractivePopCommitted?()
                }
            }
            self?.onInteractivePopEnded?(generation, context.isCancelled)
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        appearanceGeneration += 1
        let generation = appearanceGeneration
        if let coordinator = transitionCoordinator,
           coordinator.animate(alongsideTransition: nil, completion: { [weak self] context in
               guard !context.isCancelled else { return }
               self?.completeAppearance(generation: generation)
           }) {
            return
        }
        completeAppearance(generation: generation)
    }

    private func completeAppearance(generation: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  self.appearanceGeneration == generation,
                  self.viewIfLoaded?.window != nil else { return }
            self.onDidAppear?()
        }
    }
}

private struct VideoPageEnvironmentBridge: ViewModifier {
    let source: EnvironmentValues
    let nowPlaying: NowPlayingStore

    func body(content: Content) -> some View {
        content
            .environment(nowPlaying)
            .environment(source[AccountStore.self])
            .environment(source[ActionFeedback.self])
            .environment(source[AppUpdateStore.self])
            .environment(source[ThemeIconController.self])
            .environment(\.applicationServices, source.applicationServices)
            .environment(\.applicationStores, source.applicationStores)
            .environment(\.castSession, source.castSession)
            .environment(\.offlineCacheNavigation, source.offlineCacheNavigation)
            .environment(\.searchTabNavigation, source.searchTabNavigation)
            .environment(\.videoPreparation, source.videoPreparation)
            .environment(\.videoFiltering, source.videoFiltering)
            .environment(\.hidesPortraitVideos, source.hidesPortraitVideos)
            .environment(\.playbackModePreferences, source.playbackModePreferences)
            .environment(\.commentEmoteStore, source.commentEmoteStore)
            .environment(\.imagePipeline, source.imagePipeline)
            .environment(\.imageViewerFileAccess, source.imageViewerFileAccess)
            .environment(\.imageViewerMediaClient, source.imageViewerMediaClient)
            .environment(\.appThemeColor, source.appThemeColor)
            .environment(\.appThemeUIAccentColor, source.appThemeUIAccentColor)
            .environment(\.appThemeFillColor, source.appThemeFillColor)
            .environment(\.tabContentOpacity, source.tabContentOpacity)
            .environment(\.isMinePresented, source.isMinePresented)
            .environment(\.openMine, source.openMine)
            .environment(\.mineTransitionNamespace, source.mineTransitionNamespace)
    }
}
