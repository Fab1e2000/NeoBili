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
}
