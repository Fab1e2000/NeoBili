import NeoBiliDomain
import Foundation
import Observation

/// 「全部关注」：按关注时间倒序分页读取自己关注的全部 UP 主。
@MainActor
@Observable
final class FollowingAllUpsModel {
    typealias Loader = @Sendable (Int, Int) async throws -> FollowingsPage

    private struct Cursor {
        var page: Int
        var signatures: Set<Set<Int>>
        var knownMIDs: Set<Int>
    }

    private let state = PagedFeedState<FollowedUp, Cursor>(
        initialCursor: Cursor(page: 0, signatures: [], knownMIDs: []),
        hasMore: true
    )

    var ups: [FollowedUp] { state.items }
    var isLoading: Bool { state.isLoading || state.isLoadingMore }
    var errorMessage: String? { state.errorMessage }
    var hasMore: Bool { state.hasMore }

    private let mid: Int
    private let loader: Loader

    convenience init(mid: Int, services: ApplicationServices) {
        self.init(mid: mid) { mid, page in
            try await services.community.followings(mid: mid, page: page)
        }
    }

    init(mid: Int, loader: @escaping Loader) {
        self.mid = mid
        self.loader = loader
    }

    func loadInitial() async {
        guard ups.isEmpty, !isLoading else { return }
        await loadMore()
    }

    func refresh() async {
        guard !isLoading, !Task.isCancelled else { return }
        let mid = self.mid
        let loader = self.loader
        _ = await state.loadFirstPage(
            initialCursor: Cursor(page: 0, signatures: [], knownMIDs: []),
            staged: false
        ) { cursor, _ in
            try await Self.fetchBatch(mid: mid, from: cursor, loader: loader)
        }
    }

    func loadMoreIfNeeded(current up: FollowedUp, isLastVisible: Bool = false) async {
        guard (isLastVisible || up.mid == ups.last?.mid), errorMessage == nil, hasMore, !isLoading, !Task.isCancelled else { return }
        await loadMore()
    }

    func loadMore() async {
        let mid = self.mid
        let loader = self.loader
        await state.loadMore(updatesErrorMessage: true) { cursor, _ in
            try await Self.fetchBatch(mid: mid, from: cursor, loader: loader)
        }
    }

    private static func fetchBatch(
        mid: Int,
        from cursor: Cursor,
        loader: Loader
    ) async throws -> PagedFeedState<FollowedUp, Cursor>.PageBatch {
        let nextPage = cursor.page + 1
        let result = try await loader(mid, nextPage)
        var signatures = cursor.signatures
        var known = cursor.knownMIDs
        let signature = Set(result.ups.map(\.mid))
        guard !signature.isEmpty, signatures.insert(signature).inserted else {
            return .init(
                items: [],
                nextCursor: Cursor(page: nextPage, signatures: signatures, knownMIDs: known),
                hasMore: false
            )
        }
        let additions = result.ups.filter { known.insert($0.mid).inserted }
        return .init(
            items: additions,
            nextCursor: Cursor(page: nextPage, signatures: signatures, knownMIDs: known),
            hasMore: known.count < result.total
        )
    }
}

