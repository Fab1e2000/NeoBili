import NeoBiliDomain
import Foundation

@MainActor
@Observable
final class VideoDetailViewModel {
    let bvid: String
    let appPlaybackSession = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    private let sourceEntry: PlaybackEntry
    private let entryAid: Int
    @ObservationIgnored private var relatedIDs: Set<String> = []
    @ObservationIgnored private let relatedFilter = FilteredVideosMemo<VideoSummary>()
    @ObservationIgnored private var relatedMissingDuration = false
    @ObservationIgnored private var relatedMissingDimension = false
    @ObservationIgnored private var seenRelatedCursors: Set<Data> = []
    private var relatedPagination: Data?
    private(set) var needsManualRelatedContinuation = false
    static let relatedPageLimit = 3
    private var relatedLoaded = false
    private let relatedPageLoader: (@MainActor (Data?) async throws -> AppRelatedPage)?
    private(set) var canLoadMoreRelated = false
    private let likeStore: VideoLikeStore
    private let sessionID: UUID
    private let relationStore: UserRelationStore
    private let relationSessionID: UUID
    private let appAccountSessionID: UUID
    private let session: SessionService
    private let services: ApplicationServices
    private let fetchDetail: @MainActor (String) async throws -> VideoDetail
    private let fetchRelation: @MainActor (Int, String) async throws -> VideoRelation
    private let fetchTags: @MainActor (Int) async throws -> [VideoTag]
    private let sendLike: @MainActor (Int, Bool) async throws -> Void
    private let presentationGraceDuration: Duration
    @ObservationIgnored private var tagsTask: Task<Void, Never>?
    @ObservationIgnored private var relationTask: Task<Void, Never>?
    @ObservationIgnored private var tagsSettled = false
    @ObservationIgnored private var relationSettled = false
    @ObservationIgnored private var presentationGraceTask: Task<Void, Never>?
    private(set) var detail: VideoDetail?
    /// 详情就绪，且并发的标签与互动状态已就绪（或超过短宽限时间），可供页面一次性淡入。
    private(set) var isPresentationReady = false
    private(set) var isLoading = false
    private(set) var errorMessage: String?

    /// 官方相关视频推流。它和详情是两个独立的请求，谁先回来先显示谁，
    /// 所以相关视频不会被详情接口拖慢，反过来也一样。
    private(set) var related: [VideoSummary] = []
    private(set) var isLoadingRelated = false
    private(set) var relatedErrorMessage: String?
    var isWaitingForFirstRelated: Bool { !relatedLoaded && relatedErrorMessage == nil }

    /// 稿件标签。加载失败只是少一行 chip，不影响页面其它部分。
    private(set) var tags: [VideoTag] = []
    /// 当前账号与这个稿件的关系。未登录、或者接口失败时为 nil，
    /// 此时五个操作按钮全部显示成未激活。
    private(set) var relation: VideoRelation?
    private(set) var relationLoadFailed = false
    /// UP 主的粉丝数和投稿数。
    private(set) var ownerCard: MemberCard?

    /// 操作栏上的计数。
    ///
    /// `VideoDetail` 是不可变的值类型，而点赞、投币、收藏都要在请求发出前先把
    /// 数字改掉（乐观更新），所以这三个数单独镜像一份，详情回来时从 `stat` 播种。
    private(set) var likeCount = 0
    private(set) var coinCount = 0
    private(set) var favoriteCount = 0

    /// 操作结果提示。界面弹完就置回 nil。
    var actionMessage: String?

    /// 有请求正在飞的按钮，用来防连点。
    private var busyActions: Set<Action> = []

    private enum Action: Hashable {
        case like, dislike, coin, favorite, follow, triple
    }

    /// 已经三连过的稿件不再重复三连（硬币收不回来，重复投也没意义）。
    var hasTripled: Bool {
        guard let relation else { return false }
        return displayedIsLiked && relation.isCoined && relation.isFavorited
    }

    /// 界面展示用的点赞状态：全 App 共享的差量优先，让视频页和
    /// 关注流里的视频卡片始终显示同一个值。
    var displayedIsLiked: Bool {
        guard let detail else { return relation?.isLiked ?? false }
        return likeStore.isLiked(aid: detail.aid, serverValue: relation?.isLiked ?? false)
    }

    var isTogglingFollow: Bool {
        busyActions.contains(.follow)
    }

    /// 界面展示用的关注状态：`nil` 表示关注关系尚未确认，避免未就绪时误闪主题色“关注”。
    var displayedFollowState: Bool? {
        let mid = detail?.owner.mid ?? 0
        guard relation != nil else { return relationStore.knownValue(for: mid) }
        return relationStore.resolvedIsFollowing(mid: mid, serverValue: relation?.isFollowing)
    }

    init(bvid: String, aid: Int = 0, playbackEntry: PlaybackEntry = .other, likeStore: VideoLikeStore = .shared,
         relationStore: UserRelationStore = .shared,
         session: SessionService? = nil, services: ApplicationServices = .live,
         cachedDetail: VideoDetail? = nil,
         fetchDetail: @escaping @MainActor (String) async throws -> VideoDetail = {
             try await VideoPreparationCache.shared.detail(for: $0)
         },
         fetchRelation: (@MainActor (Int, String) async throws -> VideoRelation)? = nil,
         fetchTags: (@MainActor (Int) async throws -> [VideoTag])? = nil,
         relatedPageLoader: (@MainActor (Data?) async throws -> AppRelatedPage)? = nil,
         sendLike: (@MainActor (Int, Bool) async throws -> Void)? = nil,
         presentationGraceDuration: Duration = .milliseconds(200)) {
        let session = session ?? services.session
        self.bvid = bvid
        self.entryAid = aid
        self.sourceEntry = playbackEntry
        self.relatedPageLoader = relatedPageLoader
        self.likeStore = likeStore
        self.sessionID = likeStore.sessionID
        self.relationStore = relationStore
        self.relationSessionID = relationStore.sessionID
        self.session = session
        self.services = services
        self.appAccountSessionID = session.currentID()
        self.fetchDetail = fetchDetail
        self.fetchRelation = fetchRelation ?? { try await services.video.videoRelation(aid: $0, bvid: $1) }
        self.fetchTags = fetchTags ?? { try await services.video.videoTags(aid: $0) }
        self.presentationGraceDuration = presentationGraceDuration
        let accountSession = session.currentID()
        self.sendLike = sendLike ?? { aid, liked in
            try await services.video.likeVideo(aid: aid, like: liked, entry: playbackEntry,
                expectedSessionID: accountSession)
        }
        if let cachedDetail { applyDetail(cachedDetail) }
    }

    func sendDanmaku(_ text: String, cid: Int, progress: TimeInterval, mode: Int) async throws {
        _ = try await services.comment.shootDanmaku(cid: cid, bvid: detail?.bvid ?? bvid,
                                                   message: text, progress: progress, mode: mode)
    }

    func load() async {
        guard detail == nil, acceptsLoadResult else { return }
        isLoading = true
        defer { isLoading = false }
        errorMessage = nil
        do {
            // 搜索卡片如果已经预取过详情，这里会直接读取缓存，不再重复请求。
            let loaded = try await fetchDetail(bvid)
            guard acceptsLoadResult else { return }
            applyDetail(loaded)
        } catch {
            if !error.isCancellation, acceptsLoadResult { errorMessage = error.loadFailureDescription }
        }
    }

    private func applyDetail(_ loaded: VideoDetail) {
        if entryAid > 0, loaded.aid != entryAid {
            tagsTask?.cancel()
            tagsTask = nil
            relationTask?.cancel()
            relationTask = nil
            relation = nil
            relationLoadFailed = false
            tags = []
            tagsSettled = false
            relationSettled = false
        }
        detail = loaded
        likeCount = loaded.stat.like
        coinCount = loaded.stat.coin
        favoriteCount = loaded.stat.favorite
        if loaded.owner.mid > 0, let relation {
            relationStore.recordServerValue(mid: loaded.owner.mid, isFollowing: relation.isFollowing,
                                            sessionID: relationSessionID)
        }
        schedulePresentationReadiness()
    }

    private func schedulePresentationReadiness() {
        guard detail != nil else { return }
        if completePresentationIfReady() { return }
        guard !isPresentationReady, presentationGraceTask == nil else { return }
        let duration = presentationGraceDuration
        presentationGraceTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard let self, !Task.isCancelled else { return }
            self.isPresentationReady = true
            self.presentationGraceTask = nil
        }
    }

    @discardableResult
    private func completePresentationIfReady() -> Bool {
        guard detail != nil, tagsSettled, relationSettled else { return isPresentationReady }
        presentationGraceTask?.cancel()
        presentationGraceTask = nil
        if !isPresentationReady { isPresentationReady = true }
        return true
    }

    func loadRelated() async { await fetchRelatedPage(loadMore: false) }

    func filteredRelated(hidesPortraitVideos: Bool, filtering: VideoFilterDependencies)
        -> (videos: [VideoSummary], hasPendingMetadata: Bool) {
        let videos = related
        let filtersByDuration = filtering.duration.minimumSeconds > 0
        guard hidesPortraitVideos || filtersByDuration else { return (videos, false) }
        // Metadata lookups can expire without publishing a new revision.
        // Memoize only projections that the summaries can resolve themselves.
        if (filtersByDuration && relatedMissingDuration) || (hidesPortraitVideos && relatedMissingDimension) {
            let visible = videos.hidingKnownPortraitVideos(hidesPortraitVideos, filtering: filtering)
            return (visible, visible.isEmpty && videos.hasPendingVideoDimensions(hidesPortraitVideos, filtering: filtering))
        }
        return (relatedFilter.videos(videos, revision: videos.count, hidesPortraitVideos: hidesPortraitVideos,
                                    filtering: filtering), false)
    }

    func loadMoreRelated(hasVisibleRows: @MainActor ([VideoSummary]) async -> Bool = { !$0.isEmpty }) async {
        guard relatedErrorMessage == nil, !needsManualRelatedContinuation else { return }
        await fetchRelatedPage(loadMore: true, hasVisibleRows: hasVisibleRows)
    }

    func retryRelated(hasVisibleRows: @MainActor ([VideoSummary]) async -> Bool = { !$0.isEmpty }) async {
        await fetchRelatedPage(loadMore: relatedLoaded, hasVisibleRows: hasVisibleRows)
    }

    private func fetchRelatedPage(loadMore: Bool, hasVisibleRows: @MainActor ([VideoSummary]) async -> Bool = { !$0.isEmpty }) async {
        guard !isLoadingRelated, acceptsLoadResult,
              loadMore ? canLoadMoreRelated : !relatedLoaded else { return }
        isLoadingRelated = true
        relatedErrorMessage = nil
        needsManualRelatedContinuation = false
        defer { isLoadingRelated = false }
        do {
            for _ in 0..<Self.relatedPageLimit {
                let page: AppRelatedPage
                if let relatedPageLoader { page = try await relatedPageLoader(relatedPagination) }
                else { page = try await services.video.appRelatedPage(bvid: bvid, aid: detail?.aid ?? entryAid,
                    entry: sourceEntry, playbackSession: appPlaybackSession,
                    expectedSessionID: appAccountSessionID, pagination: relatedPagination) }
                guard acceptsLoadResult else { return }
                let unique = page.videos.filter { relatedIDs.insert($0.bvid).inserted }
                if !unique.isEmpty {
                    relatedMissingDuration = relatedMissingDuration || unique.contains { !$0.skipsVideoFilters && $0.duration <= 0 }
                    relatedMissingDimension = relatedMissingDimension || unique.contains { !$0.skipsVideoFilters && $0.dimension?.isValid != true }
                    related.append(contentsOf: unique)
                }
                relatedLoaded = true
                relatedPagination = page.pagination
                canLoadMoreRelated = page.canLoadMore && page.pagination.map { seenRelatedCursors.insert($0).inserted } == true
                guard loadMore, canLoadMoreRelated else { return }
                let visible = await hasVisibleRows(unique)
                guard acceptsLoadResult, !visible else { return }
            }
            needsManualRelatedContinuation = true
        } catch {
            guard !error.isCancellation, acceptsLoadResult else { return }
            relatedErrorMessage = error.loadFailureDescription
        }
    }

    private var acceptsLoadResult: Bool {
        !Task.isCancelled && likeStore.sessionID == sessionID
            && relationStore.sessionID == relationSessionID
            && session.currentID() == appAccountSessionID
    }

    /// 已知 av 号的入口直接请求标签和互动状态，无需等待详情。
    func loadEntryExtras() async {
        if entryAid > 0 { await loadAidExtras(aid: entryAid) }
    }

    func loadExtras() async {
        guard let detail, acceptsLoadResult else { return }
        async let aidExtras: Void = loadAidExtras(aid: detail.aid)
        if ownerCard == nil, let card = try? await services.video.memberCard(mid: detail.owner.mid), acceptsLoadResult {
            ownerCard = card
        }
        await aidExtras
    }

    private func loadAidExtras(aid: Int) async {
        guard acceptsLoadResult, aid == (detail?.aid ?? entryAid) else { return }
        async let relation: Void = loadRelationIfNeeded()
        await loadTagsIfNeeded(aid: aid)
        await relation
    }

    private func loadTagsIfNeeded(aid: Int) async {
        guard aid > 0, !tagsSettled, acceptsLoadResult, aid == (detail?.aid ?? entryAid) else { return }
        if let existing = tagsTask {
            if !existing.isCancelled {
                await existing.value
                return
            }
            tagsTask = nil
        }
        let task = Task { [weak self] in
            guard let self, acceptsLoadResult, aid == (detail?.aid ?? entryAid) else { return }
            if let loaded = try? await fetchTags(aid),
               acceptsLoadResult, aid == (detail?.aid ?? entryAid) {
                tags = loaded
            }
            if !Task.isCancelled, acceptsLoadResult, aid == (detail?.aid ?? entryAid) {
                tagsSettled = true
                completePresentationIfReady()
            }
        }
        tagsTask = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        if tagsTask == task { tagsTask = nil }
    }

    /// 操作前和初次进入页面共用同一请求，避免迟到的快照覆盖已完成的互动。
    private func loadRelationIfNeeded() async {
        let aid = detail?.aid ?? entryAid
        guard aid > 0, relation == nil, acceptsLoadResult else {
            if relation != nil { relationSettled = true; completePresentationIfReady() }
            return
        }
        if let existing = relationTask {
            if !existing.isCancelled {
                await existing.value
                return
            }
            relationTask = nil
        }
        relationLoadFailed = false
        let task = Task { [weak self] in
            guard let self, acceptsLoadResult else { return }
            do {
                let loaded = try await fetchRelation(aid, bvid)
                guard acceptsLoadResult, aid == (detail?.aid ?? entryAid) else { return }
                relation = loaded
                relationLoadFailed = false
                relationSettled = true
                if let mid = detail?.owner.mid, mid > 0 {
                    relationStore.recordServerValue(mid: mid, isFollowing: loaded.isFollowing,
                                                    sessionID: relationSessionID)
                }
                completePresentationIfReady()
            } catch {
                if !error.isCancellation, acceptsLoadResult, aid == (detail?.aid ?? entryAid) {
                    relationLoadFailed = true
                    relationSettled = true
                    actionMessage = String(localized: "互动状态加载失败，请重试")
                    completePresentationIfReady()
                }
            }
        }
        relationTask = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        if relationTask == task { relationTask = nil }
    }

    func retryRelation() async {
        await loadRelationIfNeeded()
    }

    // 写入成功后保留本地互动状态，避免服务端延迟回读覆盖它；重新进入详情时再读取快照。

    // MARK: - 操作

    func toggleLike(isLoggedIn: Bool) async {
        guard let detail, await checkReady(.like, isLoggedIn: isLoggedIn) else { return }
        defer { busyActions.remove(.like) }

        let previousRelationLike = relation?.like
        let previousRelationDislike = relation?.dislike
        let previousLikeOverride = likeStore.overrideValue(for: .video(detail.aid))
        let previousLikeCount = likeCount
        let wasLiked = displayedIsLiked
        let wasDisliked = relation?.isDisliked ?? false
        // 点赞和点踩互斥，界面上先按最终状态显示。
        apply(like: !wasLiked, dislike: wasLiked ? wasDisliked : false)
        likeCount = max(0, likeCount + (wasLiked ? -1 : 1))
        likeStore.setOverride(aid: detail.aid, liked: !wasLiked, sessionID: sessionID)

        do {
            try await sendLike(detail.aid, !wasLiked)
        } catch {
            guard likeStore.sessionID == sessionID, session.currentID() == appAccountSessionID else { return }
            restoreRelationFields(like: .some(previousRelationLike), dislike: .some(previousRelationDislike))
            likeCount = previousLikeCount
            likeStore.setOverride(.video(detail.aid), liked: previousLikeOverride, sessionID: sessionID)
            actionMessage = error.localizedDescription
        }
    }

    func toggleDislike(isLoggedIn: Bool) async {
        guard let detail, await checkReady(.dislike, isLoggedIn: isLoggedIn) else { return }
        defer { busyActions.remove(.dislike) }

        let previousRelationLike = relation?.like
        let previousRelationDislike = relation?.dislike
        let previousLikeOverride = likeStore.overrideValue(for: .video(detail.aid))
        let previousLikeCount = likeCount
        let wasDisliked = relation?.isDisliked ?? false
        let wasLiked = displayedIsLiked
        apply(like: wasDisliked ? wasLiked : false, dislike: !wasDisliked)
        // 点踩会顺带取消点赞，点赞数要跟着减。
        if !wasDisliked, wasLiked {
            likeCount = max(0, likeCount - 1)
            likeStore.setOverride(aid: detail.aid, liked: false, sessionID: sessionID)
        }

        do {
            try await services.video.dislikeVideo(aid: detail.aid, dislike: !wasDisliked, entry: sourceEntry,
                expectedSessionID: appAccountSessionID)
        } catch {
            guard likeStore.sessionID == sessionID, session.currentID() == appAccountSessionID else { return }
            restoreRelationFields(like: .some(previousRelationLike), dislike: .some(previousRelationDislike))
            likeCount = previousLikeCount
            likeStore.setOverride(.video(detail.aid), liked: previousLikeOverride, sessionID: sessionID)
            actionMessage = error.localizedDescription
        }
    }

    /// 一键投 1 币。已经投过的稿件不能再投，直接提示。
    func addCoin(isLoggedIn: Bool) async {
        guard let detail, await checkReady(.coin, isLoggedIn: isLoggedIn) else { return }
        defer { busyActions.remove(.coin) }

        guard !(relation?.isCoined ?? false) else {
            actionMessage = String(localized: "已经投过币了")
            return
        }

        let previousCoin = relation?.coin
        let previousCoinCount = coinCount
        apply(coin: 1)
        coinCount += 1

        do {
            try await services.video.addCoin(aid: detail.aid, multiply: 1, entry: sourceEntry,
                expectedSessionID: appAccountSessionID)
        } catch {
            guard likeStore.sessionID == sessionID, session.currentID() == appAccountSessionID else { return }
            // 只还原投币这一项。整个 relation 覆盖回去的话，会把这期间
            // 其它按钮刚改好的状态一起抹掉。
            restoreRelationFields(coin: .some(previousCoin))
            coinCount = previousCoinCount
            actionMessage = error.localizedDescription
        }
    }

    /// 一键三连：点赞 + 投币 + 收藏到默认收藏夹。长按点赞按钮触发。
    ///
    /// 服务端一次做完三步，但三步是分别判定的（比如硬币不够只会让投币那一步
    /// 失败），所以这里按返回的字段逐项更新，而不是笼统当成全成功。
    func tripleAction(isLoggedIn: Bool) async {
        guard let detail, await checkReady(.triple, isLoggedIn: isLoggedIn) else { return }
        defer { busyActions.remove(.triple) }

        guard !hasTripled else {
            actionMessage = String(localized: "已经三连过了")
            return
        }

        do {
            let result = try await services.video.tripleAction(aid: detail.aid, entry: sourceEntry,
                expectedSessionID: appAccountSessionID)
            guard likeStore.sessionID == sessionID, session.currentID() == appAccountSessionID else { return }

            // 本来就已点赞/已收藏的，计数不能再加一次。
            if result.didLike, !displayedIsLiked { likeCount += 1 }
            if result.didFavorite, !(relation?.isFavorited ?? false) { favoriteCount += 1 }
            if result.didLike { likeStore.setOverride(aid: detail.aid, liked: true, sessionID: sessionID) }

            // 硬币要在原有基础上累加，不能直接用这次返回的 multiply 覆盖。
            // 已经投过币的稿件再三连时，投币那一步会被服务端跳过（multiply 为 0），
            // 照搬过来就把 coin 写成 0，投币按钮的高亮凭空消失了。
            let addedCoins = result.didCoin ? max(result.multiply ?? 1, 1) : 0
            coinCount += addedCoins
            let totalCoins = (relation?.coin ?? 0) + addedCoins

            apply(
                like: result.didLike ? true : nil,
                dislike: result.didLike ? false : nil,
                favorite: result.didFavorite ? true : nil,
                coin: totalCoins > 0 ? totalCoins : nil
            )
            actionMessage = tripleSummary(result)
        } catch {
            guard likeStore.sessionID == sessionID, session.currentID() == appAccountSessionID else { return }
            actionMessage = error.localizedDescription
        }
    }

    private func tripleSummary(_ result: TripleResult) -> String {
        let failed = [
            result.didLike ? nil : String(localized: "点赞"),
            result.didCoin ? nil : String(localized: "投币"),
            result.didFavorite ? nil : String(localized: "favorite.action", defaultValue: "收藏")
        ].compactMap { $0 }
        return failed.isEmpty ? String(localized: "三连成功") : String(localized: "\(failed.formatted(.list(type: .and)))没成功")
    }

    /// 已收藏状态下再点收藏按钮：从所有收藏夹里移除。
    /// 未收藏时不走这里，而是先弹收藏夹选择弹窗。
    func unfavoriteEverywhere(isLoggedIn: Bool) async {
        guard let detail, await checkReady(.favorite, isLoggedIn: isLoggedIn) else { return }
        defer { busyActions.remove(.favorite) }

        let previousFavorite = relation?.favorite
        let previousFavoriteCount = favoriteCount
        let wasFavorited = relation?.isFavorited ?? false
        apply(favorite: false)
        if wasFavorited {
            favoriteCount = max(0, previousFavoriteCount - 1)
        }

        do {
            try await services.library.unfavoriteEverywhere(aid: detail.aid)
            guard !Task.isCancelled, likeStore.sessionID == sessionID,
                  session.currentID() == appAccountSessionID else { return }
            actionMessage = String(localized: "已取消收藏")
        } catch {
            guard likeStore.sessionID == sessionID, session.currentID() == appAccountSessionID else { return }
            restoreRelationFields(favorite: .some(previousFavorite))
            favoriteCount = previousFavoriteCount
            actionMessage = error.localizedDescription
        }
    }

    /// 收藏夹弹窗确认后调用。差集用于请求，最终选择用于整个视频的收藏状态。
    func updateFavorites(add: [Int], remove: [Int], willBeFavorited: Bool, isLoggedIn: Bool) async {
        guard let detail, await checkReady(.favorite, isLoggedIn: isLoggedIn) else { return }
        defer { busyActions.remove(.favorite) }

        guard !add.isEmpty || !remove.isEmpty else { return }

        let previousFavorite = relation?.favorite
        let wasFavorited = relation?.isFavorited ?? false
        let previousCount = favoriteCount
        apply(favorite: willBeFavorited)
        // 收藏进多个收藏夹在计数上仍然只算一次收藏。
        if willBeFavorited, !wasFavorited {
            favoriteCount = previousCount + 1
        } else if !willBeFavorited, wasFavorited {
            favoriteCount = max(0, previousCount - 1)
        }

        do {
            try await services.video.updateFavorites(
                aid: detail.aid,
                addFolderIDs: add,
                removeFolderIDs: remove,
                expectedSessionID: appAccountSessionID
            )
            guard likeStore.sessionID == sessionID, session.currentID() == appAccountSessionID else { return }
            actionMessage = willBeFavorited ? String(localized: "已收藏") : String(localized: "已取消收藏")
        } catch {
            guard likeStore.sessionID == sessionID, session.currentID() == appAccountSessionID else { return }
            restoreRelationFields(favorite: .some(previousFavorite))
            favoriteCount = previousCount
            actionMessage = error.localizedDescription
        }
    }

    func setFollow(_ targetFollow: Bool, isLoggedIn: Bool, currentAccountID: Int? = nil) async {
        if isLoggedIn, let detail, detail.owner.mid > 0, currentAccountID == detail.owner.mid {
            actionMessage = String(localized: "不能关注自己")
            return
        }
        guard let detail, detail.owner.mid > 0, await checkReady(.follow, isLoggedIn: isLoggedIn) else { return }
        defer { busyActions.remove(.follow) }

        let mid = detail.owner.mid
        if let currentAccountID, currentAccountID == mid {
            actionMessage = String(localized: "不能关注自己")
            return
        }
        let wasFollowing = displayedFollowState ?? relation?.isFollowing ?? false
        guard wasFollowing != targetFollow else { return }

        let previousOverride = relationStore.overrideValue(for: mid)
        let hadRelation = relation != nil
        if hadRelation { apply(attention: targetFollow) }
        relationStore.setOverride(mid: mid, isFollowing: targetFollow, sessionID: relationSessionID)

        do {
            try await services.video.modifyRelation(mid: mid, follow: targetFollow)
            guard likeStore.sessionID == sessionID,
                  relationStore.sessionID == relationSessionID,
                  session.currentID() == appAccountSessionID else { return }
            if !targetFollow {
                actionMessage = String(localized: "已取消关注")
            }
        } catch {
            guard likeStore.sessionID == sessionID,
                  relationStore.sessionID == relationSessionID,
                  session.currentID() == appAccountSessionID else { return }
            if hadRelation { apply(attention: wasFollowing) }
            relationStore.setOverride(mid: mid, isFollowing: previousOverride, sessionID: relationSessionID)
            if !error.isCancellation {
                actionMessage = error.localizedDescription
            }
        }
    }

    func toggleFollow(isLoggedIn: Bool, currentAccountID: Int? = nil) async {
        let current = displayedFollowState ?? relation?.isFollowing ?? false
        await setFollow(!current, isLoggedIn: isLoggedIn, currentAccountID: currentAccountID)
    }

    // MARK: - 内部

    private func conflicts(with action: Action) -> Set<Action> {
        switch action {
        case .like, .dislike: [.like, .dislike, .triple]
        case .coin: [.coin, .triple]
        case .favorite: [.favorite, .triple]
        case .triple: [.like, .dislike, .coin, .favorite, .triple]
        case .follow: [.follow]
        }
    }

    /// 未登录、详情还没到、或者冲突操作仍在途时都不该继续。
    private func checkReady(_ action: Action, isLoggedIn: Bool) async -> Bool {
        guard isLoggedIn, likeStore.sessionID == sessionID,
              relationStore.sessionID == relationSessionID,
              session.currentID() == appAccountSessionID else {
            actionMessage = String(localized: "请先登录")
            return false
        }
        guard busyActions.isDisjoint(with: conflicts(with: action)) else { return false }
        busyActions.insert(action)
        await loadRelationIfNeeded()
        let hasKnownFollow = action == .follow
            && (detail?.owner.mid).flatMap { relationStore.knownValue(for: $0) } != nil
        guard (relation != nil || hasKnownFollow),
              likeStore.sessionID == sessionID,
              relationStore.sessionID == relationSessionID,
              session.currentID() == appAccountSessionID,
              !Task.isCancelled else {
            busyActions.remove(action)
            return false
        }
        return true
    }

    /// 只改 relation 中指定的几项，其余保持原值。
    private func apply(
        like: Bool? = nil,
        dislike: Bool? = nil,
        favorite: Bool? = nil,
        coin: Int? = nil,
        attention: Bool? = nil
    ) {
        let current = relation
        relation = VideoRelation(
            attention: attention ?? current?.attention,
            favorite: favorite ?? current?.favorite,
            like: like ?? current?.like,
            dislike: dislike ?? current?.dislike,
            coin: coin ?? current?.coin
        )
    }

    /// 精确还原回滚前单字段的原始值（包括原本为 `nil` 的字段），不覆盖并发完成的非冲突字段。
    private func restoreRelationFields(
        like: Bool?? = nil,
        dislike: Bool?? = nil,
        favorite: Bool?? = nil,
        coin: Int?? = nil,
        attention: Bool?? = nil
    ) {
        guard let current = relation else { return }
        relation = VideoRelation(
            attention: { if let attention { return attention } else { return current.attention } }(),
            favorite: { if let favorite { return favorite } else { return current.favorite } }(),
            like: { if let like { return like } else { return current.like } }(),
            dislike: { if let dislike { return dislike } else { return current.dislike } }(),
            coin: { if let coin { return coin } else { return current.coin } }()
        )
    }
}
