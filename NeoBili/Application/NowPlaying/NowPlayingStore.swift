import NeoBiliDomain
import Foundation
import SwiftUI

/// 评论列表滚动偏移的非观察盒子，见 `NowPlayingStore.commentScrollBox`。
@MainActor
final class CommentScrollBox {
    var offset: CGFloat = 0
}

/// Per-ID transition source slot: opening/dismissing a video invalidates at most
/// 2 cards (old active & new active) instead of every mounted card across all tabs.
@MainActor @Observable
private final class TransitionSourceSlot {
    var source: MediaPresentationState.Source
    init(_ source: MediaPresentationState.Source) { self.source = source }
}

/// 视频、直播及详情页面的持久状态。
/// 开启「应用内小窗」时，播放中退出详情先 zoom 回原卡片，缩放完成后由应用内可拖拽悬浮小窗淡入接管；
/// 切出应用时由「切出应用自动画中画」决定是否无缝拉起系统画中画。
@MainActor
@Observable
final class NowPlayingStore {
    /// 播放配置每次新建播放器时从系统设置现读（见 `VideoPlaybackConfiguration.current`），
    /// 设置页改完清晰度，下一个打开的视频就生效。
    var playbackConfiguration: VideoPlaybackConfiguration {
        VideoPlaybackConfiguration.current
    }

    private(set) var isReplacingVideo = false
    private var previousAspectRatio: Double?
    @ObservationIgnored private var aspectRatioTimeout: Task<Void, Never>?

    /// 当前点播路由；收起到缩略播放器时仍保留。直播使用 livePlayer。
    private(set) var route: VideoDetailRoute?
    private(set) var detailViewModel: VideoDetailViewModel?
    private(set) var commentsViewModel: CommentsViewModel?
    private(set) var player: PlayerViewModel?
    private(set) var livePlayer: LivePlayerModel?
    private(set) var offline: OfflinePlaybackDescriptor?
    private var offlineService: OfflineCacheService?
    private var offlineOpenRequest = UUID()
    private var hasRequestedPlayback = false
    var isWaitingForPlayback: Bool { route != nil && !hasRequestedPlayback }

    var hasMedia: Bool { route != nil || livePlayer != nil }
    var activeSession: MPVPlayerSession? { livePlayer?.session ?? player?.session }
    var hasRenderedFirstFrame: Bool { livePlayer?.hasRenderedFirstFrame ?? player?.hasRenderedFirstFrame ?? false }
    var isPlaying: Bool { livePlayer?.isPlaying ?? player?.isPlaying ?? false }
    var isLoading: Bool { livePlayer?.isLoading ?? player?.isLoading ?? true }

    func togglePlayback() {
        if let livePlayer { livePlayer.togglePlayback() }
        else if let player { player.togglePlayPause() }
        else { requestPlayback() }
    }

    func exitCasting(in castSession: CastSessionModel) async {
        if let player, castSession.isCasting(mediaID: player.castMediaID) {
            await player.resumeAfterCasting(in: castSession)
        } else if let livePlayer, castSession.isCasting(mediaID: livePlayer.castMediaID) {
            await livePlayer.resumeAfterCasting(in: castSession)
        } else if castSession.isCastModeActive {
            await castSession.stopCasting()
        }
    }

    func requestPlayback() {
        guard route != nil, !hasRequestedPlayback else { return }
        hasRequestedPlayback = true
        startPlayerIfPossible()
    }

    /// 描述视频导航栈中的一层（已挂起的底层或当前活跃顶层）。
    struct VideoLayerDescriptor: Identifiable, Equatable {
        let id: UUID
        let entrySourceID: String
        let isLive: Bool
        let livePlayerID: ObjectIdentifier?
    }

    /// 挂起在导航栈底层的视频页状态快照：释放解码器，同时保留页面内容、滚动位置与播放进度，
    /// 供上层 UP 主主页左滑返回时无闪烁还原并自动续播。
    struct SuspendedVideoLayer: Identifiable {
        let id: UUID
        let entrySourceID: String
        let route: VideoDetailRoute
        let selectedCid: Int?
        let savedPlaybackTime: TimeInterval?
        var detailViewModel: VideoDetailViewModel?
        var commentsViewModel: CommentsViewModel?
        let section: VideoPageSection
        let isDescriptionExpanded: Bool
        let descriptionScroll: VideoDescriptionScrollState
        let commentScrollBox: CommentScrollBox
        let history: PlaybackNavigationHistory
        let visitedBvids: Set<String>
        let inlineAspectRatio: Double?
    }

    private static let maxDetailedSuspendedLayers = 8

    func openLive(_ room: LiveRoom, from sourceID: String) {
        if shouldNestNewPresentation {
            suspendActiveLayer()
        }
        let isSameRoom = livePlayer?.room.roomID == room.roomID
        if !isSameRoom {
            closeActiveMedia(cancellingOfflineOpen: true)
            let services = dependencies.services
            let model = LivePlayerModel(room: room,
                roomLoader: { try await services.streaming.roomInfo(roomID: $0) },
                playbackLoader: { try await services.streaming.playback(roomID: $0, quality: $1) },
                systemMedia: dependencies.systemMedia)
            model.session.surfaceOwnership.onPageHostMounted = { [weak self] in
                self?.pipCoordinator?.syncState()
            }
            livePlayer = model
            model.requestLoad()
        }
        isVideoPageDismissalInProgress = false
        isVideoPageInteractionInProgress = false
        dismissalPlaybackPhase = nil
        requestPageExpansion(from: sourceID, reusingActiveMiniPlayer: isSameRoom)
    }

    /// Per-ID transition source slots: opening/dismissing a video invalidates at most
    /// 2 cards (old active & new active) instead of every mounted card across all tabs.
    @ObservationIgnored private var transitionSourceSlots: [String: TransitionSourceSlot] = [:]
    @ObservationIgnored private var observedActiveSourceID = ""

    private var presentationState = MediaPresentationState() {
        didSet {
            let nextID = presentationState.activeSourceID
            if nextID != observedActiveSourceID {
                let previousID = observedActiveSourceID
                observedActiveSourceID = nextID
                if !previousID.isEmpty, let oldSlot = transitionSourceSlots[previousID] {
                    oldSlot.source = .content(previousID)
                }
                if !nextID.isEmpty, let newSlot = transitionSourceSlots[nextID] {
                    newSlot.source = .player
                }
            }
        }
    }
    var videoPresentation: MediaPresentationState.Destination? { presentationState.destination }

    /// The native cover's item is the single source of presentation state.
    var isExpanded: Bool {
        get { presentationState.destination != nil }
        set { presentationState.destination = newValue ? .player : nil }
    }
    @ObservationIgnored weak var pipCoordinator: SystemPiPCoordinator?
    @ObservationIgnored weak var castSession: CastSessionModel?
    var settingsDefaults: UserDefaults { defaults }
    let miniPlayerPosition: FloatingMiniPlayerPositionStore

    private(set) var modalVideoPresenters: [UUID] = []
    var modalVideoPresenterCount: Int { modalVideoPresenters.count }
    private(set) var openEventRevision = 0
    private(set) var lastVideoChangeWasAutomatic = false
    private(set) var activeLayerID: UUID?
    private(set) var suspendedLayers: [SuspendedVideoLayer] = []
    @ObservationIgnored private var layerHosts: [UUID: UUID] = [:]
    @ObservationIgnored private var layersWithSubpage: Set<UUID> = []
    private(set) var isMiniPlayerPresented = false
    private(set) var isCastMiniPlayerDismissed = false

    /// 任一视频层（含底下已挂起、上层正显示 UP 主主页的层）仍覆盖在浏览层之上。
    var hasOpenVideoLayer: Bool { isExpanded || !suspendedLayers.isEmpty }

    private var activeLayerHasSubpage: Bool {
        activeLayerID.map { layersWithSubpage.contains($0) } ?? false
    }

    private var shouldNestNewPresentation: Bool {
        guard isExpanded, livePlayer == nil, offline == nil, route != nil else { return false }
        if activeLayerHasSubpage { return true }
        if let activeModal = modalVideoPresenters.last,
           let activeLayerID,
           layerHosts[activeLayerID] != activeModal {
            return true
        }
        return false
    }

    func setLayerHasSubpage(_ id: UUID, hasSubpage: Bool) {
        if hasSubpage {
            layersWithSubpage.insert(id)
        } else {
            layersWithSubpage.remove(id)
        }
    }

    func suspendedLayer(for id: UUID) -> SuspendedVideoLayer? {
        suspendedLayers.last(where: { $0.id == id })
    }

    func assignHost(_ hostID: UUID, toLayer layerID: UUID) {
        layerHosts[layerID] = hostID
    }

    func presentedLayers(forHost hostID: UUID, isActiveHost: Bool) -> [VideoLayerDescriptor] {
        var layers: [VideoLayerDescriptor] = []
        for layer in suspendedLayers {
            let assigned = layerHosts[layer.id]
            if assigned == hostID || (assigned == nil && isActiveHost) {
                layers.append(VideoLayerDescriptor(
                    id: layer.id,
                    entrySourceID: layer.entrySourceID,
                    isLive: false,
                    livePlayerID: nil
                ))
            }
        }
        if isExpanded, let id = activeLayerID {
            let assigned = layerHosts[id]
            if assigned == hostID || (assigned == nil && isActiveHost) {
                layers.append(VideoLayerDescriptor(
                    id: id,
                    entrySourceID: presentationState.entrySourceID,
                    isLive: livePlayer != nil,
                    livePlayerID: livePlayer.map(ObjectIdentifier.init)
                ))
            }
        }
        return layers
    }

    func hasPresentedLayers(forHost hostID: UUID, isActiveHost: Bool) -> Bool {
        !presentedLayers(forHost: hostID, isActiveHost: isActiveHost).isEmpty
    }

    func registerModalVideoPresenter(_ id: UUID) {
        guard !modalVideoPresenters.contains(id) else { return }
        modalVideoPresenters.append(id)
    }

    func unregisterModalVideoPresenter(_ id: UUID) {
        modalVideoPresenters.removeAll { $0 == id }
        if !isExpanded, modalVideoPresenters.isEmpty,
           let topSuspended = suspendedLayers.last,
           !layersWithSubpage.contains(topSuspended.id) {
            restoreSuspendedLayerIfNeeded(topSuspended.id)
        }
    }

    private(set) var isVideoPageDismissalInProgress = false
    private(set) var isVideoPageInteractionInProgress = false
    private(set) var dismissalPlaybackPhase: InlineVideoPlaybackPhase?
    /// 为 true 时进场 zoom 起点迁移为应用内悬浮小窗位置（而非首页卡片）。
    private(set) var usesMiniPlayerZoomTransition = false

    var isCastingActive: Bool { castSession?.isCastModeActive == true }

    /// 退出视频页后是否会进入应用内悬浮小窗（退场 zoom 仍回落到原卡片，完成后浮窗淡入）。
    var willEnterMiniPlayerOnDismiss: Bool { shouldKeepSessionOnDismiss }

    /// 应用内悬浮小窗是否应显示（视频页退场缩放进行中保持隐藏，避免双画面重叠，zoom 落定后淡入接管图层）。
    var showsInAppMiniPlayer: Bool {
        guard !isExpanded, !isVideoPageDismissalInProgress else { return false }
        if isCastingActive { return !isCastMiniPlayerDismissed }
        return isMiniPlayerPresented && hasMedia
    }

    var miniPlayerAspectRatio: Double? {
        livePlayer?.displayAspectRatio ?? activeSession?.displayAspectRatio ?? inlineAspectRatio
    }

    private var shouldKeepSessionOnDismiss: Bool {
        PiPPolicy.inAppMiniPlayerMode(
            inAppEnabled: PlaybackWindowSettings.isEnabled(in: defaults),
            hasMedia: hasMedia,
            isPlaying: isPlaying || dismissalPlaybackPhase == .playing,
            isLive: livePlayer != nil,
            isCasting: isCastingActive
        ) != nil
    }

    var section: VideoPageSection = .description
    private(set) var awaitsPageEntrance = false
    /// 进场放大动画期间锁定播放器画幅，避免详情中途返回导致内容区顶边无动画硬跳。
    private var entranceAspectRatio: Double?
    var presentedDetailModel: VideoDetailViewModel? { awaitsPageEntrance ? nil : detailViewModel }

    var isDescriptionExpanded = false
    private(set) var selectedCid: Int?
    private var pendingStartTime: TimeInterval?

    /// 两个列表各自的滚动位置，切换视频页内容时回到原处。
    var descriptionScroll = VideoDescriptionScrollState()
    /// 评论集合视图的实际滚动偏移。逐帧写入，放在不参与观察的盒子里，
    /// 避免滚动本身触发整页 body 重算。
    @ObservationIgnored private(set) var commentScrollBox = CommentScrollBox()

    /// Keep the entry identity for diagnostics; only the matching source moves.
    var transitionSourceID: String { presentationState.entrySourceID }
    /// 当前缩放转场（进场或退场）应对齐的来源视图 ID。
    var activeTransitionSourceID: String { presentationState.activeSourceID }

    func matchedTransitionSource(for id: String) -> MediaPresentationState.Source {
        if let slot = transitionSourceSlots[id] { return slot.source }
        let initial: MediaPresentationState.Source = id == observedActiveSourceID ? .player : .content(id)
        let slot = TransitionSourceSlot(initial)
        if transitionSourceSlots.count >= 512 {
            // Keep active slot and prune stale offscreen slots.
            transitionSourceSlots = transitionSourceSlots.filter { $0.key == observedActiveSourceID }
        }
        transitionSourceSlots[id] = slot
        return slot.source
    }

    /// 进场从点击的卡片原地 zoom 展开；如果正在悬浮小窗中点回同一条视频，则直接从小窗位置 zoom 展开。
    private func requestPageExpansion(from cardID: String, reusingActiveMiniPlayer: Bool = false) {
        presentationState.prepareSource(cardID)
        let expandFromMini = reusingActiveMiniPlayer && showsInAppMiniPlayer && !isExpanded
        usesMiniPlayerZoomTransition = expandFromMini
        if expandFromMini {
            awaitsPageEntrance = false
        }
        if !isExpanded || activeLayerID == nil {
            activeLayerID = UUID()
        }
        isCastMiniPlayerDismissed = false
        activeSession?.surfacePresentation = .page
        isMiniPlayerPresented = false
        isExpanded = true
        pipCoordinator?.syncState()
    }

    /// 视频页里点相关视频是就地替换，这里记着来路，供左上角返回按钮逐级回退。
    private var history = PlaybackNavigationHistory()
    /// 当前会话已播过的稿件，用于自动连播跳过重复推荐。
    private var visitedBvids: Set<String> = []
    private var loadTasks: [Task<Void, Never>] = []
    @ObservationIgnored private var commentLoadTask: Task<Void, Never>?
    private var playerLoadTask: Task<Void, Never>?
    private var detailLoadTask: Task<Void, Never>?
    private let detailModelFactory: @MainActor (VideoDetailRoute, VideoDetail?) -> VideoDetailViewModel
    private let offlineGroupEntryIDsProvider: @MainActor (String) -> [String]

    var preparationCache: VideoPreparationCache { dependencies.preparation }
    private let dependencies: PlaybackDependencies
    private let defaults: UserDefaults

    init(configuration: VideoPlaybackConfiguration = .fastStart, defaults: UserDefaults = .standard,
         detailModelFactory: (@MainActor (VideoDetailRoute) -> VideoDetailViewModel)? = nil,
         offlineGroupEntryIDsProvider: (@MainActor (String) -> [String])? = nil,
         dependencies: PlaybackDependencies = .live) {
        // configuration 形参保留给测试注入使用；线上路径每次都读 `.current`。
        _ = configuration
        self.defaults = defaults
        self.miniPlayerPosition = FloatingMiniPlayerPositionStore(defaults: defaults)
        self.dependencies = dependencies
        self.offlineGroupEntryIDsProvider = offlineGroupEntryIDsProvider ?? { groupID in
            OfflineCacheStore.shared.entries(in: groupID).map(\.id)
        }
        self.detailModelFactory = { route, cached in
            if let detailModelFactory { return detailModelFactory(route) }
            return VideoDetailViewModel(bvid: route.bvid, aid: route.aid ?? 0, playbackEntry: route.playbackEntry,
                likeStore: dependencies.likes, relationStore: dependencies.relations, services: dependencies.services,
                cachedDetail: cached,
                fetchDetail: { try await dependencies.preparation.detail(for: $0) })
        }
    }

    var canGoBack: Bool { history.canGoBack }

    /// 正在播放的分P。入口已经给了 cid 时立刻有值，播放器不必等详情接口。
    var activeCid: Int? {
        if let selectedCid { return selectedCid }
        guard let detail = detailViewModel?.detail else { return nil }
        if let part = route?.initialPart,
           let matched = detail.pages.first(where: { $0.page == part }) {
            return matched.cid
        }
        return detail.cid
    }

    /// DASH 编码尺寸可能尚未计入旋转。等待换片时优先采用分 P 元数据或解码画幅。
    private var trustedAspectRatio: Double? {
        if player?.hasDecodedAspectRatio == true, let ratio = player?.displayAspectRatio { return ratio }
        guard let dimension = route?.dimension(for: activeCid, detail: detailViewModel?.detail) else { return nil }
        return InlineVideoLayout.aspectRatio(width: dimension.width, height: dimension.height, rotation: dimension.rotate)
    }

    var holdsReplacementLayout: Bool {
        previousAspectRatio != nil && trustedAspectRatio == nil
    }

    var inlineAspectRatio: Double? {
        if awaitsPageEntrance, let entranceAspectRatio { return entranceAspectRatio }
        if let ratio = trustedAspectRatio { return ratio }
        return previousAspectRatio ?? player?.displayAspectRatio
    }

    // MARK: - 打开与关闭

    /// 从推荐页、搜索页或 UP 主主页的卡片打开。
    /// 若当前视频页正展示 UP 主主页等子页面，则挂起当前层并从新卡片原地 zoom 压入新视频层；
    /// 否则点的是正在播的那个视频时只重新显示，不重新加载，进度也不会丢。
    func open(_ newRoute: VideoDetailRoute, from sourceID: String) {
        openEventRevision &+= 1
        lastVideoChangeWasAutomatic = false
        if shouldNestNewPresentation {
            suspendActiveLayer()
        } else if livePlayer != nil || offline != nil {
            closeActiveMedia(cancellingOfflineOpen: true)
        }
        isVideoPageDismissalInProgress = false
        isVideoPageInteractionInProgress = false
        dismissalPlaybackPhase = nil
        if route?.bvid == newRoute.bvid {
            applyInPlaceNavigation(from: newRoute)
            requestPageExpansion(from: sourceID, reusingActiveMiniPlayer: true)
            return
        }
        // 打开另一条完全不同的视频时，旧悬浮小窗直接原地消失，新视频从新卡片原生 zoom 展开。
        isMiniPlayerPresented = false
        isCastMiniPlayerDismissed = false
        history.reset()
        visitedBvids.removeAll()
        if !isExpanded { awaitsPageEntrance = true }
        start(newRoute)
        requestPageExpansion(from: sourceID)
    }

    /// 将当前活跃视频页挂起到栈底：保存播放进度与页面状态，立刻释放解码器。
    private func suspendActiveLayer() {
        guard let route, let layerID = activeLayerID else { return }
        player?.savePlaybackProgress()
        let savedTime: TimeInterval? = {
            if let current = player?.currentTime, current.isFinite, current > 0 {
                return current
            }
            return pendingStartTime
        }()
        let snapshot = SuspendedVideoLayer(
            id: layerID,
            entrySourceID: presentationState.entrySourceID,
            route: route,
            selectedCid: activeCid,
            savedPlaybackTime: savedTime,
            detailViewModel: detailViewModel,
            commentsViewModel: commentsViewModel,
            section: section,
            isDescriptionExpanded: isDescriptionExpanded,
            descriptionScroll: descriptionScroll,
            commentScrollBox: commentScrollBox,
            history: history,
            visitedBvids: visitedBvids,
            inlineAspectRatio: inlineAspectRatio
        )
        suspendedLayers.append(snapshot)
        trimBuriedSuspendedLayerCaches()
        let preservedHost = layerHosts[layerID]
        let hadSubpage = layersWithSubpage.contains(layerID)
        closeActiveMedia(cancellingOfflineOpen: true)
        if let preservedHost {
            layerHosts[layerID] = preservedHost
        }
        if hadSubpage {
            layersWithSubpage.insert(layerID)
        }
    }

    private func trimBuriedSuspendedLayerCaches() {
        let excess = suspendedLayers.count - Self.maxDetailedSuspendedLayers
        guard excess > 0 else { return }
        for index in 0..<excess {
            suspendedLayers[index].detailViewModel = nil
            suspendedLayers[index].commentsViewModel = nil
        }
    }

    /// 从 UP 主主页返回挂起的底层视频页时调用：清理上层小窗残留，还原页面状态并自动继续播放。
    func restoreSuspendedLayerIfNeeded(_ layerID: UUID) {
        guard !isExpanded, let index = suspendedLayers.lastIndex(where: { $0.id == layerID }),
              index == suspendedLayers.count - 1 else {
            return
        }
        let snapshot = suspendedLayers.remove(at: index)
        let preservedHost = layerHosts[snapshot.id]
        closeActiveMedia(cancellingOfflineOpen: true)
        if let preservedHost {
            layerHosts[snapshot.id] = preservedHost
        }
        route = snapshot.route
        selectedCid = snapshot.selectedCid
        pendingStartTime = snapshot.savedPlaybackTime
        detailViewModel = snapshot.detailViewModel
        commentsViewModel = snapshot.commentsViewModel
        section = snapshot.section
        isDescriptionExpanded = snapshot.isDescriptionExpanded
        descriptionScroll = snapshot.descriptionScroll
        commentScrollBox = snapshot.commentScrollBox
        history = snapshot.history
        visitedBvids = snapshot.visitedBvids
        activeLayerID = snapshot.id
        awaitsPageEntrance = false
        entranceAspectRatio = nil
        usesMiniPlayerZoomTransition = false
        isVideoPageDismissalInProgress = false
        isVideoPageInteractionInProgress = false
        dismissalPlaybackPhase = nil
        isMiniPlayerPresented = false
        isCastMiniPlayerDismissed = false
        presentationState.prepareSource(snapshot.entrySourceID)
        isExpanded = true
        presentationState.completeEntrance(returningTo: snapshot.entrySourceID)
        hasRequestedPlayback = true

        if detailViewModel == nil {
            let cached = preparationCache.cachedDetail(for: snapshot.route.bvid)
            let viewModel = detailModelFactory(snapshot.route, cached)
            detailViewModel = viewModel
            loadDetail(viewModel)
            loadTasks = [
                Task { await viewModel.loadRelated() },
                Task { await viewModel.loadEntryExtras() }
            ]
        } else if let viewModel = detailViewModel {
            if viewModel.detail == nil {
                retryDetail()
            } else {
                loadTasks = [
                    Task { await viewModel.loadRelated() },
                    Task { await viewModel.loadExtras() }
                ]
            }
        }
        if commentsViewModel == nil {
            buildCommentsIfNeeded(since: nil)
        } else {
            loadFirstComments()
        }
        startPlayerIfPossible()
        pipCoordinator?.syncState()
    }

    /// 评论视频链接保留返回路径；同一视频不重建播放会话，但支持定位分 P 或起播时间。
    func openCommentVideo(_ newRoute: VideoDetailRoute) {
        guard isExpanded, !shouldNestNewPresentation, route != nil, livePlayer == nil else {
            open(newRoute, from: "comment-link")
            return
        }
        openEventRevision &+= 1
        lastVideoChangeWasAutomatic = false
        if route?.bvid == newRoute.bvid {
            applyInPlaceNavigation(from: newRoute)
            return
        }
        if let route { history.record(route, activeCid: activeCid, detail: detailViewModel?.detail) }
        start(newRoute)
    }

    /// 视频页里点相关视频：就地换掉当前视频，旧的压进历史。
    func openRelated(_ video: VideoSummary) {
        openRelated(video, forceAutoPlay: false)
    }

    func openRelated(_ video: VideoSummary, forceAutoPlay: Bool,
                     preservesMiniPlayer: Bool = false, isAutomatic: Bool = false) {
        lastVideoChangeWasAutomatic = isAutomatic
        if let route {
            history.record(route, activeCid: activeCid, detail: detailViewModel?.detail)
        }
        start(
            VideoDetailRoute(
                video: video,
                playbackEntry: video.playbackEntry.source == .other ? .related : video.playbackEntry
            ),
            forceAutoPlay: forceAutoPlay,
            preservesMiniPlayer: preservesMiniPlayer
        )
    }

    /// 合集里选另一集：和点相关视频一样就地换片，旧的压进历史，
    /// 所以左上角返回能一级级退回原来那一集。
    func openEpisode(_ episode: UgcSeasonEpisode) {
        openEpisode(episode, forceAutoPlay: false)
    }

    func openEpisode(_ episode: UgcSeasonEpisode, forceAutoPlay: Bool,
                     preservesMiniPlayer: Bool = false, isAutomatic: Bool = false) {
        guard let bvid = episode.bvid else { return }
        lastVideoChangeWasAutomatic = isAutomatic
        let owner = detailViewModel?.detail?.owner
        if let route {
            history.record(route, activeCid: activeCid, detail: detailViewModel?.detail)
        }
        start(
            VideoDetailRoute(
                bvid: bvid,
                cid: episode.cid,
                cover: episode.arc?.pic,
                title: episode.title,
                artist: owner?.name, aid: episode.aid, playbackEntry: .collection,
                dimension: episode.dimension
            ),
            forceAutoPlay: forceAutoPlay,
            preservesMiniPlayer: preservesMiniPlayer
        )
    }

    /// 沿视频返回栈回退；到达栈底后按缩略播放器设置退出详情。
    func goBack() {
        if let previous = history.pop() {
            lastVideoChangeWasAutomatic = false
            start(previous)
        } else {
            dismissVideoPage()
        }
    }

    /// Move the matched source only after entrance finishes. The cover's native
    /// navigationTransition and its source ID remain unchanged throughout.
    func videoPageDidAppear() {
        guard isExpanded, hasMedia, !isVideoPageInteractionInProgress,
              !isVideoPageDismissalInProgress else { return }
        awaitsPageEntrance = false
        entranceAspectRatio = nil
        usesMiniPlayerZoomTransition = false
        presentationState.completeEntrance(returningTo: presentationState.entrySourceID)
    }

    /// UIKit begins the interactive transition before SwiftUI changes its binding.
    /// Freeze page layout now, without committing dismissal or pausing playback.
    func videoPageInteractionBegan() {
        guard isExpanded, hasMedia else { return }
        isVideoPageInteractionInProgress = true
        dismissalPlaybackPhase = InlineVideoPlaybackPhase(
            isPlaying: isPlaying,
            hasRenderedFirstFrame: hasRenderedFirstFrame,
            isLoading: isLoading
        )
    }

    func videoPageInteractionEnded(cancelled: Bool) {
        guard isVideoPageInteractionInProgress else { return }
        isVideoPageInteractionInProgress = false
        if cancelled, hasMedia {
            let wasDismissing = isVideoPageDismissalInProgress
            let resume = wasDismissing && dismissalPlaybackPhase == .playing
            isExpanded = true
            isMiniPlayerPresented = false
            isVideoPageDismissalInProgress = false
            dismissalPlaybackPhase = nil
            activeSession?.surfacePresentation = .page
            videoPageDidAppear()
            if wasDismissing {
                startPlayerIfPossible()
            }
            if resume {
                if let livePlayer { livePlayer.play() } else { player?.play() }
            }
        }
    }

    /// 退出播放页：播放中且开启「应用内小窗」（或正在投屏）时保留会话，
    /// 原生 zoom 动画先缩回原卡片，落定后由应用内浮窗淡入接管图层；否则暂停并在转场结束后释放会话。
    func dismissVideoPage() {
        guard !isVideoPageDismissalInProgress else { return }
        player?.savePlaybackProgress()
        guard hasMedia else { close(); return }
        dismissalPlaybackPhase = InlineVideoPlaybackPhase(
            isPlaying: isPlaying,
            hasRenderedFirstFrame: hasRenderedFirstFrame,
            isLoading: isLoading
        )
        isVideoPageDismissalInProgress = true
        let keepsSession = shouldKeepSessionOnDismiss
        if !keepsSession {
            livePlayer?.pause()
            player?.pause()
        }
        if isCastingActive {
            isCastMiniPlayerDismissed = false
        }
        isMiniPlayerPresented = keepsSession
        isExpanded = false
    }

    /// 点击应用内悬浮小窗或从应用外画中画点恢复按钮时调用：从小窗位置原生 zoom 展开回播放页。
    func expandFromMiniPlayer() {
        guard hasMedia else { return }
        isVideoPageDismissalInProgress = false
        isVideoPageInteractionInProgress = false
        dismissalPlaybackPhase = nil
        awaitsPageEntrance = false
        usesMiniPlayerZoomTransition = true
        isCastMiniPlayerDismissed = false
        if !isExpanded || activeLayerID == nil {
            activeLayerID = UUID()
        }
        presentationState.prepareSource(presentationState.entrySourceID)
        activeSession?.surfacePresentation = .page
        isMiniPlayerPresented = false
        isExpanded = true
        pipCoordinator?.syncState()
    }

    /// 跳转到其他顶层标签（如点击视频标签进入搜索页或查看离线缓存）时收起全部视频层；
    /// 若当前顶层正在播放且开启了悬浮小窗，仍按常规退场交由小窗续播。
    func dismissAllVideoPages() {
        for layer in suspendedLayers {
            layerHosts.removeValue(forKey: layer.id)
        }
        suspendedLayers.removeAll()
        layersWithSubpage.removeAll()
        if isExpanded {
            dismissVideoPage()
        }
    }

    func expandMiniPlayer() {
        expandFromMiniPlayer()
    }

    /// 投屏浮窗点「×」时仅隐藏应用内投屏浮窗，不停止电视投屏。
    func dismissCastMiniPlayer() {
        isCastMiniPlayerDismissed = true
        isMiniPlayerPresented = false
    }

    func applyMiniPlayerSetting() {
        pipCoordinator?.syncState()
        if !PlaybackWindowSettings.isEnabled(in: defaults),
           !isExpanded,
           !isVideoPageDismissalInProgress,
           !isCastingActive {
            close()
        }
    }

    /// 关闭当前活跃播放会话并彻底停止播放（保留已挂起的底层视频页）。
    func close() {
        closeActiveMedia(cancellingOfflineOpen: true)
    }

    /// 关闭全部视频层与播放会话（如切换账号时调用）。
    func closeAll() {
        suspendedLayers.removeAll()
        layersWithSubpage.removeAll()
        layerHosts.removeAll()
        closeActiveMedia(cancellingOfflineOpen: true)
    }

    private func closeActiveMedia(cancellingOfflineOpen: Bool) {
        pipCoordinator?.stopProgrammatically()
        releaseOffline(cancellingPendingOpen: cancellingOfflineOpen)
        awaitsPageEntrance = false
        entranceAspectRatio = nil
        livePlayer?.stop()
        livePlayer = nil
        cancelLoads()
        player?.stop()
        player = nil
        hasRequestedPlayback = false
        detailViewModel = nil
        commentsViewModel = nil
        route = nil
        pendingStartTime = nil
        history.reset()
        visitedBvids.removeAll()
        if let activeLayerID {
            layersWithSubpage.remove(activeLayerID)
            layerHosts.removeValue(forKey: activeLayerID)
        }
        activeLayerID = nil
        isExpanded = false
        isMiniPlayerPresented = false
        isCastMiniPlayerDismissed = false
        isVideoPageDismissalInProgress = false
        isVideoPageInteractionInProgress = false
        dismissalPlaybackPhase = nil
        usesMiniPlayerZoomTransition = false
    }

    /// Called after the system dismissal animation ends.
    /// The old dismissal callback may arrive after the user has tapped another
    /// card. In that case `open` has made the new page expanded again, so the
    /// stale callback must not tear down the new route and player.
    func finishDismissal() {
        guard !isExpanded else { return }
        usesMiniPlayerZoomTransition = false
        if let activeLayerID {
            layersWithSubpage.remove(activeLayerID)
            layerHosts.removeValue(forKey: activeLayerID)
        }
        activeLayerID = nil
        guard shouldKeepSessionOnDismiss else {
            closeActiveMedia(cancellingOfflineOpen: false)
            return
        }
        isVideoPageDismissalInProgress = false
        isVideoPageInteractionInProgress = false
        dismissalPlaybackPhase = nil
        if hasMedia {
            activeSession?.surfacePresentation = .mini
            isMiniPlayerPresented = true
            pipCoordinator?.syncState()
        } else {
            closeActiveMedia(cancellingOfflineOpen: true)
        }
    }

    // MARK: - 分P

    func selectPart(cid: Int) {
        selectPart(cid: cid, preservesPendingStartTime: false)
    }

    private func selectPart(cid: Int, preservesPendingStartTime: Bool) {
        guard selectedCid != cid else { return }
        if !preservesPendingStartTime { pendingStartTime = nil }
        previousAspectRatio = nil
        selectedCid = cid
        startPlayerIfPossible()
    }

    private func resolvedCid(for target: VideoDetailRoute, in detail: VideoDetail?) -> Int? {
        if let cid = target.cid { return cid }
        if let part = target.initialPart,
           let matched = detail?.pages.first(where: { $0.page == part }) {
            return matched.cid
        }
        return nil
    }

    private func applyInPlaceNavigation(from target: VideoDetailRoute) {
        if let detail = detailViewModel?.detail {
            if let targetCid = resolvedCid(for: target, in: detail), targetCid != activeCid {
                pendingStartTime = target.initialStartTime
                selectPart(cid: targetCid, preservesPendingStartTime: true)
                return
            }
        } else if target.cid != nil || target.initialPart != nil {
            route?.initialPart = target.initialPart
            if let cid = target.cid { selectedCid = cid }
        }
        guard let seekTime = target.initialStartTime else { return }
        if let player, player.hasRenderedFirstFrame, !player.isLoading {
            let clamped = player.duration.isFinite && player.duration > 0
                ? min(max(0, seekTime), max(0, player.duration - 1))
                : max(0, seekTime)
            Task { [weak self, weak player] in
                guard let self, let player, self.player === player else { return }
                await player.seek(to: clamped)
            }
        } else {
            pendingStartTime = seekTime
        }
    }

    // MARK: - 内部

    /// 换一个视频。整份状态归零后重新开始加载。
    private func start(_ newRoute: VideoDetailRoute, forceAutoPlay: Bool = false, preservesMiniPlayer: Bool = false) {
        let replacesVideo = isExpanded && route != nil && !awaitsPageEntrance
        let oldRatio = inlineAspectRatio ?? InlineVideoLayout.defaultAspectRatio
        let keepsMiniPlayer = preservesMiniPlayer && !isExpanded && isMiniPlayerPresented
        releaseOffline()
        cancelLoads()
        player?.stop()
        player = nil
        isMiniPlayerPresented = keepsMiniPlayer

        let cached = preparationCache.cachedDetail(for: newRoute.bvid)
        var newRoute = newRoute
        if newRoute.dimension?.isValid != true {
            newRoute.dimension = dependencies.cachedDimension(newRoute.bvid, newRoute.cid)
                ?? newRoute.dimension(for: newRoute.cid, detail: cached)
                ?? preparationCache.cachedDimension(for: newRoute)
        }
        route = newRoute
        visitedBvids.insert(newRoute.bvid)
        hasRequestedPlayback = forceAutoPlay || DetailPlaybackSettings.isAutoPlayEnabled(in: defaults)
        selectedCid = newRoute.cid ?? resolvedCid(for: newRoute, in: cached)
        pendingStartTime = newRoute.initialStartTime
        // 页内切换视频时保留用户当前停留在「简介」或「评论」的状态；外部首次打开才回到「简介」。
        if !replacesVideo {
            section = .description
        }
        isDescriptionExpanded = false
        descriptionScroll = VideoDescriptionScrollState()
        commentScrollBox = CommentScrollBox()
        commentsViewModel = newRoute.aid.flatMap { aid in
            guard aid > 0 else { return nil }
            return CommentsViewModel(oid: aid, type: 1, services: dependencies.services)
        }

        let viewModel = detailModelFactory(newRoute, cached)
        detailViewModel = viewModel
        entranceAspectRatio = awaitsPageEntrance ? (trustedAspectRatio ?? InlineVideoLayout.defaultAspectRatio) : nil
        isReplacingVideo = replacesVideo
        previousAspectRatio = replacesVideo && trustedAspectRatio == nil ? oldRatio : nil
        if previousAspectRatio != nil {
            aspectRatioTimeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                self?.previousAspectRatio = nil
            }
        }

        loadDetail(viewModel)
        loadTasks = [
            Task { await viewModel.loadRelated() },
            Task { await viewModel.loadEntryExtras() }
        ]
        loadFirstComments()

        // 自动播放且入口带了 cid 时直接取流；手动播放只加载页面数据。
        startPlayerIfPossible()
        if keepsMiniPlayer {
            pipCoordinator?.syncState()
        }
    }

    /// 页面退回小窗后仍由会话持有请求；重试补齐全部依赖详情的数据。
    func retryDetail() {
        guard let viewModel = detailViewModel, viewModel.detail == nil,
              detailLoadTask == nil else { return }
        loadDetail(viewModel)
    }

    private func loadDetail(_ viewModel: VideoDetailViewModel) {
        detailLoadTask = Task(priority: .userInitiated) { [weak self] in
            let commentRevision = self?.commentsViewModel?.mutationRevision
            await viewModel.load()
            guard !Task.isCancelled, let self, self.detailViewModel === viewModel else { return }
            defer {
                if self.detailViewModel === viewModel { self.detailLoadTask = nil }
            }
            guard let detail = viewModel.detail else {
                if viewModel.errorMessage != nil { self.previousAspectRatio = nil }
                return
            }
            if self.selectedCid == nil, let route = self.route,
               let targetCid = self.resolvedCid(for: route, in: detail) {
                self.selectedCid = targetCid
            }
            self.startPlayerIfPossible()
            self.refreshSystemMediaMetadata()
            self.buildCommentsIfNeeded(since: commentRevision)
            await viewModel.loadExtras()
        }
    }

    private func startPlayerIfPossible() {
        guard offline == nil else { return }
        if isVideoPageDismissalInProgress, !PlaybackWindowSettings.isEnabled(in: defaults) {
            return
        }
        guard hasRequestedPlayback, let route, let cid = activeCid else { return }
        // 已经在放这一个了就不要重建，否则会打断正在进行的播放。
        if let player, player.bvid == route.bvid, player.cid == cid {
            player.updateWatchAid(route.aid ?? detailViewModel?.detail?.aid ?? 0)
            return
        }

        playerLoadTask?.cancel()
        playerLoadTask = nil
        player?.stop()
        let startTime = pendingStartTime
        pendingStartTime = nil
        let newPlayer = PlayerViewModel(
            bvid: route.bvid,
            cid: cid,
            aid: route.aid ?? detailViewModel?.detail?.aid ?? 0, playbackEntry: route.playbackEntry,
            initialStartTime: startTime,
            configuration: playbackConfiguration, danmakuLoader: dependencies.loadDanmaku, dependencies: dependencies
        )
        newPlayer.onPlaybackEnded = { [weak self, weak newPlayer] in
            guard let self, let newPlayer else { return }
            self.handlePlaybackEnded(for: newPlayer)
        }
        newPlayer.session.surfacePresentation = isMiniPlayerPresented && !isVideoPageDismissalInProgress ? .mini : .page
        newPlayer.session.surfaceOwnership.onPageHostMounted = { [weak self] in
            self?.pipCoordinator?.syncState()
        }
        player = newPlayer
        pipCoordinator?.syncState()
        refreshSystemMediaMetadata()
        playerLoadTask = Task(priority: .userInitiated) {
            guard !Task.isCancelled else { return }
            await newPlayer.load()
        }
    }

    /// 列表信息足够让锁屏界面立即识别媒体；详情回来后再补上准确标题、作者、
    /// 封面以及分P名称，不让系统媒体卡片一直显示占位内容。
    private func refreshSystemMediaMetadata() {
        guard let route, let player else { return }
        let detail = detailViewModel?.detail
        var title = detail?.title ?? route.title ?? String(localized: "Bilibili 视频")
        if let detail,
           detail.pages.count > 1,
           let part = detail.pages.first(where: { $0.cid == player.cid })?.part,
           !part.isEmpty {
            title += " · \(part)"
        }
        player.updateSystemMediaMetadata(
            title: title,
            artist: detail?.owner.name ?? route.artist ?? "",
            artworkURL: detail?.secureCoverURL ?? route.secureCoverURL
        )
    }

    private func buildCommentsIfNeeded(since commentRevision: Int?) {
        guard let detail = detailViewModel?.detail, detail.aid > 0 else { return }
        if let commentsViewModel, commentsViewModel.oid == detail.aid {
            commentsViewModel.updateVideoContext(uploaderID: detail.owner.mid, initialCount: detail.stat.reply,
                                                 since: commentRevision ?? commentsViewModel.mutationRevision)
        } else {
            commentsViewModel = CommentsViewModel(oid: detail.aid, type: 1, uploaderID: detail.owner.mid,
                                                 initialCount: detail.stat.reply, services: dependencies.services)
            loadFirstComments()
        }
    }

    /// The page owns media presentation. The video session owns the comment request,
    /// including when the comment collection has never entered the viewport.
    private func loadFirstComments() {
        commentLoadTask?.cancel()
        guard let commentsViewModel else { return }
        commentLoadTask = Task(priority: .utility) {
            guard !Task.isCancelled else { return }
            await commentsViewModel.loadInitial()
        }
    }

    private func cancelLoads() {
        aspectRatioTimeout?.cancel()
        aspectRatioTimeout = nil
        previousAspectRatio = nil
        isReplacingVideo = false
        commentLoadTask?.cancel()
        commentLoadTask = nil
        detailLoadTask?.cancel()
        detailLoadTask = nil
        playerLoadTask?.cancel()
        playerLoadTask = nil
        for task in loadTasks {
            task.cancel()
        }
        loadTasks.removeAll()
    }

    func openOffline(_ id: String, service: OfflineCacheService, from sourceID: String,
                     preservesMiniPlayer: Bool = false) async throws {
        let request = UUID(); offlineOpenRequest = request
        if offline?.entry.id == id {
            if !preservesMiniPlayer {
                isVideoPageDismissalInProgress = false
                isVideoPageInteractionInProgress = false
                dismissalPlaybackPhase = nil
                requestPageExpansion(from: sourceID, reusingActiveMiniPlayer: true)
            }
            return
        }
        let descriptor = try await service.playback(id)
        guard offlineOpenRequest == request, !Task.isCancelled else {
            await service.releasePlayback(descriptor.leaseID); return
        }
        let keepsMiniPlayer = preservesMiniPlayer && !isExpanded && isMiniPlayerPresented
        closeActiveMedia(cancellingOfflineOpen: false)
        offline = descriptor; offlineService = service
        section = .description
        isDescriptionExpanded = false
        descriptionScroll = VideoDescriptionScrollState()
        let video = descriptor.entry.video
        route = VideoDetailRoute(bvid: video.bvid, cid: video.cid, cover: descriptor.coverURL?.absoluteString,
                                 title: video.displayTitle, artist: video.author, aid: video.aid)
        selectedCid = video.cid; hasRequestedPlayback = true
        let model = PlayerViewModel(bvid: video.bvid, cid: video.cid, offline: descriptor,
            configuration: playbackConfiguration,
            progressStore: dependencies.offlineProgress ?? PlaybackProgressStore(defaults: defaults, storageNamespace: "offline"),
            dependencies: dependencies)
        model.onPlaybackEnded = { [weak self, weak model] in
            guard let self, let model else { return }
            self.handlePlaybackEnded(for: model)
        }
        model.session.surfacePresentation = keepsMiniPlayer ? .mini : .page
        model.session.surfaceOwnership.onPageHostMounted = { [weak self] in
            self?.pipCoordinator?.syncState()
        }
        player = model
        if keepsMiniPlayer {
            isMiniPlayerPresented = true
        }
        pipCoordinator?.syncState()
        model.updateSystemMediaMetadata(title: video.displayTitle, artist: video.author, artworkURL: descriptor.coverURL)
        playerLoadTask = Task { await model.load() }
        if !keepsMiniPlayer {
            requestPageExpansion(from: sourceID)
        }
    }

    // MARK: - 播放模式与播完切换

    /// 当前视频是否存在分 P / 合集（或离线多 P），用于区分「自动切集」与「自动连播」。
    var hasCurrentEpisodes: Bool {
        if let offline {
            return offlineGroupEntryIDsProvider(offline.entry.video.groupID).count > 1
        }
        let partsCount = detailViewModel?.detail?.pages.count ?? 0
        if partsCount > 1 { return true }
        return detailViewModel?.detail?.ugcSeason?.episodes.isEmpty == false
    }

    func handlePlaybackEnded(for endedPlayer: PlayerViewModel) {
        guard player === endedPlayer else { return }
        let action = resolveEndAction(sleepsAfterVideoEnd: endedPlayer.sleepsAfterVideoEnd, player: endedPlayer)
        applyEndAction(action, onLoop: { endedPlayer.play() })
    }

    func handleCastPlaybackEnded(mediaID: String, castSession: CastSessionModel) {
        guard let player else { return }
        guard player.castMediaID == mediaID else { return }
        let action = resolveEndAction(sleepsAfterVideoEnd: player.sleepsAfterVideoEnd, player: player)
        applyEndAction(action, onSleep: { player.cancelSleepTimer() },
                       onLoop: { Task { await castSession.replayCurrentMedia() } })
    }

    private func applyEndAction(
        _ action: PlaybackModeSettings.EndAction, onSleep: () -> Void = {}, onLoop: () -> Void
    ) {
        let keepsMiniPlayer = !isExpanded && isMiniPlayerPresented
        switch action {
        case .sleep:
            onSleep()
        case .pause:
            break
        case .loop:
            onLoop()
        case .nextPart(let cid):
            hasRequestedPlayback = true
            selectPart(cid: cid)
        case .nextSeasonEpisode(let episode):
            openEpisode(episode, forceAutoPlay: true, preservesMiniPlayer: keepsMiniPlayer, isAutomatic: true)
        case .nextOfflineEntry(let id):
            switchOfflineEntry(to: id, preservesMiniPlayer: keepsMiniPlayer)
        case .nextRelated(let video):
            openRelated(video, forceAutoPlay: true, preservesMiniPlayer: keepsMiniPlayer, isAutomatic: true)
        }
    }

    private func resolveEndAction(sleepsAfterVideoEnd: Bool, player: PlayerViewModel) -> PlaybackModeSettings.EndAction {
        let offlineIDs = offline.map { offlineGroupEntryIDsProvider($0.entry.video.groupID) } ?? []
        return PlaybackModeSettings.resolveEndAction(
            sleepsAfterVideoEnd: sleepsAfterVideoEnd,
            loopEnabled: PlaybackModeSettings.isLoopEnabled(in: defaults),
            autoAdvanceEnabled: PlaybackModeSettings.isAutoAdvanceEnabled(in: defaults),
            isOffline: player.isOffline,
            currentBvid: player.bvid,
            currentCid: player.cid,
            parts: detailViewModel?.detail?.pages ?? [],
            season: detailViewModel?.detail?.ugcSeason,
            related: detailViewModel?.related ?? [],
            visitedBvids: visitedBvids,
            offlineEntryIDs: offlineIDs,
            currentOfflineEntryID: offline?.entry.id
        )
    }

    private func switchOfflineEntry(to id: String, preservesMiniPlayer: Bool = false) {
        guard let service = offlineService else { return }
        let sourceID = presentationState.entrySourceID
        Task { @MainActor [weak self] in
            guard let self else { return }
            try? await self.openOffline(id, service: service, from: sourceID, preservesMiniPlayer: preservesMiniPlayer)
        }
    }

    private func releaseOffline(cancellingPendingOpen: Bool = true) {
        if cancellingPendingOpen { offlineOpenRequest = UUID() }
        if let offline, let offlineService {
            if let player {
                player.stop { Task { await offlineService.releasePlayback(offline.leaseID) } }
            } else { Task { await offlineService.releasePlayback(offline.leaseID) } }
        }
        offline = nil; offlineService = nil
    }

    func removeOfflineProgress(for entry: OfflineCacheEntry) {
        let progress = dependencies.offlineProgress ?? PlaybackProgressStore(defaults: defaults, storageNamespace: "offline")
        progress.remove(bvid: entry.video.bvid, cid: entry.video.cid)
    }
}
