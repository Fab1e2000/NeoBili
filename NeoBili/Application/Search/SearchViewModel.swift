import NeoBiliDomain
import Foundation

@MainActor
@Observable
final class SearchViewModel {
    @ObservationIgnored private let services: ApplicationServices
    let history: SearchHistory
    var query: String = ""
    private(set) var hotSearches: [HotSearchItem] = []
    private(set) var isLoadingHotSearches = false
    private(set) var hotSearchError: String?

    func loadHotSearches() async {
        guard hotSearches.isEmpty, !isLoadingHotSearches else { return }
        isLoadingHotSearches = true
        hotSearchError = nil
        defer { isLoadingHotSearches = false }
        do {
            let payload = try await services.search.hotSearches()
            guard !Task.isCancelled else { return }
            var seen = Set<String>()
            hotSearches = payload.filter { !$0.keyword.isEmpty && seen.insert($0.keyword).inserted }
        } catch {
            if !Task.isCancelled { hotSearchError = error.loadFailureDescription }
        }
    }

    private(set) var suggestions: [SearchSuggestion] = []
    private let feed = PagedFeedState<SearchResultItem, Int>(initialCursor: 0)
    var results: [SearchResultItem] { feed.items }
    /// 每次首批结果发布时递增，让相同关键词的重新搜索也能触发进入动画。
    private(set) var resultsGeneration = 0
    /// 结果列表每变一次加一，视图的过滤缓存据此重算。
    private(set) var resultsRevision = 0
    var isLoading: Bool { searchTask != nil || feed.isLoading }
    var errorMessage: String? { feed.errorMessage }
    /// 已经真正搜过的那个词。为空表示这一页还没搜过东西，页面停在提示状态。
    private(set) var submittedKeyword = ""

    @ObservationIgnored private let searchVideos: (String, Int) async throws -> SearchResultPage
    @ObservationIgnored private let searchSuggestions: (String) async throws -> [SearchSuggestion]
    @ObservationIgnored private let recordHistory: @MainActor (String) -> Void
    @ObservationIgnored private var suggestionRequest = UUID()
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var initialPageLimit: Int?
    var pageNumber: Int { feed.cursor }
    var isLoadingMore: Bool { feed.isLoadingMore }
    var hasMore: Bool { feed.hasMore }
    var loadMoreError: String? { feed.paginationError }

    init(services: ApplicationServices = .live, searchVideos: ((String, Int) async throws -> SearchResultPage)? = nil,
         searchSuggestions: ((String) async throws -> [SearchSuggestion])? = nil,
         recordHistory: (@MainActor (String) -> Void)? = nil,
         history: SearchHistory = .shared) {
        self.history = history
        self.services = services
        self.searchVideos = searchVideos ?? { try await services.search.searchVideos(keyword: $0, page: $1) }
        self.searchSuggestions = searchSuggestions ?? { try await services.search.searchSuggestions(term: $0) }
        self.recordHistory = recordHistory ?? { history.record($0) }
    }

    var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 输入非空且不同于已提交关键词时，提供新的搜索建议。
    var isShowingSuggestions: Bool {
        !trimmedQuery.isEmpty && trimmedQuery != submittedKeyword
    }

    var hasSubmittedSearch: Bool {
        !submittedKeyword.isEmpty
    }

    /// 清除已提交结果和请求状态；输入框内容由调用方管理。
    func reset() {
        searchTask?.cancel()
        searchTask = nil
        generation = UUID()
        suggestionRequest = UUID()
        initialPageLimit = nil
        feed.reset(cursor: 0)
        submittedKeyword = ""
        resultsRevision += 1
        suggestions = []
    }

    /// 开始搜索。传 `keyword` 表示这是点了某个联想词，顺手把输入框也换成它。
    func submit(keyword: String? = nil) {
        if let keyword {
            query = keyword
        }
        let trimmed = trimmedQuery
        reset()
        guard !trimmed.isEmpty else { return }
        recordHistory(trimmed)
        submittedKeyword = trimmed
        loadInitialResults(keyword: trimmed)
    }

    func retryInitialSearch() {
        guard !isLoading, errorMessage != nil, !submittedKeyword.isEmpty else { return }
        loadInitialResults(keyword: submittedKeyword)
    }

    private func loadInitialResults(keyword: String) {
        let request = generation
        searchTask = Task { [weak self] in
            guard let self else { return }
            let success = await feed.loadFirstPage(initialCursor: 0, staged: false, skipInitialEmptyPages: true,
                isCurrent: { [weak self] in self?.generation == request }) { [weak self, searchVideos] cursor, _ in
                let next = cursor + 1
                let page = try await searchVideos(keyword, next)
                if next == 1, self?.generation == request { self?.initialPageLimit = page.numPages }
                let limit = self?.initialPageLimit
                let items = (page.result ?? []).filter { !$0.bvid.isEmpty }
                let more = (page.numPages.map { next < $0 } ?? !items.isEmpty)
                    && (limit.map { next < $0 } ?? true)
                return .init(items: items, nextCursor: next, hasMore: more)
            }
            guard generation == request else { return }
            if success {
                resultsGeneration += 1
                resultsRevision += 1
            }
            searchTask = nil
        }
    }

    func loadMore() async {
        guard !isLoading, errorMessage == nil, !submittedKeyword.isEmpty else { return }
        let request = generation
        let keyword = submittedKeyword
        let oldCount = results.count
        let limit = initialPageLimit
        await feed.loadMore(isCurrent: { [weak self] in self?.generation == request }) { [searchVideos] cursor, _ in
            let next = cursor + 1
            let page = try await searchVideos(keyword, next)
            let items = (page.result ?? []).filter { !$0.bvid.isEmpty }
            let more = (page.numPages.map { next < $0 } ?? !items.isEmpty)
                && (limit.map { next < $0 } ?? true)
            return .init(items: items, nextCursor: next, hasMore: more)
        }
        if generation == request, results.count != oldCount { resultsRevision += 1 }
    }

    /// 取当前输入的联想词。
    ///
    /// 由视图的 `.task(id:)` 驱动：输入变化时上一次的任务会被取消，所以这里
    /// 先睡一小会儿就等于防抖——用户还在连着打字时不会发出请求。
    /// 新输入立即移除旧候选；失败时仍可直接提交当前词。
    func loadSuggestions() async {
        let term = trimmedQuery
        let request = UUID()
        suggestionRequest = request
        suggestions = []
        guard isShowingSuggestions else {
            return
        }

        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }

        do {
            let list = try await searchSuggestions(term)
            guard !Task.isCancelled, suggestionRequest == request,
                  term == trimmedQuery, isShowingSuggestions else { return }
            suggestions = list
        } catch {
            // 静默失败：搜索本身仍然可用。
        }
    }
}
