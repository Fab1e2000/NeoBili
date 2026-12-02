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
    private(set) var results: [SearchResultItem] = []
    /// 每次首批结果发布时递增，让相同关键词的重新搜索也能触发进入动画。
    private(set) var resultsGeneration = 0
    /// 结果列表每变一次加一，视图的过滤缓存据此重算。
    private(set) var resultsRevision = 0
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    /// 已经真正搜过的那个词。为空表示这一页还没搜过东西，页面停在提示状态。
    private(set) var submittedKeyword = ""

    @ObservationIgnored private let searchVideos: (String, Int) async throws -> SearchResultPage
    @ObservationIgnored private let searchSuggestions: (String) async throws -> [SearchSuggestion]
    @ObservationIgnored private let recordHistory: @MainActor (String) -> Void
    @ObservationIgnored private var knownResultIDs = Set<String>()
    @ObservationIgnored private var suggestionRequest = UUID()
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var initialPageLimit: Int?
    private(set) var pageNumber = 0
    private(set) var isLoadingMore = false
    private(set) var hasMore = false
    private(set) var loadMoreError: String?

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
        knownResultIDs.removeAll(keepingCapacity: true)
        initialPageLimit = nil
        pageNumber = 0
        isLoadingMore = false
        hasMore = false
        loadMoreError = nil
        submittedKeyword = ""
        results = []
        resultsRevision += 1
        suggestions = []
        errorMessage = nil
        isLoading = false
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
        isLoading = true
        errorMessage = nil
        let request = generation
        searchTask = Task {
            defer {
                if generation == request {
                    isLoading = false
                    searchTask = nil
                }
            }
            do {
                repeat {
                    try Task.checkCancellation()
                    let next = pageNumber + 1
                    let page = try await searchVideos(keyword, next)
                    guard !Task.isCancelled, generation == request else { return }
                    append(page, number: next)
                    guard results.isEmpty else { break }
                    // Without a visible row the footer cannot trigger pagination.
                    // Use the first advertised limit to bound this scan of empty pages.
                    if next == 1 { initialPageLimit = page.numPages }
                    if let initialPageLimit, next >= initialPageLimit { hasMore = false }
                } while hasMore
                resultsGeneration += 1
            } catch {
                guard !Task.isCancelled, generation == request else { return }
                errorMessage = error.loadFailureDescription
            }
        }
    }

    func loadMore() async {
        guard !isLoading, !isLoadingMore, errorMessage == nil, hasMore, !submittedKeyword.isEmpty else { return }
        let request = generation
        let keyword = submittedKeyword
        let next = pageNumber + 1
        isLoadingMore = true
        loadMoreError = nil
        defer { if generation == request { isLoadingMore = false } }
        do {
            let page = try await searchVideos(keyword, next)
            guard !Task.isCancelled, generation == request else { return }
            append(page, number: next)
        } catch {
            guard !Task.isCancelled, generation == request else { return }
            loadMoreError = error.loadFailureDescription
        }
    }

    private func append(_ page: SearchResultPage, number: Int) {
        // Keep the index across pages instead of rescanning the accumulated list.
        let incoming = (page.result ?? []).filter { !$0.bvid.isEmpty && knownResultIDs.insert($0.bvid).inserted }
        if !incoming.isEmpty {
            results.append(contentsOf: incoming)
            resultsRevision += 1
        }
        pageNumber = number
        // 有总页数时以接口为准；缺失时在空页或整页重复时停止。
        hasMore = page.numPages.map { number < $0 } ?? !incoming.isEmpty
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
