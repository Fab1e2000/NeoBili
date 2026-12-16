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
        VideoZoomNavigationHost(isActive: isActive, namespace: namespace, root: self)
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

    func body(content: Content) -> some View {
        content
            .environment(\.videoTransitionNamespace, videoTransition)
            .videoPagePresenter(isActive: { nowPlaying.modalVideoPresenters.last == presenterID }, namespace: videoTransition)
            .interactiveDismissDisabled(nowPlaying.isExpanded)
            .onAppear { nowPlaying.registerModalVideoPresenter(presenterID) }
            .onDisappear { nowPlaying.unregisterModalVideoPresenter(presenterID) }
    }
}

private struct VideoZoomNavigationHost<Root: View>: View {
    let isActive: () -> Bool
    let namespace: Namespace.ID
    let root: Root

    @Environment(NowPlayingStore.self) private var nowPlaying
    @State private var zoomSources = VideoZoomSourceRegistry()

    private var shouldPresent: Bool {
        isActive() && nowPlaying.videoPresentation != nil
    }

    var body: some View {
        VideoZoomNavigationContainer(
            shouldPresent: shouldPresent,
            isLive: nowPlaying.livePlayer != nil,
            livePlayerID: nowPlaying.livePlayer.map(ObjectIdentifier.init),
            nowPlaying: nowPlaying,
            zoomSources: zoomSources,
            namespace: namespace,
            root: root
        )
    }
}

private struct VideoZoomNavigationContainer<Root: View>: UIViewControllerRepresentable {
    let shouldPresent: Bool
    let isLive: Bool
    let livePlayerID: ObjectIdentifier?
    let nowPlaying: NowPlayingStore
    let zoomSources: VideoZoomSourceRegistry
    let namespace: Namespace.ID
    let root: Root

    func makeCoordinator() -> VideoZoomNavigationCoordinator {
        VideoZoomNavigationCoordinator(nowPlaying: nowPlaying, zoomSources: zoomSources, namespace: namespace)
    }

    func makeUIViewController(context: Context) -> VideoZoomNavigationController {
        let rootView = makeRootView(environment: context.environment)
        let rootController = UIHostingController(rootView: rootView)
        rootController.view.backgroundColor = .clear
        let nav = VideoZoomNavigationController(rootViewController: rootController)
        nav.setNavigationBarHidden(true, animated: false)
        nav.delegate = context.coordinator
        context.coordinator.rootController = rootController
        context.coordinator.navigationController = nav
        context.coordinator.update(
            environment: context.environment,
            shouldPresent: shouldPresent,
            isLive: isLive,
            livePlayerID: livePlayerID
        )
        return nav
    }

    func updateUIViewController(_ nav: VideoZoomNavigationController, context: Context) {
        context.coordinator.rootController?.rootView = makeRootView(environment: context.environment)
        context.coordinator.update(
            environment: context.environment,
            shouldPresent: shouldPresent,
            isLive: isLive,
            livePlayerID: livePlayerID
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

    private weak var nowPlaying: NowPlayingStore?
    private let zoomSources: VideoZoomSourceRegistry
    private let namespace: Namespace.ID
    private var latestEnvironment = EnvironmentValues()
    private var desiredPresentation = false
    private var desiredIsLive = false
    private var desiredLivePlayerID: ObjectIdentifier?
    private var activeControllerIsLive = false
    private var activeLivePlayerID: ObjectIdentifier?
    private var interactionGeneration = 0

    init(nowPlaying: NowPlayingStore, zoomSources: VideoZoomSourceRegistry, namespace: Namespace.ID) {
        self.nowPlaying = nowPlaying
        self.zoomSources = zoomSources
        self.namespace = namespace
    }

    func handleHostDismantled() {
        guard hasActiveVideoSession else { return }
        hasActiveVideoSession = false
        activeVideoController = nil
        if let nowPlaying, !nowPlaying.isExpanded {
            nowPlaying.finishDismissal()
        }
    }

    func update(environment: EnvironmentValues, shouldPresent: Bool, isLive: Bool, livePlayerID: ObjectIdentifier?) {
        latestEnvironment = environment
        desiredPresentation = shouldPresent
        desiredIsLive = isLive
        desiredLivePlayerID = livePlayerID
        if let nav = navigationController {
            syncPresentationIfNeeded(in: nav)
        }
    }

    func syncPresentationIfNeeded(in nav: UINavigationController) {
        if desiredPresentation {
            if let existing = activeVideoController {
                let matchesContent = activeControllerIsLive == desiredIsLive
                    && (!desiredIsLive || activeLivePlayerID == desiredLivePlayerID)
                if matchesContent {
                    if nav.viewControllers.contains(where: { $0 === existing }) {
                        return
                    }
                    if !existing.hasCommittedDismissal,
                       nav.transitionCoordinator?.viewController(forKey: .from) === existing {
                        return
                    }
                }
            }
            // 对齐 NeoMusic：退出缩放已提交并在收尾（transitionCoordinator 未归零）时
            // 不阻塞新的 push，直接交由 UIKit 导航栈打断收尾并立即展开新页面。
            if nav.viewControllers.count == 1 {
                pushVideoPage(in: nav)
            } else if let root = rootController {
                pushVideoPage(in: nav, replacingStackRoot: root)
            }
        } else {
            if let top = nav.topViewController,
               top !== rootController,
               !top.isMovingFromParent {
                (top as? VideoZoomPageController)?.hasCommittedDismissal = true
                let animated = nav.viewIfLoaded?.window != nil
                nav.popToRootViewController(animated: animated)
                if nav.transitionCoordinator == nil {
                    scheduleRootSettlement(in: nav)
                }
            }
        }
    }

    private func pushVideoPage(in nav: UINavigationController, replacingStackRoot root: UIViewController? = nil) {
        guard let nowPlaying else { return }
        activeVideoController?.isSuperseded = true
        interactionGeneration += 1

        let dismissPolicy = VideoZoomDismissPolicy()
        let layoutActivity = VideoPageLayoutActivity()
        let isLive = desiredIsLive || nowPlaying.livePlayer != nil
        let content = makeVideoRootView(
            isLive: isLive,
            nowPlaying: nowPlaying,
            layoutActivity: layoutActivity,
            dismissPolicy: dismissPolicy,
            environment: latestEnvironment
        )

        let controller = VideoZoomPageController(
            rootView: content,
            dismissPolicy: dismissPolicy,
            layoutActivity: layoutActivity
        )
        controller.onDidAppear = { [weak self, weak controller, weak nowPlaying] in
            guard let self, let controller, self.activeVideoController === controller else { return }
            self.zoomSources.restoreAllSourceGeometries(reattachIfNeeded: true)
            nowPlaying?.videoPageDidAppear()
        }
        controller.onInteractivePopBegan = { [weak self, weak controller, weak nowPlaying] in
            guard let self, let controller, self.activeVideoController === controller else { return 0 }
            self.interactionGeneration += 1
            nowPlaying?.videoPageInteractionBegan()
            return self.interactionGeneration
        }
        controller.onInteractivePopCommitted = { [weak self, weak controller, weak nowPlaying] in
            guard let self, let controller, self.activeVideoController === controller else { return }
            nowPlaying?.dismissVideoPage()
        }
        controller.onInteractivePopEnded = { [weak self, weak controller, weak nowPlaying] generation, cancelled in
            // 若旧取消/退场动画收尾时已有更新一次手势或新 push 开始，不能覆盖新交互状态。
            guard let self, self.interactionGeneration == generation else { return }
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

        activeVideoController = controller
        activeControllerIsLive = isLive
        activeLivePlayerID = isLive ? nowPlaying.livePlayer.map(ObjectIdentifier.init) : nil
        hasActiveVideoSession = true
        // 必须始终以 `animated: true` 推入，UIKit 才会为 `.zoom` 安装交互式滑动/下拉退场手势；
        // 从画中画恢复时由 `resolveZoomSourceView` 返回全屏锚点，实现平滑淡入且保留完整手势。
        if let root {
            nav.setViewControllers([root, controller], animated: true)
        } else {
            nav.pushViewController(controller, animated: true)
        }
    }

    private func ensureMiniPlayerZoomAnchor() -> UIView? {
        guard let rootView = rootController?.view, let nowPlaying else { return nil }
        let safeTop = rootView.window?.safeAreaInsets.top ?? rootView.safeAreaInsets.top
        let safeBottom = rootView.window?.safeAreaInsets.bottom ?? rootView.safeAreaInsets.bottom
        let containerSize = rootView.window?.bounds.size ?? rootView.bounds.size
        let targetFrame = FloatingMiniPlayerLayout.frame(
            for: nowPlaying.miniPlayerPosition.corner,
            in: containerSize,
            safeAreaTop: safeTop,
            safeAreaBottom: safeBottom,
            aspectRatio: nowPlaying.miniPlayerAspectRatio,
            isCasting: nowPlaying.isCastingActive
        )
        if miniPlayerZoomAnchorView.superview !== rootView {
            miniPlayerZoomAnchorView.removeFromSuperview()
            rootView.addSubview(miniPlayerZoomAnchorView)
        }
        let converted = rootView.window.map { rootView.convert(targetFrame, from: $0) } ?? targetFrame
        miniPlayerZoomAnchorView.frame = converted
        return miniPlayerZoomAnchorView
    }

    private func resolveZoomSourceView(for controller: VideoZoomPageController?) -> UIView? {
        resolvedZoomSourceView(isEntering: controller?.isMovingToParent == true)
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
        isLive: Bool,
        nowPlaying: NowPlayingStore,
        layoutActivity: VideoPageLayoutActivity,
        dismissPolicy: VideoZoomDismissPolicy,
        environment: EnvironmentValues
    ) -> AnyView {
        let base = Group {
            if isLive, let player = nowPlaying.livePlayer {
                LiveRoomView(player: player, keepsPlaybackOnDismiss: true, onReturn: nowPlaying.dismissVideoPage)
            } else {
                VideoPage(layoutActivity: layoutActivity)
            }
        }
        .appTheme()
        .appTextSize()
        .environment(\.videoTransitionNamespace, namespace)
        .environment(\.videoZoomSources, zoomSources)
        .environment(\.videoZoomDismissPolicy, dismissPolicy)
        .modifier(VideoPageEnvironmentBridge(source: environment, nowPlaying: nowPlaying))
        return AnyView(base)
    }

    func navigationController(_ navigationController: UINavigationController,
                              willShow viewController: UIViewController,
                              animated: Bool) {
        if !navigationController.isNavigationBarHidden {
            navigationController.setNavigationBarHidden(true, animated: false)
        }
        guard viewController === rootController else { return }
        let activeTarget = nowPlaying.flatMap {
            zoomSources.registeredView(for: $0.activeTransitionSourceID)
                ?? zoomSources.registeredView(for: $0.transitionSourceID)
        }
        zoomSources.restoreAllSourceGeometries(excluding: activeTarget, reattachIfNeeded: false)
        navigationController.transitionCoordinator?.animate(alongsideTransition: nil) { [weak self] context in
            guard let self, !context.isCancelled else { return }
            self.zoomSources.restoreAllSourceGeometries(reattachIfNeeded: true)
        }
    }

    func navigationController(_ navigationController: UINavigationController,
                              didShow viewController: UIViewController,
                              animated: Bool) {
        if viewController === rootController,
           navigationController.topViewController === viewController,
           navigationController.transitionCoordinator == nil {
            zoomSources.restoreAllSourceGeometries(reattachIfNeeded: true)
        }
        guard viewController === rootController else { return }
        scheduleRootSettlement(in: navigationController)
    }

    private func scheduleRootSettlement(in navigationController: UINavigationController) {
        // 与 NeoMusic 一致：被中途打断的缩放转场可能在新交互启动后才回调 didShow，
        // 放到下一轮主线程事件核对当前真实栈顶后再结算。
        DispatchQueue.main.async { [weak self, weak navigationController] in
            guard let self, let navigationController, let root = self.rootController else { return }
            guard navigationController.topViewController === root else { return }
            if let destination = navigationController.transitionCoordinator?.viewController(forKey: .to),
               destination !== root {
                return
            }
            let hadVideo = self.hasActiveVideoSession
            self.hasActiveVideoSession = false
            self.activeVideoController = nil
            self.zoomSources.restoreAllSourceGeometries(reattachIfNeeded: true)
            if hadVideo {
                self.nowPlaying?.finishDismissal()
            }
            self.syncPresentationIfNeeded(in: navigationController)
        }
    }
}

/// 承载视频页 / 直播间的 UIKit 托管控制器：直接挂接只读触摸起点探针与交互生命周期。
final class VideoZoomPageController: UIHostingController<AnyView> {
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
        rootView: AnyView,
        dismissPolicy: VideoZoomDismissPolicy,
        layoutActivity: VideoPageLayoutActivity
    ) {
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
            if let self, !self.isSuperseded, !context.isCancelled, !self.hasCommittedDismissal {
                self.hasCommittedDismissal = true
                self.onInteractivePopCommitted?()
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
            .environment(\.videoPreparation, source.videoPreparation)
            .environment(\.videoFiltering, source.videoFiltering)
            .environment(\.hidesPortraitVideos, source.hidesPortraitVideos)
            .environment(\.playbackModePreferences, source.playbackModePreferences)
            .environment(\.commentEmoteStore, source.commentEmoteStore)
            .environment(\.imagePipeline, source.imagePipeline)
            .environment(\.imageViewerFileAccess, source.imageViewerFileAccess)
            .environment(\.imageViewerMediaClient, source.imageViewerMediaClient)
            .environment(\.appThemeColor, source.appThemeColor)
            .environment(\.tabContentOpacity, source.tabContentOpacity)
            .environment(\.isMinePresented, source.isMinePresented)
            .environment(\.openMine, source.openMine)
            .environment(\.mineTransitionNamespace, source.mineTransitionNamespace)
    }
}
