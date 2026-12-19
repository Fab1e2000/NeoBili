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
    @Environment(\.applicationStores) private var stores
    @Environment(NowPlayingStore.self) private var store
    /// 点赞、投币这些操作都要求登录，按钮点下去时据此决定是执行还是提示登录。
    @Environment(AccountStore.self) private var account
    @Environment(ActionFeedback.self) private var feedback
    @Environment(\.castSession) private var castSession
    @Environment(\.hidesPortraitVideos) private var hidesPortraitVideos
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.searchTabNavigation) private var searchTabNavigation

    /// 横屏全屏仍以实际方向为准；竖屏全屏不旋转，单独记录它的显示意图。
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var isPortraitFullScreen = false
    @State private var orientationOwner = UUID()
    @State private var requestsFullscreenOrientation = false
    @State private var controlsSafeArea = EdgeInsets()
    @State private var controlsVisibility = VideoControlsVisibilityBox()
    @State private var commentTimeJump = EnvironmentAction<Double> { _ in }
    @State private var commentAuthor = EnvironmentAction<CommentMember> { _ in }

    /// 收起状态下标题最多显示几行。展开后标题不再截断，简介正文也跟着铺开。

    private let offlineCache: OfflineCacheStore

    private let layerID: UUID?
    private let layoutActivity: VideoPageLayoutActivity?

    init(layerID: UUID? = nil, offlineCache: OfflineCacheStore = .shared, layoutActivity: VideoPageLayoutActivity? = nil) {
        self.layerID = layerID
        self.offlineCache = offlineCache
        self.layoutActivity = layoutActivity
    }

    private var isActiveLayer: Bool {
        guard let layerID else { return true }
        return store.activeLayerID == layerID
    }

    private var suspendedSnapshot: NowPlayingStore.SuspendedVideoLayer? {
        guard let layerID, !isActiveLayer else { return nil }
        return store.suspendedLayer(for: layerID)
    }

    private var viewModel: VideoDetailViewModel? {
        isActiveLayer ? store.presentedDetailModel : suspendedSnapshot?.detailViewModel
    }

    private var pageRoute: VideoDetailRoute? {
        isActiveLayer ? store.route : suspendedSnapshot?.route
    }

    private var pagePlayer: PlayerViewModel? {
        isActiveLayer ? store.player : nil
    }

    private var pageOffline: OfflinePlaybackDescriptor? {
        isActiveLayer ? store.offline : nil
    }

    private var pageCommentsModel: CommentsViewModel? {
        isActiveLayer ? store.commentsViewModel : suspendedSnapshot?.commentsViewModel
    }

    private var pageCommentScrollBox: CommentScrollBox {
        isActiveLayer ? store.commentScrollBox : (suspendedSnapshot?.commentScrollBox ?? store.commentScrollBox)
    }

    private var pageSection: VideoPageSection {
        isActiveLayer ? store.section : (suspendedSnapshot?.section ?? .description)
    }

    private var pageIsDescriptionExpanded: Bool {
        isActiveLayer ? store.isDescriptionExpanded : (suspendedSnapshot?.isDescriptionExpanded ?? false)
    }

    private var pageDescriptionScroll: VideoDescriptionScrollState {
        isActiveLayer ? store.descriptionScroll : (suspendedSnapshot?.descriptionScroll ?? store.descriptionScroll)
    }

    private var pageAwaitsEntrance: Bool {
        isActiveLayer ? store.awaitsPageEntrance : false
    }

    private var pageIsReplacingVideo: Bool {
        isActiveLayer ? store.isReplacingVideo : false
    }

    private var pageHoldsReplacementLayout: Bool {
        isActiveLayer ? store.holdsReplacementLayout : false
    }

    private var pageActiveCid: Int? {
        isActiveLayer ? store.activeCid : suspendedSnapshot?.selectedCid
    }

    private var pageIsWaitingForPlayback: Bool {
        isActiveLayer ? store.isWaitingForPlayback : false
    }

    private var isFullScreen: Bool { isPortraitFullScreen || verticalSizeClass == .compact }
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
            isLoading: store.player?.isLoading ?? true
        )
    }

    /// 方向请求完成前忽略重复全屏点击，避免旋转中途反向切换。
    @State private var transitioningFullscreen = false
    @State private var lastFullScreenToggle = Date.distantPast
    private static let fullScreenToggleCooldown: TimeInterval = 0.6

    /// 简介区左右留白。tag 那一行要用同样的值才能和正文对齐。
    private static let contentInset: CGFloat = 16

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
    private enum SheetContent {
        case download(VideoDetailRoute)
        case season(UgcSeason)
        case offlineParts([OfflineCacheEntry])
        case parts(VideoPartsPickerContent)
        case favoriteFolders(ownerMid: Int, videoAid: Int)
    }
    @State private var sheet: VideoPickerPresentation<SheetContent>?
    @State private var isShowingDanmakuComposer = false
    @State private var isShowingFullScreenDanmakuInput = false
    /// 发弹幕面板的草稿和位置：没发出去就关掉时保留。
    @State private var danmakuDraft = ""
    @State private var danmakuMode = DanmakuMode.scroll
    /// 打开面板前视频在播放，关闭后恢复。
    @State private var resumesAfterDanmaku = false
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
            commentAuthor.setHandler { [path = $spacePath] member in
                guard let mid = member.mid else { return }
                path.wrappedValue.append(FollowedUp(mid: mid, uname: member.uname, face: member.avatar, hasUpdate: false))
            }
        }
        .onChange(of: spacePath.isEmpty) { wasEmpty, isEmpty in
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

    /// 视频页上弹出的面板：合集、分 P、发弹幕、收藏夹。单独拆出来以减轻主体的类型推断负担。
    private func withSheets<Content: View>(_ content: Content) -> some View {
        content
        .modifier(DanmakuComposerPresentation(
            isPresented: $isShowingDanmakuComposer,
            isFullScreenInputPresented: $isShowingFullScreenDanmakuInput,
            isFullScreen: isFullScreen,
            draft: $danmakuDraft, mode: $danmakuMode,
            send: sendDanmaku,
            onDismiss: {
                if resumesAfterDanmaku { store.player?.play() }
                resumesAfterDanmaku = false
            }
        ))
        .sheet(item: $sheet) { item in
            sheetView(item.content).appTextSize()
        }
    }

    @ViewBuilder
    private func sheetView(_ content: SheetContent) -> some View {
        switch content {
        case .download(let route):
            OfflineDownloadSheet(bvid: route.bvid, cid: route.cid)
        case .season(let season):
            UgcSeasonPlaybackSheet(season: season)
        case .offlineParts(let entries):
            OfflinePartsPlaybackSheet(entries: entries, cache: offlineCache)
        case .parts(let picker):
            VideoPartsPlaybackSheet(parts: picker.parts, coverURL: picker.coverURL)
        case .favoriteFolders(let mid, let aid):
            FavoriteFolderSheet(ownerMid: mid, videoAid: aid) { add, remove, willBeFavorited in
                Task {
                    guard viewModel?.detail?.aid == aid else { return }
                    await viewModel?.updateFavorites(
                        add: add,
                        remove: remove,
                        willBeFavorited: willBeFavorited,
                        isLoggedIn: account.isLoggedIn
                    )
                }
            }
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
            let target = InlineVideoCollapseLayout(expandedHeight: fullHeight, standardHeight: standardHeight,
                                                   allowsCompact: allowsCompact)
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
            // 切到新视频时，如果上一条视频正收起在粉色标题栏或半折叠态，立刻平滑展开，
            // 避免等待未知画幅期间顶部卡死在折叠状态。
            if collapseMotion.distance > 0 {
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

    private func canConsumeVideoScroll(_ distance: CGFloat) -> Bool {
        guard canInteractWithVideoCollapse else { return false }
        return distance < 0 ? collapseMotion.distance > 0
            : collapseMotion.distance < collapseLayout.maximumDistance(for: collapsePhase)
    }

    private var canInteractWithVideoCollapse: Bool {
        isActiveLayer && store.isExpanded && !store.isVideoPageInteractionInProgress
            && spacePath.isEmpty && !isFullScreen && pageRoute != nil
            && pagePlayer?.errorMessage == nil && viewModel?.errorMessage == nil
    }

    private func consumeVideoScroll(_ distance: CGFloat) -> CGFloat {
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
        guard canInteractWithVideoCollapse, collapseLayout.compactTravel > 0 else { return nil }
        return { toggleCompactVideo() }
    }

    /// 简介和评论使用原生横向 ScrollView 分页，与选项栏共享选中状态。
    /// 容器不预留页码指示器区域，纵向滚动仍由各自列表持有。
    private var sectionPages: some View {
        let selection = Binding(get: { pageSection }, set: { if isActiveLayer { store.section = $0 } })
        return VideoSectionPager(selection: selection, showsComments: pageOffline == nil,
            description: descriptionSection.environment(\.commentTimeJump, commentTimeJump),
            comments: VisibleCommentsPage(selected: pageSection == .comments,
                                          entranceComplete: !pageAwaitsEntrance) {
                commentsSection
            })
    }

    private var contentFade: Animation? { reduceMotion ? nil : .easeInOut(duration: VideoPageAnimation.contentDuration) }

    private var commentsSection: some View {
        let model = pageCommentsModel
        let modelIdentity = model.map(ObjectIdentifier.init)
        let scrollBox = pageCommentScrollBox
        return ZStack {
            if let model {
                CommentsView(viewModel: model,
                             initialOffset: scrollBox.offset,
                             onOffsetChanged: { [box = scrollBox] in box.offset = $0 },
                             collapseConsume: consumeVideoScroll, canCollapse: canConsumeVideoScroll)
                    .environment(\.commentTimeJump, commentTimeJump)
                    .id(ObjectIdentifier(model))
                    .transition(.opacity)
            } else {
                VideoCommentsLoadingView(consume: consumeVideoScroll, canConsume: canConsumeVideoScroll)
                    .transition(.opacity)
            }
        }
        .animation(contentFade, value: modelIdentity)
    }

    private var isDescriptionReady: Bool {
        if pageOffline != nil { return true }
        return viewModel?.detail != nil && viewModel?.isPresentationReady == true
    }

    @ViewBuilder private var descriptionSection: some View {
        let ready = !pageAwaitsEntrance && isDescriptionReady
        ZStack {
            if ready {
                loadedDescriptionSection
                    .transition(.opacity)
            } else {
                VideoDescriptionLoadingBlank(
                    ownerID: pageDescriptionScroll.id,
                    hasError: pageOffline == nil && viewModel?.errorMessage != nil,
                    consume: consumeVideoScroll,
                    canConsume: canConsumeVideoScroll,
                    contentFade: contentFade
                )
                .transition(.opacity)
            }
        }
        .animation(contentFade, value: ready)
    }

    private var loadedDescriptionSection: some View {
        VideoDescriptionContent(store: store, viewModel: viewModel,
                                scrollState: pageDescriptionScroll,
                                components: pageOffline.map(offlineInfoComponents)
                                    ?? viewModel?.detail.map(infoComponents)
                                    ?? [],
                                showsRelated: pageOffline == nil,
                                onOpenOwner: { owner in
                                    guard owner.mid > 0 else { return }
                                    spacePath.append(FollowedUp(mid: owner.mid, uname: owner.name,
                                                                face: owner.face, hasUpdate: false))
                                },
                                consume: consumeVideoScroll, canConsume: canConsumeVideoScroll)
    }

    private func offlineInfoComponents(_ descriptor: OfflinePlaybackDescriptor) -> [VideoDescriptionComponent] {
        let entries = offlineCache.entries(in: descriptor.entry.video.groupID)
        return OfflineDescriptionComponents.make(descriptor, entries: entries, contentInset: Self.contentInset,
            descriptionExpanded: Binding(get: { pageIsDescriptionExpanded }, set: { if isActiveLayer { store.isDescriptionExpanded = $0 } }),
            onShowParts: { sheet = .init(content: .offlineParts(entries)) })
    }

    private func showsFollowButton(for ownerMid: Int) -> Bool {
        guard ownerMid > 0 else { return true }
        return !(account.isLoggedIn && account.accountID == ownerMid)
    }

    private func detailFollowPhase(for ownerMid: Int) -> FollowButtonPhase {
        if !account.isLoggedIn { return .notFollowing }
        if let known = viewModel?.displayedFollowState ?? stores.relations.knownValue(for: ownerMid) {
            return known ? .following : .notFollowing
        }
        if viewModel?.relationLoadFailed == true { return .retry }
        return .pending
    }

    private func infoComponents(_ detail: VideoDetail) -> [VideoDescriptionComponent] {
        VideoDescriptionComponents(viewModel: viewModel, contentInset: Self.contentInset,
            descriptionExpanded: Binding(get: { pageIsDescriptionExpanded }, set: { if isActiveLayer { store.isDescriptionExpanded = $0 } }),
            currentEpisodeIndex: currentEpisodeIndex, currentPartIndex: currentPartIndex,
            followPhase: detailFollowPhase(for: detail.owner.mid),
            showsFollowButton: showsFollowButton(for: detail.owner.mid),
            isFollowBusy: viewModel?.isTogglingFollow == true,
            onFollow: {
                Task { await viewModel?.setFollow(true, isLoggedIn: account.isLoggedIn, currentAccountID: account.accountID) }
            },
            onUnfollow: {
                Task { await viewModel?.setFollow(false, isLoggedIn: account.isLoggedIn, currentAccountID: account.accountID) }
            },
            onRetryFollow: {
                Task { await viewModel?.retryRelation() }
            },
            onOpenSpace: {
                spacePath.append(FollowedUp(mid: detail.owner.mid, uname: detail.owner.name,
                    face: detail.owner.face, hasUpdate: false))
            },
            onOpenTag: { tag in
                if let searchTabNavigation {
                    searchTabNavigation.search(tag.tagName)
                } else {
                    spacePath.append(VideoTagSearchRoute(keyword: tag.tagName))
                }
            },
            onShowSeason: {
                guard let season = detail.ugcSeason else { return }
                sheet = .init(content: .season(season))
            }, onShowParts: {
                guard detail.pages.count > 1 else { return }
                sheet = .init(content: .parts(.init(parts: detail.pages, coverURL: pageRoute?.secureCoverURL)))
            },
            onCopyBvid: { _ in
                feedback.show(String(localized: "已复制 BV 号"))
            },
            actionBar: actionBar).make(detail)
    }

    private func actionBar(_ detail: VideoDetail) -> some View {
        let relation = viewModel?.relation

        return VideoActionBar(
            likeCount: viewModel?.likeCount ?? detail.stat.like,
            coinCount: viewModel?.coinCount ?? detail.stat.coin,
            favoriteCount: viewModel?.favoriteCount ?? detail.stat.favorite,
            shareCount: detail.stat.share,
            isLiked: viewModel?.displayedIsLiked ?? (relation?.isLiked ?? false),
            isDisliked: relation?.isDisliked ?? false,
            isCoined: relation?.isCoined ?? false,
            isFavorited: relation?.isFavorited ?? false,
            shareURL: URL(string: "https://www.bilibili.com/video/\(detail.bvid)"),
            onLike: { Task { await viewModel?.toggleLike(isLoggedIn: account.isLoggedIn) } },
            onTriple: { Task { await viewModel?.tripleAction(isLoggedIn: account.isLoggedIn) } },
            onDislike: { Task { await viewModel?.toggleDislike(isLoggedIn: account.isLoggedIn) } },
            onCoin: { Task { await viewModel?.addCoin(isLoggedIn: account.isLoggedIn) } },
            onFavorite: {
                // 还没收藏时要先问收进哪个收藏夹；已经收藏了再点就是撤销，
                // 直接从所有收藏夹里移除，不必再弹一次窗让用户挨个取消勾选。
                if relation?.isFavorited == true {
                    Task { await viewModel?.unfavoriteEverywhere(isLoggedIn: account.isLoggedIn) }
                } else {
                    presentFavoriteFolders()
                }
            },
            onPickFavoriteFolder: presentFavoriteFolders,
            onCache: showCacheSelection
        )
    }

    private func showCacheSelection() {
        guard var route = store.route else { return }
        route.cid = store.activeCid
        sheet = .init(content: .download(route))
    }

    private var onlineShareURL: URL? {
        guard pageOffline == nil, let route = pageRoute else { return nil }
        return URL(string: "https://www.bilibili.com/video/\(route.bvid)")
    }

    private var onlineCacheAction: (() -> Void)? {
        guard pageOffline == nil else { return nil }
        return showCacheSelection
    }

    /// 详情加载好之后即可启用「发弹幕」；加载期间按钮常驻在位但变淡禁用。
    private var sendDanmakuAction: (() -> Void)? {
        guard isActiveLayer, pageOffline == nil, viewModel?.detail != nil else { return nil }
        return openDanmakuComposer
    }

    /// 与 PiliPlus 一致：打开发弹幕面板时暂停，弹幕出现在暂停的那一刻，关掉面板后继续播放。
    private func openDanmakuComposer() {
        guard account.isLoggedIn else {
            viewModel?.actionMessage = String(localized: "请先登录")
            return
        }
        resumesAfterDanmaku = store.player?.isPlaying == true
        store.player?.pause()
        // 全屏横屏时浮在画面上输入，竖屏用系统卡片。
        if isFullScreen {
            isShowingFullScreenDanmakuInput = true
        } else {
            isShowingDanmakuComposer = true
        }
    }

    private func sendDanmaku(_ text: String, mode: DanmakuMode) async throws {
        guard let detail = viewModel?.detail else { return }
        let player = store.player
        try await viewModel?.sendDanmaku(text, cid: store.activeCid ?? detail.cid,
                                        progress: player?.currentTime ?? 0, mode: mode.rawValue)
        player?.danmaku?.appendSent(text: text, mode: mode)
        feedback.show(String(localized: "弹幕已发送"))
    }

    /// 收藏夹选择弹窗要用当前账号的 mid 去查收藏夹，未登录或资料未就绪时提示而非弹出空白页。
    private func presentFavoriteFolders() {
        guard account.isLoggedIn else {
            viewModel?.actionMessage = String(localized: "请先登录")
            return
        }
        guard let mid = account.profile?.mid ?? account.accountID,
              let aid = viewModel?.detail?.aid else {
            feedback.show(String(localized: "账号信息暂未加载"))
            return
        }
        sheet = .init(content: .favoriteFolders(ownerMid: mid, videoAid: aid))
    }

    /// 当前这一集在合集里排第几，用于折叠行右侧的「12/41」。
    private func currentEpisodeIndex(in season: UgcSeason) -> Int? {
        guard let bvid = pageRoute?.bvid else { return nil }
        var offset = 0
        for section in season.sections ?? [] {
            let episodes = section.episodes ?? []
            if let index = episodes.firstIndex(where: { $0.bvid == bvid }) {
                return offset + index + 1
            }
            offset += episodes.count
        }
        return nil
    }

    /// 当前播放的分P排第几（从 1 开始），用于折叠行右侧的「P3/12」。
    private func currentPartIndex(in detail: VideoDetail) -> Int? {
        let cid = pageActiveCid ?? detail.cid
        guard let index = detail.pages.firstIndex(where: { $0.cid == cid }) else { return nil }
        return index + 1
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

private struct VideoLayoutChange: Equatable {
    let owner: UUID?
    let ratio: Double?
}

/// 隔离逐帧折叠距离的观察边界：滚动拖动仅失效本壳层，不重建 VideoPage、
/// 播放器子树、分段栏、简介组件或评论列表。
private struct VideoCollapseShell<Video: View, DetailError: View, SectionBar: View, Pages: View>: View {
    let collapseMotion: VideoCollapseMotion
    let target: InlineVideoCollapseLayout
    let previousLayout: InlineVideoCollapseLayout
    let standardHeight: CGFloat
    let allowsCompact: Bool
    let phase: InlineVideoPlaybackPhase
    let holdsLayout: Bool
    let resets: Bool
    let change: VideoLayoutChange
    let owner: UUID
    let layoutAnimation: Animation?
    let isFullScreen: Bool
    let geometrySize: CGSize
    let safeAreaInsets: EdgeInsets
    let store: NowPlayingStore
    let selectedSection: VideoPageSection
    let awaitsPageEntrance: Bool
    let player: PlayerViewModel?
    let themeFillColor: Color
    let contentCornerRadius: CGFloat
    let showsSectionBar: Bool
    let sectionBarHeight: CGFloat
    let detailErrorHeight: CGFloat
    let hasDetailError: Bool
    let canInteractWithVideoCollapse: Bool
    let spacePathEmpty: Bool
    let transitioningFullscreen: Bool
    let contentFade: Animation?
    let onExpand: () -> Void
    let video: Video
    let detailError: DetailError
    let sectionBar: SectionBar
    let pages: Pages

    private var targetDistance: CGFloat {
        guard !isFullScreen, !resets else { return 0 }
        if holdsLayout { return collapseMotion.distance }
        return collapseMotion.resolvedDistance(layout: target, previousLayout: previousLayout, phase: phase)
    }

    var body: some View {
        InlineVideoHeightTransition(height: target.expandedHeight, distance: targetDistance) { height, offset in
            let layout = InlineVideoCollapseLayout(expandedHeight: height, standardHeight: standardHeight,
                                                   allowsCompact: allowsCompact)
            let hidden = !isFullScreen && layout.hidesVideo(for: offset)
            VStack(spacing: 0) {
                CollapsibleVideoSlot(
                    distance: offset,
                    layout: layout,
                    phase: phase,
                    isFullScreen: isFullScreen,
                    size: geometrySize,
                    content: video
                )
                .background {
                    VideoZoomRegionAnchor(
                        isBlocked: !spacePathEmpty || isFullScreen,
                        leadingReturnWidth: isFullScreen ? 0 : VideoZoomDismissPolicy.defaultLeadingReturnWidth
                    )
                        .allowsHitTesting(false)
                }

                if !isFullScreen {
                    // 悬浮玻璃胶囊固定在播放器下方，列表内容真正从下方滑过并由顶部柔化边缘自然过渡。
                    detailError
                    let effectiveBarHeight = showsSectionBar ? sectionBarHeight : 0
                    let canvasHeight = max(0, geometrySize.height + safeAreaInsets.bottom
                                           - layout.minimumHeight
                                           - (hasDetailError ? detailErrorHeight : 0))
                    ZStack(alignment: .top) {
                        ZStack {
                            if awaitsPageEntrance && selectedSection == .description {
                                // 系统 zoom 期间保持干净留白，动画停稳后再挂载滚动画布并整体淡入。
                                Color.clear
                                    .transition(.opacity)
                            } else {
                                VideoSectionCanvas(
                                    owner: owner,
                                    height: canvasHeight,
                                    minimumHeight: max(0, canvasHeight - effectiveBarHeight
                                                       - (layout.expandedHeight - layout.minimumHeight)
                                                       + layout.maximumDistance(for: phase)),
                                    // 原生列表持有逻辑折叠距离，顶部预留同时计入悬浮顶栏高度与本帧可见画幅。
                                    reservation: layout.containerHeight(for: offset) - layout.minimumHeight
                                        + effectiveBarHeight + collapseMotion.distance,
                                    selectedSection: selectedSection,
                                    enabled: canInteractWithVideoCollapse,
                                    store: store,
                                    motion: collapseMotion
                                ) {
                                    pages.environment(\.commentBottomInset, safeAreaInsets.bottom)
                                 }
                                .transition(.opacity)
                            }
                        }
                        .animation(contentFade, value: awaitsPageEntrance)

                        if showsSectionBar {
                            NativeVideoSectionBar(content: sectionBar, edge: collapseMotion.topScrollEdge)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(uiColor: .systemBackground))
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: contentCornerRadius,
                                                      topTrailingRadius: contentCornerRadius, style: .continuous))
                    .background(alignment: .top) {
                        CollapsedThemeStrip(distance: offset, layout: layout, phase: phase,
                                            color: themeFillColor, height: contentCornerRadius)
                    }
                    // 简介和相关视频、评论区与视频画面盖同一条左缘死区，
                    // 防止边缘误触点开相关视频。
                    .leftEdgeTapDeadZone()
                    .opacity(transitioningFullscreen ? 0 : 1)
                    .transition(.opacity)
                }
            }
            // 内容真正延伸到下边缘；输入栏用实测安全区抬高，不留整条不透明底栏。
            .frame(width: geometrySize.width,
                   height: geometrySize.height + (isFullScreen ? 0 : safeAreaInsets.bottom),
                   alignment: .top)
            .overlay(alignment: .top) {
                if !isFullScreen {
                    CollapseChromeSlot(distance: offset, layout: layout, phase: phase,
                                       topInset: safeAreaInsets.top,
                                       player: player, onBack: store.goBack, onExpand: onExpand)
                }
            }
            .onChange(of: hidden, initial: true) { _, isHidden in
                collapseMotion.updatePresentation(isVideoHidden: isHidden, expandedHeight: height)
            }
            .onChange(of: height, initial: true) { _, currentHeight in
                collapseMotion.updatePresentation(isVideoHidden: hidden, expandedHeight: currentHeight)
            }
            .transaction(value: change) { $0.animation = nil }
            .transaction(value: owner) { $0.animation = nil }
        }
        .transaction(value: change) { transaction in
            if !transaction.disablesAnimations { transaction.animation = layoutAnimation }
        }
    }
}

/// 播放器与原生滚动列表共用插值后的高度，使顶部预留也跟随每一帧。
private struct InlineVideoHeightTransition<Content: View>: View, Animatable {
    nonisolated var height: CGFloat
    nonisolated var distance: CGFloat
    @ViewBuilder var content: (CGFloat, CGFloat) -> Content

    nonisolated var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(height, distance) }
        set {
            height = newValue.first
            distance = newValue.second
        }
    }

    var body: some View {
        content(height, distance)
            .transaction(value: animatableData) { $0.animation = nil }
    }
}

/// 详情尚未就绪时的留白页：首秒保持纯粹空白，超时后柔和淡入居中系统转圈。
private struct VideoDescriptionLoadingBlank: View {
    let ownerID: UUID
    let hasError: Bool
    let consume: (CGFloat) -> CGFloat
    let canConsume: (CGFloat) -> Bool
    let contentFade: Animation?
    @Environment(\.videoScrollContext) private var geometry
    @State private var showsSpinner = false

    private struct SpinnerTaskKey: Equatable {
        let ownerID: UUID
        let hasError: Bool
    }

    var body: some View {
        ScrollView {
            Color.clear
                .frame(maxWidth: .infinity, minHeight: geometry?.minimumContentHeight ?? 0, alignment: .top)
                .background {
                    PausedVideoCollapseScroll(consume: consume, canConsume: canConsume, section: .description)
                        .allowsHitTesting(false)
                }
                .padding(.top, geometry?.reservation ?? 0)
        }
        .scrollBounceBehavior(.always, axes: .vertical)
        .overlay {
            if showsSpinner, !hasError {
                GeometryReader { proxy in
                    let hiddenTop = max(0, (geometry?.reservation ?? 0) - (geometry?.distance() ?? 0))
                    ProgressView()
                        .frame(width: proxy.size.width, height: max(0, proxy.size.height - hiddenTop))
                        .offset(y: hiddenTop)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .task(id: SpinnerTaskKey(ownerID: ownerID, hasError: hasError)) {
            showsSpinner = false
            guard !hasError else { return }
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, !hasError else { return }
            withAnimation(contentFade) { showsSpinner = true }
        }
    }
}

/// Keep the native paging targets in place. The first horizontal reveal mounts
/// the comment collection, which then retains its selection and reading position.
private struct VisibleCommentsPage<Content: View>: View {
    let selected: Bool
    let entranceComplete: Bool
    @ViewBuilder var content: () -> Content
    @State private var hasBeenVisible = false

    var body: some View {
        ZStack {
            Color.clear
            if entranceComplete && (selected || hasBeenVisible) {
                content()
            }
        }
        .onScrollVisibilityChange(threshold: 0.01) { visible in
            if visible { hasBeenVisible = true }
        }
    }
}

private struct VideoSectionCanvas<Content: View>: View {
    let height: CGFloat
    let minimumHeight: CGFloat
    let reservation: CGFloat
    let selectedSection: VideoPageSection
    let enabled: Bool
    let topEdge: VideoTopScrollEdgeCoordinator
    let content: Content
    private let context: VideoScrollContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(owner: UUID, height: CGFloat, minimumHeight: CGFloat, reservation: CGFloat,
         selectedSection: VideoPageSection, enabled: Bool,
         store: NowPlayingStore, motion: VideoCollapseMotion, @ViewBuilder content: () -> Content) {
        self.height = height
        self.minimumHeight = minimumHeight
        self.reservation = reservation
        self.selectedSection = selectedSection
        self.enabled = enabled
        self.topEdge = motion.topScrollEdge
        self.content = content()
        context = motion.scrollContext(owner: owner, store: store, minimumHeight: minimumHeight, reservation: reservation, enabled: enabled)
    }

    var body: some View {
        VideoScrollCanvas(height: height, topEdge: topEdge,
                          content: content.environment(\.videoScrollContext, context))
            .onChange(of: enabled, initial: true) { _, value in context.enabled = value }
            .onChange(of: minimumHeight, initial: true) { _, value in context.minimumContentHeight = value }
            .onChange(of: reservation, initial: true) { _, value in context.reservation = value }
            .onChange(of: selectedSection) { _, section in
                context.synchronizeTopEdge(for: section, animated: !reduceMotion)
            }
    }
}

struct VideoSectionPager<Description: View, Comments: View>: View {
    @Binding var selection: VideoPageSection
    let showsComments: Bool
    let description: Description
    let comments: Comments

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                description.frame(maxHeight: .infinity).containerRelativeFrame(.horizontal)
                    .id(VideoPageSection.description)
                if showsComments {
                    comments.frame(maxHeight: .infinity).containerRelativeFrame(.horizontal)
                        .id(VideoPageSection.comments)
                }
            }
            .scrollTargetLayout()
        }
        .defaultScrollAnchor(showsComments && selection == .comments ? .trailing : .leading, for: .initialOffset)
        .scrollPosition(id: Binding(get: { selection }, set: {
            if let section = $0, section != selection { selection = section }
        }))
        .scrollTargetBehavior(.paging)
        .scrollIndicators(.hidden, axes: .horizontal)
    }
}

/// Isolate control overlay visibility from VideoPage.body so tapping to show/hide
/// player controls never rebuilds the description or comment collection views.
@MainActor @Observable
private final class VideoControlsVisibilityBox {
    var isVisible = false
}

private struct VideoPlaceholderControlsTapLayer: View {
    let visibility: VideoControlsVisibilityBox
    let isWaitingForPlayback: Bool

    var body: some View {
        Color.clear.contentShape(Rectangle())
            .onTapGesture { visibility.isVisible.toggle() }
        if !visibility.isVisible && !isWaitingForPlayback {
            ProgressView().tint(.white).allowsHitTesting(false)
        }
    }
}

private struct VideoPlaceholderChromeOverlay: View {
    @Environment(\.applicationServices) private var services
    @Environment(AccountStore.self) private var account
    @Environment(ActionFeedback.self) private var feedback
    let visibility: VideoControlsVisibilityBox
    let isWaitingForPlayback: Bool
    let hasError: Bool
    let title: String
    let subtitle: String
    let isFullScreen: Bool
    let isCompact: Bool
    let safeAreaInsets: EdgeInsets
    let bvid: String?
    let onBack: () -> Void
    let onTogglePlayback: () -> Void
    let onToggleFullScreen: () -> Void
    let onToggleCompact: (() -> Void)?

    var body: some View {
        if visibility.isVisible || isWaitingForPlayback || hasError {
            PlayerGlassChrome(
                title: title,
                subtitle: subtitle,
                videoQualityControl: PlayerQualityControl(title: String(localized: "分辨率"),
                                                          accessibilityLabel: String(localized: "分辨率"),
                                                          options: [], selectedID: 0, isEnabled: false,
                                                          onSelect: { _ in }),
                canControlPlayback: isWaitingForPlayback && !hasError,
                isWaiting: !isWaitingForPlayback && !hasError,
                isFullScreen: isFullScreen, isCompact: isCompact,
                hasError: hasError,
                safeAreaInsets: safeAreaInsets,
                onBack: onBack,
                onTogglePlayback: onTogglePlayback,
                onToggleFullScreen: onToggleFullScreen, onToggleCompact: onToggleCompact,
                menuElements: {
                    guard let bvid else { return [] }
                    return [
                        UIAction(
                            title: String(localized: "稍后再看"),
                            image: UIImage(systemName: AppSymbol.watchLater)
                        ) { _ in
                            WatchLaterAction.add(aid: nil, bvid: bvid, services: services, account: account, feedback: feedback)
                        }
                    ]
                }
            )
        }
    }
}

#Preview {
    VideoPage()
        .environment(NowPlayingStore())
        .environment(AccountStore())
        .environment(ActionFeedback())
}
