import NeoBiliDomain
import SwiftUI

/// 列表卡片需要用同一个命名空间登记自己是 zoom 转场的起点，
/// 而这个命名空间属于最外层，所以走环境传下去。
extension EnvironmentValues {
    @Entry var videoTransitionNamespace: Namespace.ID?
    /// 切换标签时页面内容的淡入进度。各页只把它用在内容上，标题栏和顶部模糊不参与：
    /// 系统模糊在祖先半透明时不渲染，整页淡入会让模糊等淡入结束才出现。
    @Entry var tabContentOpacity: Double = 1
}

struct RootView: View {
    @State private var nowPlaying: NowPlayingStore
    @State private var cacheNavigation: OfflineCacheNavigation
    @State private var searchNavigation = SearchTabNavigation()
    private let offlineCache: OfflineCacheStore
    @State private var account = AccountStore()
    @State private var feedback = ActionFeedback()
    @State private var castSession = CastSessionModel(service: ApplicationServices.live.cast)
    @State private var pipCoordinator = SystemPiPCoordinator()
    @State private var floatingMiniPlayerHost = FloatingMiniPlayerWindowController()
    @State private var appUpdate: AppUpdateStore
    @State private var themeIcon = ThemeIconController(endpoint: .uiKit)
    @AppStorage(MainTabSettings.orderKey) private var tabOrder = MainTabSettings.stored(MainTabSettings.defaultOrder)
    @AppStorage(MainTabSettings.hiddenKey) private var hiddenTabs: String?
    @AppStorage(PlaybackWindowSettings.storageKey) private var miniPlayerEnabled = PlaybackWindowSettings.defaultValue
    @AppStorage(PlaybackWindowSettings.autoBackgroundPiPKey) private var autoBackgroundPiPEnabled = PlaybackWindowSettings.defaultAutoBackgroundPiP
    @AppStorage(AppTheme.storageKey) private var themeID = AppTheme.defaultID
    @State private var search = SearchViewModel()
    @State private var isSearchFocused = false
    @State private var isMinePresented = false
    @Environment(\.scenePhase) private var scenePhase
    @Namespace private var videoTransition

    /// 内容过滤同样在根视图转成环境值，所有列表即时响应设置变化。
    @AppStorage(PortraitVideoFilterSettings.storageKey) private var hidesPortraitVideos = PortraitVideoFilterSettings.defaultValue

    /// 主页面切换只为新内容淡入；速度由 AnimationSpeedSettings 固定。
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 当前页面。点下去立刻就换，高亮跟着立刻走。
    @State private var displayedTab: MainTab = {
        let defaults = UserDefaults.standard
        let visible = MainTabSettings.visible(order: defaults.string(forKey: MainTabSettings.orderKey) ?? "",
                                              hidden: defaults.string(forKey: MainTabSettings.hiddenKey))
        return MainTabSettings.launchTab(from: defaults.string(forKey: MainTabSettings.launchKey) ?? "", visible: visible)
    }()
    /// 新页面的浓度：切换那一刻置 0，随后淡入。
    @State private var tabContentOpacity: Double = 1
    @State private var tabSwitchTask: Task<Void, Never>?

    init(nowPlaying: NowPlayingStore = NowPlayingStore(),
         cacheNavigation: OfflineCacheNavigation = OfflineCacheNavigation(),
         offlineCache: OfflineCacheStore = .shared,
         appUpdate: AppUpdateStore = AppUpdateStore(service: ApplicationServices.live.appUpdate)) {
        _nowPlaying = State(initialValue: nowPlaying)
        _cacheNavigation = State(initialValue: cacheNavigation)
        self.offlineCache = offlineCache
        _appUpdate = State(initialValue: appUpdate)
    }

    var body: some View {
        tabContent
            .environment(nowPlaying)
            .environment(\.offlineCacheNavigation, cacheNavigation)
            .environment(\.searchTabNavigation, searchNavigation)
            .environment(\.videoPreparation, nowPlaying.preparationCache)
            .environment(account)
            .environment(feedback)
            .environment(\.castSession, castSession)
            .environment(appUpdate)
            .environment(themeIcon)
            .environment(\.videoTransitionNamespace, videoTransition)
            .environment(\.isMinePresented, isMinePresented)
            .environment(\.tabContentOpacity, tabContentOpacity)
            .environment(\.hidesPortraitVideos, hidesPortraitVideos)
            .appTextSize()
            .onChange(of: themeID, initial: true) { _, id in
                AppTheme.syncWindowTint(themeID: id)
            }
            // 冷启动时用 Keychain 里可能存在的登录凭据恢复会话；
            // 「我的」页在恢复完成前不会闪出登录按钮。
            .task { await account.restoreSessionIfNeeded() }
            .task { await appUpdate.checkAutomaticallyIfNeeded() }
            .task(id: "\(themeID)-\(scenePhase == .active)") {
                guard scenePhase == .active else { return }
                // Coalesce rapid taps before asking the system to change the icon.
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                await themeIcon.apply(themeID: themeID)
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await account.retrySessionIfNeeded() } }
                else { nowPlaying.player?.savePlaybackProgress() }
            }
            .onChange(of: animatesPageEntrance) { _, enabled in
                if !enabled { finishTabEntrance() }
            }
            .onChange(of: account.sessionID) {
                if nowPlaying.offline == nil { nowPlaying.closeAll() }
                Task { await OfflineCacheComposition.repository.accountDidChange() }
            }
            .onChange(of: cacheNavigation.requestID) { _, request in
                guard request != nil else { return }
                if nowPlaying.hasOpenVideoLayer { nowPlaying.dismissAllVideoPages() }
                switchTab(to: .offlineCache)
            }
            .onChange(of: searchNavigation.request) { _, request in
                guard let request else { return }
                if isMinePresented { isMinePresented = false }
                if nowPlaying.hasOpenVideoLayer { nowPlaying.dismissAllVideoPages() }
                switchTab(to: .search)
                search.submit(keyword: request.keyword)
            }
            // 当前页被隐藏时切到第一个仍显示的标签。
            .onChange(of: visibleTabs) { _, visible in
                if displayedTab != .search, !visible.contains(displayedTab), let first = visible.first {
                    switchTab(to: first)
                }
            }
    }

    private var tabContent: some View {
        TabView(selection: tabSelection) {
            // 顺序和显示与否来自设置；各页以自身为 id，调整顺序不会重建页面和丢失状态。
            ForEach(visibleTabs) { tab in
                Tab(tab.title, systemImage: tab.systemImage, value: tab) {
                    page(for: tab)
                }
            }
            Tab(MainTab.search.title, systemImage: MainTab.search.systemImage, value: MainTab.search, role: .search) {
                RootSearchPage(search: search, isFocused: $isSearchFocused, onSubmit: submitSearch)
                .scrollEdgeEffectHidden(true, for: .bottom)
                .background {
                    Color(uiColor: .systemBackground).ignoresSafeArea()
                }
            }
        }
        .background {
            TabReselectionObserver {
                guard !nowPlaying.hasOpenVideoLayer, !isMinePresented else { return }
                if displayedTab == .search {
                    isSearchFocused = true
                } else {
                    NotificationCenter.default.post(name: .mainTabReselected, object: displayedTab)
                }
            }.frame(width: 0, height: 0)
        }
        .tint(AppTheme.selected(themeID).color)
        .tabBarMinimizeBehavior(.never)
        #if PERFORMANCE_DEMO
        .onChange(of: StallContext(selectedTab: displayedTab.rawValue, playerExpanded: nowPlaying.isExpanded,
                                   playing: nowPlaying.isPlaying), initial: true) { _, context in
            StallMonitor.shared.context = context
        }
        #endif
        .background {
            OnlinePlaybackOfflineBridge(nowPlaying: nowPlaying, offlineCache: offlineCache)
        }
        .onChange(of: miniPlayerEnabled) { nowPlaying.applyMiniPlayerSetting() }
        .onChange(of: autoBackgroundPiPEnabled) { pipCoordinator.syncState() }
        // 提示浮层只包住 TabView，不要包住下面那个 fullScreenCover。
        //
        // 浮层内部带一个 `.animation(value:)`，把它套在 cover 外面时，每次提示
        // 出现/消失都会给整条链路（含 cover 和它的 zoom 转场）开一次动画事务，
        // 视频页重新 present 时会因此被构建两遍，出现两个渲染容器互相抢渲染层。
        .actionFeedbackOverlay()
        // 视频页由最外层持有，播放器和整页状态统一由 NowPlayingStore 管理；
        // 视频页退出后由 store 将播放器交给小窗，关闭小窗时才释放。
        .videoPagePresenter(isActive: { !isMinePresented && nowPlaying.modalVideoPresenters.isEmpty }, namespace: videoTransition)
        // 应用内悬浮小窗与系统画中画状态桥接放在 videoPagePresenter 之外：
        // 推入视频页时 UINavigationController 会摘除 rootController 的视图树，放在外层才能持续同步。
        .background {
            FloatingMiniPlayerHostAnchor(
                controller: floatingMiniPlayerHost,
                store: nowPlaying,
                castSession: castSession,
                positionStore: nowPlaying.miniPlayerPosition,
                pipCoordinator: pipCoordinator
            )
            .frame(width: 1, height: 1)
            SystemPiPStateBridge(
                coordinator: pipCoordinator,
                floatingHost: floatingMiniPlayerHost,
                nowPlaying: nowPlaying,
                castSession: castSession,
                miniPlayerEnabled: miniPlayerEnabled,
                autoBackgroundPiPEnabled: autoBackgroundPiPEnabled,
                isMinePresented: isMinePresented
            )
        }
        // 「我的」页面由根部统一呈现；各页头像通过环境里的 openMine 打开它。
        .mineSheetHost(isPresented: $isMinePresented)
        #if PERFORMANCE_DEMO
        .overlay(alignment: .topTrailing) { PerformanceDemoControl(store: nowPlaying) }
        #endif
        .modifier(AppAuthorizationRecovery(account: account))
    }

    @ViewBuilder
    private func page(for tab: MainTab) -> some View {
        // 有底部操作栏的列表按编辑状态控制滚动边缘效果。
        switch tab {
        case .live:
            if !account.hasRestoredLocalSession {
                sessionRestoringPlaceholder(title: String(localized: "直播"), barFollowsCollapse: true)
            } else {
                LiveView(onOpenRoom: openLiveRoom)
                    .scrollEdgeEffectHidden(true, for: .bottom)
            }
        case .home:
            if !account.hasRestoredLocalSession {
                sessionRestoringPlaceholder(title: String(localized: "推荐"), barFollowsCollapse: false)
            } else {
                HomeView(isSelected: displayedTab == .home)
                    .scrollEdgeEffectHidden(true, for: .bottom)
            }
        case .following:
            FollowingView(onOpenLiveRoom: { openLiveRoom($0, sourceID: $1) })
                .scrollEdgeEffectHidden(true, for: .bottom)
        case .watchLater, .favorites, .history:
            // 列表只在首次出现时加载，换账号后要整页重建，否则会留着上个账号的内容。
            LibraryTabPage(tab: tab)
                .id(account.sessionID)
        case .offlineCache:
            NavigationStack {
                OfflineCacheView(cache: offlineCache, showsDownloads: cacheNavigation.requestID != nil, isTabRoot: true)
            }
            .id(cacheNavigation.requestID)
            .onAppear { OrientationController.enterPortrait() }
        case .search:
            EmptyView()
        }
    }

    private func sessionRestoringPlaceholder(title: String, barFollowsCollapse: Bool) -> some View {
        NavigationStack {
            LoadingTaskAnchor()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(uiColor: .systemGroupedBackground))
                .rootPageChrome(title: title, barFollowsCollapse: barFollowsCollapse)
        }
        .scrollEdgeEffectHidden(true, for: .bottom)
    }

    private var visibleTabs: [MainTab] {
        MainTabSettings.visible(order: tabOrder, hidden: hiddenTabs,
                                revealing: displayedTab == .offlineCache ? .offlineCache : nil)
    }

    private func submitSearch(_ keyword: String?) {
        search.submit(keyword: keyword)
        guard search.hasSubmittedSearch else { return }
        // 仅收起键盘，不退出搜索会话（把 isSearchFocused 置 false 会让系统清空 query）。
        dismissKeyboard()
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func openLiveRoom(_ room: LiveRoom, sourceID: String) {
        nowPlaying.openLive(room, from: sourceID)
    }

    /// 选择与标签高亮立即切换，只为新页面内容添加淡入。
    private var tabSelection: Binding<MainTab> {
        Binding(
            get: { displayedTab },
            set: { switchTab(to: $0) }
        )
    }

    private func switchTab(to tab: MainTab) {
        // 重复点当前 Tab 是"回到顶部/刷新"的手势，
        // 由 TabReselectionObserver 单独接管，这里不插手。
        guard tab != displayedTab else { return }

        tabSwitchTask?.cancel()

        // 切换标签时仅收起键盘，保留搜索页会话状态与已搜结果。
        dismissKeyboard()
        guard animatesPageEntrance, tab != .search else {
            finishTabEntrance()
            displayedTab = tab
            return
        }

        tabContentOpacity = 0
        displayedTab = tab

        let fadeIn = AnimationSpeedSettings.tabFade
        tabSwitchTask = Task { @MainActor in
            // 隔一帧再启动：同一帧内改两次状态会被合并成"没有动画"。
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: fadeIn)) { tabContentOpacity = 1 }
        }
    }

    private var animatesPageEntrance: Bool {
        !reduceMotion
    }

    private func finishTabEntrance() {
        tabSwitchTask?.cancel()
        tabSwitchTask = nil
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { tabContentOpacity = 1 }
    }
}

#Preview {
    RootView()
}

/// Isolate playback/loading state from RootView.body so play/pause/buffer changes
/// never rebuild the root TabView or any mounted tab.
private struct OnlinePlaybackOfflineBridge: View {
    let nowPlaying: NowPlayingStore
    let offlineCache: OfflineCacheStore

    private var onlinePlaybackActive: Bool {
        nowPlaying.offline == nil && (nowPlaying.player != nil || nowPlaying.livePlayer != nil)
            && (nowPlaying.isLoading || nowPlaying.isPlaying)
    }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: onlinePlaybackActive) { [active = onlinePlaybackActive] in
                await offlineCache.service.setOnlinePlaybackActive(active)
            }
    }
}

private struct SystemPiPStateBridge: View {
    let coordinator: SystemPiPCoordinator
    let floatingHost: FloatingMiniPlayerWindowController
    let nowPlaying: NowPlayingStore
    let castSession: CastSessionModel
    let miniPlayerEnabled: Bool
    let autoBackgroundPiPEnabled: Bool
    let isMinePresented: Bool

    private var syncToken: Int {
        var hasher = Hasher()
        hasher.combine(miniPlayerEnabled)
        hasher.combine(autoBackgroundPiPEnabled)
        hasher.combine(isMinePresented)
        hasher.combine(nowPlaying.modalVideoPresenters.count)
        hasher.combine(nowPlaying.hasMedia)
        hasher.combine(nowPlaying.isExpanded)
        hasher.combine(nowPlaying.showsInAppMiniPlayer)
        hasher.combine(nowPlaying.isPlaying)
        hasher.combine(nowPlaying.livePlayer != nil)
        hasher.combine(nowPlaying.activeSession.map(ObjectIdentifier.init))
        hasher.combine(castSession.isCastModeActive)
        return hasher.finalize()
    }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear {
                nowPlaying.pipCoordinator = coordinator
                nowPlaying.castSession = castSession
                coordinator.bind(store: nowPlaying, castSession: castSession)
            }
            .onChange(of: syncToken) {
                nowPlaying.pipCoordinator = coordinator
                nowPlaying.castSession = castSession
                coordinator.syncState()
                if nowPlaying.showsInAppMiniPlayer {
                    floatingHost.bringToFrontIfNeeded()
                }
            }
    }
}

/// Search typing observes the query inside its own tab, leaving the root's
/// player presentation, tab configuration and account lifecycle unaffected.
private struct RootSearchPage: View {
    let search: SearchViewModel
    @Binding var isFocused: Bool
    let onSubmit: (String?) -> Void

    var body: some View {
        NavigationStack {
            SearchPage(viewModel: search, isFocused: $isFocused, onSubmit: onSubmit)
        }
        .task(id: search.trimmedQuery) { await search.loadSuggestions() }
        .onChange(of: search.trimmedQuery) {
            if search.trimmedQuery.isEmpty { search.reset() }
        }
    }
}
