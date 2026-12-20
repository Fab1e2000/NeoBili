import NeoBiliDomain
import SwiftUI

/// 关注页的推入目标：UP 主空间，或「全部关注」列表。
enum FollowingRoute: Hashable {
    case space(FollowedUp)
    case allFollowings
}

/// 「关注」Tab：标题下方是横向头像条，下面是动态流。
struct FollowingView: View {
    var onOpenLiveRoom: (LiveRoom, String) -> Void = { _, _ in }

    @Environment(\.applicationServices) private var services
    @Environment(\.applicationStores) private var stores
    @Environment(AccountStore.self) private var account

    var body: some View {
        FollowingPage(services: services, stores: stores, onOpenLiveRoom: onOpenLiveRoom)
            .id(account.sessionID)
    }
}

private struct FollowingPage: View {
    private let services: ApplicationServices
    private let onOpenLiveRoom: (LiveRoom, String) -> Void

    @Environment(NowPlayingStore.self) private var nowPlaying
    @Environment(AccountStore.self) private var account
    @Environment(ActionFeedback.self) private var feedback
    @Environment(\.videoTransitionNamespace) private var videoTransition
    @Environment(\.searchTabNavigation) private var searchTabNavigation
    @Environment(\.tabContentOpacity) private var tabContentOpacity
    @Environment(\.videoFiltering) private var filtering
    @Environment(\.hidesPortraitVideos) private var hidesPortraitVideos
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    private let dynamicTransitionPrefix = "following-dynamic-"
    @Namespace private var dynamicTransition

    // 数据与导航
    @State private var viewModel: FollowingViewModel
    @State private var path: [FollowingRoute] = []
    /// 正在看哪条动态的详情。有值时推入详情页。
    @State private var detailEntry: DynamicEntry?
    @State private var isFollowingVisible = false
    @State private var liveRefreshGeneration = 0

    // 头像条切换
    @State private var selectionTransitionTask: Task<Void, Never>?
    /// 已点选、正在淡出旧动态或等待数据的目标；头像条立即高亮它。
    @State private var pendingSelectionID: FollowingSelection.ID?
    @State private var pendingSelectionFeed: DynamicFeedModel?
    /// 目标动态需要联网加载时才显示小菊花，缓存命中的切换不闪提示。
    @State private var isSelectionLoading = false

    // 列表滚动与刷新
    @State private var listPosition = ScrollPosition(edge: .top)
    @State private var isAwayFromTop = false
    @State private var shortcutTask: Task<Void, Never>?
    /// 暂存刷新由统一控制器持有任务：淡出、并行取回、换入与淡入都不再在页面里手写。
    @State private var refresh = ListRefreshController()
    @State private var feedOpacity = 1.0
    @State private var feedGeneration = 0

    private struct LiveRefreshContext: Hashable {
        let isActive: Bool
        let accountID: Int?
        let isLoggedIn: Bool
        let generation: Int
    }

    init(services: ApplicationServices, stores: ApplicationStores, onOpenLiveRoom: @escaping (LiveRoom, String) -> Void) {
        self.services = services
        self.onOpenLiveRoom = onOpenLiveRoom
        _viewModel = State(initialValue: FollowingViewModel(services: services, readStore: stores.followingRead,
                                                            likeStore: stores.likes))
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if account.isLoggedIn {
                    feed
                } else if account.isRestoringSession {
                    LoadingTaskAnchor()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    loggedOutView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemGroupedBackground))
            // 标题用原生栏内大标题；头像条常驻导航栏下方，动态从下面滑过。
            .safeAreaBar(edge: .top, spacing: 0) {
                headerBlock
            }
            .scrollEdgeEffectStyle(.hard, for: .top)
            .rootPageChrome(title: String(localized: "关注"), barFollowsCollapse: true)
            .navigationDestination(for: FollowingRoute.self) { route in
                switch route {
                case .space(let up):
                    SpaceView(up: up)
                case .allFollowings:
                    FollowingAllUpsView(
                        mid: account.accountID ?? 0, services: services,
                        decorated: Dictionary(viewModel.selectionItems.compactMap(\.up).map { ($0.mid, $0) },
                                              uniquingKeysWith: { first, _ in first }),
                        onOpenUp: { path.append(.space($0)) }
                    )
                }
            }
            .onChange(of: searchTabNavigation?.request?.id) { _, requestID in
                if requestID != nil { detailEntry = nil }
            }
            .fullScreenCover(item: $detailEntry) { entry in
                NavigationStack {
                    DynamicDetailView(entry: entry, feed: viewModel.activeFeed, services: services)
                }
                .appTextSize()
                .actionFeedbackOverlay()
                .modalVideoPagePresenter()
                .navigationTransition(.zoom(sourceID: dynamicTransitionPrefix + entry.id, in: dynamicTransition))
            }
            .imageViewerHost()
            .commentLinkHost(fallback: .externalSafari)
            // 关注流滚动时底部标签栏始终保留；进入子页面后由子页面自行隐藏。
            .tabBarMinimizeBehavior(.never)
            .onAppear {
                OrientationController.enterPortrait()
            }
        }
        .resolvePortraitVideos(viewModel.activeFeed.entries.compactMap(\.video), batchID: feedGeneration, providesEntrance: false) {
            let feed = viewModel.activeFeed
            await feed.loadReplacementPage()
            return feed.entries.compactMap(\.video)
        }
    }

    private var loggedOutView: some View {
        ContentUnavailableView("尚未登录", systemImage: "person.crop.circle.badge.exclamationmark")
    }

    /// 头像条常驻顶部。
    private var headerBlock: some View {
        VStack(spacing: 0) {
            if account.isLoggedIn {
                FollowingUpStrip(
                    items: viewModel.selectionItems,
                    selectedID: pendingSelectionID ?? viewModel.selectedTarget.id,
                    onSelect: select,
                    onOpenLive: { up in
                        guard let room = viewModel.liveRoom(for: up) else {
                            feedback.show(String(localized: "这位 UP 主当前未开播"))
                            return
                        }
                        onOpenLiveRoom(room, "following-live-\(up.mid)")
                    },
                    onOpenAll: { path.append(.allFollowings) }
                )
            }
        }
    }

    // MARK: - 已登录

    private var feed: some View {
        list
            .task(id: account.accountID) {
                viewModel.configureAccount(account.accountID)
                await viewModel.loadInitial()
            }

    }


    private var list: some View {
        ScrollView {
            VStack(spacing: 0) {
                LazyVStack(spacing: 0) {
                    feedContent
                }
                // 切换 UP 主与刷新都只淡动态；列表本身保持不透明，顶部模糊立即出现。
                .opacity(reduceMotion ? tabContentOpacity : feedOpacity * refresh.contentOpacity * tabContentOpacity)
                .overlay(alignment: .top) {
                    if isSelectionLoading {
                        LoadingTaskAnchor().controlSize(.small).padding(.top, 24)
                    }
                }
                // 手势观察器不参与纵向布局，避免独立零高占位产生默认间距。
                .background(alignment: .top) {
                    ListPullRefresh(enabled: !refresh.isRefreshing, onRefresh: startRefresh)
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
        }
        .scrollPosition($listPosition)
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 1 } action: { _, away in
            isAwayFromTop = away
        }
        // 即使内容不足一屏也允许下拉刷新。
        .scrollBounceBehavior(.always, axes: .vertical)
        .scrollEdgeEffectHidden(true, for: .bottom)
        .scrollDisabled(refresh.isRefreshing && refresh.contentOpacity < 1)
        .accessibilityAction(named: "刷新关注动态") { startRefresh() }
        // 左缘一小条是触控死区：点击不生效，避免滑动返回时误触卡片。
        .leftEdgeTapDeadZone()
        .onAppear { isFollowingVisible = true }
        .onChange(of: viewModel.selectionItems) { _, _ in
            viewModel.reconcileSelection()
        }
        .task(id: LiveRefreshContext(isActive: isFollowingVisible && scenePhase == .active,
                                     accountID: account.accountID, isLoggedIn: account.isLoggedIn, generation: liveRefreshGeneration)) {
            guard isFollowingVisible, scenePhase == .active, account.isLoggedIn else { return }
            let directory = viewModel.liveDirectory
            // 每次回到关注页立即请求，不受上次成功后 60 秒缓存窗口限制。
            await directory.refresh(force: true)
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                await directory.refresh()
            }
        }
        // 与推荐页一致：重复点「关注」标签，不在顶部时回到顶部，已在顶部时刷新。
        .onTabReselected(.following) {
            guard account.isLoggedIn, shortcutTask == nil, !refresh.isRefreshing,
                  path.isEmpty, detailEntry == nil else { return }
            if isAwayFromTop {
                withAnimation(reduceMotion ? nil : .smooth) { listPosition.scrollTo(edge: .top) }
                // 回顶动画结束前忽略重复点击，避免误触发刷新。
                shortcutTask = Task {
                    try? await Task.sleep(for: .milliseconds(300))
                    shortcutTask = nil
                }
            } else {
                startRefresh()
            }
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced {
                refresh.restoreContent()
                feedOpacity = 1
            }
        }
        .onDisappear {
            isFollowingVisible = false
            cancelRefreshAnimation()
            cancelSelectionTransition()
        }
    }

    private var feedContent: some View {
        let feed = viewModel.activeFeed
        return FollowingFeedContent(feed: feed, showsAuthor: viewModel.selectedUp == nil,
            hidesPortraitVideos: hidesPortraitVideos, filtering: filtering, dynamicTransition: dynamicTransition,
            transitionPrefix: dynamicTransitionPrefix, emptyTitle: "还没有新动态",
            onRetry: { Task { await viewModel.activeFeed.refresh() } },
            onLoadReplacement: { Task { await feed.loadReplacementPage() } },
            onOpenVideo: open,
            onOpenAuthor: { entry in
                path.append(.space(FollowedUp(mid: entry.authorMid, uname: entry.authorName,
                    face: entry.authorFace, hasUpdate: false)))
            },
            onLike: like,
            onOpenDetail: { detailEntry = $0 })
    }

    private func startRefresh() {
        guard !refresh.isRefreshing else { return }
        liveRefreshGeneration += 1
        cancelSelectionTransition()
        let model = viewModel
        let feed = model.activeFeed
        let stagingID = UUID()
        // 与推荐页一致：松手即开始淡出，请求并行进行，两者都结束后再换上新内容。
        refresh.start(
            hasContent: !feed.entries.isEmpty,
            animatesExit: !reduceMotion,
            source: .recommendation,
            category: .dynamic,
            fadeIn: !reduceMotion,
            fetch: {
                // 加载期间保留旧页面及其高度，新数据只暂存，不提前替换卡片。
                await model.refresh(staged: true, stagingID: stagingID)
                return !Task.isCancelled && feed.errorMessage == nil
            },
            commit: {
                // 与推荐页一致：新内容换上后淡入。刷新回来的动态常与原来相同，
                // 卡片自带的入场不会重播，所以由整列来淡入。
                feed.commitStagedRefresh(id: stagingID)
                feedGeneration += 1
            },
            discard: { feed.discardStagedRefresh() }
        )
    }

    private func cancelRefreshAnimation() {
        refresh.reset(discard: { viewModel.activeFeed.discardStagedRefresh() })
    }


    /// 轻点头像立即切换：旧动态淡出的同时取数据，两者都结束后换上新动态再淡入。
    private func select(_ target: FollowingSelection) {
        // 点回当前页面：取消尚未完成的切换，丢弃暂存数据并把淡出的动态恢复出来。
        if target.id == viewModel.selectedTarget.id {
            guard pendingSelectionID != nil else {
                if let up = target.up { path.append(.space(up)) }
                return
            }
            selectionTransitionTask?.cancel()
            selectionTransitionTask = nil
            pendingSelectionFeed?.discardStagedRefresh()
            pendingSelectionFeed = nil
            pendingSelectionID = nil
            isSelectionLoading = false
            withAnimation(reduceMotion ? nil : .easeIn(duration: fadeInDuration)) { feedOpacity = 1 }
            return
        }
        guard pendingSelectionID != target.id else { return }
        cancelRefreshAnimation()
        selectionTransitionTask?.cancel()
        pendingSelectionFeed?.discardStagedRefresh()
        let model = viewModel
        let targetFeed = model.feed(for: target)
        pendingSelectionID = target.id
        pendingSelectionFeed = targetFeed
        // 有更新的 UP 主总是重新拉取：既拿到新动态，也让服务端清除他的红点。
        let hadUpdate = model.beginSelection(target)
        let needsLoad = targetFeed.entries.isEmpty || hadUpdate
        let stagingID = UUID()
        let exitDuration = reduceMotion ? 0 : FollowingSwitchFade.exit / AnimationSpeedSettings.exitSpeed
        let exitStart = ProcessInfo.processInfo.systemUptime
        if exitDuration > 0 { withAnimation(.easeOut(duration: exitDuration)) { feedOpacity = 0 } }

        selectionTransitionTask = Task { @MainActor in
            // 加载期间保留旧页面及其高度，新数据只暂存，不提前替换卡片。
            if needsLoad {
                isSelectionLoading = true
                await targetFeed.refresh(staged: true, stagingID: stagingID)
                // 被下一次点选取消时，菊花归新的切换管。
                if !Task.isCancelled { isSelectionLoading = false }
            }
            guard !Task.isCancelled else { targetFeed.discardStagedRefresh(); return }
            if exitDuration > 0 {
                let remaining = max(0, exitDuration - (ProcessInfo.processInfo.systemUptime - exitStart))
                do {
                    try await Task.sleep(for: .seconds(remaining))
                } catch {
                    targetFeed.discardStagedRefresh()
                    return
                }
            }
            guard !Task.isCancelled else { targetFeed.discardStagedRefresh(); return }
            // 同一帧提交目标和数据，避免闪过空状态或半成品列表。
            let animatesEnter = !reduceMotion
            withAnimation(nil) {
                targetFeed.commitStagedRefresh(id: stagingID)
                model.select(target)
                if pendingSelectionFeed === targetFeed { pendingSelectionFeed = nil }
                pendingSelectionID = nil
                listPosition.scrollTo(edge: .top)
                feedGeneration += 1
                feedOpacity = animatesEnter ? 0 : 1
            }
            if animatesEnter {
                // 隔一帧再启动：同一帧内先置 0 再改回 1 会被合并成没有动画。
                try? await Task.sleep(for: .milliseconds(16))
                if !Task.isCancelled {
                    withAnimation(reduceMotion ? nil : .easeIn(duration: fadeInDuration)) { feedOpacity = 1 }
                }
            }
            selectionTransitionTask = nil
        }
    }

    private var fadeInDuration: Double {
        FeedRefreshTuning.fadeIn
    }

    private func cancelSelectionTransition() {
        selectionTransitionTask?.cancel()
        selectionTransitionTask = nil
        pendingSelectionFeed?.discardStagedRefresh()
        pendingSelectionFeed = nil
        pendingSelectionID = nil
        isSelectionLoading = false
        feedOpacity = 1
    }

    private func open(_ entry: DynamicEntry) {
        guard let video = entry.video else { return }
        // 动态流不带 cid，进详情页后再取，和搜索结果的路径一样。
        nowPlaying.open(
            VideoDetailRoute(
                bvid: video.bvid,
                cover: video.cover,
                title: video.title,
                artist: video.authorName, aid: video.aid, playbackEntry: .following,
                dimension: video.dimension,
                replyCount: entry.commentType == 1 ? entry.commentCount : nil
            ),
            from: "\(dynamicTransitionPrefix)\(entry.id)-\(video.bvid)"
        )
    }

    private func like(_ entry: DynamicEntry) {
        Task {
            if let message = await viewModel.activeFeed.toggleLike(entry, isLoggedIn: account.isLoggedIn) {
                feedback.show(message)
            }
        }
    }
}

/// 切换 UP 主时旧动态的淡出时长。比下拉刷新的淡出短得多：轻点是明确的操作，应当立刻有回应。
private enum FollowingSwitchFade {
    static let exit: Double = 0.15
}

#Preview {
    FollowingView()
        .environment(NowPlayingStore())
        .environment(AccountStore())
        .environment(ActionFeedback())
}
