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
    static let defaultDismissalFallbackTimeout: Duration = .milliseconds(900)

    /// 播放配置每次新建播放器时从系统设置现读（见 `VideoPlaybackConfiguration.current`），
    /// 设置页改完清晰度，下一个打开的视频就生效。
    var playbackConfiguration: VideoPlaybackConfiguration {
        VideoPlaybackConfiguration.current
    }

    private(set) var isReplacingVideo = false
    var previousAspectRatio: Double?
    @ObservationIgnored var aspectRatioTimeout: Task<Void, Never>?

    /// 当前点播路由；收起到缩略播放器时仍保留。直播使用 livePlayer。
    var route: VideoDetailRoute?
    var detailViewModel: VideoDetailViewModel?
    var commentsViewModel: CommentsViewModel?
    var player: PlayerViewModel?
    var livePlayer: LivePlayerModel?
    var offline: OfflinePlaybackDescriptor?
    var offlineService: OfflineCacheService?
    var offlineOpenRequest = UUID()
    var hasRequestedPlayback = false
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
        cancelPendingDismissalCleanup()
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
            model.suppressesLocalPlaybackForCasting = isCastingActive
            model.session.surfaceOwnership.onPageHostMounted = { [weak self] in
                self?.pipCoordinator?.syncState()
            }
            livePlayer = model
            model.requestLoad()
        } else {
            livePlayer?.suppressesLocalPlaybackForCasting = isCastingActive
        }
        requestPageExpansion(from: sourceID, reusingActiveMiniPlayer: isSameRoom, waitsForEntrance: false)
    }

    @ObservationIgnored private var transitionSourceSlots: [String: TransitionSourceSlot] = [:]
    @ObservationIgnored private var observedActiveSourceID = ""

    var presentationState = MediaPresentationState() {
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

    private(set) var presentationPhase: VideoPresentationPhase = .idle {
        didSet {
            let destination: MediaPresentationState.Destination? = presentationPhase.isExpanded ? .player : nil
            if presentationState.destination != destination {
                presentationState.destination = destination
            }
        }
    }

    @ObservationIgnored private var dismissalFallbackTask: Task<Void, Never>?
    @ObservationIgnored private var dismissalGeneration: UInt64 = 0
    @ObservationIgnored var backgroundCastHandoffTask: Task<Void, Never>?
    private let dismissalFallbackTimeout: Duration

    /// 兼容视图与测试读取：由 `presentationPhase` 单一真源派生，退场中打开任何新媒体立即清零。
    var holdsTabBarMinimize: Bool { presentationPhase.isDismissing }

    var isExpanded: Bool {
        get { presentationPhase.isExpanded }
        set {
            if newValue {
                cancelPendingDismissalCleanup()
                if !presentationPhase.isExpanded {
                    presentationPhase = .expanded(isInteracting: false, interactionPlayback: nil)
                }
            } else if presentationPhase.isExpanded {
                presentationPhase = .idle
            }
        }
    }

    @ObservationIgnored weak var pipCoordinator: SystemPiPCoordinator?
    @ObservationIgnored private weak var _castSession: CastSessionModel?
    var castSession: CastSessionModel? {
        get { _castSession }
        set {
            guard _castSession !== newValue else { return }
            _castSession = newValue
            bindCastSession()
        }
    }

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

    var isMiniPlayerPresented: Bool { presentationPhase.isMiniPlayerPresented }
    var isCastMiniPlayerDismissed: Bool { presentationPhase.isCastMiniPlayerDismissed }
    var isVideoPageDismissalInProgress: Bool { presentationPhase.isDismissing }
    var isVideoPageInteractionInProgress: Bool { presentationPhase.isInteracting }
    var dismissalPlaybackPhase: InlineVideoPlaybackPhase? { presentationPhase.dismissalPlaybackPhase }
    var usesMiniPlayerZoomTransition: Bool { presentationPhase.usesMiniPlayerZoomTransition }
    var awaitsPageEntrance: Bool { presentationPhase.awaitsPageEntrance }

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
        if hasSubpage { layersWithSubpage.insert(id) }
        else { layersWithSubpage.remove(id) }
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

    var shouldKeepSessionOnDismiss: Bool {
        PiPPolicy.inAppMiniPlayerMode(
            inAppEnabled: PlaybackWindowSettings.isEnabled(in: defaults),
            hasMedia: hasMedia,
            isPlaying: isPlaying || dismissalPlaybackPhase == .playing,
            isLive: livePlayer != nil,
            isCasting: isCastingActive
        ) != nil
    }

    var section: VideoPageSection = .description
    /// 进场放大动画期间锁定播放器画幅，避免详情中途返回导致内容区顶边无动画硬跳。
    var entranceAspectRatio: Double?
    var presentedDetailModel: VideoDetailViewModel? { awaitsPageEntrance ? nil : detailViewModel }

    var isDescriptionExpanded = false
    var selectedCid: Int?
    var pendingStartTime: TimeInterval?

    var descriptionScroll = VideoDescriptionScrollState()
    @ObservationIgnored private(set) var commentScrollBox = CommentScrollBox()

    var transitionSourceID: String { presentationState.entrySourceID }
    var activeTransitionSourceID: String { presentationState.activeSourceID }

    func matchedTransitionSource(for id: String) -> MediaPresentationState.Source {
        if let slot = transitionSourceSlots[id] { return slot.source }
        let initial: MediaPresentationState.Source = id == observedActiveSourceID ? .player : .content(id)
        let slot = TransitionSourceSlot(initial)
        if transitionSourceSlots.count >= 512 {
            transitionSourceSlots = transitionSourceSlots.filter { $0.key == observedActiveSourceID }
        }
        transitionSourceSlots[id] = slot
        return slot.source
    }

    func cancelPendingDismissalCleanup() {
        dismissalGeneration &+= 1
        dismissalFallbackTask?.cancel()
        dismissalFallbackTask = nil
    }

    private func scheduleDismissalFallback() {
        cancelPendingDismissalCleanup()
        let generation = dismissalGeneration
        let timeout = dismissalFallbackTimeout
        dismissalFallbackTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: timeout)
            } catch {
                return
            }
            guard !Task.isCancelled,
                  let self,
                  self.dismissalGeneration == generation,
                  self.isVideoPageDismissalInProgress else { return }
            self.dismissalFallbackTask = nil
            self.finishDismissal()
        }
    }

    /// 进场从点击的卡片原地 zoom 展开；如果正在悬浮小窗中点回同一条视频，则直接从小窗位置 zoom 展开。
    func requestPageExpansion(from cardID: String, reusingActiveMiniPlayer: Bool = false, waitsForEntrance: Bool = false) {
        let expandFromMini = reusingActiveMiniPlayer && showsInAppMiniPlayer && !isExpanded
        cancelPendingDismissalCleanup()
        presentationState.prepareSource(cardID)
        if !isExpanded || activeLayerID == nil {
            activeLayerID = UUID()
        }
        activeSession?.surfacePresentation = .page
        if expandFromMini {
            presentationPhase = .enteringPage(fromMiniPlayer: true)
        } else if waitsForEntrance {
            presentationPhase = .enteringPage(fromMiniPlayer: false)
        } else {
            presentationPhase = .expanded(isInteracting: false, interactionPlayback: nil)
        }
        pipCoordinator?.syncState()
    }

    var history = PlaybackNavigationHistory()
    var visitedBvids: Set<String> = []
    var loadTasks: [Task<Void, Never>] = []
    @ObservationIgnored var commentLoadTask: Task<Void, Never>?
    var playerLoadTask: Task<Void, Never>?
    var detailLoadTask: Task<Void, Never>?
    let detailModelFactory: @MainActor (VideoDetailRoute, VideoDetail?) -> VideoDetailViewModel
    let offlineGroupEntryIDsProvider: @MainActor (String) -> [String]
    @ObservationIgnored lazy var fallbackOfflineProgressStore = PlaybackProgressStore.offline(defaults: defaults)

    var preparationCache: VideoPreparationCache { dependencies.preparation }
    let dependencies: PlaybackDependencies
    let defaults: UserDefaults

    init(configuration: VideoPlaybackConfiguration = .fastStart, defaults: UserDefaults = .standard,
         dismissalFallbackTimeout: Duration = NowPlayingStore.defaultDismissalFallbackTimeout,
         detailModelFactory: (@MainActor (VideoDetailRoute) -> VideoDetailViewModel)? = nil,
         offlineGroupEntryIDsProvider: (@MainActor (String) -> [String])? = nil,
         dependencies: PlaybackDependencies = .live) {
        _ = configuration
        self.defaults = defaults
        self.dismissalFallbackTimeout = dismissalFallbackTimeout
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

    var trustedAspectRatio: Double? {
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

    func open(_ newRoute: VideoDetailRoute, from sourceID: String) {
        openEventRevision &+= 1
        lastVideoChangeWasAutomatic = false
        let wasExpandedBeforeOpen = isExpanded
        let canReuseMini = showsInAppMiniPlayer && !wasExpandedBeforeOpen
        cancelPendingDismissalCleanup()
        if shouldNestNewPresentation {
            suspendActiveLayer()
        } else if livePlayer != nil || offline != nil {
            closeActiveMedia(cancellingOfflineOpen: true)
        }
        if route?.bvid == newRoute.bvid {
            applyInPlaceNavigation(from: newRoute)
            requestPageExpansion(from: sourceID, reusingActiveMiniPlayer: canReuseMini, waitsForEntrance: false)
            return
        }
        history.reset()
        visitedBvids.removeAll()
        let waitsEntrance = !isExpanded
        if waitsEntrance {
            presentationPhase = .enteringPage(fromMiniPlayer: false)
        }
        start(newRoute)
        requestPageExpansion(from: sourceID, reusingActiveMiniPlayer: false, waitsForEntrance: waitsEntrance)
    }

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
        if let preservedHost { layerHosts[layerID] = preservedHost }
        if hadSubpage { layersWithSubpage.insert(layerID) }
    }

    private func trimBuriedSuspendedLayerCaches() {
        let excess = suspendedLayers.count - Self.maxDetailedSuspendedLayers
        guard excess > 0 else { return }
        for index in 0..<excess {
            suspendedLayers[index].detailViewModel = nil
            suspendedLayers[index].commentsViewModel = nil
        }
    }

    func restoreSuspendedLayerIfNeeded(_ layerID: UUID) {
        guard !isExpanded, let index = suspendedLayers.lastIndex(where: { $0.id == layerID }),
              index == suspendedLayers.count - 1 else {
            return
        }
        cancelPendingDismissalCleanup()
        let snapshot = suspendedLayers.remove(at: index)
        let preservedHost = layerHosts[snapshot.id]
        closeActiveMedia(cancellingOfflineOpen: true)
        if let preservedHost { layerHosts[snapshot.id] = preservedHost }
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
        entranceAspectRatio = nil
        presentationState.prepareSource(snapshot.entrySourceID)
        presentationPhase = .expanded(isInteracting: false, interactionPlayback: nil)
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

    func goBack() {
        if let previous = history.pop() {
            lastVideoChangeWasAutomatic = false
            start(previous)
        } else {
            dismissVideoPage()
        }
    }

    func videoPageDidAppear() {
        guard isExpanded, hasMedia, !isVideoPageInteractionInProgress,
              !isVideoPageDismissalInProgress else { return }
        entranceAspectRatio = nil
        presentationPhase = .expanded(isInteracting: false, interactionPlayback: nil)
        presentationState.completeEntrance(returningTo: presentationState.entrySourceID)
    }

    func videoPageInteractionBegan() {
        guard isExpanded, hasMedia else { return }
        let phase = InlineVideoPlaybackPhase(
            isPlaying: isPlaying,
            hasRenderedFirstFrame: hasRenderedFirstFrame,
            isLoading: isLoading,
            isAwaitingPlaybackStart: player?.isAwaitingPlaybackStart == true
        )
        presentationPhase = .expanded(isInteracting: true, interactionPlayback: phase)
    }

    func videoPageInteractionEnded(cancelled: Bool) {
        guard isVideoPageInteractionInProgress else { return }
        if cancelled, hasMedia {
            let wasDismissing = isVideoPageDismissalInProgress
            let resume = wasDismissing && dismissalPlaybackPhase == .playing
            cancelPendingDismissalCleanup()
            presentationPhase = .expanded(isInteracting: false, interactionPlayback: nil)
            activeSession?.surfacePresentation = .page
            videoPageDidAppear()
            if wasDismissing {
                startPlayerIfPossible()
            }
            if resume && !isCastingActive {
                if let livePlayer { livePlayer.play() } else { player?.play() }
            }
        } else if case .expanded(_, let playback) = presentationPhase {
            presentationPhase = .expanded(isInteracting: false, interactionPlayback: playback)
        } else if case .dismissing(let keeps, let playback, _) = presentationPhase {
            presentationPhase = .dismissing(keepsMiniPlayer: keeps, playbackPhase: playback, isInteracting: false)
        }
    }

    func dismissVideoPage() {
        guard !isVideoPageDismissalInProgress else { return }
        player?.savePlaybackProgress()
        guard hasMedia else { close(); return }
        let snapshot = dismissalPlaybackPhase ?? InlineVideoPlaybackPhase(
            isPlaying: isPlaying,
            hasRenderedFirstFrame: hasRenderedFirstFrame,
            isLoading: isLoading,
            isAwaitingPlaybackStart: player?.isAwaitingPlaybackStart == true
        )
        let wasInteracting = isVideoPageInteractionInProgress
        let keepsSession = PiPPolicy.inAppMiniPlayerMode(
            inAppEnabled: PlaybackWindowSettings.isEnabled(in: defaults),
            hasMedia: hasMedia,
            isPlaying: isPlaying || snapshot == .playing,
            isLive: livePlayer != nil,
            isCasting: isCastingActive
        ) != nil
        if !keepsSession {
            livePlayer?.pause()
            player?.pause()
        }
        presentationPhase = .dismissing(
            keepsMiniPlayer: keepsSession,
            playbackPhase: snapshot,
            isInteracting: wasInteracting
        )
        scheduleDismissalFallback()
    }

    func expandFromMiniPlayer() {
        guard hasMedia else { return }
        cancelPendingDismissalCleanup()
        entranceAspectRatio = nil
        if !isExpanded || activeLayerID == nil {
            activeLayerID = UUID()
        }
        presentationState.prepareSource(presentationState.entrySourceID)
        activeSession?.surfacePresentation = .page
        presentationPhase = .enteringPage(fromMiniPlayer: true)
        pipCoordinator?.syncState()
    }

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

    func dismissCastMiniPlayer() {
        cancelPendingDismissalCleanup()
        presentationPhase = .castDetached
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

    func close() {
        closeActiveMedia(cancellingOfflineOpen: true)
    }

    func closeAll() {
        suspendedLayers.removeAll()
        layersWithSubpage.removeAll()
        layerHosts.removeAll()
        closeActiveMedia(cancellingOfflineOpen: true)
    }

    func closeActiveMedia(cancellingOfflineOpen: Bool) {
        cancelPendingDismissalCleanup()
        backgroundCastHandoffTask?.cancel()
        backgroundCastHandoffTask = nil
        pipCoordinator?.stopProgrammatically()
        releaseOffline(cancellingPendingOpen: cancellingOfflineOpen)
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
        presentationPhase = .idle
    }

    func finishDismissal() {
        cancelPendingDismissalCleanup()
        guard !isExpanded else { return }
        if let activeLayerID {
            layersWithSubpage.remove(activeLayerID)
            layerHosts.removeValue(forKey: activeLayerID)
        }
        activeLayerID = nil
        guard shouldKeepSessionOnDismiss else {
            closeActiveMedia(cancellingOfflineOpen: false)
            return
        }
        if hasMedia || isCastingActive {
            activeSession?.surfacePresentation = .mini
            presentationPhase = .miniPlayer
            pipCoordinator?.syncState()
        } else {
            closeActiveMedia(cancellingOfflineOpen: true)
        }
    }

    // MARK: - 分P

    func setReplacementState(_ replacing: Bool) { isReplacingVideo = replacing }
    func resetCommentScroll() { commentScrollBox = CommentScrollBox() }
    func setPlaybackPresentationPhase(_ phase: VideoPresentationPhase) { presentationPhase = phase }

    func setPresentationPhaseToMiniPlayer() {
        cancelPendingDismissalCleanup()
        presentationPhase = .miniPlayer
    }
}
