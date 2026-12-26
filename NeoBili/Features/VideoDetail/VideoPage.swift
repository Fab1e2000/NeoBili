import NeoBiliDomain
import SwiftUI
import UIKit

enum VideoPageAnimation {
    static let contentDuration: TimeInterval = 0.22
    static let height = Animation.smooth(duration: 0.35)
}

/// 全屏的视频页。
///
/// 视频、详情、评论和滚动状态由 NowPlayingStore 管理。
/// 退出转场结束后，按缩略播放器设置继续或结束播放。
struct VideoPage: View {
    @Environment(\.appThemeFillColor) private var themeFillColor
    @Environment(\.applicationStores) var stores
    @Environment(NowPlayingStore.self) var store
    /// 点赞、投币这些操作都要求登录，按钮点下去时据此决定是执行还是提示登录。
    @Environment(AccountStore.self) var account
    @Environment(ActionFeedback.self) var feedback
    @Environment(\.castSession) private var castSession
    @Environment(\.hidesPortraitVideos) private var hidesPortraitVideos
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.searchTabNavigation) private var searchTabNavigation

    /// 横屏全屏仍以实际方向为准；竖屏全屏不旋转，单独记录它的显示意图。
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var isPortraitFullScreen = false
    @State private var orientationOwner = UUID()
    @State private var requestsFullscreenOrientation = false
    @State private var controlsSafeArea = EdgeInsets()
    @State private var controlsVisibility = VideoControlsVisibilityBox()
    @State var commentTimeJump = EnvironmentAction<Double> { _ in }
    @State private var commentAuthor = EnvironmentAction<CommentMember> { _ in }

    /// 收起状态下标题最多显示几行。展开后标题不再截断，简介正文也跟着铺开。

    let offlineCache: OfflineCacheStore

    private let layerID: UUID?
    private let layoutActivity: VideoPageLayoutActivity?

    init(layerID: UUID? = nil, offlineCache: OfflineCacheStore = .shared, layoutActivity: VideoPageLayoutActivity? = nil) {
        self.layerID = layerID
        self.offlineCache = offlineCache
        self.layoutActivity = layoutActivity
    }

    var isActiveLayer: Bool {
        guard let layerID else { return true }
        return store.activeLayerID == layerID
    }

    private var suspendedSnapshot: NowPlayingStore.SuspendedVideoLayer? {
        guard let layerID, !isActiveLayer else { return nil }
        return store.suspendedLayer(for: layerID)
    }

    var viewModel: VideoDetailViewModel? {
        isActiveLayer ? store.presentedDetailModel : suspendedSnapshot?.detailViewModel
    }

    var pageRoute: VideoDetailRoute? {
        isActiveLayer ? store.route : suspendedSnapshot?.route
    }

    private var pagePlayer: PlayerViewModel? {
        isActiveLayer ? store.player : nil
    }

    var pageOffline: OfflinePlaybackDescriptor? {
        isActiveLayer ? store.offline : nil
    }

    var pageCommentsModel: CommentsViewModel? {
        isActiveLayer ? store.commentsViewModel : suspendedSnapshot?.commentsViewModel
    }

    var pageCommentScrollBox: CommentScrollBox {
        isActiveLayer ? store.commentScrollBox : (suspendedSnapshot?.commentScrollBox ?? store.commentScrollBox)
    }

    var pageSection: VideoPageSection {
        isActiveLayer ? store.section : (suspendedSnapshot?.section ?? .description)
    }

    var pageIsDescriptionExpanded: Bool {
        isActiveLayer ? store.isDescriptionExpanded : (suspendedSnapshot?.isDescriptionExpanded ?? false)
    }

    var pageDescriptionScroll: VideoDescriptionScrollState {
        isActiveLayer ? store.descriptionScroll : (suspendedSnapshot?.descriptionScroll ?? store.descriptionScroll)
    }

    var pageAwaitsEntrance: Bool {
        isActiveLayer ? store.awaitsPageEntrance : false
    }

    private var pageIsReplacingVideo: Bool {
        isActiveLayer ? store.isReplacingVideo : false
    }

    private var pageHoldsReplacementLayout: Bool {
        isActiveLayer ? store.holdsReplacementLayout : false
    }

    var pageActiveCid: Int? {
        isActiveLayer ? store.activeCid : suspendedSnapshot?.selectedCid
    }

    private var pageIsWaitingForPlayback: Bool {
        isActiveLayer ? store.isWaitingForPlayback : false
    }

    var isFullScreen: Bool { isPortraitFullScreen || verticalSizeClass == .compact }
    private var isPortraitVideo: Bool { VideoFullscreenOrientation.preferred(for: inlineAspectRatio) == .portrait }
    private var isCastingCurrentVideo: Bool {
        guard let player = pagePlayer else { return false }
        let mediaID = player.castMediaID
        return castSession?.isCasting(mediaID: mediaID) == true
    }

    /// 首帧前以及重取播放地址期间属于加载，不能套用暂停后的隐藏／染色行为；
    /// 投屏期间按播放态约束：横屏视频保持固定展开，竖屏视频最多收缩至默认横视频尺寸，绝不收进标题栏。
    private var collapsePhase: InlineVideoPlaybackPhase {
        guard isActiveLayer else { return .loading }
        if isCastingCurrentVideo { return .playing }
        return store.dismissalPlaybackPhase ?? InlineVideoPlaybackPhase(
            isPlaying: store.player?.isPlaying == true,
            hasRenderedFirstFrame: store.player?.hasRenderedFirstFrame == true,
            isLoading: store.player?.isLoading ?? true,
            isAwaitingPlaybackStart: store.player?.isAwaitingPlaybackStart == true
        )
    }

    /// 方向请求完成前忽略重复全屏点击，避免旋转中途反向切换。
    @State private var transitioningFullscreen = false
    @State private var lastFullScreenToggle = Date.distantPast
    private static let fullScreenToggleCooldown: TimeInterval = 0.6

    /// 简介区左右留白。tag 那一行要用同样的值才能和正文对齐。
    static let contentInset: CGFloat = 16

    @State private var layoutOwner: UUID?
    @State private var collapseLayout = InlineVideoCollapseLayout(expandedHeight: 0, standardHeight: 0, allowsCompact: false)
    /// 同一段滚动距离先缩小竖屏画面，暂停后才继续将画面收进 56pt 标题栏。
    /// 放在独立观察盒子里：滚动逐帧只失效依赖它的子视图，不重建整页。
    @State private var collapseMotion = VideoCollapseMotion()
    @State private var sectionBarHeight: CGFloat = 48
    @State private var detailErrorHeight: CGFloat = 0
    /// 内容区顶部的圆角半径（连续曲率），与全局大圆角规格一致。
    private let contentCornerRadius: CGFloat = AppLayout.largeCornerRadius
    /// 合集、分P 面板以「要展示的内容」作为弹出条件：点击时一次性取好，
    /// 面板第一次弹出也不会读到空数据。见 `VideoPickerPresentation`。
    @State var sheet: VideoPickerPresentation<SheetContent>?
    @State var isShowingDanmakuComposer = false
    @State var isShowingFullScreenDanmakuInput = false
    /// 发弹幕面板的草稿和位置：没发出去就关掉时保留。
    @State var danmakuDraft = ""
    @State var danmakuMode = DanmakuMode.scroll
    /// 打开面板前视频在播放，关闭后恢复。
    @State var resumesAfterDanmaku = false
    /// 头像点开的 UP 主空间页。视频页本身是 fullScreenCover，不在任何
    /// 导航栈里，所以自己带一个栈来推空间页。
    @State private var spacePath = NavigationPath()

    var body: some View {
        NavigationStack(path: $spacePath) {
            withSheets(videoPageRoot)
                .environment(\.openCommentAuthor, commentAuthor)
                // 视频页自己不显示导航栏；推入 UP 主空间页后由那一页显示。
                .toolbarVisibility(.hidden, for: .navigationBar)
                .navigationDestination(for: FollowedUp.self) { up in
                    SpaceView(up: up)
                }
                .navigationDestination(for: VideoTagSearchRoute.self) { route in
                    VideoTagSearchPage(keyword: route.keyword)
                }
        }
        .task { if pageOffline != nil { offlineCache.connect() } }
        .onAppear {
            installCommentTimeJump()
            if let session = castSession {
                session.onPlaybackEnded = { [store, weak session] mediaID in
                    guard let session else { return }
                    store.handleCastPlaybackEnded(mediaID: mediaID, castSession: session)
                }
            }
            commentAuthor.setHandler { member in
                guard let mid = member.mid else { return }
                pushSpace(FollowedUp(mid: mid, uname: member.uname, face: member.avatar, hasUpdate: false))
            }
        }
        .onChange(of: spacePath.isEmpty) { wasEmpty, isEmpty in
            if !isEmpty {
                endFullScreenOrientation()
            }
            guard let layerID else { return }
            store.setLayerHasSubpage(layerID, hasSubpage: !isEmpty)
            if !wasEmpty, isEmpty {
                store.restoreSuspendedLayerIfNeeded(layerID)
            }
        }
        .onDisappear {
            // 播放画面由 cover 的 onDismiss 在原生缩小动画完成后交给小窗。
            if isActiveLayer || isFullScreen {
                endFullScreenOrientation()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            guard isActiveLayer else { return }
            if phase != .active { store.player?.savePlaybackProgress() }
        }
    }

    /// 评论与简介里的时间链接跳到对应进度。只用到全局的 store 和提示浮层，页面出现时装一次即可。
    private func installCommentTimeJump() {
        commentTimeJump.setHandler { [weak store] seconds in
            guard let store else { return }
            jumpToPlaybackTime(seconds, store: store)
        }
    }

    private func jumpToPlaybackTime(_ seconds: Double, store: NowPlayingStore) {
        guard let player = store.player, player.hasRenderedFirstFrame,
              !player.isLoading, player.duration.isFinite, player.duration > 0 else {
            feedback.show(String(localized: "视频尚未准备好，请稍后重试"))
            return
        }
        guard seconds.isFinite, seconds >= 0, seconds <= player.duration else {
            feedback.show(String(localized: "该时间点超出当前视频时长"))
            return
        }
        Task {
            guard store.player === player else { return }
            await player.seek(to: seconds)
        }
    }

    /// 视频页的完整内容：播放区、选项栏、简介与评论。
    private var videoPageRoot: some View {
        let pages = sectionPages
        return GeometryReader { geometry in
            // 竖屏播放区从顶部安全区下沿开始，避免画面进入屏幕圆角。
            // 把安全区还原为整屏尺寸，竖屏高度上限不会在进出全屏时因安全区变化而跳动。
            let layoutSize = CGSize(
                width: geometry.size.width + geometry.safeAreaInsets.leading + geometry.safeAreaInsets.trailing,
                height: geometry.size.height + geometry.safeAreaInsets.top + geometry.safeAreaInsets.bottom
            )
            let fullHeight = Self.inlineVideoHeight(
                for: layoutSize,
                aspectRatio: inlineAspectRatio,
                hidesPortraitVideos: hidesPortraitVideos
            )
            let standardHeight = Self.inlineVideoHeight(for: layoutSize)
            let allowsCompact = InlineVideoLayout.allowsCompact(expandedHeight: fullHeight, standardHeight: standardHeight)
            let allowsLoadingCompact = isPortraitVideo && allowsCompact
            let target = InlineVideoCollapseLayout(expandedHeight: fullHeight, standardHeight: standardHeight,
                                                   allowsCompact: allowsCompact,
                                                   allowsLoadingCompact: allowsLoadingCompact)
            let owner = pageDescriptionScroll.id
            let holdsLayout = pageHoldsReplacementLayout
            // 内容身份随换片立即变化。布局身份等画幅就绪才接手，届时与展开一起插值。
            let nextOwner = holdsLayout ? layoutOwner : owner
            let change = VideoLayoutChange(owner: nextOwner, ratio: inlineAspectRatio)
            let hasDetailError = pagePlayer != nil && viewModel?.errorMessage != nil
            VideoCollapseShell(
                collapseMotion: collapseMotion,
                target: target,
                previousLayout: collapseLayout,
                standardHeight: standardHeight,
                allowsCompact: allowsCompact,
                allowsLoadingCompact: allowsLoadingCompact,
                phase: collapsePhase,
                holdsLayout: holdsLayout,
                resets: nextOwner != layoutOwner,
                change: change,
                owner: owner,
                layoutAnimation: layoutAnimation,
                isFullScreen: isFullScreen,
                geometrySize: geometry.size,
                safeAreaInsets: geometry.safeAreaInsets,
                store: store,
                selectedSection: pageSection,
                awaitsPageEntrance: pageAwaitsEntrance,
                player: pagePlayer,
                themeFillColor: themeFillColor,
                contentCornerRadius: contentCornerRadius,
                showsSectionBar: showsSectionBar,
                sectionBarHeight: sectionBarHeight,
                detailErrorHeight: detailErrorHeight,
                hasDetailError: hasDetailError,
                canInteractWithVideoCollapse: canInteractWithVideoCollapse,
                spacePathEmpty: spacePath.isEmpty,
                transitioningFullscreen: transitioningFullscreen,
                contentFade: contentFade,
                onExpand: {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        collapseMotion.distance = 0
                        pagePlayer?.play()
                    }
                },
                video: videoArea(expandedHeight: fullHeight),
                detailError: detailErrorBanner,
                sectionBar: sectionBarView,
                pages: pages
            )
            .onChange(of: nextOwner, initial: true) { _, owner in
                if layoutOwner != owner { collapseMotion.distance = 0 }
                layoutOwner = owner
            }
            .onChange(of: target, initial: true) { _, layout in
                guard !isFullScreen else { return }
                if !holdsLayout, nextOwner == layoutOwner {
                    collapseMotion.distance = layout.rebasedDistance(collapseMotion.distance, from: collapseLayout, for: collapsePhase)
                }
                collapseLayout = layout
            }
        }
        // 顶部导航栏隐藏后，状态栏安全区会露出最外层背景。设为黑色后，它会和视频画面连成一体。
        .background(Color.black.ignoresSafeArea(edges: .top))
        // 竖屏保留底部安全区，评论输入栏位于 Home 指示条和屏幕圆角上方。
        .ignoresSafeArea(isFullScreen ? .all : [], edges: .all)
        .statusBarHidden(isFullScreen)
        .background {
            PlayerSafeAreaReader { controlsSafeArea = $0 }
                .allowsHitTesting(false)
        }
        .task(id: lastFullScreenToggle) {
            guard transitioningFullscreen else { return }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.15)) { transitioningFullscreen = false }
        }
        .onChange(of: store.descriptionScroll.id) {
            guard isActiveLayer else { return }
            controlsVisibility.isVisible = false
            if !spacePath.isEmpty, !store.lastVideoChangeWasAutomatic { spacePath = NavigationPath() }
            // 切到未知画幅的新视频时（holdsReplacementLayout == true），平滑展开上一条视频的折叠态，
            // 避免等待画幅期间顶部卡在折叠状态；已知画幅时由 VideoCollapseShell 单一事务统一动画展开。
            if store.holdsReplacementLayout, collapseMotion.distance > 0 {
                withAnimation(reduceMotion ? nil : VideoPageAnimation.height) {
                    collapseMotion.distance = 0
                }
            }
        }
        .onChange(of: store.activeCid) { old, _ in
            guard isActiveLayer else { return }
            if old != nil, !store.holdsReplacementLayout { collapseMotion.distance = 0; controlsVisibility.isVisible = false }
        }
        .onChange(of: collapsePhase) { _, phase in
            guard isActiveLayer, !store.holdsReplacementLayout else { return }
            if phase == .loading {
                // 换源／重试时立即恢复完整画面，不能残留暂停时的粉色栏。
                clampVideoCollapse()
            } else {
                withAnimation(.easeInOut(duration: 0.2)) {
                    collapseMotion.distance = collapseLayout.distanceAfterPlaybackChange(collapseMotion.distance, to: phase)
                }
            }
        }
        .onChange(of: isCastingCurrentVideo) { _, casting in
            guard isActiveLayer else { return }
            if casting {
                withAnimation(.easeInOut(duration: 0.2)) {
                    collapseMotion.distance = collapseLayout.constrainedDistance(collapseMotion.distance, for: .playing)
                }
            }
        }
        .onChange(of: inlineAspectRatio) {
            guard isActiveLayer else { return }
            updateFullScreenOrientation()
        }
        .onChange(of: verticalSizeClass) { _, sizeClass in
            if sizeClass == .compact, !isPortraitVideo { isPortraitFullScreen = false }
        }
        // 评论里的配图点开看大图。视频页本身就是 fullScreenCover，
        // 查看器挂在它内部而不是根视图上。
        .imageViewerHost()
        // 操作结果统一交给那个非模态浮层。用 alert 的话，视频页本身是
        // fullScreenCover，弹窗会和它抢 present，页面会被弹走。
        .onChange(of: viewModel?.actionMessage) { _, message in
            guard isActiveLayer, let message else { return }
            feedback.show(message)
            viewModel?.actionMessage = nil
        }
        // 视频页盖在根视图上面，根视图那层浮层在它下面看不见，得自己再挂一层。
        .actionFeedbackOverlay()
    }

    private var layoutAnimation: Animation? {
        guard isActiveLayer, !reduceMotion, !isFullScreen, !requestsFullscreenOrientation, !pageAwaitsEntrance,
              !store.isVideoPageInteractionInProgress, !store.isVideoPageDismissalInProgress,
              spacePath.isEmpty, layoutActivity?.permitsAnimation != false else { return nil }
        return VideoPageAnimation.height
    }

    @ViewBuilder
    private var detailErrorBanner: some View {
        if pagePlayer != nil, let message = viewModel?.errorMessage {
            InlineLoadFailure(title: "视频详情加载失败", message: message, onRetry: store.retryDetail)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { detailErrorHeight = $0 }
        }
    }

    private var showsSectionBar: Bool {
        pageOffline == nil
    }

    @ViewBuilder
    private var sectionBarView: some View {
        if showsSectionBar {
            let commentsModel = pageCommentsModel
            let displayedSort = commentsModel?.pendingSort ?? commentsModel?.sort ?? .hot
            let isSorting = commentsModel?.pendingSort != nil && commentsModel?.pendingSort != commentsModel?.sort
            let resolvedCommentCount = commentsModel?.displayCount
                ?? viewModel?.detail?.stat.reply
                ?? pageRoute?.replyCount
                ?? 0
            VideoSectionBar(
                selection: Binding(get: { pageSection }, set: { if isActiveLayer { store.section = $0 } }),
                commentCount: resolvedCommentCount,
                showsComments: true,
                showsDanmaku: pageOffline == nil,
                commentSort: displayedSort,
                isSortingComments: isSorting,
                onSelectCommentSort: commentsModel.map { model in
                    { sort in
                        Task { await model.changeSort(to: sort) }
                    }
                },
                onSendDanmaku: sendDanmakuAction
            )
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { sectionBarHeight = $0 }
        }
    }

    private var onlinePosterUpgradeURL: URL? {
        guard !pageAwaitsEntrance, pageOffline == nil else { return nil }
        return viewModel?.detail?.secureCoverURL ?? pageRoute?.secureCoverURL
    }

    @ViewBuilder
    private func videoArea(expandedHeight: CGFloat) -> some View {
        if let player = pagePlayer {
            InlineVideoPlayer(
                viewModel: player,
                controlsVisible: Binding(
                    get: { controlsVisibility.isVisible },
                    set: { controlsVisibility.isVisible = $0 }
                ),
                coverURL: pageOffline?.coverURL ?? pageRoute?.secureCoverURL ?? viewModel?.detail?.secureCoverURL,
                posterUpgradeURL: onlinePosterUpgradeURL,
                isReplacement: pageIsReplacingVideo,
                isFullScreen: isFullScreen,
                onToggleFullScreen: toggleFullScreen,
                transitioningFullscreen: transitioningFullscreen,
                onSendDanmaku: sendDanmakuAction,
                onToggleCompact: compactVideoAction,
                expandedSurfaceHeight: expandedHeight,
                collapseMotion: collapseMotion,
                controlsSafeAreaInsets: isFullScreen ? controlsSafeArea : EdgeInsets(),
                onDismiss: store.goBack,
                videoTitle: viewModel?.detail?.title ?? pageRoute?.title ?? "",
                videoSubtitle: viewModel?.detail?.owner.name ?? pageRoute?.artist ?? "",
                shareURL: onlineShareURL,
                onCache: onlineCacheAction,
                hasEpisodes: !pageAwaitsEntrance && store.hasCurrentEpisodes,
                leadingReturnEdgeWidth: spacePath.isEmpty && !isFullScreen ? VideoZoomDismissPolicy.defaultLeadingReturnWidth : 0
            )
        } else {
            // 等待详情、挂起在栈底或等待用户点播放时都保留列表封面。
            ZStack {
                Color.black

                let coverURL = pageRoute?.secureCoverURL ?? viewModel?.detail?.secureCoverURL
                if coverURL != nil || pageIsReplacingVideo {
                    VideoPlaybackPoster(url: coverURL, upgradeURL: onlinePosterUpgradeURL,
                                        isReplacement: pageIsReplacingVideo)
                        .aspectRatio(contentMode: .fit)
                }

                if isActiveLayer, let message = viewModel?.errorMessage {
                    ContentUnavailableView {
                        Label("视频详情加载失败", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("重试", systemImage: "arrow.clockwise", action: store.retryDetail)
                            .secondaryActionGlassStyle()
                    }
                }
                if isActiveLayer, viewModel?.errorMessage == nil {
                    VideoPlaceholderControlsTapLayer(
                        visibility: controlsVisibility,
                        isWaitingForPlayback: pageIsWaitingForPlayback
                    )
                }
            }
            .overlay {
                if isActiveLayer {
                    VideoPlaceholderChromeOverlay(
                        visibility: controlsVisibility,
                        isWaitingForPlayback: pageIsWaitingForPlayback,
                        hasError: viewModel?.errorMessage != nil,
                        title: viewModel?.detail?.title ?? pageRoute?.title ?? "",
                        subtitle: viewModel?.detail?.owner.name ?? pageRoute?.artist ?? "",
                        isFullScreen: isFullScreen,
                        isCompact: collapseMotion.isCompact,
                        safeAreaInsets: isFullScreen ? controlsSafeArea : EdgeInsets(),
                        bvid: pageRoute?.bvid,
                        onBack: { if isFullScreen { toggleFullScreen() } else { store.goBack() } },
                        onTogglePlayback: store.requestPlayback,
                        onToggleFullScreen: toggleFullScreen,
                        onToggleCompact: compactVideoAction
                    )
                }
            }
        }
    }

    func canConsumeVideoScroll(_ distance: CGFloat) -> Bool {
        guard canInteractWithVideoCollapse else { return false }
        return distance < 0 ? collapseMotion.distance > 0
            : collapseMotion.distance < collapseLayout.maximumDistance(for: collapsePhase)
    }

    private var canInteractWithVideoCollapse: Bool {
        isActiveLayer && store.isExpanded && !store.isVideoPageInteractionInProgress
            && spacePath.isEmpty && !isFullScreen && pageRoute != nil
            && pagePlayer?.errorMessage == nil && viewModel?.errorMessage == nil
    }

    func consumeVideoScroll(_ distance: CGFloat) -> CGFloat {
        guard canConsumeVideoScroll(distance) else { return 0 }
        let old = collapseMotion.distance
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            let limit = collapseLayout.maximumDistance(for: collapsePhase)
            // 加载中的新视频可能暂时保留暂停标题栏。拖动时仍只消费手指移动的距离。
            let maximum = store.holdsReplacementLayout ? max(limit, old) : limit
            collapseMotion.distance = min(max(0, old + distance), maximum)
        }
        return collapseMotion.distance - old
    }

    private func clampVideoCollapse() {
        collapseMotion.distance = collapseLayout.constrainedDistance(collapseMotion.distance, for: collapsePhase)
    }

    private func toggleCompactVideo() {
        guard canInteractWithVideoCollapse else { return }
        withAnimation(.easeInOut(duration: 0.25)) {
            collapseMotion.distance = collapseMotion.distance > 0 ? 0 : collapseLayout.compactTravel
        }
    }

    private var compactVideoAction: (() -> Void)? {
        guard canInteractWithVideoCollapse,
              collapsePhase != .loading || collapseLayout.allowsLoadingCompact,
              collapseLayout.compactTravel > 0 else { return nil }
        return { toggleCompactVideo() }
    }

    /// 播放内核给出的实际画幅优先；首帧前用当前分P尺寸，避免切到竖屏P仍显示横屏画幅。
    private var inlineAspectRatio: Double? {
        isActiveLayer ? store.inlineAspectRatio : suspendedSnapshot?.inlineAspectRatio
    }

    static func inlineVideoHeight(
        for size: CGSize,
        aspectRatio: Double? = nil,
        hidesPortraitVideos: Bool = false
    ) -> CGFloat {
        InlineVideoLayout.height(for: size, aspectRatio: aspectRatio, hidesPortraitVideos: hidesPortraitVideos)
    }

    private func toggleFullScreen() {
        let now = Date()
        guard now.timeIntervalSince(lastFullScreenToggle) > Self.fullScreenToggleCooldown else { return }
        if !reduceMotion {
            withAnimation(.easeOut(duration: 0.12)) { transitioningFullscreen = true }
        }
        lastFullScreenToggle = now

        if isFullScreen || requestsFullscreenOrientation {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { endFullScreenOrientation() }
        } else {
            requestsFullscreenOrientation = true
            if isPortraitVideo {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { isPortraitFullScreen = true }
            }
            OrientationController.setPlaybackOrientation(isPortraitVideo ? .portrait : .landscape, owner: orientationOwner)
        }
    }

    /// 推入 UP 主空间或标签搜索页前必须先释放横屏方向锁，避免子页面被困在横屏。
    func pushSpace(_ up: FollowedUp) {
        endFullScreenOrientation()
        spacePath.append(up)
    }

    func openTagSearch(_ keyword: String) {
        endFullScreenOrientation()
        if let searchTabNavigation {
            searchTabNavigation.search(keyword)
        } else {
            spacePath.append(VideoTagSearchRoute(keyword: keyword))
        }
    }

    private func endFullScreenOrientation() {
        // Aspect-ratio updates may arrive before UIKit finishes the return to portrait.
        requestsFullscreenOrientation = false
        isPortraitFullScreen = false
        OrientationController.endPlaybackOrientation(owner: orientationOwner)
    }

    /// 播放内核补齐旋转元数据或切换分P后，让全屏方向跟随当前画幅。
    private func updateFullScreenOrientation() {
        guard requestsFullscreenOrientation, let ratio = inlineAspectRatio, ratio.isFinite, ratio > 0 else { return }
        if isPortraitVideo {
            guard !isPortraitFullScreen else { return }
            isPortraitFullScreen = true
            OrientationController.setPlaybackOrientation(.portrait, owner: orientationOwner)
        } else {
            // 等实际横屏后再清除竖屏全屏标记，方向请求失败时仍保留完整播放器。
            OrientationController.setPlaybackOrientation(.landscape, owner: orientationOwner)
        }
    }
}

#Preview {
    VideoPage()
        .environment(NowPlayingStore())
        .environment(AccountStore())
        .environment(ActionFeedback())
}
