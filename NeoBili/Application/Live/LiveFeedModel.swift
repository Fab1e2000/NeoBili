import NeoBiliDomain
import Foundation
import Observation

@MainActor
@Observable
final class LiveFeedModel {
    private struct Cursor {
        var page: Int
        var signatures: Set<Set<Int>>
    }

    private let state = PagedFeedState<LiveRoom, Cursor>(
        initialCursor: Cursor(page: 0, signatures: []),
        hasMore: true
    )

    var rooms: [LiveRoom] { state.items }
    var isLoading: Bool { state.isLoading }
    var isLoadingMore: Bool { state.isLoadingMore }
    var hasMore: Bool { state.hasMore }
    var errorMessage: String? { state.errorMessage }
    var paginationError: String? { state.paginationError }
    var loadedPage: Int { state.cursor.page }
    var entranceGeneration: Int { state.generation }

    @ObservationIgnored private var accountSessionID: UUID?
    @ObservationIgnored private var accountIsLoggedIn = false
    @ObservationIgnored private let loader: @Sendable (Int) async throws -> LiveRoomPage

    init(loader: @escaping @Sendable (Int) async throws -> LiveRoomPage = { page in
        try await ApplicationServices.live.streaming.recommended(page: page)
    }) {
        self.loader = loader
    }

    func synchronizeAccount(sessionID: UUID, isLoggedIn: Bool) {
        guard accountSessionID != sessionID || accountIsLoggedIn != isLoggedIn else { return }
        accountSessionID = sessionID
        accountIsLoggedIn = isLoggedIn
        state.reset(cursor: Cursor(page: 0, signatures: []), hasMore: true)
    }

    func loadInitial() async {
        guard loadedPage == 0, !isLoading, !Task.isCancelled else { return }
        await refresh()
    }

    func refresh(staged: Bool = false) async {
        let loader = self.loader
        _ = await state.loadFirstPage(
            initialCursor: Cursor(page: 0, signatures: []),
            staged: staged,
            cancelsActiveReload: true,
            skipInitialEmptyPages: true
        ) { cursor, _ in
            try await Self.fetchBatch(from: cursor, loader: loader)
        }
    }

    /// Refresh keeps the old cards until their existing video-card exit effect
    /// finishes. An account change discards this pending snapshot.
    func commitStagedRefresh() {
        _ = state.commitStagedRefresh()
    }

    func discardStagedRefresh() {
        state.discardStagedRefresh(cancellingLoad: false)
    }

    func loadMoreIfNeeded(current room: LiveRoom) async {
        guard rooms.suffix(4).contains(where: { $0.id == room.id }), paginationError == nil else { return }
        await loadMore()
    }

    func loadMore() async {
        guard loadedPage > 0 else { return }
        let loader = self.loader
        await state.loadMore { cursor, _ in
            try await Self.fetchBatch(from: cursor, loader: loader)
        }
    }

    private static func fetchBatch(
        from cursor: Cursor,
        loader: @Sendable (Int) async throws -> LiveRoomPage
    ) async throws -> PagedFeedState<LiveRoom, Cursor>.PageBatch {
        let nextPage = cursor.page + 1
        let result = try await loader(nextPage)
        var signatures = cursor.signatures
        let signature = Set((result.sourceRoomIDs ?? result.rooms.map(\.roomID)).filter { $0 > 0 })
        guard !signature.isEmpty, signatures.insert(signature).inserted else {
            return .init(
                items: [],
                nextCursor: Cursor(page: nextPage, signatures: signatures),
                hasMore: false
            )
        }
        return .init(
            items: result.rooms.filter { $0.roomID > 0 },
            nextCursor: Cursor(page: nextPage, signatures: signatures),
            hasMore: result.hasMore
        )
    }
}
