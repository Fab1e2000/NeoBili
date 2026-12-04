@testable import NeoBiliDomain
import XCTest
@testable import NeoBili

@MainActor
final class PortraitVideoFilterTests: XCTestCase {
    func testStrictPortraitClassificationUsesPresentedAxes() {
        XCTAssertTrue(VideoDimension(width: 1080, height: 1920).isPortrait)
        XCTAssertFalse(VideoDimension(width: 1920, height: 1080).isPortrait)
        XCTAssertFalse(VideoDimension(width: 1080, height: 1080).isPortrait)
        XCTAssertFalse(VideoDimension(width: 0, height: 1920).isPortrait)

        XCTAssertTrue(VideoDimension(width: 1920, height: 1080, rotate: 90).isPortrait)
        XCTAssertFalse(VideoDimension(width: 1080, height: 1920, rotate: 270).isPortrait)
    }

    func testPortraitFilterOnlyAdmitsConfirmedNonPortraitVideos() {
        let portrait = video("portrait", dimension: .init(width: 720, height: 1280))
        let landscape = video("landscape", dimension: .init(width: 1280, height: 720))
        let square = video("square", dimension: .init(width: 720, height: 720))
        let unknown = video("unknown", dimension: nil)
        let videos = [portrait, landscape, square, unknown]
        let filtering = fixture()

        XCTAssertEqual(videos.hidingKnownPortraitVideos(false, filtering: filtering).map(\.bvid), videos.map(\.bvid))
        XCTAssertEqual(
            videos.hidingKnownPortraitVideos(true, filtering: filtering).map(\.bvid),
            // 尺寸未知时等待详情补齐，严格过滤只放行已确认非竖屏的条目。
            ["landscape", "square"]
        )
    }

    func testVisibleVideoSuffixStopsAfterFiveEligibleItemsWithoutScanningTheList() {
        let filtering = fixture()
        filtering.duration.minimumMinutes = 1
        var inspected = 0
        let videos = (0..<100).map { id in
            let dimension: VideoDimension? = switch id {
            case 95: .init(width: 720, height: 1280)
            case 99: nil
            default: .init(width: 1280, height: 720)
            }
            return SuffixVideo(id: id, dimension: dimension, videoDurationSeconds: id == 93 ? 30 : 120,
                               recordInspection: { inspected += 1 })
        }
        let visibleTail = videos.hidingKnownPortraitVideos(true, filtering: filtering).suffix(5).map(\.id)
        XCTAssertEqual(visibleTail, [92, 94, 96, 97, 98])
        XCTAssertEqual(inspected, 100)

        for id in [91, 92, 93, 95, 99] {
            inspected = 0
            let found = videos.containsInVisibleVideoSuffix(5, hidingPortrait: true, filtering: filtering,
                                                            where: { $0.id == id })
            XCTAssertEqual(found, visibleTail.contains(id))
            XCTAssertEqual(inspected, 8)
        }
    }

    func testDimensionDecodesNumbersAndNumericStrings() throws {
        let data = Data(#"{"width":"1080","height":1920,"rotate":-0.5}"#.utf8)
        let dimension = try JSONDecoder().decode(VideoDimension.self, from: data)

        XCTAssertEqual(dimension, VideoDimension(width: 1080, height: 1920))
        XCTAssertTrue(dimension.isPortrait)
    }

    func testOutOfRangeDimensionsUseExistingUnknownMetadataFallback() throws {
        let data = Data(#"{"width":9223372036854775808,"height":-1e20,"rotate":"Infinity"}"#.utf8)
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(
            positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN"
        )

        let dimension = try decoder.decode(VideoDimension.self, from: data)

        XCTAssertEqual(dimension, VideoDimension(width: 0, height: 0))
        XCTAssertFalse(dimension.isValid)
    }

    func testVideoSummaryDecodesListDimension() throws {
        let data = Data(#"{"bvid":"BV1","aid":1,"cid":2,"title":"竖屏","pic":"","desc":"","duration":10,"pubdate":1,"owner":{"mid":3,"name":"UP","face":""},"stat":{"view":0,"danmaku":0,"like":0,"favorite":0,"coin":0,"share":0,"reply":0},"dimension":{"width":720,"height":1280,"rotate":0}}"#.utf8)
        let video = try JSONDecoder().decode(VideoSummary.self, from: data)

        XCTAssertTrue(video.dimension?.isPortrait == true)
        XCTAssertFalse(video.isWebRecommendation)
        XCTAssertNil(video.recommendationFeedback)
        XCTAssertNil(video.recommendationBadge)
        XCTAssertNil(video.recommendationTarget)
    }

    func testIndependentFilterSettingsAndMetadataDoNotAffectAnotherGraph() async {
        let first = fixture(), second = fixture()
        let landscape = video("landscape", dimension: .init(width: 1280, height: 720))
        first.duration.minimumMinutes = 10
        XCTAssertFalse(landscape.canDisplayVideo(hidingPortrait: false, filtering: first))
        XCTAssertTrue(landscape.canDisplayVideo(hidingPortrait: false, filtering: second))
        first.duration.minimumMinutes = 0
        let unknown = video("unknown", dimension: nil)
        await first.metadata.resolve(["unknown"])
        XCTAssertTrue(unknown.canDisplayVideo(hidingPortrait: true, filtering: first))
        XCTAssertFalse(unknown.canDisplayVideo(hidingPortrait: true, filtering: second))
    }

    func testPendingMetadataOnlyVisitsVideosWhenAFilterNeedsIt() {
        let filtering = fixture()
        let unknown = video("unknown", dimension: nil)
        var inspected = 0
        let videos = [unknown].lazy.map { value in inspected += 1; return value }
        XCTAssertFalse(videos.hasPendingVideoDimensions(false, filtering: filtering))
        XCTAssertEqual(inspected, 0)
        XCTAssertTrue(videos.hasPendingVideoDimensions(true, filtering: filtering))
        XCTAssertEqual(inspected, 1)
        filtering.duration.minimumMinutes = 1
        XCTAssertFalse(videos.hasPendingVideoDimensions(false, filtering: filtering))
        XCTAssertEqual(inspected, 2)
    }

    private func fixture() -> VideoFilterDependencies {
        let suite = "neobili.filter-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return VideoFilterDependencies(duration: VideoDurationFilterSettings(defaults: defaults),
            metadata: PortraitVideoStore(defaults: defaults, metadataLoader: { _ in
                .init(dimension: .init(width: 1920, height: 1080), durationSeconds: 700)
            }))
    }

    private func video(_ id: String, dimension: VideoDimension?) -> VideoSummary {
        VideoSummary(
            bvid: id,
            aid: 1,
            cid: 1,
            title: id,
            pic: "",
            desc: "",
            duration: 1,
            pubdate: 1,
            owner: VideoOwner(mid: 1, name: "UP", face: ""),
            stat: VideoStat(view: 0, danmaku: 0, like: 0, favorite: 0, coin: 0, share: 0, reply: 0),
            dimension: dimension
        )
    }
}

private struct SuffixVideo: VideoDimensionProviding {
    let id: Int
    let dimension: VideoDimension?
    let videoDurationSeconds: Int?
    let recordInspection: () -> Void

    var dimensionLookupBVID: String? { nil }
    var skipsVideoFilters: Bool {
        recordInspection()
        return false
    }
}
