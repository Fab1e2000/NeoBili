@testable import NeoBili
@testable import NeoBiliDomain
import XCTest

@MainActor
final class VideoEntranceDimensionTests: XCTestCase {
    func testMetadataRetainsRotationAndOnlySeedsMatchingPartAfterReload() async {
        let suite = "neobili.entrance-tests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let dimension = VideoDimension(width: 1920, height: 1080, rotate: 90)
        let metadata = PortraitVideoStore(defaults: defaults, metadataLoader: { _ in
            .init(cid: 11, dimension: dimension, durationSeconds: nil)
        })
        await metadata.resolve(["BV1"])

        let restored = PortraitVideoStore(defaults: defaults, loader: { _ in nil })
        XCTAssertEqual(restored.dimension(bvid: "BV1", cid: nil), dimension)
        XCTAssertEqual(restored.dimension(bvid: "BV1", cid: 11), dimension)
        XCTAssertNil(restored.dimension(bvid: "BV1", cid: 12))
    }

    func testCachedDefaultDetailDoesNotSetAnotherPartsAspectRatio() async throws {
        let session = UUID()
        let detail: VideoDetail = {
            var detail = OfflineSelectionTests.detail()
            detail.dimension = .init(width: 1920, height: 1080, rotate: 90)
            return detail
        }()
        let cache = VideoPreparationCache(detailLoader: { _ in detail }, sessionProvider: { session })
        _ = try await cache.detail(for: detail.bvid)
        XCTAssertEqual(cache.cachedDimension(for: .init(bvid: detail.bvid)), detail.dimension)
        XCTAssertNil(cache.cachedDimension(for: .init(bvid: detail.bvid, cid: 12)))
    }

    func testCachedDetailIsReadyBeforeReplacementStartsLoading() async throws {
        let detail = OfflineSelectionTests.detail()
        let session = UUID()
        let cache = VideoPreparationCache(detailLoader: { _ in detail }, sessionProvider: { session })
        _ = try await cache.detail(for: detail.bvid)
        let model = VideoDetailViewModel(bvid: detail.bvid, cachedDetail: cache.cachedDetail(for: detail.bvid),
            fetchDetail: { _ in
                XCTFail("缓存命中后不应再次请求详情")
                return detail
            })
        XCTAssertEqual(model.detail?.bvid, detail.bvid)
        XCTAssertEqual(model.likeCount, detail.stat.like)
        await model.load()
    }

    func testReplacementHoldsPortraitAcrossUnknownRoutesUntilDetailResolves() async throws {
        let suite = "neobili.replacement-tests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: DetailPlaybackSettings.storageKey)
        let dependencies = PlaybackDependencies.isolated(defaults: defaults)
        let store = NowPlayingStore(defaults: defaults, detailModelFactory: { route in
            VideoDetailViewModel(bvid: route.bvid, services: dependencies.services, fetchDetail: { bvid in
                var detail = OfflineSelectionTests.detail(bvid)
                detail.dimension = .init(width: 4, height: 3)
                return detail
            })
        }, dependencies: dependencies)
        defer { store.close() }

        store.open(.init(bvid: "portrait", dimension: .init(width: 9, height: 16)), from: "card")
        store.videoPageDidAppear()
        for bvid in ["unknown-1", "unknown-2"] {
            store.openCommentVideo(.init(bvid: bvid))
            XCTAssertTrue(store.holdsReplacementLayout)
            XCTAssertEqual(store.inlineAspectRatio, 9.0 / 16)
        }

        let current = try XCTUnwrap(store.detailViewModel)
        await current.load()
        XCTAssertFalse(store.holdsReplacementLayout)
        XCTAssertEqual(store.inlineAspectRatio, 4.0 / 3)
        store.selectPart(cid: 12)
        XCTAssertNil(store.inlineAspectRatio)
    }

    func testPreparedPlaybackSeedsOnlyMatchingPartAndInvalidationDropsSize() async throws {
        let session = UUID()
        let payload = try JSONDecoder().decode(PlayURLData.self, from: Data(#"{"dash":{"duration":10,"video":[{"id":80,"baseUrl":"https://example.invalid/v","bandwidth":1,"mimeType":"video/mp4","codecs":"avc","width":720,"height":1280}]}}"#.utf8))
        let cache = VideoPreparationCache(playbackLoader: { _, _ in payload }, sessionProvider: { session })
        let route = VideoDetailRoute(bvid: "BV1", cid: 11)
        XCTAssertNil(cache.cachedDimension(for: route))
        _ = try await cache.playbackURL(bvid: route.bvid, cid: 11)
        XCTAssertEqual(cache.cachedDimension(for: route), VideoDimension(width: 720, height: 1280))
        XCTAssertNil(cache.cachedDimension(for: VideoDetailRoute(bvid: route.bvid, cid: 12)))
        await cache.invalidatePlaybackURL(bvid: route.bvid, cid: 11)
        XCTAssertNil(cache.cachedDimension(for: route))
    }

    func testInPlaceSwitchRetainsCommentsSectionAndReplyCount() async throws {
        let suite = "neobili.switch-section-tests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: DetailPlaybackSettings.storageKey)
        let dependencies = PlaybackDependencies.isolated(defaults: defaults)
        let store = NowPlayingStore(defaults: defaults, dependencies: dependencies)
        defer { store.close() }

        let firstVideo = VideoSummary(
            bvid: "BV1FIRST",
            aid: 101,
            cid: 1001,
            title: "第一条视频标题",
            pic: "https://example.com/1.jpg",
            desc: "这是简介正文",
            duration: 180,
            pubdate: 1_700_000_000,
            owner: VideoOwner(mid: 42, name: "测试UP主", face: "https://example.com/face.jpg"),
            stat: VideoStat(view: 25_000, danmaku: 320, like: 1200, favorite: 400, coin: 200, share: 50, reply: 88)
        )
        let firstRoute = VideoDetailRoute(video: firstVideo)
        XCTAssertEqual(firstRoute.replyCount, 88)

        store.open(firstRoute, from: firstVideo.bvid)
        store.videoPageDidAppear()
        XCTAssertEqual(store.section, .description)

        // 用户切到「评论」页后，页内切换相关视频应保留停留在「评论」页。
        store.section = .comments
        let relatedVideo = VideoSummary(
            bvid: "BV1SECOND",
            aid: 202,
            cid: 2002,
            title: "第二条相关视频",
            pic: "https://example.com/2.jpg",
            desc: "",
            duration: 90,
            pubdate: 1_700_001_000,
            owner: VideoOwner(mid: 99, name: "另一位UP", face: "https://example.com/face2.jpg"),
            stat: VideoStat(view: 8_000, danmaku: 40, like: 300, favorite: 0, coin: 0, share: 0, reply: 19)
        )
        store.openRelated(relatedVideo)
        XCTAssertEqual(store.section, .comments)
        XCTAssertEqual(store.route?.replyCount, 19)

        // 回退上一条视频同样保留在「评论」页，且保留评论总数。
        store.goBack()
        XCTAssertEqual(store.section, .comments)
        XCTAssertEqual(store.route?.bvid, "BV1FIRST")
        XCTAssertEqual(store.route?.replyCount, 88)
    }

    func testEntranceLocksAspectRatioUntilZoomCompletes() async throws {
        let suite = "neobili.entrance-lock-tests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: DetailPlaybackSettings.storageKey)
        let dependencies = PlaybackDependencies.isolated(defaults: defaults)
        let store = NowPlayingStore(defaults: defaults, detailModelFactory: { route in
            VideoDetailViewModel(bvid: route.bvid, services: dependencies.services, fetchDetail: { bvid in
                var detail = OfflineSelectionTests.detail(bvid)
                detail.dimension = .init(width: 9, height: 16)
                return detail
            })
        }, dependencies: dependencies)
        defer { store.close() }

        store.open(.init(bvid: "unknown-aspect"), from: "card")
        XCTAssertTrue(store.awaitsPageEntrance)
        XCTAssertEqual(store.inlineAspectRatio, InlineVideoLayout.defaultAspectRatio)

        // 即使详情在缩放期间返回竖屏画幅，进场动画完成前也保持锁定的默认画幅。
        let current = try XCTUnwrap(store.detailViewModel)
        await current.load()
        XCTAssertEqual(store.inlineAspectRatio, InlineVideoLayout.defaultAspectRatio)

        store.videoPageDidAppear()
        XCTAssertFalse(store.awaitsPageEntrance)
        XCTAssertEqual(store.inlineAspectRatio, 9.0 / 16)
    }

    func testPresentationReadinessWaitsBrieflyForExtrasThenReleasesOnGraceTimeout() async throws {
        let detail = OfflineSelectionTests.detail("BV1READY")
        // 1. 标签和互动状态在宽限期内都完成时，立即就绪。
        let fastModel = VideoDetailViewModel(
            bvid: detail.bvid,
            aid: detail.aid,
            fetchDetail: { _ in detail },
            fetchRelation: { _, _ in VideoRelation(attention: true, favorite: false, like: false, dislike: false, coin: 0) },
            fetchTags: { _ in [VideoTag(tagId: 1, tagName: "测试标签")] },
            presentationGraceDuration: .seconds(5)
        )
        XCTAssertFalse(fastModel.isPresentationReady)
        await fastModel.load()
        XCTAssertFalse(fastModel.isPresentationReady)
        await fastModel.loadEntryExtras()
        XCTAssertTrue(fastModel.isPresentationReady)

        // 2. 扩展接口慢于宽限时间时，宽限到期自动放行，不长期白屏。
        let slowModel = VideoDetailViewModel(
            bvid: detail.bvid,
            aid: detail.aid,
            fetchDetail: { _ in detail },
            fetchRelation: { _, _ in
                try await Task.sleep(for: .seconds(5))
                return VideoRelation(attention: false, favorite: false, like: false, dislike: false, coin: 0)
            },
            fetchTags: { _ in [] },
            presentationGraceDuration: .milliseconds(30)
        )
        await slowModel.load()
        XCTAssertFalse(slowModel.isPresentationReady)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(slowModel.isPresentationReady)
    }

    func testTallerThanStandardVideosAllowCompactWhileNearStandardAndUltrawideStayFixed() {
        let container = CGSize(width: 393, height: 852)
        let standardHeight = InlineVideoLayout.height(for: container)

        func makeCollapseLayout(aspectRatio: Double) -> InlineVideoCollapseLayout {
            let expanded = InlineVideoLayout.height(for: container, aspectRatio: aspectRatio)
            let allows = InlineVideoLayout.allowsCompact(expandedHeight: expanded, standardHeight: standardHeight)
            let allowsLoading = VideoFullscreenOrientation.preferred(for: aspectRatio) == .portrait && allows
            return InlineVideoCollapseLayout(
                expandedHeight: expanded,
                standardHeight: standardHeight,
                allowsCompact: allows,
                allowsLoadingCompact: allowsLoading
            )
        }

        // 16:10、4:3、1:1 在加载态固定展开，播放态可缩至标准 16:9 高度，暂停态可继续收进控制条。
        for ratio in [16.0 / 10.0, 4.0 / 3.0, 1.0] {
            let layout = makeCollapseLayout(aspectRatio: ratio)
            XCTAssertGreaterThan(layout.compactTravel, 0, "比例 \(ratio) 应支持在播放态缩至标准 16:9 高度")
            XCTAssertEqual(layout.compactHeight, standardHeight, accuracy: 0.5)
            XCTAssertEqual(layout.maximumDistance(for: .loading), 0, accuracy: 0.001)
            XCTAssertEqual(layout.maximumDistance(for: .playing), layout.compactTravel, accuracy: 0.5)
            XCTAssertEqual(layout.maximumDistance(for: .paused), layout.expandedHeight - layout.minimumHeight, accuracy: 0.5)
        }

        // 比 1:1 更窄的竖屏在加载态和播放态都可缩至标准 16:9 高度，暂停态可继续收进控制条。
        let portraitLayout = makeCollapseLayout(aspectRatio: 9.0 / 16.0)
        XCTAssertGreaterThan(portraitLayout.compactTravel, 0)
        XCTAssertEqual(portraitLayout.compactHeight, standardHeight, accuracy: 0.5)
        XCTAssertEqual(portraitLayout.maximumDistance(for: .loading), portraitLayout.compactTravel, accuracy: 0.5)
        XCTAssertEqual(portraitLayout.maximumDistance(for: .playing), portraitLayout.compactTravel, accuracy: 0.5)
        XCTAssertEqual(portraitLayout.maximumDistance(for: .paused), portraitLayout.expandedHeight - portraitLayout.minimumHeight, accuracy: 0.5)

        // 4:3 和 1:1 全屏仍保持横屏，不受详情页可缩小逻辑影响。
        XCTAssertEqual(VideoFullscreenOrientation.preferred(for: 4.0 / 3.0), .landscape)
        XCTAssertEqual(VideoFullscreenOrientation.preferred(for: 1.0), .landscape)
        XCTAssertEqual(VideoFullscreenOrientation.preferred(for: 9.0 / 16.0), .portrait)

        // 16:9、轻微取整误差（1920×1088）与超宽屏（21:9）不触发播放态缩小。
        for ratio in [16.0 / 9.0, 1920.0 / 1088.0, 21.0 / 9.0] {
            let layout = makeCollapseLayout(aspectRatio: ratio)
            XCTAssertEqual(layout.compactTravel, 0, accuracy: 0.001, "比例 \(ratio) 不应在播放态缩小")
        }
    }

    func testFirstFrameBeforePlayingSignalStaysLoadingInsteadOfPaused() {
        XCTAssertEqual(
            InlineVideoPlaybackPhase(
                isPlaying: false,
                hasRenderedFirstFrame: true,
                isLoading: false,
                isAwaitingPlaybackStart: true
            ),
            .loading
        )
        XCTAssertEqual(
            InlineVideoPlaybackPhase(
                isPlaying: true,
                hasRenderedFirstFrame: true,
                isLoading: false,
                isAwaitingPlaybackStart: false
            ),
            .playing
        )
        XCTAssertEqual(
            InlineVideoPlaybackPhase(
                isPlaying: false,
                hasRenderedFirstFrame: true,
                isLoading: false,
                isAwaitingPlaybackStart: false
            ),
            .paused
        )
    }
}
