import NeoBiliDomain
import Foundation

/// 动态列表的公共部分。
///
/// 关注页和 UP 主空间页的动态只有「问哪个接口要下一页」不同，其余——游标
/// 翻页、去重、点赞的即时状态——完全一样，所以放在同一个模型里，两边各持有
/// 一个实例。
@MainActor
@Observable
final class DynamicFeedModel {
    @ObservationIgnored private let services: ApplicationServices
    enum Source: Equatable {
        /// 关注的所有 UP 主。
        case following
        /// 关注页头像条选中的一位 UP 主：走关注流接口，服务端会随之清除他的更新红点。
        case followedUp(hostMid: Int)
        /// 某一个 UP 主自己的动态（空间页）。
        case space(hostMid: Int)
    }

    let source: Source
    private let likeStore: VideoLikeStore
    private var accountSessionID: UUID

    private struct Cursor {
        var page: Int
        var offset: String?
        var seenOffsets: Set<String>
    }

    static let maxConsecutiveEmptyPages = 5

    private let feedState: PagedFeedState<DynamicEntry, Cursor>
    private let fetchFeed: @MainActor (Source, Int, String?) async throws -> DynamicFeedPage

    var entriesGeneration: Int { feedState.generation }
    var entries: [DynamicEntry] { feedState.items }
    var isLoading: Bool { feedState.isLoading }
    var isLoadingMore: Bool { feedState.isLoadingMore }
    var errorMessage: String? { feedState.errorMessage }
    var hasMore: Bool { feedState.hasMore }

    init(
        source: Source,
        likeStore: VideoLikeStore = .shared,
        services: ApplicationServices = .live,
        maxConsecutiveEmptyPages: Int = DynamicFeedModel.maxConsecutiveEmptyPages,
        fetchFeed: (@MainActor (Source, Int, String?) async throws -> DynamicFeedPage)? = nil
    ) {
        self.services = services
        self.source = source
        self.likeStore = likeStore
        self.accountSessionID = likeStore.sessionID
        self.feedState = PagedFeedState(
            initialCursor: Cursor(page: 0, offset: nil, seenOffsets: []),
            hasMore: true,
            maxConsecutiveEmptyPages: maxConsecutiveEmptyPages
        )
        self.fetchFeed = fetchFeed ?? { source, page, offset in
             switch source {
             case .following: try await services.community.followedDynamics(page: page, offset: offset)
             case .followedUp(let mid): try await services.community.followedDynamics(page: page, offset: offset, hostMid: mid)
             case .space(let mid): try await services.community.spaceDynamics(hostMid: mid, offset: offset)
             }
         }
    }

    // MARK: - 加载

    /// 账号会话切换时清空旧会话状态并绑定新会话，避免复用中的空间动态页永久拒载。
    func resetForCurrentSession() {
        guard accountSessionID != likeStore.sessionID else { return }
        accountSessionID = likeStore.sessionID
        feedState.reset(
            cursor: Cursor(page: 0, offset: nil, seenOffsets: []),
            hasMore: true,
            bumpingGeneration: true
        )
    }

    func loadInitial() async {
        guard entries.isEmpty, !isLoading else { return }
        await reload()
    }

    func refresh(staged: Bool = false, stagingID: UUID? = nil) async {
        await reload(staged: staged, stagingID: stagingID)
    }

    private func reload(staged: Bool = false, stagingID: UUID? = nil) async {
        let session = accountSessionID
        _ = await feedState.loadFirstPage(
            initialCursor: Cursor(page: 0, offset: nil, seenOffsets: []),
            staged: staged,
            stagingID: stagingID,
            cancelsActiveReload: true,
            skipInitialEmptyPages: true,
            isCurrent: { [weak self] in
                guard let self else { return false }
                return self.likeStore.sessionID == session && self.accountSessionID == session
            },
            fetch: { [weak self] cursor, _ in
                guard let self else { throw CancellationError() }
                return try await self.fetchBatch(from: cursor)
            }
        )
    }

    func hasStagedRefresh(id: UUID) -> Bool {
        feedState.hasStagedRefresh(id: id)
    }

    /// 放弃暂存的刷新，并让仍在进行的刷新请求作废；没有暂存/刷新时不干扰进行中的翻页。
    func discardStagedRefresh() {
        feedState.discardStagedRefresh(cancellingLoad: true, onlyIfRefreshing: true)
    }

    func commitStagedRefresh(id: UUID? = nil) {
        let session = accountSessionID
        _ = feedState.commitStagedRefresh(id: id) { [weak self] in
            guard let self else { return false }
            return self.likeStore.sessionID == session && self.accountSessionID == session
        }
    }

    /// 滚到列表尾部附近时取下一页。失败就静默收手，再滚一次会自动重试。
    func loadMoreIfNeeded(current entry: DynamicEntry, lastVisibleID: String? = nil) async {
        guard likeStore.sessionID == accountSessionID, feedState.canLoadMore,
              entries.contains(where: { $0.id == entry.id }),
              entry.id == lastVisibleID || entries.suffix(4).contains(where: { $0.id == entry.id })
        else { return }
        await loadReplacementPage()
    }

    func loadReplacementPage() async {
        let session = accountSessionID
        await feedState.loadMore(
            isCurrent: { [weak self] in
                guard let self else { return false }
                return self.likeStore.sessionID == session && self.accountSessionID == session
            },
            silencesPaginationError: true
        ) { [weak self] cursor, _ in
            guard let self else { throw CancellationError() }
            return try await self.fetchBatch(from: cursor)
        }
    }

    private func fetchBatch(from cursor: Cursor) async throws -> PagedFeedState<DynamicEntry, Cursor>.PageBatch {
        let nextPage = cursor.page + 1
        let response = try await fetchFeed(source, nextPage, cursor.offset)
        let nextOffset = response.offset
        var visited = cursor.seenOffsets
        let hasMore = response.hasMore && !nextOffset.isEmpty && visited.insert(nextOffset).inserted
        return .init(
            items: response.entries,
            nextCursor: Cursor(page: nextPage, offset: nextOffset, seenOffsets: visited),
            hasMore: hasMore
        )
    }

    // MARK: - 点赞

    private func likeTarget(_ entry: DynamicEntry) -> VideoLikeStore.Target {
        entry.video.map { .video($0.aid) } ?? .dynamic(entry.id)
    }

    func isLiked(_ entry: DynamicEntry) -> Bool {
        likeStore.isLiked(likeTarget(entry), serverValue: entry.isLikedByServer)
    }

    /// 展示用的点赞数：接口给的原始值，加上本地这一次的增减。
    func likeCount(_ entry: DynamicEntry) -> Int {
        guard isLiked(entry) != entry.isLikedByServer else {
            return entry.likeCount
        }
        return max(0, entry.likeCount + (isLiked(entry) ? 1 : -1))
    }

    /// 点赞 / 取消点赞。界面先变，失败再改回去并把接口原话交给调用方提示。
    ///
    /// 视频动态点的是稿件本身（`archive/like`），和视频详情页同一个对象；
    /// 文字/图文动态点的是动态（`dyn/thumb`）。
    func toggleLike(_ entry: DynamicEntry, isLoggedIn: Bool) async -> String? {
        guard isLoggedIn, likeStore.sessionID == accountSessionID else { return String(localized: "请先登录") }
        let target = likeTarget(entry)
        guard likeStore.beginDynamicFeedWrite(target) else { return nil }
        let sessionID = likeStore.sessionID
        defer { likeStore.finishDynamicFeedWrite(target, sessionID: sessionID) }

        let previousOverride = likeStore.overrideValue(for: target)
        let willBeLiked = !(previousOverride ?? entry.isLikedByServer)
        likeStore.setOverride(target, liked: willBeLiked, sessionID: sessionID)

        do {
            switch target {
            case .video(let aid):
                try await services.video.likeVideo(aid: aid, like: willBeLiked)
            case .dynamic(let id):
                try await services.community.likeDynamic(id: id, like: willBeLiked)
            }
            return nil
        } catch {
            guard likeStore.sessionID == sessionID else { return nil }
            likeStore.setOverride(target, liked: previousOverride, sessionID: sessionID)
            return error.isCancellation ? nil : error.localizedDescription
        }
    }
}
