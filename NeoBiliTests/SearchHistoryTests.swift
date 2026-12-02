@testable import NeoBiliDomain
import XCTest
@testable import NeoBili

@MainActor
final class SearchHistoryTests: XCTestCase {
    func testHistoryDeduplicatesMovesToFrontAndPersistsDeletion() {
        let suite = "SearchHistoryTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = SearchHistory(defaults: defaults)
        history.record(" Swift ")
        history.record("视频")
        history.record("swift")
        history.record(" \n ")
        XCTAssertEqual(history.keywords, ["swift", "视频"])
        XCTAssertEqual(SearchHistory(defaults: defaults).keywords, history.keywords)
        for index in 0..<40 { history.record("关键词\(index)") }
        XCTAssertEqual(history.keywords.count, 30)
        XCTAssertEqual(history.keywords.first, "关键词39")
        history.clear()
        XCTAssertTrue(SearchHistory(defaults: defaults).keywords.isEmpty)
    }
}

@MainActor
final class SearchViewModelTests: XCTestCase {
    private func item(_ id: String) -> SearchResultItem {
        SearchResultItem(bvid: id, title: id, author: "UP", pic: "", duration: "1:00", play: 0)
    }

    func testPaginationDeduplicatesAndResetAllowsSameIDsAgain() async throws {
        let model = SearchViewModel(searchVideos: { _, page in
            SearchResultPage(result: page == 1 ? [self.item("A"), self.item("A"), self.item("")]
                             : [self.item("A"), self.item("B"), self.item("B")], vVoucher: nil, numPages: 2)
        }, recordHistory: { _ in })
        model.submit(keyword: "first")
        try await waitUntil { !model.isLoading }
        XCTAssertEqual(model.results.map(\.bvid), ["A"])
        await model.loadMore()
        XCTAssertEqual(model.results.map(\.bvid), ["A", "B"])
        XCTAssertFalse(model.hasMore)
        model.submit(keyword: "second")
        try await waitUntil { !model.isLoading }
        XCTAssertEqual(model.results.map(\.bvid), ["A"])
        XCTAssertEqual(model.pageNumber, 1)
    }

    func testInitialSearchContinuesPastPageWithoutUsableVideos() async throws {
        var requestedPages: [Int] = []
        let model = SearchViewModel(searchVideos: { _, page in
            requestedPages.append(page)
            return SearchResultPage(result: [self.item(page == 1 ? "" : "A")], numPages: 3)
        }, recordHistory: { _ in })
        model.submit(keyword: "first")
        try await waitUntil { !model.isLoading }

        XCTAssertEqual(requestedPages, [1, 2])
        XCTAssertEqual(model.results.map(\.bvid), ["A"])
        XCTAssertEqual(model.pageNumber, 2)
        XCTAssertEqual(model.resultsGeneration, 1)
        XCTAssertTrue(model.hasMore)
    }

    func testInitialSearchRetryResumesAfterAnEmptyPage() async throws {
        var requestedPages: [Int] = []
        var recordedKeywords: [String] = []
        let model = SearchViewModel(searchVideos: { _, page in
            requestedPages.append(page)
            if page == 1 { return SearchResultPage(result: [], numPages: 2) }
            if requestedPages == [1, 2] { throw URLError(.timedOut) }
            return SearchResultPage(result: [self.item("A")], numPages: 2)
        }, recordHistory: { recordedKeywords.append($0) })
        model.submit(keyword: "first")
        try await waitUntil { !model.isLoading }
        XCTAssertEqual(model.errorMessage, URLError(.timedOut).loadFailureDescription)
        XCTAssertEqual(model.pageNumber, 1)
        XCTAssertEqual(model.resultsGeneration, 0)

        model.retryInitialSearch()
        try await waitUntil { !model.isLoading }
        XCTAssertEqual(requestedPages, [1, 2, 2])
        XCTAssertEqual(recordedKeywords, ["first"])
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.results.map(\.bvid), ["A"])
        XCTAssertEqual(model.resultsGeneration, 1)
        XCTAssertFalse(model.hasMore)
    }

    func testInitialEmptyPageScanStopsAtFirstAdvertisedLimit() async throws {
        var requestedPages: [Int] = []
        let model = SearchViewModel(searchVideos: { _, page in
            requestedPages.append(page)
            return SearchResultPage(result: [], numPages: page == 2 ? 3 : 2)
        }, recordHistory: { _ in })
        model.submit(keyword: "first")
        try await waitUntil { !model.isLoading }

        XCTAssertEqual(requestedPages, [1, 2])
        XCTAssertTrue(model.results.isEmpty)
        XCTAssertFalse(model.hasMore)
    }

    func testSearchPresentationReadsPersistedMinimumDurationWithoutWritingItBack() async throws {
        let suite = "SearchViewModelTests.duration.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let duration = VideoDurationFilterSettings(defaults: defaults)
        duration.minimumMinutes = 10

        let reopenedDefaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let filtering = VideoFilterDependencies(
            duration: VideoDurationFilterSettings(defaults: reopenedDefaults),
            metadata: PortraitVideoStore(defaults: reopenedDefaults, metadataLoader: { _ in
                XCTFail("Search results with known durations do not require metadata")
                return .init(dimension: nil, durationSeconds: nil)
            })
        )
        let savedPreferences = try XCTUnwrap(reopenedDefaults.persistentDomain(forName: suite)) as NSDictionary
        XCTAssertEqual(filtering.duration.minimumMinutes, 10)

        let samples = ["9:00", "9:59", "10:00", "11:00"].map { duration in
            SearchResultItem(bvid: duration, title: duration, author: "UP", pic: "", duration: duration, play: 0)
        }
        let model = SearchViewModel(searchVideos: { keyword, _ in
            SearchResultPage(result: keyword == "all" ? samples : Array(samples.prefix(1)))
        }, recordHistory: { _ in })
        let presentation = FilteredVideosMemo<SearchResultItem>()

        model.submit(keyword: "all")
        try await waitUntil { !model.isLoading }
        XCTAssertEqual(
            presentation.videos(model.results, revision: model.resultsRevision,
                                hidesPortraitVideos: false, filtering: filtering).map(\.bvid),
            ["10:00", "11:00"]
        )
        XCTAssertFalse(model.results.hasPendingVideoDimensions(false, filtering: filtering))
        XCTAssertEqual(model.results.map(\.bvid), samples.map(\.bvid))

        model.submit(keyword: "short")
        try await waitUntil { !model.isLoading }
        XCTAssertTrue(presentation.videos(model.results, revision: model.resultsRevision,
                                          hidesPortraitVideos: false, filtering: filtering).isEmpty)
        XCTAssertEqual(filtering.duration.minimumMinutes, 10)
        XCTAssertEqual(try XCTUnwrap(reopenedDefaults.persistentDomain(forName: suite)) as NSDictionary, savedPreferences)

        filtering.duration.minimumMinutes = 0
        XCTAssertEqual(
            presentation.videos(model.results, revision: model.resultsRevision,
                                hidesPortraitVideos: false, filtering: filtering).map(\.bvid),
            ["9:00"]
        )
    }

    func testResetInvalidatesUncancelledSuggestionResponse() async throws {
        var response: CheckedContinuation<[SearchSuggestion], Error>?
        let model = SearchViewModel(searchSuggestions: { _ in
            try await withCheckedThrowingContinuation { response = $0 }
        }, recordHistory: { _ in })
        model.query = "query"
        let loading = Task { await model.loadSuggestions() }
        try await waitUntil { response != nil }
        // Reset does not change the query: a term equality check alone accepts this stale response.
        model.reset()
        response?.resume(returning: [.init(value: "stale")])
        await loading.value
        XCTAssertTrue(model.suggestions.isEmpty)
    }

    func testSupersededSearchCannotReplaceNewerResults() async throws {
        var oldResponse: CheckedContinuation<SearchResultPage, Error>?
        let model = SearchViewModel(searchVideos: { keyword, page in
            if keyword == "old" {
                if page == 1 { return SearchResultPage(result: [], numPages: 2) }
                return try await withCheckedThrowingContinuation { oldResponse = $0 }
            }
            return SearchResultPage(result: [self.item("new")], vVoucher: nil)
        }, recordHistory: { _ in })
        model.submit(keyword: "old")
        try await waitUntil { oldResponse != nil }
        model.submit(keyword: "new")
        try await waitUntil { !model.isLoading }
        oldResponse?.resume(returning: SearchResultPage(result: [item("old")], vVoucher: nil))
        await Task.yield()
        XCTAssertEqual(model.results.map(\.bvid), ["new"])
        XCTAssertEqual(model.submittedKeyword, "new")
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw NSError(domain: "SearchViewModelTests.timeout", code: 1)
    }
}
