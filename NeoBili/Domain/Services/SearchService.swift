import Foundation

public struct SearchService: Sendable {
    public typealias HotSearchesOp = @Sendable () async throws -> [HotSearchItem]
    public typealias SearchVideosOp = @Sendable (String, Int) async throws -> SearchResultPage
    public typealias SearchSuggestionsOp = @Sendable (String) async throws -> [SearchSuggestion]

    public var hotSearches: HotSearchesOp
    public var searchVideosOperation: SearchVideosOp
    public var searchSuggestionsOperation: SearchSuggestionsOp

    public func searchVideos(keyword: String, page: Int) async throws -> SearchResultPage { try await searchVideosOperation(keyword, page) }
    public func searchSuggestions(term: String) async throws -> [SearchSuggestion] { try await searchSuggestionsOperation(term) }

    public init(
        hotSearches: @escaping HotSearchesOp = ServiceError.unconfiguredOp("Search.hotSearches"),
        searchVideosOperation: @escaping SearchVideosOp = ServiceError.unconfiguredOp("Search.searchVideos"),
        searchSuggestionsOperation: @escaping SearchSuggestionsOp = ServiceError.unconfiguredOp("Search.searchSuggestions")
    ) {
        self.hotSearches = hotSearches; self.searchVideosOperation = searchVideosOperation
        self.searchSuggestionsOperation = searchSuggestionsOperation
    }
}
