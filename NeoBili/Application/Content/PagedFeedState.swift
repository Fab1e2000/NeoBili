import Foundation
import Observation

/// 统一的分页列表与暂存刷新（Staged Refresh）状态内核：
/// - 支持按 `Item.ID` 去重、可选重排、下拉退出动画期间暂存新首页（`stageRefresh` / `commitStagedRefresh` / `discardStagedRefresh`）；
/// - 独立持有翻页任务，避免尾行滑出视口取消已发出的请求导致列表永久停滞；
/// - 限制首屏和翻页连续空页自动跳过次数（默认最多 5 页），防止全部被过滤或重复时陷入无限请求循环。
@MainActor
@Observable
final class PagedFeedState<Item: Identifiable, Cursor> {
    struct PageBatch {
        let items: [Item]
        let nextCursor: Cursor
        let hasMore: Bool
        var rawItemCount: Int = 0
        var reportedPageNumber: Int? = nil
        var expectedPageNumber: Int? = nil
    }

    static var defaultMaxConsecutiveEmptyPages: Int { 5 }

    private(set) var items: [Item] = []
    private(set) var generation = 0
    private(set) var hasLoaded = false
    private(set) var isLoading = false
    private(set) var isLoadingMore = false
    private(set) var hasMore: Bool
    private(set) var errorMessage: String?
    private(set) var paginationError: String?
    private(set) var cursor: Cursor
    private(set) var loadedRawCount = 0

    let maxConsecutiveEmptyPages: Int

    @ObservationIgnored private var seenIDs: Set<Item.ID> = []
    @ObservationIgnored private var requestID = UUID()
    @ObservationIgnored private var reloadTask: Task<Bool, Never>?
    @ObservationIgnored private var loadMoreTask: Task<Void, Never>?
    @ObservationIgnored private var order: ((Item, Item) -> Bool)?

    private struct StagedSnapshot {
        let items: [Item]
        let seenIDs: Set<Item.ID>
        let nextCursor: Cursor
        let hasMore: Bool
        let rawCount: Int
        let stagingID: UUID?
    }
    private var stagedSnapshot: StagedSnapshot?

    var hasStagedRefresh: Bool { stagedSnapshot != nil }

    var canLoadMore: Bool {
        hasMore && !isLoading && !isLoadingMore && stagedSnapshot == nil
    }

    init(
        initialCursor: Cursor,
        hasMore: Bool = false,
        hasLoaded: Bool = false,
        maxConsecutiveEmptyPages: Int = PagedFeedState.defaultMaxConsecutiveEmptyPages,
        order: ((Item, Item) -> Bool)? = nil
    ) {
        self.cursor = initialCursor
        self.hasMore = hasMore
        self.hasLoaded = hasLoaded
        self.maxConsecutiveEmptyPages = max(1, maxConsecutiveEmptyPages)
        self.order = order
    }

    func hasStagedRefresh(id: UUID) -> Bool {
        stagedSnapshot != nil && stagedSnapshot?.stagingID == id
    }

    func reset(
        cursor: Cursor,
        hasMore: Bool = false,
        hasLoaded: Bool = false,
        bumpingGeneration: Bool = false,
        order: ((Item, Item) -> Bool)?? = nil
    ) {
        stagedSnapshot = nil
        reloadTask?.cancel()
        reloadTask = nil
        loadMoreTask?.cancel()
        loadMoreTask = nil
        requestID = UUID()
        isLoading = false
        isLoadingMore = false
        errorMessage = nil
        paginationError = nil
        items = []
        seenIDs.removeAll(keepingCapacity: true)
        self.cursor = cursor
        self.hasMore = hasMore
        self.hasLoaded = hasLoaded
        loadedRawCount = 0
        if let order { self.order = order }
        if bumpingGeneration { generation += 1 }
    }

    @discardableResult
    func loadFirstPage(
        initialCursor: Cursor,
        staged: Bool,
        stagingID: UUID? = nil,
        cancelsActiveReload: Bool = false,
        stopOnEmptyFailure: Bool = false,
        skipInitialEmptyPages: Bool = false,
        isCurrent: @escaping @MainActor () -> Bool = { true },
        fetch: @escaping @MainActor (Cursor, Int) async throws -> PageBatch
    ) async -> Bool {
        guard isCurrent(), !Task.isCancelled else { return false }
        if !cancelsActiveReload {
            guard !isLoading, stagedSnapshot == nil else { return false }
        } else {
            stagedSnapshot = nil
            reloadTask?.cancel()
            reloadTask = nil
        }

        loadMoreTask?.cancel()
        loadMoreTask = nil
        let request = UUID()
        requestID = request
        isLoadingMore = false
        isLoading = true
        errorMessage = nil
        paginationError = nil

        let task = Task<Bool, Never> { @MainActor [weak self] in
            guard let self else { return false }
            defer {
                if self.requestID == request {
                    self.isLoading = false
                    self.reloadTask = nil
                }
            }
            guard isCurrent(), self.requestID == request, !Task.isCancelled else { return false }
            do {
                var currentCursor = initialCursor
                var totalRaw = 0
                var seen: Set<Item.ID> = []
                var collected: [Item] = []
                var more = false
                var emptyPages = 0

                while true {
                    try Task.checkCancellation()
                    let batch = try await fetch(currentCursor, totalRaw)
                    guard isCurrent(), self.requestID == request, !Task.isCancelled else { return false }

                    if let reported = batch.reportedPageNumber,
                       let expected = batch.expectedPageNumber,
                       reported > 0,
                       reported != expected {
                        more = false
                        break
                    }

                    let additions = batch.items.filter { seen.insert($0.id).inserted }
                    collected.append(contentsOf: additions)
                    totalRaw += batch.rawItemCount
                    currentCursor = batch.nextCursor
                    more = batch.hasMore

                    if !skipInitialEmptyPages || !collected.isEmpty || !more {
                        break
                    }
                    emptyPages += 1
                    if emptyPages >= self.maxConsecutiveEmptyPages {
                        break
                    }
                }

                if let order = self.order, !collected.isEmpty {
                    collected.sort(by: order)
                }

                let snapshot = StagedSnapshot(
                    items: collected,
                    seenIDs: seen,
                    nextCursor: currentCursor,
                    hasMore: more,
                    rawCount: totalRaw,
                    stagingID: stagingID
                )
                self.stagedSnapshot = snapshot
                if !staged {
                    self.commitStagedRefresh(id: stagingID, isCurrent: isCurrent)
                }
                return true
            } catch {
                guard isCurrent(), self.requestID == request, !Task.isCancelled, !error.isCancellation else {
                    return false
                }
                if stopOnEmptyFailure && self.items.isEmpty {
                    self.hasMore = false
                }
                self.errorMessage = error.loadFailureDescription
                return false
            }
        }
        reloadTask = task
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            if cancelsActiveReload { return }
            task.cancel()
        }
    }

    @discardableResult
    func commitStagedRefresh(
        id: UUID? = nil,
        isCurrent: @MainActor () -> Bool = { true }
    ) -> Bool {
        guard id == nil || id == stagedSnapshot?.stagingID else { return false }
        guard let snapshot = stagedSnapshot else { return false }
        stagedSnapshot = nil
        guard isCurrent() else { return false }

        items = snapshot.items
        seenIDs = snapshot.seenIDs
        cursor = snapshot.nextCursor
        hasMore = snapshot.hasMore
        loadedRawCount = snapshot.rawCount
        hasLoaded = true
        paginationError = nil
        errorMessage = nil
        generation += 1
        return true
    }

    /// 丢弃暂存刷新。当 `onlyIfRefreshing` 为真时（如动态页切换/离开视图），
    /// 若当前并没有暂存页或进行中的首页刷新，则不旋转 `requestID`，避免误杀正在飞行的尾部翻页请求。
    func discardStagedRefresh(cancellingLoad: Bool = true, onlyIfRefreshing: Bool = false) {
        let hadRefresh = stagedSnapshot != nil || reloadTask != nil
        stagedSnapshot = nil
        if onlyIfRefreshing && !hadRefresh { return }
        if cancellingLoad && (isLoading || reloadTask != nil) {
            requestID = UUID()
            reloadTask?.cancel()
            reloadTask = nil
            loadMoreTask?.cancel()
            loadMoreTask = nil
            isLoading = false
            isLoadingMore = false
        }
    }

    /// Library pages use their own request lifetime to invalidate requests on removal.
    /// Keep page publication and ID bookkeeping identical for both loaders.
    func stagePage(_ page: PageBatch) {
        var ids = Set<Item.ID>()
        let unique = page.items.filter { ids.insert($0.id).inserted }
        stagedSnapshot = StagedSnapshot(items: unique, seenIDs: ids, nextCursor: page.nextCursor,
                                        hasMore: page.hasMore, rawCount: page.rawItemCount, stagingID: nil)
    }

    func appendPage(_ batch: PageBatch) {
        let additions = batch.items.filter { seenIDs.insert($0.id).inserted }
        if !additions.isEmpty {
            items.append(contentsOf: additions)
            if let order { items.sort(by: order) }
        }
        cursor = batch.nextCursor
        loadedRawCount += batch.rawItemCount
        hasMore = batch.hasMore
        hasLoaded = true
    }

    func contains(_ id: Item.ID) -> Bool { seenIDs.contains(id) }

    func editItems<Result>(_ edit: (inout [Item]) -> Result) -> Result {
        let result = edit(&items)
        seenIDs = Set(items.map(\.id))
        return result
    }

    func loadMore(
        isCurrent: @escaping @MainActor () -> Bool = { true },
        silencesPaginationError: Bool = false,
        updatesErrorMessage: Bool = false,
        fetch: @escaping @MainActor (Cursor, Int) async throws -> PageBatch
    ) async {
        guard isCurrent(), canLoadMore, !Task.isCancelled else { return }
        let request = requestID
        isLoadingMore = true
        paginationError = nil
        if updatesErrorMessage { errorMessage = nil }

        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.requestID == request {
                    self.isLoadingMore = false
                    self.loadMoreTask = nil
                }
            }

            let previousCount = self.items.count
            var emptyPages = 0

            do {
                while self.hasMore, self.items.count == previousCount {
                    try Task.checkCancellation()
                    let batch = try await fetch(self.cursor, self.loadedRawCount)
                    guard isCurrent(), self.requestID == request, !Task.isCancelled else { return }

                    if let reported = batch.reportedPageNumber,
                       let expected = batch.expectedPageNumber,
                       reported > 0,
                       reported != expected {
                        self.hasMore = false
                        return
                    }

                    self.appendPage(batch)

                    if self.items.count == previousCount {
                        emptyPages += 1
                        if emptyPages >= self.maxConsecutiveEmptyPages {
                            return
                        }
                    }
                }
            } catch {
                guard isCurrent(), self.requestID == request, !Task.isCancelled, !error.isCancellation else { return }
                if !silencesPaginationError {
                    let message = error.loadFailureDescription
                    self.paginationError = message
                    if updatesErrorMessage {
                        self.errorMessage = message
                    }
                }
            }
        }
        loadMoreTask = task
        await task.value
    }
}
