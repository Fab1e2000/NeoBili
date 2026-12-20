@testable import NeoBili
@testable import NeoBiliDomain
import Foundation
import XCTest

final class SearchPaginationTests: XCTestCase {
    @MainActor
    func testEmptyFirstPageAndDuplicateLaterPageAdvanceToNewResult() async throws {
        func item(_ id: String) throws -> SearchResultItem {
            try JSONDecoder().decode(SearchResultItem.self, from: Data("""
            {"bvid":"\(id)","title":"t","author":"a","pic":"","duration":"1:00","play":1}
            """.utf8))
        }
        let first = try item("BV1")
        let second = try item("BV2")
        var requested: [Int] = []
        let model = SearchViewModel(searchVideos: { _, page in
            requested.append(page)
            switch page {
            case 1: return SearchResultPage(result: [], numPages: 4)
            case 2: return SearchResultPage(result: [first], numPages: 4)
            case 3: return SearchResultPage(result: [first], numPages: 4)
            default: return SearchResultPage(result: [second], numPages: 4)
            }
        }, recordHistory: { _ in })
        model.submit(keyword: "test")
        for _ in 0..<100 where model.isLoading { await Task.yield() }
        XCTAssertEqual(model.results.map(\.bvid), ["BV1"])
        await model.loadMore()
        XCTAssertEqual(model.results.map(\.bvid), ["BV1", "BV2"])
        XCTAssertEqual(requested, [1, 2, 3, 4])
        XCTAssertFalse(model.hasMore)
    }
}
