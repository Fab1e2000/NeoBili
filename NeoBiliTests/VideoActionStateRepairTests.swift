@testable import NeoBiliDomain
import XCTest
import Observation
import Synchronization
@testable import NeoBili

@MainActor
final class VideoActionStateRepairTests: XCTestCase {
    func testDanmakuUsesInjectedDetailServiceAndPlaybackSnapshot() async throws {
        let captured = Mutex<[(Int, String, String, TimeInterval, Int)]>([])
        let sessionID = UUID()
        var services = ApplicationServices(session: SessionService(currentID: { sessionID }, homeAccount: { HomeFeedAccount(accountID: nil, hasAppCredential: false) }))
        services.comment.shootDanmakuOperation = { cid, bvid, text, progress, mode in
            captured.withLock { $0.append((cid, bvid, text, progress, mode)) }
            return 1
        }
        let model = VideoDetailViewModel(bvid: "BV-fixture", likeStore: VideoLikeStore(), services: services)
        try await model.sendDanmaku("fixture message", cid: 42, progress: 12.5, mode: 1)
        let request = try XCTUnwrap(captured.withLock { $0.first })
        XCTAssertEqual(request.0, 42)
        XCTAssertEqual(request.1, "BV-fixture")
        XCTAssertEqual(request.2, "fixture message")
        XCTAssertEqual(request.3, 12.5)
        XCTAssertEqual(request.4, 1)
    }

    func testRemovingOneOfTwoFoldersKeepsFavoriteAndCount() async throws {
        let calls = ActionCalls()
        let model = try await model(favorited: true, calls: calls)
        await model.updateFavorites(add: [], remove: [1], willBeFavorited: true, isLoggedIn: true)
        XCTAssertEqual(model.relation?.isFavorited, true)
        XCTAssertEqual(model.favoriteCount, 5)
        XCTAssertEqual(model.actionMessage, String(localized: "已收藏"))
        let request = await calls.favoriteRequests.first
        XCTAssertEqual(request?.add, [])
        XCTAssertEqual(request?.remove, [1])
        XCTAssertNotNil(request?.session)
    }

    func testRemovingLastFolderClearsFavoriteOnce() async throws {
        let model = try await model(favorited: true)
        await model.updateFavorites(add: [], remove: [1, 2], willBeFavorited: false, isLoggedIn: true)
        XCTAssertEqual(model.relation?.isFavorited, false)
        XCTAssertEqual(model.favoriteCount, 4)
        XCTAssertEqual(model.actionMessage, String(localized: "已取消收藏"))
    }

    func testAddingMultipleFoldersCountsVideoOnce() async throws {
        let model = try await model(favorited: false)
        await model.updateFavorites(add: [1, 2], remove: [], willBeFavorited: true, isLoggedIn: true)
        XCTAssertEqual(model.relation?.isFavorited, true)
        XCTAssertEqual(model.favoriteCount, 6)
    }

    func testFavoriteFailureRestoresPreviousRelationshipAndCount() async throws {
        let calls = ActionCalls(fails: true)
        let model = try await model(favorited: true, calls: calls)
        await model.updateFavorites(add: [], remove: [1], willBeFavorited: false, isLoggedIn: true)
        XCTAssertEqual(model.relation?.isFavorited, true)
        XCTAssertEqual(model.favoriteCount, 5)
        XCTAssertNotNil(model.actionMessage)
    }

    func testFavoritePendingWriteBlocksOtherActionsAndReleasesAfterCompletion() async throws {
        let calls = ActionCalls(holdFavorite: true)
        let model = try await model(favorited: true, calls: calls)
        let write = Task {
            await model.updateFavorites(add: [], remove: [1], willBeFavorited: true, isLoggedIn: true)
        }
        for _ in 0..<1000 {
            if await calls.isWaiting { break }
            await Task.yield()
        }
        let waiting = await calls.isWaiting
        XCTAssertTrue(waiting)
        await model.updateFavorites(add: [], remove: [2], willBeFavorited: false, isLoggedIn: true)
        await model.tripleAction(isLoggedIn: true)
        let favorites = await calls.favoriteRequests
        let triples = await calls.tripleRequests
        XCTAssertEqual(favorites.count, 1)
        XCTAssertEqual(triples, 0)
        await calls.releaseFavorite()
        await write.value
        await model.tripleAction(isLoggedIn: true)
        let completedTriples = await calls.tripleRequests
        XCTAssertEqual(completedTriples, 1)
    }

    func testTripleSuccessfulLikeClearsDislikeEvenWithPartialSuccess() async throws {
        let calls = ActionCalls(result: TripleResult(like: true, coin: false, fav: true, multiply: 0))
        let model = try await model(disliked: true, calls: calls)
        await model.tripleAction(isLoggedIn: true)
        XCTAssertTrue(model.displayedIsLiked)
        XCTAssertEqual(model.relation?.isDisliked, false)
        XCTAssertEqual(model.relation?.isCoined, false)
        XCTAssertEqual(model.relation?.isFavorited, true)
        XCTAssertEqual(model.likeCount, 11)
    }

    func testTripleFailedLikeKeepsDislikeWhileApplyingOtherSuccesses() async throws {
        let calls = ActionCalls(result: TripleResult(like: false, coin: true, fav: true, multiply: 1))
        let model = try await model(disliked: true, calls: calls)
        await model.tripleAction(isLoggedIn: true)
        XCTAssertFalse(model.displayedIsLiked)
        XCTAssertEqual(model.relation?.isDisliked, true)
        XCTAssertEqual(model.relation?.isCoined, true)
        XCTAssertEqual(model.relation?.isFavorited, true)
        XCTAssertEqual(model.likeCount, 10)
    }

    func testTripleRequestFailurePreservesRelationshipAndCounts() async throws {
        let model = try await model(disliked: true, calls: ActionCalls(fails: true))
        await model.tripleAction(isLoggedIn: true)
        XCTAssertFalse(model.displayedIsLiked)
        XCTAssertEqual(model.relation?.isDisliked, true)
        XCTAssertEqual(model.relation?.isCoined, false)
        XCTAssertEqual(model.likeCount, 10)
        XCTAssertEqual(model.favoriteCount, 5)
        XCTAssertNotNil(model.actionMessage)
    }

    func testLateUnfavoriteSuccessCannotShowMessageAfterAccountChange() async throws {
        let current = Mutex(UUID())
        let gate = DetailActionGate()
        let started = expectation(description: "unfavorite started")
        let model = try await model(favorited: true) { services in
            services.session.currentID = { current.withLock { $0 } }
            services.library.unfavoriteEverywhereOperation = { _ in await gate.wait(started: started) }
        }
        let action = Task { await model.unfavoriteEverywhere(isLoggedIn: true) }
        await fulfillment(of: [started], timeout: 2)
        current.withLock { $0 = UUID() }
        await gate.release()
        await action.value
        XCTAssertNil(model.actionMessage)
    }

    func testFastOwnerCardPublishesWhileTagsAreSuspended() async throws {
        let gate = DetailActionGate()
        let tagsStarted = expectation(description: "Tags request suspended")
        let cardPublished = expectation(description: "Owner card published independently")
        let model = try await model { services in
            services.video.videoTagsOperation = { _ in
                await gate.wait(started: tagsStarted)
                return [VideoTag(tagId: 1, tagName: "fixture")]
            }
            services.video.memberCardOperation = { _ in MemberCard(follower: 42, archiveCount: 1) }
        }
        withObservationTracking { _ = model.ownerCard } onChange: { cardPublished.fulfill() }
        let extras = Task { await model.loadExtras() }
        await fulfillment(of: [tagsStarted, cardPublished], timeout: 2)
        XCTAssertEqual(model.ownerCard?.follower, 42)
        XCTAssertTrue(model.tags.isEmpty)
        await gate.release()
        await extras.value
        XCTAssertEqual(model.tags.first?.tagId, 1)
    }

    func testEntryAidStartsTagsAndRelationBeforeDetailAndEachLoadsOnce() async throws {
        let tags = Mutex<[Int]>([])
        let model = try await model(entryAid: 9, loadsDetail: false) { services in
            services.video.videoTagsOperation = { aid in
                tags.withLock { $0.append(aid) }
                return [VideoTag(tagId: 1, tagName: "fixture")]
            }
        }
        await model.loadEntryExtras()
        XCTAssertNil(model.detail)
        XCTAssertNotNil(model.relation)
        XCTAssertEqual(model.tags.first?.tagId, 1)
        await model.load()
        await model.loadExtras()
        XCTAssertEqual(tags.withLock { $0 }, [9])
    }

    func testCancelledExtrasDoNotPublishLateResponses() async throws {
        let gate = DetailActionGate()
        let cardGate = DetailActionGate()
        let started = expectation(description: "tags started")
        let cardStarted = expectation(description: "card started")
        let model = try await model { services in
            services.video.videoTagsOperation = { _ in
                await gate.wait(started: started)
                return [VideoTag(tagId: 1, tagName: "late")]
            }
            services.video.memberCardOperation = { _ in
                await cardGate.wait(started: cardStarted)
                return MemberCard(follower: 42, archiveCount: 1)
            }
        }
        let extras = Task { await model.loadExtras() }
        await fulfillment(of: [started, cardStarted], timeout: 2)
        extras.cancel()
        await gate.release()
        await cardGate.release()
        await extras.value
        XCTAssertTrue(model.tags.isEmpty)
        XCTAssertNil(model.ownerCard)
    }

    private func model(favorited: Bool = false, disliked: Bool = false, entryAid: Int = 0, loadsDetail: Bool = true,
                       calls: ActionCalls = ActionCalls(), configure: (inout ApplicationServices) -> Void = { _ in }) async throws -> VideoDetailViewModel {
        let generation = UUID()
        var services = ApplicationServices(session: SessionService(currentID: { generation },
            homeAccount: { HomeFeedAccount(accountID: 42, hasAppCredential: true) }))
        services.video.updateFavoritesOperation = { _, add, remove, session in
            try await calls.updateFavorites(add: add, remove: remove, session: session)
        }
        services.video.tripleActionOperation = { _, _, _ in try await calls.triple() }
        configure(&services)
        let detail = try JSONDecoder().decode(VideoDetail.self, from: Data(#"""
        {"bvid":"BVTest","aid":9,"cid":1,"title":"test","desc":"","pic":"","duration":60,
        "pubdate":1,"owner":{"mid":42,"name":"test","face":""},
        "stat":{"view":1,"danmaku":0,"like":10,"favorite":5,"coin":0,"share":0,"reply":0},"pages":[]}
        """#.utf8))
        let relation = VideoRelation(attention: false, favorite: favorited, like: false, dislike: disliked, coin: 0)
        let model = VideoDetailViewModel(bvid: detail.bvid, aid: entryAid, likeStore: VideoLikeStore(), services: services,
            fetchDetail: { _ in detail }, fetchRelation: { _, _ in relation })
        if loadsDetail { await model.load() }
        return model
    }
}

private actor ActionCalls {
    struct FavoriteRequest: Sendable {
        let add: [Int]
        let remove: [Int]
        let session: UUID?
    }
    private(set) var favoriteRequests: [FavoriteRequest] = []
    private(set) var tripleRequests = 0
    private let fails: Bool
    private let result: TripleResult
    private let holdFavorite: Bool
    private var continuation: CheckedContinuation<Void, Never>?
    var isWaiting: Bool { continuation != nil }

    init(fails: Bool = false, result: TripleResult = TripleResult(like: true, coin: true, fav: true, multiply: 1),
         holdFavorite: Bool = false) {
        self.fails = fails
        self.result = result
        self.holdFavorite = holdFavorite
    }

    func updateFavorites(add: [Int], remove: [Int], session: UUID?) async throws {
        favoriteRequests.append(FavoriteRequest(add: add, remove: remove, session: session))
        if holdFavorite { await withCheckedContinuation { continuation = $0 } }
        if fails { throw URLError(.timedOut) }
    }

    func releaseFavorite() {
        continuation?.resume()
        continuation = nil
    }

    func triple() throws -> TripleResult {
        tripleRequests += 1
        if fails { throw URLError(.timedOut) }
        return result
    }
}

private actor DetailActionGate {
    private var continuation: CheckedContinuation<Void, Never>?
    func wait(started: XCTestExpectation) async {
        await withCheckedContinuation { continuation = $0; started.fulfill() }
    }
    func release() { continuation?.resume(); continuation = nil }
}
