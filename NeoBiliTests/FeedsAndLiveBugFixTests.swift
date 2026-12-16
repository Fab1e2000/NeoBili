import Foundation
import Synchronization
import XCTest
@testable import NeoBili
@testable import NeoBiliData
@testable import NeoBiliDomain

@MainActor
final class FeedsAndLiveBugFixTests: XCTestCase {
    private struct StubItem: Identifiable, Equatable, Sendable {
        let id: String
    }

    // MARK: - 1. 空间分页非结构化加载与重置取消

    func testSpacePaginationLoadMoreSurvivesCallerTaskCancellation() async throws {
        let pagination = SpacePagination<StubItem>()
        await pagination.reload { _, _ in
            .init(items: [.init(id: "p1-1")], rawItemCount: 1, number: 1, hasMore: true)
        }
        XCTAssertEqual(pagination.items.map(\.id), ["p1-1"])
        XCTAssertTrue(pagination.hasMore)

        var fetchContinuation: CheckedContinuation<SpacePagination<StubItem>.Page, Error>?
        var fetchStartedContinuation: CheckedContinuation<Void, Never>?

        let callerTask = Task {
            await pagination.loadMore { page, _ in
                XCTAssertEqual(page, 2)
                return try await withCheckedThrowingContinuation { continuation in
                    fetchContinuation = continuation
                    fetchStartedContinuation?.resume()
                    fetchStartedContinuation = nil
                }
            }
        }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if fetchContinuation != nil {
                continuation.resume()
            } else {
                fetchStartedContinuation = continuation
            }
        }

        XCTAssertTrue(pagination.isLoadingMore)
        // 模拟尾行滑出视口后 SwiftUI 取消行内 `.task`。
        callerTask.cancel()
        await Task.yield()

        fetchContinuation?.resume(returning: .init(items: [.init(id: "p2-1")], rawItemCount: 1, number: 2, hasMore: false))
        await callerTask.value

        XCTAssertEqual(pagination.items.map(\.id), ["p1-1", "p2-1"])
        XCTAssertFalse(pagination.isLoadingMore)
        XCTAssertFalse(pagination.hasMore)
        XCTAssertNil(pagination.paginationError)
    }

    func testSpacePaginationReloadCancelsInFlightLoadMore() async throws {
        let pagination = SpacePagination<StubItem>()
        await pagination.reload { _, _ in
            .init(items: [.init(id: "p1-old")], rawItemCount: 1, number: 1, hasMore: true)
        }

        var fetchContinuation: CheckedContinuation<SpacePagination<StubItem>.Page, Error>?
        var fetchStartedContinuation: CheckedContinuation<Void, Never>?

        let loadMoreTask = Task {
            await pagination.loadMore { _, _ in
                try await withCheckedThrowingContinuation { continuation in
                    fetchContinuation = continuation
                    fetchStartedContinuation?.resume()
                    fetchStartedContinuation = nil
                }
            }
        }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if fetchContinuation != nil {
                continuation.resume()
            } else {
                fetchStartedContinuation = continuation
            }
        }

        await pagination.reload { _, _ in
            .init(items: [.init(id: "p1-fresh")], rawItemCount: 1, number: 1, hasMore: false)
        }
        fetchContinuation?.resume(returning: .init(items: [.init(id: "p2-stale")], rawItemCount: 1, number: 2, hasMore: false))
        await loadMoreTask.value

        XCTAssertEqual(pagination.items.map(\.id), ["p1-fresh"])
        XCTAssertFalse(pagination.isLoadingMore)
    }

    // MARK: - 2. 空间动态在账号切换/登录后同步重绑会话

    func testSpaceViewModelDynamicsResetsAndReloadsAfterAccountSessionChange() async throws {
        let likeStore = VideoLikeStore()
        let relationStore = UserRelationStore()
        let firstSession = likeStore.sessionID
        let activeSession = Mutex(firstSession)
        let likedIDs = Mutex<[String]>([])
        let fetchCount = Mutex(0)

        var services = ApplicationServices(
            session: .init(
                currentID: { activeSession.withLock { $0 } },
                homeAccount: { .init(accountID: 99, hasAppCredential: true) }
            )
        )
        services.community.spaceDynamicsOperation = { _, _ in
            let attempt = fetchCount.withLock { count -> Int in
                count += 1
                return count
            }
            return try Self.decodeDynamicPage(
                itemsJSON: """
                [{"id_str":"dyn-\(attempt)","type":"DYNAMIC_TYPE_WORD","modules":{"module_author":{"mid":777,"name":"UP"},"module_dynamic":{"desc":{"text":"hello \(attempt)"}},"module_stat":{"like":{"count":1,"status":false}}}}]
                """,
                offset: "",
                hasMore: false
            )
        }
        services.community.likeDynamicOperation = { id, _ in
            likedIDs.withLock { $0.append(id) }
        }

        let space = SpaceViewModel(mid: 777, services: services, likeStore: likeStore, relationStore: relationStore)
        space.setFollowContext(.init(sessionID: firstSession, isLoggedIn: false, accountID: nil))
        await space.dynamics.loadInitial()
        XCTAssertEqual(space.dynamics.entries.map(\.id), ["dyn-1"])

        // 模拟登录/换号：VideoLikeStore 切换 sessionID，SpaceViewModel 收到新 FollowContext。
        likeStore.resetSession()
        let secondSession = likeStore.sessionID
        activeSession.withLock { $0 = secondSession }
        XCTAssertNotEqual(firstSession, secondSession)
        space.setFollowContext(.init(sessionID: secondSession, isLoggedIn: true, accountID: 99))

        XCTAssertTrue(space.dynamics.entries.isEmpty)
        await space.dynamics.loadInitial()
        XCTAssertEqual(space.dynamics.entries.map(\.id), ["dyn-2"])

        let entry = try XCTUnwrap(space.dynamics.entries.first)
        let likeMessage = await space.dynamics.toggleLike(entry, isLoggedIn: true)
        XCTAssertNil(likeMessage)
        XCTAssertEqual(likedIDs.withLock { $0 }, ["dyn-2"])
    }

    // MARK: - 3 & 12. 动态首屏全过滤自动续拉与 hasMore 暴露

    func testDynamicFeedInitialReloadSkipsUnsupportedEmptyPagesAndExposesHasMore() async throws {
        var requestedOffsets: [String?] = []
        let feed = DynamicFeedModel(source: .space(hostMid: 100), likeStore: VideoLikeStore(), fetchFeed: { _, page, offset in
            requestedOffsets.append(offset)
            if page == 1 {
                return try Self.decodeDynamicPage(
                    itemsJSON: #"[{"id_str":"fwd-1","type":"DYNAMIC_TYPE_FORWARD"}]"#,
                    offset: "cursor-1",
                    hasMore: true
                )
            }
            return try Self.decodeDynamicPage(
                itemsJSON: #"[{"id_str":"word-2","type":"DYNAMIC_TYPE_WORD","modules":{"module_author":{"mid":100,"name":"UP"},"module_dynamic":{"desc":{"text":"visible post"}}}}]"#,
                offset: "cursor-2",
                hasMore: false
            )
        })

        await feed.loadInitial()

        XCTAssertEqual(requestedOffsets, [nil, "cursor-1"])
        XCTAssertEqual(feed.entries.map(\.id), ["word-2"])
        XCTAssertFalse(feed.hasMore)
    }

    // MARK: - 4, 9 & 10. 直播暂停后切清晰度/重连恢复播放、保留画中画回调与轮播态区分

    func testLivePlayerReconnectAfterPauseRestoresPlaybackAndPreservesSurfaceHook() async throws {
        let room = LiveRoom(roomID: 666, title: "测试直播", username: "主播", uid: 123, liveStatus: 1)
        let streamURL = try XCTUnwrap(URL(string: "https://example.com/live.m3u8"))
        let model = LivePlayerModel(
            room: room,
            roomLoader: { _ in room },
            playbackLoader: { roomID, quality in
                LivePlayback(
                    roomID: roomID,
                    liveStatus: 1,
                    isPortrait: false,
                    qualities: [LiveQuality(id: 10000, name: "原画"), LiveQuality(id: 250, name: "超清")],
                    candidates: [LiveStreamCandidate(url: streamURL, protocolName: "http_hls", formatName: "fmp4", codecName: "avc", quality: quality)]
                )
            },
            sourceOpener: { _, _, _ in },
            publishesSystemMedia: false,
            startupTimeout: .seconds(10)
        )

        var mountedCount = 0
        model.session.surfaceOwnership.onPageHostMounted = { mountedCount += 1 }

        await model.load()
        model.receive(.firstFrame)
        XCTAssertTrue(model.isPlaying)

        // 暂停后切换清晰度 / 重新连接：必须恢复播放意图且保留新 session 上的画中画挂载回调。
        model.pause()
        XCTAssertFalse(model.isPlaying)

        let previousSession = model.session
        await model.load(quality: 250)
        XCTAssertFalse(model.session === previousSession)
        model.receive(.firstFrame)
        XCTAssertTrue(model.isPlaying)
        XCTAssertEqual(model.selectedQuality, 250)

        model.session.surfaceOwnership.onPageHostMounted?()
        XCTAssertEqual(mountedCount, 1)

        model.stop()
    }

    func testLivePlayerDistinguishesRoundPlayFromOffline() async {
        let room = LiveRoom(roomID: 888, title: "轮播间", username: "主播", uid: 456, liveStatus: 1)
        let roundPlayModel = LivePlayerModel(
            room: room,
            roomLoader: { _ in room },
            playbackLoader: { roomID, _ in
                LivePlayback(roomID: roomID, liveStatus: 2, isPortrait: false, qualities: [], candidates: [])
            },
            sourceOpener: { _, _, _ in },
            publishesSystemMedia: false
        )
        await roundPlayModel.load()
        XCTAssertTrue(roundPlayModel.isOffline)
        XCTAssertTrue(roundPlayModel.isRoundPlay)
        XCTAssertEqual(roundPlayModel.liveStatus, 2)
        roundPlayModel.stop()

        let offlineModel = LivePlayerModel(
            room: room,
            roomLoader: { _ in room },
            playbackLoader: { roomID, _ in
                LivePlayback(roomID: roomID, liveStatus: 0, isPortrait: false, qualities: [], candidates: [])
            },
            sourceOpener: { _, _, _ in },
            publishesSystemMedia: false
        )
        await offlineModel.load()
        XCTAssertTrue(offlineModel.isOffline)
        XCTAssertFalse(offlineModel.isRoundPlay)
        XCTAssertEqual(offlineModel.liveStatus, 0)
        offlineModel.stop()
    }

    // MARK: - 7 & 8. 首页换号清空旧卡、过期反馈提示与过滤空屏自动补页

    func testHomeViewModelSessionSwitchReplacesOldCardsAndReportsStaleFeedback() async throws {
        let suite = "home-session-fix-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let sessionA = UUID()
        let sessionB = UUID()
        let activeSession = Mutex(sessionA)
        let activeAccount = Mutex(HomeFeedAccount(accountID: 1, hasAppCredential: true))
        let reason = RecommendationFeedbackOptions.Reason(id: 1, name: "不感兴趣", toast: "已减少推荐")

        var oldVideo = Self.makeVideo(bvid: "BV1OLD", aid: 1)
        oldVideo.playbackEntry.loginSessionID = sessionA
        oldVideo.recommendationFeedback = RecommendationFeedbackOptions(
            goto: "av", param: 1, dislikeReasons: [reason],
            requestContext: .init(loginSessionID: sessionA, parameters: [:])
        )
        var newVideo = Self.makeVideo(bvid: "BV1NEW", aid: 2)
        newVideo.playbackEntry.loginSessionID = sessionB
        newVideo.recommendationFeedback = RecommendationFeedbackOptions(
            goto: "av", param: 2, dislikeReasons: [reason],
            requestContext: .init(loginSessionID: sessionB, parameters: [:])
        )

        let feedbackService = RecommendationService(
            feedbackOptionsOperation: { video, expectedSessionID in
                if let origin = video.playbackEntry.loginSessionID, origin != expectedSessionID {
                    throw CancellationError()
                }
                return video.recommendationFeedback
            }
        )

        let model = HomeViewModel(
            defaults: defaults,
            source: .app,
            currentAccount: { activeAccount.withLock { $0 } },
            currentSessionID: { activeSession.withLock { $0 } },
            feedbackService: feedbackService,
            fetchRecommendations: { _ in
                let isA = activeSession.withLock { $0 == sessionA }
                return RecommendationBatch(videos: [isA ? oldVideo : newVideo], nextRequest: nil)
            }
        )

        await model.loadInitial()
        XCTAssertEqual(model.videos.map(\.bvid), ["BV1OLD"])

        activeSession.withLock { $0 = sessionB }
        let nextAccount = HomeFeedAccount(accountID: 2, hasAppCredential: true)
        activeAccount.withLock { $0 = nextAccount }

        await model.refreshIfAccountChanged(to: nextAccount)
        XCTAssertEqual(model.videos.map(\.bvid), ["BV1NEW"])
        XCTAssertNil(model.lastRefreshAt)

        // 若仍对跨会话旧卡发起不感兴趣，返回明确提示而非静默 nil。
        let staleFeedbackMessage = await model.markUninterested(oldVideo, reason: reason)
        XCTAssertNotNil(staleFeedbackMessage)
    }

    func testHomeViewModelInitialLoadAdvancesPastFilteredEmptyPages() async throws {
        let suite = "home-empty-fix-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var attempts = 0
        let model = HomeViewModel(
            defaults: defaults,
            source: .app,
            fetchRecommendations: { request in
                attempts += 1
                if attempts == 1 {
                    return RecommendationBatch(videos: [], nextRequest: request.next(appCursor: 100))
                }
                return RecommendationBatch(videos: [Self.makeVideo(bvid: "BV1OK", aid: 10)], nextRequest: nil)
            }
        )

        await model.loadInitial()
        XCTAssertEqual(attempts, 2)
        XCTAssertTrue(model.hasCompletedLoad)
        XCTAssertEqual(model.videos.map(\.bvid), ["BV1OK"])
    }

    // MARK: - 13. 首页大卡内联预览出错后清理封面播放态残留

    func testHomeInlinePreviewErrorClearsFirstFrameAndProgress() async throws {
        let suite = "home-preview-fix-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let dependencies = PlaybackDependencies.isolated(defaults: defaults)
        var card = Self.makeVideo(bvid: "BV1LARGE", aid: 20)
        card.isLargeRecommendationCard = true
        let streamURL = try XCTUnwrap(URL(string: "https://example.com/preview.mp4"))

        let preview = HomeInlinePreview(
            loader: { _, _, _ in
                (20, PlaybackSource(video: PlaybackStream(primary: streamURL, backups: []), audio: nil, duration: 60))
            },
            opener: { _, _ in },
            dependencies: dependencies
        )

        preview.select(card)
        for _ in 0..<40 where preview.session == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        let session = try XCTUnwrap(preview.session)
        session.onEvent?(.firstFrame)
        session.onEvent?(.playing(true))
        session.onEvent?(.position(12))
        XCTAssertTrue(preview.hasFirstFrame)
        XCTAssertEqual(preview.progress, 12)
        XCTAssertEqual(preview.duration, 60)

        session.onEvent?(.error("network lost"))
        XCTAssertNil(preview.session)
        XCTAssertFalse(preview.hasFirstFrame)
        XCTAssertEqual(preview.progress, 0)
        XCTAssertEqual(preview.duration, 0)
        preview.stop()
    }

    // MARK: - 14. 全部关注页下拉刷新同步列表

    func testFollowingAllUpsModelRefreshReplacesRemovedUp() async throws {
        let phase = Mutex(1)
        let model = FollowingAllUpsModel(mid: 1) { _, _ in
            let current = phase.withLock { $0 }
            let json = current == 1
                ? #"{"list":[{"mid":10,"uname":"UP1","face":""},{"mid":20,"uname":"UP2","face":""}],"total":2}"#
                : #"{"list":[{"mid":10,"uname":"UP1","face":""}],"total":1}"#
            return try JSONDecoder().decode(FollowingsPage.self, from: Data(json.utf8))
        }

        await model.loadInitial()
        XCTAssertEqual(model.ups.map(\.mid), [10, 20])

        phase.withLock { $0 = 2 }
        await model.refresh()
        XCTAssertEqual(model.ups.map(\.mid), [10])
        XCTAssertFalse(model.hasMore)
    }

    // MARK: - Helpers

    private nonisolated static func decodeDynamicPage(itemsJSON: String, offset: String, hasMore: Bool) throws -> DynamicFeedPage {
        let json = #"{"items":\#(itemsJSON),"offset":"\#(offset)","has_more":\#(hasMore ? "true" : "false")}"#
        return try JSONDecoder().decode(DynamicFeedPage.self, from: Data(json.utf8))
    }

    private nonisolated static func makeVideo(bvid: String, aid: Int) -> VideoSummary {
        VideoSummary(
            bvid: bvid, aid: aid, cid: aid, title: "Title \(aid)", pic: "", desc: "", duration: 60, pubdate: 0,
            owner: VideoOwner(mid: 1, name: "UP", face: ""),
            stat: VideoStat(view: 100, danmaku: 1, like: 10, favorite: 1, coin: 1, share: 1, reply: 1)
        )
    }
}
