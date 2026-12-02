@testable import NeoBiliDomain
import XCTest
@testable import NeoBili

@MainActor
final class DynamicFeedPerformanceTests: XCTestCase {
    func testPaginationUsesIdentityAndOnlyLoadsNearTail() async throws {
        let first = try page(ids: (0..<100).map(String.init))
        var calls = 0
        let model = DynamicFeedModel(source: .following, likeStore: VideoLikeStore()) { _, _, _ in
            calls += 1
            return first
        }
        await model.loadInitial()
        await model.loadMoreIfNeeded(current: first.entries[0])
        XCTAssertEqual(calls, 1)
        // 同一动态的其他字段变化不应影响分页边界判断。
        let changed = try page(ids: ["96"], text: "updated").entries[0]
        await model.loadMoreIfNeeded(current: changed)
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(model.entries.count, 100)
    }

    func testFilteredTailCanRequestNextPageAndDeduplicatesIncomingPage() async throws {
        let first = try page(ids: (0..<10).map(String.init))
        let next = try page(ids: ["9", "10", "10", "11"])
        var calls = 0
        let model = DynamicFeedModel(source: .following, likeStore: VideoLikeStore()) { _, _, _ in
            calls += 1
            return calls == 1 ? first : next
        }
        await model.loadInitial()
        // 后九条被用户的筛选条件隐藏，真实可见尾行仍应能触发续页。
        await model.loadMoreIfNeeded(current: first.entries[0], lastVisibleID: "0")
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(model.entries.map(\.id), (0..<12).map(String.init))
    }

    func testPaginationContinuesAcrossPagesWithoutNewEntries() async throws {
        let first = try page(ids: ["first"], offset: "first")
        let duplicate = try page(ids: ["first"], offset: "duplicate")
        let unsupported = try page(ids: ["forwarded"], offset: "unsupported", type: "DYNAMIC_TYPE_FORWARD")
        let last = try page(ids: ["next"], offset: "", hasMore: false)
        let pages = [first, duplicate, unsupported, last]
        var requestedPages: [Int] = []
        var requestedOffsets: [String?] = []
        let model = DynamicFeedModel(source: .following, likeStore: VideoLikeStore()) { _, number, offset in
            requestedPages.append(number)
            requestedOffsets.append(offset)
            guard pages.indices.contains(number - 1) else { throw URLError(.badServerResponse) }
            return pages[number - 1]
        }

        await model.loadInitial()
        await model.loadMoreIfNeeded(current: try XCTUnwrap(first.entries.first))

        XCTAssertEqual(requestedPages, [1, 2, 3, 4])
        XCTAssertEqual(requestedOffsets, [nil, "first", "duplicate", "unsupported"])
        XCTAssertEqual(model.entries.map(\.id), ["first", "next"])
        XCTAssertFalse(model.isLoadingMore)
    }

    func testPaginationStopsAtCursorCycleAfterKeepingNewEntries() async throws {
        let pages = [try page(ids: ["a"], offset: "a"),
                     try page(ids: ["b"], offset: "b"),
                     try page(ids: ["c"], offset: "a")]
        var requestedPages: [Int] = []
        let model = DynamicFeedModel(source: .space(hostMid: 1), likeStore: VideoLikeStore()) { _, number, _ in
            requestedPages.append(number)
            guard pages.indices.contains(number - 1) else { throw URLError(.badServerResponse) }
            return pages[number - 1]
        }

        await model.loadInitial()
        await model.loadReplacementPage()
        await model.loadReplacementPage()
        await model.loadReplacementPage()

        XCTAssertEqual(requestedPages, [1, 2, 3])
        XCTAssertEqual(model.entries.map(\.id), ["a", "b", "c"])
    }

    func testPaginationFailureRetriesFromTheLastSuccessfullyAdvancedOffset() async throws {
        let first = try page(ids: ["first"], offset: "first")
        let duplicate = try page(ids: ["first"], offset: "duplicate")
        let last = try page(ids: ["next"], offset: "", hasMore: false)
        var requestedPages: [Int] = []
        var requestedOffsets: [String?] = []
        let model = DynamicFeedModel(source: .following, likeStore: VideoLikeStore()) { _, number, offset in
            requestedPages.append(number)
            requestedOffsets.append(offset)
            switch requestedPages.count {
            case 1: return first
            case 2: return duplicate
            case 3: throw URLError(.notConnectedToInternet)
            default: return last
            }
        }

        await model.loadInitial()
        await model.loadReplacementPage()
        XCTAssertEqual(model.entries.map(\.id), ["first"])
        XCTAssertFalse(model.isLoadingMore)
        await model.loadReplacementPage()

        XCTAssertEqual(requestedPages, [1, 2, 3, 3])
        XCTAssertEqual(requestedOffsets, [nil, "first", "duplicate", "duplicate"])
        XCTAssertEqual(model.entries.map(\.id), ["first", "next"])
    }

    func testRefreshDropsOldIdentityIndexAndAllowsOldIDsInNewPages() async throws {
        let first = try page(ids: ["old"])
        let refreshed = try page(ids: ["new"])
        var calls = 0
        let model = DynamicFeedModel(source: .following, likeStore: VideoLikeStore()) { _, _, _ in
            calls += 1
            return calls == 2 ? refreshed : first
        }
        await model.loadInitial()
        await model.refresh()
        await model.loadMoreIfNeeded(current: first.entries[0], lastVisibleID: "old")
        XCTAssertEqual(calls, 2, "已移除的行不能触发分页")
        await model.loadMoreIfNeeded(current: refreshed.entries[0])
        XCTAssertEqual(model.entries.map(\.id), ["new", "old"])
    }

    func testLeavingViewportDoesNotDiscardInFlightPage() async throws {
        let first = try page(ids: ["first"])
        let next = try page(ids: ["next"])
        var pending: CheckedContinuation<DynamicFeedPage, Never>?
        var calls = 0
        let model = DynamicFeedModel(source: .following, likeStore: VideoLikeStore()) { _, _, _ in
            calls += 1
            if calls == 1 { return first }
            return await withCheckedContinuation { pending = $0 }
        }
        await model.loadInitial()
        let visibleRow = Task { await model.loadMoreIfNeeded(current: first.entries[0]) }
        for _ in 0..<10_000 {
            if pending != nil { break }
            await Task.yield()
        }
        let continuation = try XCTUnwrap(pending)
        visibleRow.cancel()
        continuation.resume(returning: next)
        await visibleRow.value
        XCTAssertEqual(model.entries.map(\.id), ["first", "next"])
        XCTAssertFalse(model.isLoadingMore)
    }

    func testDiscardingStagedRefreshInvalidatesALateResponseAndKeepsPaginationOpen() async throws {
        let first = try page(ids: ["old"]), late = try page(ids: ["late"])
        var calls = 0
        let model = DynamicFeedModel(source: .following, likeStore: VideoLikeStore()) { _, _, _ in
            calls += 1
            if calls == 1 { return first }
            try await Task.sleep(for: .milliseconds(300))
            return late
        }
        await model.loadInitial()
        let stagingID = UUID()
        let refresh = Task { await model.refresh(staged: true, stagingID: stagingID) }
        try await Task.sleep(for: .milliseconds(60))
        model.discardStagedRefresh()
        await refresh.value
        XCTAssertFalse(model.hasStagedRefresh(id: stagingID), "a response that arrives after the discard is dropped")
        XCTAssertFalse(model.isLoading)
        await model.loadMoreIfNeeded(current: first.entries[0])
        XCTAssertEqual(calls, 3, "a stale staged page must not block pagination")
    }

    func testDiscardWithoutARefreshLeavesAnInFlightPaginationRequestAlone() async throws {
        let first = try page(ids: ["a"]), second = try page(ids: ["b"])
        var calls = 0
        let model = DynamicFeedModel(source: .following, likeStore: VideoLikeStore()) { _, _, _ in
            calls += 1
            if calls == 1 { return first }
            try await Task.sleep(for: .milliseconds(200))
            return second
        }
        await model.loadInitial()
        let paging = Task { await model.loadMoreIfNeeded(current: first.entries[0]) }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(model.isLoadingMore)
        model.discardStagedRefresh()
        await paging.value
        XCTAssertFalse(model.isLoadingMore, "leaving the page must not strand the pagination flag")
        XCTAssertEqual(model.entries.map(\.id), ["a", "b"], "the in-flight page still lands")
    }

    func testDiscardingARefreshResetsTheLoadingFlagsItInvalidated() async throws {
        let first = try page(ids: ["a"]), late = try page(ids: ["late"])
        var calls = 0
        let model = DynamicFeedModel(source: .following, likeStore: VideoLikeStore()) { _, _, _ in
            calls += 1
            if calls == 1 { return first }
            try await Task.sleep(for: .milliseconds(200))
            return late
        }
        await model.loadInitial()
        let paging = Task { await model.loadMoreIfNeeded(current: first.entries[0]) }
        try await Task.sleep(for: .milliseconds(30))
        let refresh = Task { await model.refresh(staged: true, stagingID: UUID()) }
        try await Task.sleep(for: .milliseconds(30))
        model.discardStagedRefresh()
        XCTAssertFalse(model.isLoading)
        XCTAssertFalse(model.isLoadingMore, "an invalidated pagination request cannot clear its own flag")
        await paging.value
        await refresh.value
        XCTAssertFalse(model.isLoadingMore)
        XCTAssertFalse(model.isLoading)
    }

    private func page(ids: [String], text: String = "test", offset: String = "cursor",
                      hasMore: Bool = true, type: String = "DYNAMIC_TYPE_WORD") throws -> DynamicFeedPage {
        let items: [[String: Any]] = ids.map {
            ["id_str": $0, "type": type,
             "modules": ["module_dynamic": ["desc": ["text": text]]]]
        }
        let data = try JSONSerialization.data(withJSONObject: ["has_more": hasMore, "offset": offset, "items": items])
        return try JSONDecoder().decode(DynamicFeedPage.self, from: data)
    }
}
