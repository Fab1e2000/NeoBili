import NeoBiliDomain
import Foundation
import Observation

/// 「全部关注」：按关注时间倒序分页读取自己关注的全部 UP 主。
@MainActor
@Observable
final class FollowingAllUpsModel {
    typealias Loader = @Sendable (Int, Int) async throws -> FollowingsPage
    private(set) var ups: [FollowedUp] = []
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    private(set) var hasMore = true
    private var page = 0
    private let mid: Int
    private let loader: Loader
    private var pageSignatures: Set<Set<Int>> = []
    @ObservationIgnored private var knownMIDs: Set<Int> = []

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
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            try Task.checkCancellation()
            let result = try await loader(mid, 1)
            try Task.checkCancellation()
            let signature = Set(result.ups.map(\.mid))
            var seen = Set<Int>()
            let fresh = result.ups.filter { seen.insert($0.mid).inserted }
            page = 1
            pageSignatures = signature.isEmpty ? [] : [signature]
            knownMIDs = seen
            ups = fresh
            hasMore = !signature.isEmpty && fresh.count < result.total
        } catch {
            guard !Task.isCancelled, !error.isCancellation else { return }
            errorMessage = error.loadFailureDescription
        }
    }

    func loadMoreIfNeeded(current up: FollowedUp, isLastVisible: Bool = false) async {
        guard (isLastVisible || up.mid == ups.last?.mid), errorMessage == nil, hasMore, !isLoading, !Task.isCancelled else { return }
        // A tail cell can disappear and reappear while the page is in flight.
        // Let the request finish even if SwiftUI cancels the cell's task.
        let task = Task {
            guard (isLastVisible || up.mid == ups.last?.mid), errorMessage == nil else { return }
            await loadMore()
        }
        await task.value
    }

    func loadMore() async {
        guard hasMore, !isLoading, !Task.isCancelled else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            // A shifting follow list can overlap page boundaries. Keep scanning
            // duplicate-only pages without requiring the unchanged last cell to reappear.
            while hasMore {
                try Task.checkCancellation()
                let result = try await loader(mid, page + 1)
                try Task.checkCancellation()
                page += 1
                let signature = Set(result.ups.map(\.mid))
                guard !signature.isEmpty, pageSignatures.insert(signature).inserted else {
                    hasMore = false
                    return
                }
                let additions = result.ups.filter { knownMIDs.insert($0.mid).inserted }
                ups.append(contentsOf: additions)
                hasMore = ups.count < result.total
                if !additions.isEmpty { return }
            }
        } catch {
            guard !Task.isCancelled, !error.isCancellation else { return }
            errorMessage = error.loadFailureDescription
        }
    }
}

