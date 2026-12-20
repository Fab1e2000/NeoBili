import SwiftUI
import Synchronization
import UIKit
import XCTest
@testable import NeoBili
@testable import NeoBiliDomain

@MainActor
final class DetailAndNavigationBugFixTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        let suite = "detail-nav-bugfix-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: PlaybackWindowSettings.storageKey)
        defaults.set(true, forKey: DetailPlaybackSettings.storageKey)
        defaults.set(false, forKey: PlaybackModeSettings.loopEnabledKey)
        defaults.set(true, forKey: PlaybackModeSettings.autoAdvanceEnabledKey)
        return defaults
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<60 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(30))
        }
    }

    private func makeSummary(bvid: String, aid: Int, cid: Int) -> VideoSummary {
        VideoSummary(
            bvid: bvid,
            aid: aid,
            cid: cid,
            title: "视频 \(bvid)",
            pic: "",
            desc: "",
            duration: 60,
            pubdate: 0,
            owner: VideoOwner(mid: 88, name: "UP", face: ""),
            stat: VideoStat(view: 10, danmaku: 1, like: 5, favorite: 2, coin: 1, share: 0, reply: 1)
        )
    }

    private func makeDetail(bvid: String, aid: Int, cid: Int = 11, ownerMid: Int = 8801) -> VideoDetail {
        VideoDetail(
            bvid: bvid,
            aid: aid,
            cid: cid,
            title: "测试视频 \(bvid)",
            desc: "简介正文",
            pic: "",
            duration: 60,
            pubdate: 0,
            owner: VideoOwner(mid: ownerMid, name: "测试UP", face: ""),
            stat: VideoStat(view: 100, danmaku: 10, like: 20, favorite: 5, coin: 3, share: 1, reply: 2),
            pages: [VideoPart(cid: cid, page: 1, part: "P1", duration: 60)],
            tname: nil,
            copyright: nil,
            ugcSeason: nil
        )
    }

    // MARK: - #11.1 [P0] 模态视频宿主关闭后自动恢复底层挂起的视频页

    func testUnregisteringModalPresenterRestoresSuspendedVideoWithoutSubpage() async throws {
        let defaults = makeDefaults()
        let store = NowPlayingStore(defaults: defaults, dependencies: .isolated(defaults: defaults))
        defer { store.closeAll() }

        let rootHostID = UUID()
        let modalHostID = UUID()

        // 1. 底层视频 A 展开（无子页面，如评论/简介打开动态 Sheet）。
        store.open(VideoDetailRoute(bvid: "BV1VIDEOA", cid: 101, title: "视频 A", aid: 1001), from: "home-A")
        let layerA = try XCTUnwrap(store.activeLayerID)
        store.assignHost(rootHostID, toLayer: layerA)
        store.videoPageDidAppear()

        // 2. 注册模态视频宿主并在其中打开视频 B，底层视频 A 被挂起。
        store.registerModalVideoPresenter(modalHostID)
        XCTAssertEqual(store.modalVideoPresenterCount, 1)
        store.open(VideoDetailRoute(bvid: "BV1VIDEOB", cid: 202, title: "视频 B", aid: 2002), from: "dynamic-B")
        let layerB = try XCTUnwrap(store.activeLayerID)
        XCTAssertNotEqual(layerA, layerB)
        store.assignHost(modalHostID, toLayer: layerB)
        XCTAssertEqual(store.suspendedLayers.map(\.id), [layerA])

        // 3. 退出视频 B 并关闭模态弹窗：底层视频 A 无子页面，必须自动恢复活跃并续播。
        store.dismissVideoPage()
        store.finishDismissal()
        XCTAssertFalse(store.isExpanded)
        XCTAssertNil(store.activeLayerID)

        store.unregisterModalVideoPresenter(modalHostID)
        XCTAssertEqual(store.modalVideoPresenterCount, 0)
        XCTAssertTrue(store.isExpanded)
        XCTAssertEqual(store.activeLayerID, layerA)
        XCTAssertEqual(store.route?.bvid, "BV1VIDEOA")
        XCTAssertTrue(store.suspendedLayers.isEmpty)
        XCTAssertEqual(store.player?.bvid, "BV1VIDEOA")
    }

    func testUnregisteringModalPresenterKeepsSuspendedVideoWhenSubpageRemainsOpen() async throws {
        let defaults = makeDefaults()
        let store = NowPlayingStore(defaults: defaults, dependencies: .isolated(defaults: defaults))
        defer { store.closeAll() }

        let rootHostID = UUID()
        let modalHostID = UUID()

        store.open(VideoDetailRoute(bvid: "BV1VIDEOA", cid: 101, title: "视频 A", aid: 1001), from: "home-A")
        let layerA = try XCTUnwrap(store.activeLayerID)
        store.assignHost(rootHostID, toLayer: layerA)
        store.setLayerHasSubpage(layerA, hasSubpage: true)
        store.videoPageDidAppear()

        store.registerModalVideoPresenter(modalHostID)
        store.open(VideoDetailRoute(bvid: "BV1VIDEOB", cid: 202, title: "视频 B", aid: 2002), from: "dynamic-B")
        store.dismissVideoPage()
        store.finishDismissal()

        // 底层视频 A 仍有未关闭的 UP 主主页子页时，关闭上层动态不提前恢复视频 A。
        store.unregisterModalVideoPresenter(modalHostID)
        XCTAssertFalse(store.isExpanded)
        XCTAssertEqual(store.suspendedLayers.map(\.id), [layerA])
    }

    // MARK: - #9.1 [P0] 悬浮小窗播完自动连播 / 离线多 P 自动切集保持小窗态

    func testMiniPlayerAutoAdvanceToRelatedPreservesMiniPlayerWithoutGhostAudio() async throws {
        let defaults = makeDefaults()
        let nextVideo = makeSummary(bvid: "BV1NEXTREL", aid: 2002, cid: 202)
        let firstDetail = makeDetail(bvid: "BV1FIRSTREL", aid: 1001, cid: 101)
        let baseDependencies = PlaybackDependencies.isolated(
            defaults: defaults,
            video: VideoService(
                appRelatedPageOperation: { _, _, _, _, _, _ in
                    AppRelatedPage(videos: [nextVideo], pagination: nil, canLoadMore: false, hasRelatedModule: true)
                }
            )
        )
        let dependencies = PlaybackDependencies(
            services: baseDependencies.services,
            preparation: VideoPreparationCache(
                detailLoader: { _ in firstDetail },
                playbackLoader: { _, _ in
                    // 保持取流挂起，避免离线 fixture 立即抛错清空 session.onEvent。
                    try await Task.sleep(for: .seconds(30))
                    throw CancellationError()
                },
                scrollPrefetchEnabled: { false },
                sessionProvider: { UUID() }
            ),
            progress: baseDependencies.progress,
            likes: baseDependencies.likes,
            relations: baseDependencies.relations,
            systemMedia: baseDependencies.systemMedia
        )
        let store = NowPlayingStore(
            defaults: defaults,
            detailModelFactory: { route in
                VideoDetailViewModel(
                    bvid: route.bvid,
                    aid: route.aid ?? 0,
                    services: dependencies.services,
                    cachedDetail: route.bvid == firstDetail.bvid ? firstDetail : nil,
                    fetchDetail: { _ in firstDetail },
                    fetchRelation: { _, _ in VideoRelation() },
                    fetchTags: { _ in [] },
                    relatedPageLoader: { _ in
                        AppRelatedPage(videos: [nextVideo], pagination: nil, canLoadMore: false, hasRelatedModule: true)
                    }
                )
            },
            dependencies: dependencies
        )
        defer { store.closeAll() }

        store.open(VideoDetailRoute(bvid: firstDetail.bvid, cid: 101, title: "视频 1", aid: 1001), from: "home-1")
        await waitUntil { store.detailViewModel?.related.isEmpty == false }
        let player1 = try XCTUnwrap(store.player)
        player1.session.onEvent?(.firstFrame)
        player1.session.onEvent?(.playing(true))
        store.videoPageDidAppear()

        // 退出进入悬浮小窗。
        store.dismissVideoPage()
        store.finishDismissal()
        XCTAssertTrue(store.showsInAppMiniPlayer)
        XCTAssertFalse(store.isExpanded)

        // 小窗内播完自动连播下一条推荐：小窗必须保持可见，不得消失成后台幽灵音频。
        store.handlePlaybackEnded(for: player1)
        XCTAssertFalse(store.isExpanded)
        XCTAssertTrue(store.isMiniPlayerPresented)
        XCTAssertTrue(store.showsInAppMiniPlayer)
        XCTAssertEqual(store.route?.bvid, nextVideo.bvid)
        XCTAssertEqual(store.player?.session.surfacePresentation, .mini)
        XCTAssertTrue(store.lastVideoChangeWasAutomatic)
    }

    func testMiniPlayerOfflineAutoAdvancePreservesMiniPlayerInsteadOfExpandingVideoPage() async throws {
        let defaults = makeDefaults()
        let item1 = OfflineVideo(bvid: "BV1OFF", cid: 1, aid: 1, title: "离线 P1", partTitle: "P1",
                                 author: "UP", cover: nil, duration: 10, groupID: "grp-1", groupTitle: "合集", order: 0)
        let item2 = OfflineVideo(bvid: "BV1OFF", cid: 2, aid: 1, title: "离线 P2", partTitle: "P2",
                                 author: "UP", cover: nil, duration: 10, groupID: "grp-1", groupTitle: "合集", order: 1)
        var entry1 = OfflineCacheEntry(video: item1, quality: 80, accountID: nil); entry1.state = .completed
        var entry2 = OfflineCacheEntry(video: item2, quality: 80, accountID: nil); entry2.state = .completed
        let entry1ID = entry1.id
        let entry2ID = entry2.id
        let desc1 = OfflinePlaybackDescriptor(leaseID: UUID(), entry: entry1,
            videoURLs: [URL(fileURLWithPath: "/tmp/p1.mp4")], audioURL: nil, coverURL: nil, danmaku: [], subtitles: [])
        let desc2 = OfflinePlaybackDescriptor(leaseID: UUID(), entry: entry2,
            videoURLs: [URL(fileURLWithPath: "/tmp/p2.mp4")], audioURL: nil, coverURL: nil, danmaku: [], subtitles: [])
        let service = OfflineCacheService(playback: { id in id == entry2ID ? desc2 : desc1 })

        let store = NowPlayingStore(
            defaults: defaults,
            offlineGroupEntryIDsProvider: { _ in [entry1ID, entry2ID] },
            dependencies: .isolated(defaults: defaults)
        )
        defer { store.closeAll() }

        try await store.openOffline(entry1ID, service: service, from: "offline-1")
        let player1 = try XCTUnwrap(store.player)
        player1.session.onEvent?(.firstFrame)
        player1.session.onEvent?(.playing(true))
        store.dismissVideoPage()
        store.finishDismissal()
        XCTAssertTrue(store.showsInAppMiniPlayer)
        XCTAssertFalse(store.isExpanded)

        // 离线多 P 在小窗播完切下一 P：继续停留在悬浮小窗，不能强行展开全屏视频页。
        store.handlePlaybackEnded(for: player1)
        await waitUntil { store.offline?.entry.id == entry2ID }
        XCTAssertEqual(store.offline?.entry.id, entry2ID)
        XCTAssertFalse(store.isExpanded)
        XCTAssertTrue(store.isMiniPlayerPresented)
        XCTAssertTrue(store.showsInAppMiniPlayer)
        XCTAssertEqual(store.player?.session.surfacePresentation, .mini)
    }

    // MARK: - #11.3 [P1] 非冲突互动按钮可并发，冲突按钮才阻塞

    func testNonConflictingVideoDetailActionsRunConcurrentlyWhileConflictingActionsBlock() async throws {
        let sessionID = UUID()
        let likeStore = VideoLikeStore()
        let relationStore = UserRelationStore()
        let coinCalls = Mutex(0)
        let followCalls = Mutex(0)
        let dislikeCalls = Mutex(0)

        var services = ApplicationServices(
            session: SessionService(
                currentID: { sessionID },
                homeAccount: { HomeFeedAccount(accountID: 99, hasAppCredential: true) }
            )
        )
        services.video.addCoinOperation = { _, _, _, _, _ in
            coinCalls.withLock { $0 += 1 }
        }
        services.video.modifyRelationOperation = { _, _ in
            followCalls.withLock { $0 += 1 }
        }
        services.video.dislikeVideoOperation = { _, _, _, _ in
            dislikeCalls.withLock { $0 += 1 }
        }

        let detail = makeDetail(bvid: "BV1CONCUR", aid: 500, cid: 5001, ownerMid: 777)
        var releaseLike: CheckedContinuation<Void, Never>?
        var likeEntered: CheckedContinuation<Void, Never>?
        var didEnterLike = false

        let model = VideoDetailViewModel(
            bvid: detail.bvid,
            aid: detail.aid,
            likeStore: likeStore,
            relationStore: relationStore,
            services: services,
            cachedDetail: detail,
            fetchDetail: { _ in detail },
            fetchRelation: { _, _ in VideoRelation(attention: false, favorite: false, like: false, dislike: false, coin: 0) },
            fetchTags: { _ in [] },
            sendLike: { _, _ in
                didEnterLike = true
                likeEntered?.resume()
                likeEntered = nil
                await withCheckedContinuation { continuation in
                    releaseLike = continuation
                }
            }
        )
        await model.loadExtras()

        let likeTask = Task {
            await model.toggleLike(isLoggedIn: true)
        }
        if !didEnterLike {
            await withCheckedContinuation { continuation in
                likeEntered = continuation
            }
        }

        // 点赞请求在途时，不冲突的投币与关注必须立刻执行，冲突的点踩被阻止。
        await model.addCoin(isLoggedIn: true)
        await model.setFollow(true, isLoggedIn: true, currentAccountID: 99)
        await model.toggleDislike(isLoggedIn: true)

        XCTAssertEqual(coinCalls.withLock { $0 }, 1)
        XCTAssertEqual(followCalls.withLock { $0 }, 1)
        XCTAssertEqual(dislikeCalls.withLock { $0 }, 0)
        XCTAssertEqual(model.relation?.isCoined, true)
        XCTAssertEqual(model.displayedFollowState, true)
        XCTAssertEqual(model.relation?.isDisliked, false)

        releaseLike?.resume()
        await likeTask.value
        XCTAssertTrue(model.displayedIsLiked)
    }

    // MARK: - #11.5 [P1] & #11.8 [P2] 同视频重开事件与自动切集标记

    func testSameVideoOpenIncrementsOpenEventRevisionAndResetsAutomaticFlag() async throws {
        let defaults = makeDefaults()
        let store = NowPlayingStore(defaults: defaults, dependencies: .isolated(defaults: defaults))
        defer { store.closeAll() }

        let initialRevision = store.openEventRevision
        store.open(VideoDetailRoute(bvid: "BV1SAME", cid: 10, title: "同视频"), from: "home-same")
        XCTAssertEqual(store.openEventRevision, initialRevision + 1)
        let scrollID = store.descriptionScroll.id

        // 再次打开同一视频：descriptionScroll.id 不变，但 openEventRevision 递增供弹层关闭。
        store.open(VideoDetailRoute(bvid: "BV1SAME", cid: 10, title: "同视频"), from: "space-same")
        XCTAssertEqual(store.descriptionScroll.id, scrollID)
        XCTAssertEqual(store.openEventRevision, initialRevision + 2)
        XCTAssertFalse(store.lastVideoChangeWasAutomatic)

        // 评论链接打开同一视频同样递增 openEventRevision。
        store.openCommentVideo(VideoDetailRoute(bvid: "BV1SAME", cid: 10, initialStartTime: 12))
        XCTAssertEqual(store.openEventRevision, initialRevision + 3)
        XCTAssertFalse(store.lastVideoChangeWasAutomatic)
    }

    // MARK: - #11.7 [P2] 挂起恢复后补拉被取消的相关推荐与互动状态

    func testRestoreSuspendedLayerResumesCancelledRelatedAndExtrasLoads() async throws {
        let defaults = makeDefaults()
        let detailA = makeDetail(bvid: "BV1RESTOREA", aid: 3001, cid: 301, ownerMid: 9001)
        let relatedItem = makeSummary(bvid: "BV1RELA", aid: 3002, cid: 302)
        let relatedAttempts = Mutex(0)
        let relationAttempts = Mutex(0)

        let dependencies = PlaybackDependencies.isolated(defaults: defaults)
        let store = NowPlayingStore(
            defaults: defaults,
            detailModelFactory: { route in
                VideoDetailViewModel(
                    bvid: route.bvid,
                    aid: route.aid ?? 0,
                    services: dependencies.services,
                    cachedDetail: route.bvid == detailA.bvid ? detailA : nil,
                    fetchDetail: { _ in detailA },
                    fetchRelation: { _, _ in
                        let attempt = relationAttempts.withLock { value in
                            value += 1
                            return value
                        }
                        if attempt == 1 {
                            try await Task.sleep(for: .seconds(10))
                        }
                        return VideoRelation(attention: true, favorite: false, like: true, dislike: false, coin: 0)
                    },
                    fetchTags: { _ in [VideoTag(tagId: 1, tagName: "恢复标签")] },
                    relatedPageLoader: { _ in
                        let attempt = relatedAttempts.withLock { value in
                            value += 1
                            return value
                        }
                        if attempt == 1 {
                            try await Task.sleep(for: .seconds(10))
                        }
                        return AppRelatedPage(videos: [relatedItem], pagination: nil, canLoadMore: false, hasRelatedModule: true)
                    }
                )
            },
            dependencies: dependencies
        )
        defer { store.closeAll() }

        store.open(VideoDetailRoute(bvid: detailA.bvid, cid: 301, title: "视频 A", aid: 3001), from: "home-A")
        let layerA = try XCTUnwrap(store.activeLayerID)
        store.videoPageDidAppear()
        store.setLayerHasSubpage(layerA, hasSubpage: true)
        await waitUntil {
            relatedAttempts.withLock { $0 } >= 1 && relationAttempts.withLock { $0 } >= 1
        }

        // 挂起视频 A（取消首次未完成的相关推荐与互动关系请求）。
        store.open(VideoDetailRoute(bvid: "BV1RESTOREB", cid: 401, title: "视频 B", aid: 4001), from: "space-B")
        store.dismissVideoPage()
        store.finishDismissal()

        // 恢复视频 A：必须自动补齐此前被取消的 related 与 relation。
        store.setLayerHasSubpage(layerA, hasSubpage: false)
        store.restoreSuspendedLayerIfNeeded(layerA)

        await waitUntil {
            store.detailViewModel?.related.map(\.bvid) == [relatedItem.bvid]
                && store.detailViewModel?.relation?.isLiked == true
        }
        XCTAssertEqual(store.detailViewModel?.related.map(\.bvid), [relatedItem.bvid])
        XCTAssertEqual(store.detailViewModel?.relation?.isLiked, true)
    }

    // MARK: - #7 Verifier 警告：miniPlayerZoomAnchorView 不直接挂在 UIHostingController.view 上

    func testMiniPlayerZoomAnchorAttachesToNonHostingContainerView() async throws {
        let defaults = makeDefaults()
        let store = NowPlayingStore(defaults: defaults, dependencies: .isolated(defaults: defaults))
        defer { store.closeAll() }

        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        var namespace: Namespace.ID?
        let rootController = UIHostingController(rootView: AnyView(ZoomNamespaceFixture { namespace = $0 }))
        window.rootViewController = rootController
        window.makeKeyAndVisible()
        rootController.view.layoutIfNeeded()
        defer { window.isHidden = true }

        let coordinator = VideoZoomNavigationCoordinator(
            nowPlaying: store,
            zoomSources: VideoZoomSourceRegistry(),
            namespace: try XCTUnwrap(namespace)
        )
        coordinator.rootController = rootController

        store.open(VideoDetailRoute(bvid: "BV1ANCHOR", cid: 77, title: "小窗锚点"), from: "card-anchor")
        store.player?.session.onEvent?(.playing(true))
        store.videoPageDidAppear()
        store.dismissVideoPage()
        store.finishDismissal()
        store.expandFromMiniPlayer()

        let anchor = try XCTUnwrap(coordinator.resolvedZoomSourceView(isEntering: true))
        XCTAssertFalse(anchor.superview === rootController.view)
        XCTAssertTrue(anchor.superview === window)
    }
}
