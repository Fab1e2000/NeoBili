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
    private let offlineCache: OfflineCacheStore
    @State private var account = AccountStore()
    @State private var feedback = ActionFeedback()
    @State private var castSession = CastSessionModel(service: ApplicationServices.live.cast)
    @State private var appUpdate: AppUpdateStore
    @State private var themeIcon = ThemeIconController(endpoint: .uiKit)
    @AppStorage(MainTabSettings.orderKey) private var tabOrder = MainTabSettings.stored(MainTabSettings.defaultOrder)
    @AppStorage(MainTabSettings.hiddenKey) private var hiddenTabs: String?
    @AppStorage(PlaybackWindowSettings.storageKey) private var miniPlayerEnabled = PlaybackWindowSettings.defaultValue
    @AppStorage(AppTheme.storageKey) private var themeID = AppTheme.defaultID
    @State private var search = SearchViewModel()
    @State private var isSearchFocused = false
    @Environment(\.scenePhase) private var scenePhase
    @Namespace private var videoTransition

    /// 设置页那根滑杆选的档位。写在根视图上，改完立刻全 App 生效。
    @AppStorage(AppTextSize.storageKey) private var textSizeIndex = AppTextSize.defaultIndex
    /// 内容过滤同样在根视图转成环境值，所有列表即时响应设置变化。
    @AppStorage(PortraitVideoFilterSettings.storageKey) private var hidesPortraitVideos = PortraitVideoFilterSettings.defaultValue

    /// 主页面切换只为新内容淡入；速度由 AnimationSpeedSettings 固定。
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(CardAnimationSettings.masterKey) private var cardAnimationsEnabled = CardAnimationSettings.defaultValue
    @AppStorage(CardAnimationSettings.pageEnterKey) private var pageEntranceEnabled = CardAnimationSettings.defaultValue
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

    private var onlinePlaybackActive: Bool {
        nowPlaying.offline == nil && (nowPlaying.player != nil || nowPlaying.livePlayer != nil)
            && (nowPlaying.isLoading || nowPlaying.isPlaying)
    }

    var body: some View {
        TabView(selection: tabSelection) {
            // 顺序和显示与否来自设置；各页以自身为 id，调整顺序不会重建页面和丢失状态。
            ForEach(visibleTabs) { tab in
                Tab(tab.title, systemImage: tab.systemImage, value: tab) {
                    page(for: tab)
                }
            }
            Tab(MainTab.search.title, systemImage: MainTab.search.systemImage, value: MainTab.search, role: .search) {
                RootSearchPage(search: search, isFocused: $isSearchFocused, onSubmit: submitSearch)
                .tint(.primary)
                .background {
                    Color(uiColor: .systemBackground).ignoresSafeArea()
                }
            }
        }
        .background {
            TabReselectionObserver {
                guard !nowPlaying.isExpanded, !nowPlaying.isServiceSheetPresented else { return }
                if displayedTab == .search {
                    isSearchFocused = true
                } else {
                    NotificationCenter.default.post(name: .mainTabReselected, object: displayedTab)
                }
            }.frame(width: 0, height: 0)
        }
        .tint(AppTheme.selected(themeID).color)
        .tabBarMinimizeBehavior(miniPlayerEnabled && !nowPlaying.holdsTabBarMinimize ? .onScrollDown : .never)
        .onChange(of: StallContext(selectedTab: displayedTab.rawValue, playerExpanded: nowPlaying.isExpanded,
                                   playing: nowPlaying.isPlaying), initial: true) { _, context in
            StallMonitor.shared.context = context
        }
        .onChange(of: miniPlayerEnabled) { nowPlaying.applyMiniPlayerSetting() }
        .tabMiniPlayerHost(isActive: { !nowPlaying.isServiceSheetPresented }, transitionNamespace: videoTransition)
        // 提示浮层只包住 TabView，不要包住下面那个 fullScreenCover。
        //
        // 浮层内部带一个 `.animation(value:)`，把它套在 cover 外面时，每次提示
        // 出现/消失都会给整条链路（含 cover 和它的 zoom 转场）开一次动画事务，
        // 视频页重新 present 时会因此被构建两遍，出现两个渲染容器互相抢渲染层。
        .actionFeedbackOverlay()
        // 视频页由最外层持有，播放器和整页状态统一由 NowPlayingStore 管理；
        // 视频页退出后由 store 将播放器交给小窗，关闭小窗时才释放。
        .videoPagePresenter(isActive: { !nowPlaying.isServiceSheetPresented }, namespace: videoTransition)
        // 「我的」页面由根部统一呈现；各页头像通过环境里的 openMine 打开它。
        .mineSheetHost()
        #if PERFORMANCE_DEMO
        .overlay(alignment: .topTrailing) { PerformanceDemoControl(store: nowPlaying) }
        #endif
        // 底部内容直接延伸，不加系统渐变模糊。
        .scrollEdgeEffectHidden(true, for: .bottom)
        .appTheme()
        .appFontStyle()
        .modifier(AppAuthorizationRecovery(account: account))
        .environment(nowPlaying)
        .environment(\.offlineCacheNavigation, cacheNavigation)
        .environment(\.videoPreparation, nowPlaying.preparationCache)
        .environment(account)
        .environment(feedback)
        .environment(\.castSession, castSession)
        .environment(appUpdate)
        .environment(themeIcon)
        .environment(\.videoTransitionNamespace, videoTransition)
        .environment(\.tabContentOpacity, tabContentOpacity)
        .environment(\.hidesPortraitVideos, hidesPortraitVideos)
        // 全 App 的文字大小由设置页那根滑杆决定，不跟随系统的动态字体——
        // 两套缩放同时生效的话，同一个界面在不同设备上会被叠加缩放两次。
        // 在这里注入等于把系统档位整个覆盖掉。
        .dynamicTypeSize(AppTextSize.size(at: textSizeIndex))
        // 冷启动时用 Keychain 里可能存在的登录凭据恢复会话；
        // 「我的」页在恢复完成前不会闪出登录按钮。
        .task { await account.restoreSessionIfNeeded() }
        .task { await appUpdate.checkAutomaticallyIfNeeded() }
        .task(id: onlinePlaybackActive) { [active = onlinePlaybackActive] in
            await offlineCache.service.setOnlinePlaybackActive(active)
        }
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
            if nowPlaying.offline == nil { nowPlaying.close() }
            Task { await OfflineCacheComposition.repository.accountDidChange() }
        }
        .onChange(of: cacheNavigation.requestID) { _, request in
            guard request != nil else { return }
            if nowPlaying.isExpanded { nowPlaying.dismissVideoPage() }
            switchTab(to: .offlineCache)
        }
        // 当前页被隐藏时切到第一个仍显示的标签。
        .onChange(of: visibleTabs) { _, visible in
            if displayedTab != .search, !visible.contains(displayedTab), let first = visible.first {
                switchTab(to: first)
            }
        }
    }

    @ViewBuilder
    private func page(for tab: MainTab) -> some View {
        switch tab {
        case .live:
            LiveView(onOpenRoom: openLiveRoom)
                .tint(.primary)
        case .home:
            HomeView(isSelected: displayedTab == .home)
                .tint(.primary)
        case .following:
            FollowingView(onOpenLiveRoom: { openLiveRoom($0, sourceID: "following-live") })
                .tint(.primary)
        case .watchLater, .favorites, .history:
            // 列表只在首次出现时加载，换账号后要整页重建，否则会留着上个账号的内容。
            LibraryTabPage(tab: tab)
                .id(account.sessionID)
                .tint(.primary)
        case .offlineCache:
            NavigationStack {
                OfflineCacheView(cache: offlineCache, showsDownloads: cacheNavigation.requestID != nil)
            }
            .id(cacheNavigation.requestID)
            .tint(.primary)
            .onAppear { OrientationController.enterPortrait() }
        case .search:
            EmptyView()
        }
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
        !reduceMotion && cardAnimationsEnabled && pageEntranceEnabled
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
