import NeoBiliDomain
import Foundation

/// 首页网格中可能出现普通视频，也可能出现“上次看到这里”提示卡。
/// 把两种内容放进同一个列表后，SwiftUI 才能稳定地记住每一张卡片的位置。
enum HomeFeedItem: Identifiable {
    case video(VideoSummary)
    case lastSeen

    var id: String {
        switch self {
        case .video(let video): "video-\(video.bvid)"
        case .lastSeen: "last-seen-marker"
        }
    }
}

enum HomeFeedRow: Identifiable, Equatable {
    case videos([VideoSummary])
    case lastSeen

    var id: String {
        switch self {
        case .videos(let videos): "row-\(videos[0].bvid)"
        case .lastSeen: "last-seen-row"
        }
    }

    /// Preserve row/marker ordering while giving each card its own native cell.
    static func collectionItems(_ rows: some Collection<HomeFeedRow>) -> [HomeFeedItem] {
        rows.flatMap { row -> [HomeFeedItem] in
            switch row {
            case .videos(let videos): videos.map(HomeFeedItem.video)
            case .lastSeen: [.lastSeen]
            }
        }
    }

    static func group(_ items: [HomeFeedItem]) -> [HomeFeedRow] {
        var packing = Packing()
        for item in items { packing.append(item) }
        return packing.rows
    }

    /// A later page can supply the partner for a single card. Keep the unfinished
    /// pair and its intervening full-width items separate from the settled rows.
    struct Packing {
        private var settled: [HomeFeedRow] = []
        private var pending: VideoSummary?
        private var deferred: [HomeFeedRow] = []

        mutating func append(_ item: HomeFeedItem) {
            let fullWidth: HomeFeedRow
            switch item {
            case .video(let video) where !video.isLargeRecommendationCard:
                if let first = pending {
                    settled.append(.videos([first, video]))
                    settled.append(contentsOf: deferred)
                    deferred.removeAll(keepingCapacity: true)
                    pending = nil
                } else {
                    pending = video
                }
                return
            case .video(let video): fullWidth = .videos([video])
            case .lastSeen: fullWidth = .lastSeen
            }
            if pending == nil { settled.append(fullWidth) }
            else { deferred.append(fullWidth) }
        }

        var rows: [HomeFeedRow] {
            guard let pending else { return settled }
            var result = settled
            if let marker = deferred.firstIndex(of: .lastSeen) {
                result.append(contentsOf: deferred[..<marker])
                result.append(.videos([pending]))
                let earlier = deferred.dropFirst(marker + 1)
                if !earlier.isEmpty { result.append(.lastSeen); result.append(contentsOf: earlier) }
            } else {
                result.append(contentsOf: deferred)
                result.append(.videos([pending]))
            }
            return result
        }
    }
}

enum HomeSheet: Identifiable, Hashable {
    /// 图文卡的动态编号。
    case dynamic(id: String)
    case space(FollowedUp)

    var id: String {
        switch self {
        case .dynamic(let id): "dynamic-\(id)"
        case .space(let up): "space-\(up.mid)"
        }
    }
}

/// 请求推荐时用的是哪个账号、有没有 App 凭据；两者不变，推荐就不必重取。

@MainActor
@Observable
final class HomeViewModel {
    @ObservationIgnored let filtering: VideoFilterDependencies
    @ObservationIgnored private let feedbackService: RecommendationService
    private(set) var videos: [VideoSummary] = []
    @ObservationIgnored private var videoIDs: Set<String> = []
    private(set) var exposurePolicy = RecommendationExposurePolicy()
    private(set) var isLoading = false
    private(set) var isLoadingMore = false
    private(set) var hasCompletedLoad = false
    private(set) var errorMessage: String?
    private(set) var lastRefreshAt: Int?
    private(set) var reportingIDs: Set<String> = []
    /// 首页通过 sheet 打开图文卡详情和「访问 UP 主页」目标。
    var sheet: HomeSheet?
    /// 等用户确认拉黑的 UP 主。
    var pendingBlock: VideoOwner?
    private let defaults: UserDefaults
    private let source: RecommendationRequest.Source
    private let reportUninterested: (RecommendationFeedbackOptions, RecommendationFeedbackOptions.Reason, UUID) async throws -> Void
    private let cancelUninterested: (RecommendationFeedbackOptions, UUID) async throws -> Void
    private let dislikeVideo: (Int, Bool, UUID) async throws -> Void
    private let blockUser: (Int) async throws -> Void
    private let currentAccount: () async -> HomeFeedAccount
    private let currentSessionID: () -> UUID
    /// 最近一次从第一页取推荐时用的账号。
    private var loadedAccount: HomeFeedAccount?

    /// 登录、退出、换号或刚拿到 App 凭据时重取推荐。启动时恢复账号也会让界面上的账号
    /// 从空变成已登录，但那时第一页本来就是用这个账号取的，不能再刷掉它。
    func refreshIfAccountChanged(to account: HomeFeedAccount) async {
        guard let loadedAccount, loadedAccount != account else { return }
        await refresh()
    }

    /// 与 PiliPlus 一致：选一个原因提交，成功后提示服务端给的文案并移除这张卡。
    func markUninterested(_ video: VideoSummary, reason: RecommendationFeedbackOptions.Reason) async -> String? {
        let session = currentSessionID()
        guard !reportingIDs.contains(video.bvid) else { return nil }
        let options: RecommendationFeedbackOptions?
        do {
            options = try feedbackService.feedbackOptions(for: video, expectedSessionID: session)
        } catch {
            return error.isCancellation ? String(localized: "登录状态已变化，请刷新推荐后再试") : error.localizedDescription
        }
        guard let options else { return String(localized: "这条推荐没有提供不感兴趣选项") }
        guard options.dislikeReasons?.contains(reason) == true || options.feedbacks?.contains(reason) == true else { return nil }
        reportingIDs.insert(video.bvid)
        defer { reportingIDs.remove(video.bvid) }
        do {
            try await reportUninterested(options, reason, session)
            guard currentSessionID() == session, !Task.isCancelled else { return nil }
            remove(video)
            return reason.toast ?? String(localized: "已提交")
        } catch {
            guard currentSessionID() == session, !Task.isCancelled, !error.isCancellation else { return nil }
            return error.localizedDescription
        }
    }

    /// 撤销这张卡片的「不感兴趣」，卡片本身不动。
    func cancelUninterested(_ video: VideoSummary) async -> String? {
        let session = currentSessionID()
        guard !reportingIDs.contains(video.bvid) else { return nil }
        let options: RecommendationFeedbackOptions?
        do {
            options = try feedbackService.feedbackOptions(for: video, expectedSessionID: session)
        } catch {
            return error.isCancellation ? String(localized: "登录状态已变化，请刷新推荐后再试") : error.localizedDescription
        }
        guard let options else { return String(localized: "这条推荐没有提供不感兴趣选项") }
        reportingIDs.insert(video.bvid)
        defer { reportingIDs.remove(video.bvid) }
        do {
            try await cancelUninterested(options, session)
            guard currentSessionID() == session, !Task.isCancelled else { return nil }
            return String(localized: "成功")
        } catch {
            guard currentSessionID() == session, !Task.isCancelled, !error.isCancellation else { return nil }
            return error.localizedDescription
        }
    }

    /// 网页推荐卡片没有原因可选，和 PiliPlus 一样改用视频点踩：点踩成功后移除卡片，撤销只取消点踩。
    func dislikeWebRecommendation(_ video: VideoSummary, dislike: Bool) async -> String? {
        guard !reportingIDs.contains(video.bvid) else { return nil }
        let session = currentSessionID()
        reportingIDs.insert(video.bvid)
        defer { reportingIDs.remove(video.bvid) }
        do {
            try await dislikeVideo(video.aid, dislike, session)
            guard currentSessionID() == session, !Task.isCancelled else { return nil }
            if dislike { remove(video) }
            return dislike ? String(localized: "点踩成功") : String(localized: "取消踩")
        } catch {
            guard currentSessionID() == session, !Task.isCancelled, !error.isCancellation else { return nil }
            return error.localizedDescription
        }
    }

    /// 拉黑 UP 主：照 PiliPlus 成功后记进本地黑名单，之后的推荐不再出现他。
    /// PiliPlus 只移除当前这张卡；这里把列表里他的卡都移除，免得拉黑后眼前还留着。
    func block(_ owner: VideoOwner) async -> String? {
        let session = currentSessionID()
        do {
            try await blockUser(owner.mid)
            guard currentSessionID() == session, !Task.isCancelled else { return nil }
            RecommendationFilter.block(owner.mid, defaults: defaults)
            // Publish one list mutation, even when the UP owns many cards.
            // Count removals on the fresh side before changing the boundary.
            if let boundary = lastRefreshAt {
                let removed = videos.prefix(boundary).count { $0.owner.mid == owner.mid }
                lastRefreshAt = boundary - removed
            }
            videos.removeAll { video in
                guard video.owner.mid == owner.mid else { return false }
                videoIDs.remove(video.bvid)
                return true
            }
            rowsCache = nil
            return String(localized: "已拉黑 \(owner.name)")
        } catch {
            guard currentSessionID() == session, !Task.isCancelled, !error.isCancellation else { return nil }
            return error.localizedDescription
        }
    }

    /// 移除卡片；它在「上次看到这里」之前时，提示卡跟着前移一位。
    private func remove(_ video: VideoSummary) {
        guard let index = videos.firstIndex(where: { $0.bvid == video.bvid }) else { return }
        videos.remove(at: index)
        videoIDs.remove(video.bvid)
        rowsCache = nil
        if let lastRefreshAt, index < lastRefreshAt { self.lastRefreshAt = lastRefreshAt - 1 }
    }

    /// 这是页面真正显示的顺序。提示卡会被插在“本次刷新内容”和“上次内容”之间。
    var feedItems: [HomeFeedItem] {
        var items = videos.map(HomeFeedItem.video)
        if let lastRefreshAt,
           lastRefreshAt >= 0,
           lastRefreshAt <= items.count {
            items.insert(.lastSeen, at: lastRefreshAt)
        }
        return items
    }

    /// 按行惰性布局；分隔条放在包含刷新边界的完整一行之后。
    var feedRows: [HomeFeedRow] { HomeFeedRow.group(feedItems) }

    /// 页面真正显示的过滤/分组结果。body 会在刷新淡入等无关状态变化时反复求值，
    /// 输入（列表、刷新边界、过滤设置、元数据版本）不变时直接复用。
    @ObservationIgnored private var rowsCache: RowsCache?
    private struct RowsCache {
        let key: RowsKey
        let sourceCount: Int
        let packing: HomeFeedRow.Packing
        let rows: [HomeFeedRow]
    }
    private struct RowsKey: Equatable {
        let refreshBoundary: Int?
        let hidesPortraitVideos: Bool
        let minimumSeconds: Int
        let metadataRevision: Int
    }

    /// Only pagination retains the cached packing. Replacements and removals
    /// clear it even if the new list has the same count and refresh boundary.
    func feedRows(hidingKnownPortraitVideos hidesPortraitVideos: Bool) -> [HomeFeedRow] {
        let minimum = filtering.duration.minimumSeconds
        let filtersVideos = hidesPortraitVideos || minimum > 0
        let key = RowsKey(refreshBoundary: lastRefreshAt, hidesPortraitVideos: hidesPortraitVideos,
                          minimumSeconds: minimum, metadataRevision: filtersVideos ? filtering.metadata.metadataRevision : 0)
        let cached = rowsCache.flatMap { $0.key == key ? $0 : nil }
        let videos = self.videos
        if let cached, cached.sourceCount == videos.count { return cached.rows }
        // When filtering, a cached dimension or duration may have expired since the previous page.
        let previous = filtersVideos ? nil : cached
        var packing = previous?.packing ?? HomeFeedRow.Packing()
        for index in (previous?.sourceCount ?? 0)..<videos.count {
            if previous == nil, index == lastRefreshAt { packing.append(.lastSeen) }
            let video = videos[index]
            if !filtersVideos || video.canDisplayVideo(hidingPortrait: hidesPortraitVideos, filtering: filtering) {
                packing.append(.video(video))
            }
        }
        if previous == nil, lastRefreshAt == videos.count { packing.append(.lastSeen) }
        let rows = packing.rows
        rowsCache = RowsCache(key: key, sourceCount: videos.count, packing: packing, rows: rows)
        return rows
    }

    func hasVisibleVideos(hidingKnownPortraitVideos hidesPortraitVideos: Bool) -> Bool {
        guard hidesPortraitVideos || filtering.duration.minimumSeconds > 0 else { return !videos.isEmpty }
        return videos.contains { $0.canDisplayVideo(hidingPortrait: hidesPortraitVideos, filtering: self.filtering) }
    }

    private var nextRequest: RecommendationRequest?
    private var appRefreshCursor = 0
    private var cursorSession: UUID?
    private var cursorSource: RecommendationRequest.Source?
    private let fetchRecommendations: (RecommendationRequest) async throws -> RecommendationBatch
    /// 刷新拿到的新批次先寄存在这里，等界面把旧卡片淡尽再合并进列表。
    /// 数据一到就换列表的话，用户会看到旧卡片在半透明状态下突然变成新卡片。
    private var pendingRefresh: (batch: RecommendationBatch, session: UUID, replacingSession: Bool)?
    private static let maxEmptyInitialPages = 5
    private var activeLoadTask: Task<Void, Never>?
    private var activeLoadID: UUID?

    private enum LoadReason: Equatable {
        case initial
        case refresh
        case loadMore
    }

    init(defaults: UserDefaults = .standard,
         source: RecommendationRequest.Source? = nil,
         filtering: VideoFilterDependencies? = nil,
         reportUninterested: ((RecommendationFeedbackOptions, RecommendationFeedbackOptions.Reason) async throws -> Void)? = nil,
         cancelUninterested: ((RecommendationFeedbackOptions) async throws -> Void)? = nil,
         dislikeVideo: ((Int, Bool) async throws -> Void)? = nil,
         blockUser: @escaping (Int) async throws -> Void = ApplicationServices.live.video.blockUser,
         currentAccount: @escaping () async -> HomeFeedAccount = HomeFeedAccount.current,
         currentSessionID: @escaping () -> UUID = { ApplicationServices.live.session.currentID() },
         feedbackService: RecommendationService = ApplicationServices.live.recommendation,
         videoService: VideoService = ApplicationServices.live.video,
         fetchRecommendations: @escaping (RecommendationRequest) async throws -> RecommendationBatch = ApplicationServices.homeRecommendations) {
        self.filtering = filtering ?? .live
        self.feedbackService = feedbackService
        self.defaults = defaults
        self.source = source ?? RecommendationRequest.savedSource(
            rawValue: defaults.string(forKey: RecommendationRequest.sourceKey),
            legacyUsesApp: defaults.object(forKey: RecommendationFilter.appRecommendKey) as? Bool)
        self.reportUninterested = { options, reason, session in
            if let reportUninterested { try await reportUninterested(options, reason) }
            else {
                try await feedbackService.feedDislike(options, reason: reason,
                    expectedSessionID: session)
            }
        }
        self.cancelUninterested = { options, session in
            if let cancelUninterested { try await cancelUninterested(options) }
            else {
                try await feedbackService.feedDislikeCancel(options, expectedSessionID: session)
            }
        }
        self.dislikeVideo = { aid, dislike, session in
            if let dislikeVideo { try await dislikeVideo(aid, dislike) }
            else {
                try await videoService.dislikeVideo(aid: aid, dislike: dislike,
                    expectedSessionID: session)
            }
        }
        self.blockUser = blockUser
        self.currentAccount = currentAccount
        self.currentSessionID = currentSessionID
        self.fetchRecommendations = fetchRecommendations
    }

    func loadInitial() async {
        guard videos.isEmpty else { return }
        await startLoad(reason: .initial, replacingActiveLoad: false)
    }

    /// `staged` 为真时新批次只寄存不入列，由界面在合适的时机调用
    /// `commitStagedRefresh()` 合并——留给退出动画把旧卡片淡完。
    /// `userInitiated` 为真（下拉、点标签刷新）时照 PiliPlus：正在加载就忽略这次刷新，
    /// 不取消已发出的请求，免得多用掉一页推荐。换账号、换推荐来源的刷新不能被忽略，
    /// 会取消进行中的加载并立刻开始。
    func refresh(staged: Bool = false, userInitiated: Bool = false) async {
        if userInitiated, isLoading { return }
        // App 刷新取当前已采纳批次的首游标；网页刷新仍从第一页开始。
        await startLoad(reason: .refresh, replacingActiveLoad: true, staged: staged)
    }

    /// 将寄存批次的列表、游标与曝光规则一并换入。
    func commitStagedRefresh() {
        guard let pending = pendingRefresh else { return }
        pendingRefresh = nil
        guard pending.session == currentSessionID() else { return }
        applyRefresh(pending.batch, replacingSession: pending.replacingSession)
    }

    /// 离开页面、换账号或刷新被取消时丢弃寄存批次，避免它一直挡住分页。
    func discardStagedRefresh() {
        pendingRefresh = nil
    }

    func loadMoreIfNeeded(current video: VideoSummary, hidingKnownPortraitVideos hidesPortraitVideos: Bool = false) async {
        guard !isLoading, pendingRefresh == nil, nextRequest != nil else { return }
        // 每张卡出现都会调用：只从末尾往前看最后 5 张可见视频，
        // 不在滚动时把整个列表过滤一遍。
        let tail = videos.reversed().lazy
            .filter { $0.canDisplayVideo(hidingPortrait: hidesPortraitVideos, filtering: self.filtering) }
            .prefix(5)
        guard tail.contains(where: { $0.bvid == video.bvid }) else { return }
        await startLoad(reason: .loadMore, replacingActiveLoad: false)
    }

    func loadReplacementPage() async {
        await startLoad(reason: .loadMore, replacingActiveLoad: false)
    }

    /// 网络任务由 ViewModel 自己持有，不再依附某一张正在滚动的卡片。
    /// 因此 SwiftUI 回收卡片或结束下拉动画时，请求不会被意外取消。
    private func startLoad(reason: LoadReason, replacingActiveLoad: Bool, staged: Bool = false) async {
        // 旧卡片仍可能触发分页。等新批次提交，并且还有下一页时，才改变加载和错误状态。
        if reason == .loadMore {
            guard pendingRefresh == nil, nextRequest != nil else { return }
        }
        if let activeLoadTask {
            guard replacingActiveLoad else {
                await activeLoadTask.value
                return
            }
            activeLoadTask.cancel()
        }

        let loadID = UUID()
        activeLoadID = loadID
        isLoading = true
        isLoadingMore = reason == .loadMore
        errorMessage = nil

        let task = Task { [weak self] in
            guard let self else { return }
            await self.performLoad(reason: reason, loadID: loadID, staged: staged)
        }
        activeLoadTask = task
        await task.value

        if activeLoadID == loadID {
            activeLoadTask = nil
        }
    }

    private func performLoad(reason: LoadReason, loadID: UUID, staged: Bool) async {
        guard activeLoadID == loadID, !Task.isCancelled else { return }
        defer {
            if activeLoadID == loadID {
                isLoading = false
                isLoadingMore = false
            }
        }

        let account = await currentAccount()
        let session = currentSessionID()
        do {
            guard activeLoadID == loadID else { return }
            try Task.checkCancellation()
            let usesApp = source != .web
            let sessionChanged = cursorSession != nil && cursorSession != session
            if loadedAccount != account || cursorSession != session || cursorSource != source {
                appRefreshCursor = 0
                nextRequest = nil
            }
            loadedAccount = account
            cursorSession = session
            cursorSource = source
            let request: RecommendationRequest
            if reason == .loadMore {
                guard let nextRequest else { return }
                request = nextRequest
            } else {
                pendingRefresh = nil
                request = RecommendationRequest(source: source,
                    appCursor: reason == .refresh && usesApp ? appRefreshCursor : 0,
                    isRefresh: reason == .refresh)
            }
            try Task.checkCancellation()
            var response = try await fetchRecommendations(request)
            guard activeLoadID == loadID, !Task.isCancelled, currentSessionID() == session else { return }
            if reason != .loadMore, response.videos.isEmpty {
                // 本地推荐过滤可能把首屏全部滤空；若仍有下一页游标则自动续拉，避免空白页卡死。
                var emptyPages = 1
                while response.videos.isEmpty, let next = response.nextRequest, emptyPages < Self.maxEmptyInitialPages {
                    try Task.checkCancellation()
                    emptyPages += 1
                    let more = try await fetchRecommendations(next)
                    guard activeLoadID == loadID, !Task.isCancelled, currentSessionID() == session else { return }
                    response = more
                }
            }
            switch reason {
            case .refresh:
                if staged {
                    pendingRefresh = (response, session, sessionChanged)
                } else {
                    applyRefresh(response, replacingSession: sessionChanged)
                }
            case .initial, .loadMore:
                hasCompletedLoad = true
                applyPageMetadata(response)
                let wasEmpty = videos.isEmpty
                appendUnique(response.videos)
                if wasEmpty, !videos.isEmpty { appRefreshCursor = response.refreshCursor ?? 0 }
            }
        } catch {
            guard activeLoadID == loadID, currentSessionID() == session, !Task.isCancelled, !error.isCancellation else { return }
            // 与 PiliPlus 一致：已有推荐时刷新失败也保留旧内容，不把页面替换成错误页。
            errorMessage = error.loadFailureDescription
        }
    }

    private func applyPageMetadata(_ batch: RecommendationBatch) {
        // 即使这一页全被过滤或去重，仍以原始响应推进。
        nextRequest = batch.nextRequest
        exposurePolicy = batch.exposurePolicy ?? .init()
    }

    /// 复刻 PiliPlus 的保留刷新：新内容放在上面，旧内容接在提示卡之后。
    /// 旧列表超过 200 条时只保留前 50 条，避免连续刷新让内存无限增长。
    /// 账号会话变更时清空旧会话卡片，避免旧会话卡片无法提交「不感兴趣」反馈或跨号残留。
    private func applyRefresh(_ batch: RecommendationBatch, replacingSession: Bool = false) {
        hasCompletedLoad = true
        applyPageMetadata(batch)
        var refreshedIDs: Set<String> = []
        let newVideos = batch.videos.filter { refreshedIDs.insert($0.bvid).inserted }
        guard !newVideos.isEmpty else {
            if replacingSession {
                appRefreshCursor = batch.refreshCursor ?? 0
                videoIDs = []
                videos = []
                rowsCache = nil
                lastRefreshAt = nil
            }
            return
        }
        appRefreshCursor = batch.refreshCursor ?? 0

        guard !videos.isEmpty, !replacingSession else {
            videoIDs = refreshedIDs
            videos = newVideos
            rowsCache = nil
            lastRefreshAt = nil
            return
        }

        let keepCount = videos.count > 200 ? 50 : videos.count
        let previousVideos = videos.prefix(keepCount).filter { refreshedIDs.insert($0.bvid).inserted }

        videoIDs = refreshedIDs
        videos = newVideos + previousVideos
        rowsCache = nil
        lastRefreshAt = previousVideos.isEmpty ? nil : newVideos.count
    }

    /// 分页只追加尚未出现的视频，避免重复 bvid 破坏 SwiftUI 卡片标识。
    private func appendUnique(_ batch: [VideoSummary]) {
        let uniqueBatch = batch.filter { videoIDs.insert($0.bvid).inserted }
        guard !uniqueBatch.isEmpty else { return }
        videos.append(contentsOf: uniqueBatch)
    }
}
