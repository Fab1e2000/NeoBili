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
        if let request = store.pendingPresentationID { store.miniPlayerSourceDidLayout(request: request) }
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

    func testRouteReusesCardPreviewMetadataAndRetainsCommentsSectionOnInPlaceSwitch() async throws {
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
        XCTAssertTrue(firstRoute.hasPreviewContent)
        XCTAssertEqual(firstRoute.replyCount, 88)
        XCTAssertEqual(firstRoute.preview?.ownerMid, 42)
        XCTAssertEqual(firstRoute.preview?.ownerFace, "https://example.com/face.jpg")
        XCTAssertEqual(firstRoute.preview?.likeCount, 1200)
        XCTAssertFalse(firstRoute.preview?.metadataText.isEmpty ?? true)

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
        XCTAssertEqual(store.route?.preview?.ownerMid, 99)

        // 回退上一条视频同样保留在「评论」页，且路由保留原预览信息。
        store.goBack()
        XCTAssertEqual(store.section, .comments)
        XCTAssertEqual(store.route?.bvid, "BV1FIRST")
        XCTAssertEqual(store.route?.preview?.ownerMid, 42)
    }
}
