@testable import NeoBiliDomain
import SwiftUI
import XCTest
@testable import NeoBili

@MainActor
final class WatchLaterRefreshTests: XCTestCase {
    private func item(_ id: Int) throws -> WatchLaterItem {
        try JSONDecoder().decode(WatchLaterItem.self, from: Data("""
        {"aid":\(id),"bvid":"BVfixture\(id)","cid":\(id),"title":"稍后再看测试视频 \(id)","duration":120,"owner":{"mid":1,"name":"测试作者"}}
        """.utf8))
    }

    func testStagedRefreshKeepsOldListUntilCommitThenShowsNewVideoFirst() async throws {
        let session = UUID(); let old = try [item(1), item(2)], added = try [item(3), item(1), item(2)]
        var serverItems = old
        let model = WatchLaterModel(client: .init(load: { _, _, _ in .init(items: serverItems) },
                                                  remove: { _, _ in }, session: { session }))
        await model.load()
        XCTAssertEqual(model.items.map(\.id), [1, 2])
        let generation = model.entranceGeneration

        serverItems = added
        let staged = await model.stageRefresh()
        XCTAssertTrue(staged)
        XCTAssertEqual(model.items.map(\.id), [1, 2], "the old list stays until the fade-out ends")
        model.commitStagedRefresh()
        XCTAssertEqual(model.items.map(\.id), [3, 1, 2])
        XCTAssertGreaterThan(model.entranceGeneration, generation, "cards re-time their entrance after a refresh")
    }

    func testFailedStagedRefreshKeepsListAndRetriesFromFirstPage() async throws {
        let session = UUID(); let old = try [item(1), item(2)]
        let fresh = try item(3)
        var loads = 0
        let model = WatchLaterModel(client: .init(load: { nextKey, splitKey, _ in
            XCTAssertEqual(nextKey, "")
            XCTAssertEqual(splitKey, "")
            loads += 1
            if loads == 2 { throw URLError(.notConnectedToInternet) }
            if loads == 1 {
                return .init(items: old, nextKey: "next", splitKey: "split", hasMore: true)
            }
            return .init(items: [fresh])
        }, remove: { _, _ in }, session: { session }))
        await model.load()
        let staged = await model.stageRefresh()
        XCTAssertFalse(staged)
        model.commitStagedRefresh()
        XCTAssertEqual(model.items.map(\.id), [1, 2])
        XCTAssertNotNil(model.errorMessage)
        XCTAssertTrue(model.failedRefresh)

        await model.load()
        XCTAssertEqual(loads, 3)
        XCTAssertEqual(model.items.map(\.id), [3])
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.failedRefresh)
    }

    func testRemovalInvalidatesTheStagedRefresh() async throws {
        let session = UUID(); let items = try [item(1), item(2), item(3)]
        let model = WatchLaterModel(client: .init(load: { _, _, _ in .init(items: items) },
                                                  remove: { _, _ in }, session: { session }))
        await model.load()
        let staged = await model.stageRefresh()
        XCTAssertTrue(staged)
        let failure = await model.remove(ids: [1], confirm: { true })
        XCTAssertNil(failure)
        XCTAssertEqual(model.items.map(\.id), [2, 3])
        model.commitStagedRefresh()
        XCTAssertEqual(model.items.map(\.id), [2, 3], "a snapshot taken before the removal must not bring the item back")
    }

    func testControllerCommitsOnlyAfterSuccessfulFetchAndAlwaysRestoresOpacity() async {
        let controller = ListRefreshController()
        defer { controller.reset() }

        for succeeds in [true, false] {
            var events: [String] = []
            let finished = expectation(description: "refresh finished after fetch returned \(succeeds)")
            controller.start(
                hasContent: true, animatesExit: false, source: .watchLater,
                fetch: {
                    events.append("fetch")
                    return succeeds
                },
                commit: { events.append("commit") },
                discard: {
                    events.append("discard")
                    finished.fulfill()
                }
            )
            await fulfillment(of: [finished], timeout: 2)
            XCTAssertEqual(events, succeeds ? ["fetch", "commit", "discard"] : ["fetch", "discard"])
            XCTAssertFalse(controller.isRefreshing)
            XCTAssertEqual(controller.contentOpacity, 1)
        }
    }

    func testControllerResetCancelsInFlightRefresh() async {
        let controller = ListRefreshController()
        let response = AsyncStream<Bool>.makeStream()
        defer {
            controller.reset()
            response.continuation.finish()
        }
        let started = expectation(description: "refresh request started")
        let cancelled = expectation(description: "refresh request observed cancellation")
        controller.start(
            hasContent: true, animatesExit: false, source: .watchLater,
            fetch: {
                var iterator = response.stream.makeAsyncIterator()
                started.fulfill()
                _ = await iterator.next()
                XCTAssertTrue(Task.isCancelled)
                cancelled.fulfill()
                return true
            },
            commit: { XCTFail("A reset refresh must not commit") },
            discard: {}
        )
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(controller.isRefreshing)
        controller.reset()
        await fulfillment(of: [cancelled], timeout: 2)
        XCTAssertFalse(controller.isRefreshing)
    }

    func testControllerCoalescesStartsBeforeTheFetchRuns() async {
        let controller = ListRefreshController()
        defer { controller.reset() }
        let finished = expectation(description: "first refresh finished")
        var events: [String] = []

        controller.start(
            hasContent: true, animatesExit: false, source: .watchLater,
            fetch: {
                events.append("fetch")
                return true
            },
            commit: { events.append("commit") },
            discard: { finished.fulfill() }
        )
        XCTAssertTrue(controller.isRefreshing)
        controller.start(
            hasContent: true, animatesExit: false, source: .watchLater,
            fetch: {
                XCTFail("Repeated start must not fetch")
                return false
            },
            commit: { XCTFail("Repeated start must not commit") },
            discard: { XCTFail("Repeated start must not discard") }
        )

        await fulfillment(of: [finished], timeout: 2)
        XCTAssertEqual(events, ["fetch", "commit"])
        XCTAssertFalse(controller.isRefreshing)
    }

    func testControllerResetBeforeTheFetchRunsAllowsAReplacement() async {
        let controller = ListRefreshController()
        defer { controller.reset() }
        let finished = expectation(description: "replacement refresh finished")
        var commits = 0

        controller.start(
            hasContent: true, animatesExit: false, source: .watchLater,
            fetch: {
                XCTFail("Reset before start must not fetch")
                return false
            },
            commit: { XCTFail("Reset refresh must not commit") },
            discard: { XCTFail("Reset refresh must not discard again") }
        )
        controller.reset()
        XCTAssertFalse(controller.isRefreshing)

        controller.start(
            hasContent: true, animatesExit: false, source: .watchLater,
            fetch: { true },
            commit: { commits += 1 },
            discard: { finished.fulfill() }
        )

        await fulfillment(of: [finished], timeout: 2)
        XCTAssertEqual(commits, 1)
        XCTAssertFalse(controller.isRefreshing)
    }
}
