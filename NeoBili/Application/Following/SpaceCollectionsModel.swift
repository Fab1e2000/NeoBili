import Foundation
import NeoBiliDomain

@MainActor @Observable
final class SpaceCollectionsModel {
    private let mid: Int
    private let services: ApplicationServices
    let list = SpacePagination<SpaceCollectionSummary>()

    var collections: [SpaceCollectionSummary] { list.items }

    init(mid: Int, services: ApplicationServices) {
        self.mid = mid
        self.services = services
    }

    func loadIfNeeded() async {
        guard !list.hasLoadedCurrentOrder else { return }
        await reload()
    }

    func reload() async { await list.reload(fetchPage) }

    func stageRefresh() async -> Bool { await list.stageRefresh(fetchPage) }
    func commitRefresh() { list.commitRefresh() }
    func discardRefresh() { list.discardRefresh() }

    func loadMoreIfNeeded(current: SpaceCollectionSummary) async {
        guard list.paginationError == nil,
              collections.suffix(5).contains(where: { $0.id == current.id }) else { return }
        await loadMore()
    }

    func loadMore() async { await list.loadMore(fetchPage) }

    private func fetchPage(_ page: Int, loadedCount: Int) async throws -> SpacePagination<SpaceCollectionSummary>.Page {
        let result = try await services.community.spaceCollections(mid: mid, page: page)
        return .init(items: result.collections, rawItemCount: result.rawItemCount, number: result.pageNumber,
                     hasMore: result.rawItemCount > 0 && result.hasMore(after: loadedCount + result.rawItemCount, requestedPage: page))
    }
}

/// 投稿、合集目录和分集共用分页及暂存刷新。游标按服务端页推进，显示数据按行标识去重。
@MainActor @Observable
final class SpacePagination<Item: Identifiable & Sendable> {
    struct Page: Sendable {
        let items: [Item]
        let rawItemCount: Int
        let number: Int?
        let hasMore: Bool
    }

    typealias FetchPage = @MainActor (Int, Int) async throws -> Page

    private let state: PagedFeedState<Item, Int>

    var items: [Item] { state.items }
    var generation: Int { state.generation }
    var hasLoadedCurrentOrder: Bool { state.cursor > 0 }
    var isLoading: Bool { state.isLoading }
    var isLoadingMore: Bool { state.isLoadingMore }
    var hasMore: Bool { state.hasMore }
    var errorMessage: String? { state.errorMessage }
    var paginationError: String? { state.paginationError }
    var canLoadMore: Bool { state.canLoadMore }

    init(
        afterPage: Int = 0,
        maxConsecutiveEmptyPages: Int = PagedFeedState<Item, Int>.defaultMaxConsecutiveEmptyPages,
        order: ((Item, Item) -> Bool)? = nil
    ) {
        self.state = PagedFeedState(
            initialCursor: afterPage,
            hasMore: afterPage > 0,
            hasLoaded: afterPage > 0,
            maxConsecutiveEmptyPages: maxConsecutiveEmptyPages,
            order: order
        )
    }

    func reload(stopOnEmptyFailure: Bool = false, _ fetch: @escaping FetchPage) async {
        _ = await state.loadFirstPage(
            initialCursor: 0,
            staged: false,
            stopOnEmptyFailure: stopOnEmptyFailure
        ) { currentPage, loadedCount in
            let requested = currentPage + 1
            let result = try await fetch(requested, loadedCount)
            return .init(
                items: result.items,
                nextCursor: requested,
                hasMore: result.hasMore,
                rawItemCount: result.rawItemCount
            )
        }
    }

    func stageRefresh(_ fetch: @escaping FetchPage) async -> Bool {
        await state.loadFirstPage(initialCursor: 0, staged: true) { currentPage, loadedCount in
            let requested = currentPage + 1
            let result = try await fetch(requested, loadedCount)
            return .init(
                items: result.items,
                nextCursor: requested,
                hasMore: result.hasMore,
                rawItemCount: result.rawItemCount
            )
        }
    }

    func commitRefresh() {
        state.commitStagedRefresh()
    }

    func discardRefresh(cancellingLoad: Bool = true) {
        state.discardStagedRefresh(cancellingLoad: cancellingLoad)
    }

    func resetForNewOrder(_ order: @escaping (Item, Item) -> Bool) {
        state.reset(cursor: 0, hasMore: false, hasLoaded: false, order: .some(order))
    }

    func loadMore(_ fetch: @escaping FetchPage) async {
        await state.loadMore { currentPage, loadedCount in
            let nextPage = currentPage + 1
            let result = try await fetch(nextPage, loadedCount)
            return .init(
                items: result.items,
                nextCursor: nextPage,
                hasMore: result.hasMore,
                rawItemCount: result.rawItemCount,
                reportedPageNumber: result.number,
                expectedPageNumber: nextPage
            )
        }
    }
}
