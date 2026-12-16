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

    private(set) var entriesGeneration = 0
    private(set) var entries: [DynamicEntry] = []
    private(set) var isLoading = false
    private(set) var isLoadingMore = false
    private(set) var errorMessage: String?

    /// 随已提交列表维护的身份索引；不参与视图观察。
    @ObservationIgnored private var entryIDs: Set<String> = []
    @ObservationIgnored private var seenOffsets: Set<String> = []
    /// 下一页的游标。空串表示要从头取。
    private var offset = ""
    private var page = 1
    private(set) var hasMore = true
    private struct LoadedPage {
        let entries: [DynamicEntry]
        let offset: String
        let hasMore: Bool
        let page: Int
        let seenOffsets: Set<String>
    }
    private var pendingRefresh: LoadedPage?
    private static let maxInitialEmptyPages = 6
    private var pendingRefreshID: UUID?
    private var reloadTask: Task<Void, Never>?
    private var loadGeneration = UUID()
    private let fetchFeed: @MainActor (Source, Int, String?) async throws -> DynamicFeedPage

    init(source: Source, likeStore: VideoLikeStore = .shared, services: ApplicationServices = .live,
         fetchFeed: (@MainActor (Source, Int, String?) async throws -> DynamicFeedPage)? = nil) {
        self.services = services
        self.source = source
        self.likeStore = likeStore
        self.accountSessionID = likeStore.sessionID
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
        pendingRefresh = nil
        pendingRefreshID = nil
        reloadTask?.cancel()
        reloadTask = nil
        loadGeneration = UUID()
        isLoading = false
        isLoadingMore = false
        errorMessage = nil
        entriesGeneration += 1
        entries = []
        entryIDs = []
        seenOffsets = []
        offset = ""
        page = 1
        hasMore = true
    }

    func loadInitial() async {
        guard entries.isEmpty, !isLoading else { return }
        await reload()
    }

    func refresh(staged: Bool = false, stagingID: UUID? = nil) async {
        await reload(staged: staged, stagingID: stagingID)
    }

    private func reload(staged: Bool = false, stagingID: UUID? = nil) async {
        guard likeStore.sessionID == accountSessionID else { return }
        pendingRefresh = nil
        reloadTask?.cancel()
        let generation = UUID()
        loadGeneration = generation
        isLoading = true
        isLoadingMore = false
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performReload(generation: generation, staged: staged, stagingID: stagingID)
        }
        reloadTask = task
        await task.value
        if loadGeneration == generation { reloadTask = nil }
    }

    private func performReload(generation: UUID, staged: Bool, stagingID: UUID?) async {
        guard likeStore.sessionID == accountSessionID, loadGeneration == generation, !Task.isCancelled else { return }
        isLoading = true
        errorMessage = nil
        defer {
            if loadGeneration == generation {
                isLoading = false
                isLoadingMore = false
            }
        }

        do {
            var currentPage = 1
            var feed = try await fetch(page: currentPage, offset: nil)
            guard likeStore.sessionID == accountSessionID, loadGeneration == generation, !Task.isCancelled else { return }
            var collected = Self.removingDuplicates(feed.entries)
            var currentOffset = feed.offset
            var more = feed.hasMore && !currentOffset.isEmpty
            var visitedOffsets: Set<String> = more ? [currentOffset] : []

            // 首屏可能全为转发/直播/专栏等过滤类型；若仍有下一页游标则自动续拉，避免误报“还没有动态”。
            while collected.isEmpty, more, currentPage < Self.maxInitialEmptyPages {
                try Task.checkCancellation()
                currentPage += 1
                feed = try await fetch(page: currentPage, offset: currentOffset)
                guard likeStore.sessionID == accountSessionID, loadGeneration == generation, !Task.isCancelled else { return }
                currentOffset = feed.offset
                more = feed.hasMore && !currentOffset.isEmpty && visitedOffsets.insert(currentOffset).inserted
                collected = Self.removingDuplicates(feed.entries)
            }

            let loaded = LoadedPage(entries: collected, offset: currentOffset, hasMore: more,
                                    page: currentPage, seenOffsets: visitedOffsets)
            if staged { pendingRefresh = loaded; pendingRefreshID = stagingID }
            else { applyRefresh(loaded) }
        } catch {
            guard likeStore.sessionID == accountSessionID, loadGeneration == generation, !error.isCancellation else { return }
            errorMessage = error.loadFailureDescription
        }
    }

    func hasStagedRefresh(id: UUID) -> Bool { pendingRefresh != nil && pendingRefreshID == id }

    /// 放弃暂存的刷新，并让仍在进行的刷新请求作废：晚到的结果不会再写进 `pendingRefresh`，
    /// 否则它会一直挡住分页。
    ///
    /// 只有确实有暂存页或进行中的刷新时才作废加载代数。没有刷新时（例如离开页面）不能动它：
    /// 正在进行的分页请求靠同一个代数收尾，作废后它的响应被丢弃，`isLoadingMore` 也不会被清掉。
    /// 作废时两个加载标志一并复位，因为被作废的请求不会再替自己清除。
    func discardStagedRefresh() {
        let hadRefresh = pendingRefresh != nil || reloadTask != nil
        pendingRefresh = nil
        pendingRefreshID = nil
        guard hadRefresh else { return }
        reloadTask?.cancel()
        reloadTask = nil
        loadGeneration = UUID()
        isLoading = false
        isLoadingMore = false
    }

    func commitStagedRefresh(id: UUID? = nil) {
        guard id == nil || id == pendingRefreshID else { return }
        guard let feed = pendingRefresh else { return }
        pendingRefresh = nil
        guard likeStore.sessionID == accountSessionID else { return }
        applyRefresh(feed)
    }

    private func applyRefresh(_ feed: LoadedPage) {
        entriesGeneration += 1
        entries = feed.entries
        entryIDs = Set(entries.map(\.id))
        offset = feed.offset
        hasMore = feed.hasMore
        seenOffsets = feed.seenOffsets
        page = feed.page
    }

    /// 滚到列表尾部附近时取下一页。失败就静默收手，再滚一次会自动重试。
    func loadMoreIfNeeded(current entry: DynamicEntry, lastVisibleID: String? = nil) async {
        guard likeStore.sessionID == accountSessionID, hasMore, !isLoading, !isLoadingMore, pendingRefresh == nil,
              entryIDs.contains(entry.id),
              entry.id == lastVisibleID || entries.suffix(4).contains(where: { $0.id == entry.id })
        else { return }

        // 行滑出视口会取消可见性 task，但已经发出的分页应完成并进入缓存。
        // 否则快速滚动时其他尾行撞上 isLoadingMore 后，可能没有新的事件重试。
        // 刷新及账号切换仍由 loadGeneration / accountSessionID 拦截旧响应。
        let generation = loadGeneration
        let task = Task {
            guard self.loadGeneration == generation else { return }
            await self.loadReplacementPage()
        }
        await task.value
    }

    func loadReplacementPage() async {
        guard likeStore.sessionID == accountSessionID, hasMore, !isLoading, !isLoadingMore,
              pendingRefresh == nil else { return }
        let generation = loadGeneration
        isLoadingMore = true
        defer { if loadGeneration == generation { isLoadingMore = false } }

        do {
            while hasMore {
                try Task.checkCancellation()
                let feed = try await fetch(page: page + 1, offset: offset)
                guard likeStore.sessionID == accountSessionID, loadGeneration == generation, !Task.isCancelled else { return }
                page += 1
                offset = feed.offset
                hasMore = feed.hasMore && !offset.isEmpty && seenOffsets.insert(offset).inserted

                // 没有新行时，可见尾行不会再次触发分页。沿有效游标继续，失败后从已推进的游标重试。
                let incoming = feed.entries.filter { entryIDs.insert($0.id).inserted }
                if !incoming.isEmpty {
                    entries.append(contentsOf: incoming)
                    return
                }
            }
        } catch {
            // 翻页失败不打扰用户：列表里已有的内容仍然能看。
        }
    }

    private func fetch(page: Int, offset: String?) async throws -> DynamicFeedPage {
        try await fetchFeed(source, page, offset)
    }

    /// 合集更新会让同一个稿件在一页里出现两次，重复的 id 会打乱 SwiftUI 的列表标识。
    private static func removingDuplicates(_ entries: [DynamicEntry]) -> [DynamicEntry] {
        var seen = Set<String>()
        return entries.filter { seen.insert($0.id).inserted }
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
