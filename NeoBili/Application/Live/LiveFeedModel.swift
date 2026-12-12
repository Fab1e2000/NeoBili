import NeoBiliDomain
import Foundation
import Observation

@MainActor
@Observable
final class LiveFeedModel {
    private(set) var rooms: [LiveRoom] = []
    private(set) var isLoading = false
    private(set) var isLoadingMore = false
    private(set) var hasMore = true
    private(set) var errorMessage: String?
    private(set) var paginationError: String?
    private(set) var loadedPage = 0
    private(set) var entranceGeneration = 0

    @ObservationIgnored private var generation = UUID()
    private struct PageBatch {
        let rooms: [LiveRoom]
        let page: Int
        let hasMore: Bool
        let sourcePageSignatures: Set<Set<Int>>
    }

    @ObservationIgnored private var stagedRefresh: PageBatch?
    @ObservationIgnored private var sourcePageSignatures: Set<Set<Int>> = []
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
        reset()
    }

    func loadInitial() async {
        guard loadedPage == 0, !isLoading, !Task.isCancelled else { return }
        await refresh()
    }

    func refresh(staged: Bool = false) async {
        guard !Task.isCancelled else { return }
        let requestID = UUID()
        generation = requestID
        stagedRefresh = nil
        isLoading = true
        isLoadingMore = false
        errorMessage = nil
        paginationError = nil
        defer { if generation == requestID { isLoading = false } }

        do {
            guard let result = try await loadVisiblePage(
                startingAt: 1, excluding: [], signatures: [], requestID: requestID
            ) else { return }
            if staged {
                stagedRefresh = result
            } else {
                applyRefresh(result)
            }
        } catch {
            guard generation == requestID, !Task.isCancelled, !error.isCancellation else { return }
            errorMessage = error.loadFailureDescription
        }
    }

    /// Refresh keeps the old cards until their existing video-card exit effect
    /// finishes. An account change discards this pending snapshot.
    func commitStagedRefresh() {
        guard let result = stagedRefresh else { return }
        stagedRefresh = nil
        applyRefresh(result)
    }

    func discardStagedRefresh() {
        stagedRefresh = nil
    }

    func loadMoreIfNeeded(current room: LiveRoom) async {
        guard rooms.suffix(4).contains(where: { $0.id == room.id }), paginationError == nil else { return }
        await loadMore()
    }

    func loadMore() async {
        guard loadedPage > 0, hasMore, !isLoading, !isLoadingMore,
              stagedRefresh == nil, !Task.isCancelled else { return }
        let requestID = generation
        let nextPage = loadedPage + 1
        isLoadingMore = true
        paginationError = nil
        defer { if generation == requestID { isLoadingMore = false } }

        do {
            guard let result = try await loadVisiblePage(
                startingAt: nextPage, excluding: Set(rooms.map(\.id)),
                signatures: sourcePageSignatures, requestID: requestID,
                onSkippedPage: { page, signature in
                    // A retry can resume after pages that already returned successfully.
                    self.loadedPage = page
                    self.sourcePageSignatures.insert(signature)
                }
            ) else { return }
            rooms.append(contentsOf: result.rooms)
            loadedPage = result.page
            hasMore = result.hasMore
            sourcePageSignatures = result.sourcePageSignatures
        } catch {
            guard generation == requestID, !Task.isCancelled, !error.isCancellation else { return }
            paginationError = error.loadFailureDescription
        }
    }

    private func reset() {
        generation = UUID()
        stagedRefresh = nil
        sourcePageSignatures = []
        rooms = []
        loadedPage = 0
        hasMore = true
        isLoading = false
        isLoadingMore = false
        errorMessage = nil
        paginationError = nil
    }

    private func applyRefresh(_ result: PageBatch) {
        rooms = result.rooms
        loadedPage = result.page
        hasMore = result.hasMore
        sourcePageSignatures = result.sourcePageSignatures
        entranceGeneration += 1
    }

    /// A page can contain only previously seen rooms. An empty visible page is
    /// not the end; continue until a page adds a room, the server ends the list,
    /// or an actually empty/repeated source page proves there is no progress.
    private func loadVisiblePage(startingAt page: Int, excluding existing: Set<Int>,
                                 signatures: Set<Set<Int>>, requestID: UUID,
                                 onSkippedPage: ((Int, Set<Int>) -> Void)? = nil) async throws -> PageBatch? {
        var page = page
        var signatures = signatures
        while true {
            try Task.checkCancellation()
            let result = try await loader(page)
            guard generation == requestID, !Task.isCancelled else { return nil }
            let signature = Set((result.sourceRoomIDs ?? result.rooms.map(\.roomID)).filter { $0 > 0 })
            guard !signature.isEmpty, signatures.insert(signature).inserted else {
                return PageBatch(rooms: [], page: page, hasMore: false, sourcePageSignatures: signatures)
            }
            let additions = Self.unique(result.rooms).filter { !existing.contains($0.id) }
            if !additions.isEmpty || !result.hasMore {
                return PageBatch(rooms: additions, page: page, hasMore: result.hasMore,
                                 sourcePageSignatures: signatures)
            }
            onSkippedPage?(page, signature)
            page += 1
        }
    }

    private static func unique(_ rooms: [LiveRoom]) -> [LiveRoom] {
        var seen = Set<Int>()
        return rooms.filter { $0.roomID > 0 && seen.insert($0.id).inserted }
    }
}
