// Opt in on Simulator with OTHER_SWIFT_FLAGS='$(inherited) -DNEOBILI_VIDEO_PAGE_PROBE'.
// Timing experiments are excluded from ordinary Regression test discovery.
#if NEOBILI_VIDEO_PAGE_PROBE && targetEnvironment(simulator)
import os.signpost
import SwiftUI
import XCTest
@testable import NeoBili
@testable import NeoBiliDomain

@MainActor
final class VideoPagePerformanceProbeTests: XCTestCase {
    func testNativeZoomAndCommentScroll() async throws {
        guard RuntimePolicy.isRegression else {
            XCTFail("Run the probe with the isolated Regression configuration")
            return
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        defer { previous?.makeKey() }

        for trial in 1...3 {
            let suite = "neobili.video-page-probe.\(UUID())"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let tags = AsyncStream<Void>.makeStream()
            defer { tags.continuation.finish() }
            let graph = try graph(defaults: defaults, tags: tags.stream)
            let store = NowPlayingStore(defaults: defaults, dependencies: graph)
            let window = UIWindow(windowScene: scene)
            let route = ProbeSource.route
            let open = { store.open(route, from: "probe-card") }
            let content = ProbeSource(open: open).environment(store).environment(AccountStore())
                .environment(ActionFeedback()).environment(\.applicationServices, graph.services)
                .environment(\.videoPreparation, graph.preparation)
            #if NEOBILI_VIDEO_PAGE_CARD_SOURCE
            let coverSize = CGSize(width: 320, height: 180)
            let cover = UIGraphicsImageRenderer(size: coverSize).jpegData(withCompressionQuality: 0.8) { context in
                UIColor.systemTeal.setFill()
                context.fill(CGRect(origin: .zero, size: coverSize))
            }
            let pipeline = BiliImagePipeline { _ in cover }
            let host = UIHostingController(rootView: content.environment(\.imagePipeline, pipeline))
            #else
            let host = UIHostingController(rootView: content)
            #endif
            window.rootViewController = host
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            defer {
                store.close()
                window.isHidden = true
                window.rootViewController = nil
            }
            // Let initial mounting of the source card finish outside the measured window.
            try await Task.sleep(for: .milliseconds(200))
            #if NEOBILI_VIDEO_PAGE_CARD_SOURCE
            let coverURL = try XCTUnwrap(route.secureCoverURL)
            let pixels = try XCTUnwrap(ImagePixelSize(points: CGSize(width: VideoListCardLayout.imageWidth,
                                                                     height: VideoListCardLayout.imageWidth * 9 / 16),
                                                     scale: window.traitCollection.displayScale))
            // The real card has received a layout proposal and completed its thumbnail load.
            try await waitUntil { pipeline.cache.cachedImage(for: coverURL, pixelSize: pixels) != nil }
            #endif
            let probe = PageFrameWindow()
            let entrance = try await probe.measure(seconds: 0.5, start: open, isPresented: {
                host.presentedViewController?.viewIfLoaded?.window === window
            })
            let mounted = commentCollection(in: window) != nil
            let hasDetail = store.detailViewModel?.detail != nil
            let ownerReady = store.detailViewModel?.ownerCard != nil
            tags.continuation.finish()
            print("VIDEO_PAGE_PROBE trial=\(trial) entrance \(entrance) source=\(ProbeSource.sourceName) commentsMounted=\(mounted) detailReady=\(hasDetail) ownerReadyWhileTagsHeld=\(ownerReady)")

            try await waitUntil { store.detailViewModel?.ownerCard != nil && host.presentedViewController?.transitionCoordinator == nil }
            let player = try XCTUnwrap(store.player)
            let send = try XCTUnwrap(player.session.onEvent)
            send(.firstFrame)
            send(.playing(true))
            XCTAssertTrue(player.hasRenderedFirstFrame)
            store.section = .comments
            try await waitUntil {
                guard let list = self.commentCollection(in: window) else { return false }
                return list.numberOfSections > 0 && list.numberOfItems(inSection: 0) >= 120 && list.contentSize.height > 5000
            }
            let list = try XCTUnwrap(commentCollection(in: window))
            let initialY = list.contentOffset.y
            var lastClockTick = -1
            let scroll = try await probe.measure(seconds: 2, start: {}, onFrame: { elapsed in
                let tick = Int(elapsed * 10)
                if tick != lastClockTick {
                    lastClockTick = tick
                    send(.position(Double(tick) / 10))
                    send(.buffered(3))
                }
                list.setContentOffset(CGPoint(x: 0, y: initialY + elapsed * 900), animated: false)
            })
            let travel = list.contentOffset.y - initialY
            XCTAssertGreaterThan(travel, 1200)
            print("VIDEO_PAGE_PROBE trial=\(trial) scroll \(scroll) travel=\(Int(travel)) rows=\(list.numberOfItems(inSection: 0))")
        }
    }

    private func graph(defaults: UserDefaults, tags: AsyncStream<Void>) throws -> PlaybackDependencies {
        let isolated = PlaybackDependencies.isolated(defaults: defaults)
        var services = isolated.services
        let route = ProbeSource.route
        let author = VideoOwner(mid: 5, name: route.artist ?? "", face: "")
        let stat = VideoStat(view: 70, danmaku: 0, like: 8, favorite: 2, coin: 1, share: 0, reply: 120)
        var detail = VideoDetail(bvid: "BVProbe", aid: 9, cid: 7, title: route.title ?? "", desc: "详情与列表测试",
            pic: route.cover ?? "", duration: 60, pubdate: 1, owner: author, stat: stat, pages: [], tname: nil, copyright: nil, ugcSeason: nil)
        #if NEOBILI_VIDEO_PAGE_CARD_SOURCE
        detail.dimension = VideoDimension(width: 1920, height: 1080)
        #endif
        let preparedDetail = detail
        let related = (1...25).map { n in
            VideoSummary(bvid: "BVRelated\(n)", aid: 100 + n, cid: n, title: "相关推荐 \(n)", pic: "",
                         desc: "", duration: 60, pubdate: 0, owner: author, stat: stat)
        }
        let comments = try (1...120).map { n in
            try JSONDecoder().decode(Comment.self, from: Data("""
            {"rpid":\(n),"ctime":1,"like":3,"rcount":1,"member":{"uname":"读者\(n)","avatar":""},
             "content":{"message":"00:34 这个片段值得反复看。评论第 \(n) 条。"},
             "replies":[{"rpid":\(1000+n),"ctime":2,"like":1,"rcount":0,"member":{"uname":"回复","avatar":""},
                         "content":{"message":"02:15 这里也有同样的细节。"}}]}
            """.utf8))
        }
        services.comment.commentsOperation = { _, _, _, _ in
            CommentPage(page: .init(num: 1, size: comments.count, count: comments.count), replies: comments)
        }
        services.video.appRelatedPageOperation = { _, _, _, _, _, _ in
            AppRelatedPage(videos: related, canLoadMore: false, hasRelatedModule: true)
        }
        services.video.videoTagsOperation = { _ in
            for await _ in tags {}
            return []
        }
        services.video.memberCardOperation = { _ in MemberCard(follower: 99, archiveCount: 3) }
        services.video.videoRelationOperation = { _, _ in
            VideoRelation(attention: false, favorite: false, like: false, dislike: false, coin: 0)
        }
        let payload = try JSONDecoder().decode(PlayURLData.self, from: Data("""
        {"quality":32,"durl":[{"url":"https://example.invalid/probe.mp4","length":60000}]}
        """.utf8))
        let sessionID = services.session.currentID()
        let cache = VideoPreparationCache(detailLoader: { _ in preparedDetail }, playbackLoader: { _, _ in payload },
                                         scrollPrefetchEnabled: { false }, sessionProvider: { sessionID })
        return PlaybackDependencies(services: services, preparation: cache, progress: isolated.progress,
                                    likes: isolated.likes, systemMedia: isolated.systemMedia)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = CACurrentMediaTime() + 6
        while !condition() {
            guard CACurrentMediaTime() < deadline else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func commentCollection(in view: UIView) -> UICollectionView? {
        if let list = view as? UICollectionView, list.collectionViewLayout is CommentCollectionLayout { return list }
        for child in view.subviews {
            if let list = commentCollection(in: child) { return list }
        }
        return nil
    }
}

private struct ProbeSource: View {
    @Namespace private var zoom
    let open: () -> Void

    #if NEOBILI_VIDEO_PAGE_CARD_SOURCE
    static let sourceName = "VideoListCard"
    static let route = VideoDetailRoute(bvid: "BVProbe", cid: 7, cover: "https://example.invalid/probe-cover.jpg",
        title: "沿着江岸走进春天，在清晨的薄雾中记录城市苏醒的瞬间",
        artist: "记录生活的摄影师", aid: 9)
    #else
    static let sourceName = "gray"
    static let route = VideoDetailRoute(bvid: "BVProbe", cid: 7, title: "本地回放", artist: "测试", aid: 9)
    #endif

    @ViewBuilder private var card: some View {
        #if NEOBILI_VIDEO_PAGE_CARD_SOURCE
        Button(action: open) {
            VideoListCard(coverURL: Self.route.secureCoverURL, title: Self.route.title ?? "",
                          author: Self.route.artist ?? "", playCount: 70, durationText: "1:00",
                          animatesEntrance: false)
        }
        .buttonStyle(CardPressStyle(cornerRadius: VideoListCardLayout.cardCornerRadius))
        .padding(.horizontal, VideoListCardLayout.pageHorizontalInset)
        #else
        Color.gray.frame(width: 160, height: 100)
        #endif
    }

    var body: some View {
        card.videoTransitionSource("probe-card", in: zoom)
            .videoPagePresenter(namespace: zoom)
    }
}

/// First obtain three stable source-card frame intervals. Start the operation inside the next
/// display callback, so the first measured gap includes synchronous work and its following layout.
@MainActor
private final class PageFrameWindow: NSObject {
    private static let log = OSLog(subsystem: "com.elsterlee.NeoBili.probe", category: .pointsOfInterest)
    private var sample: ((CADisplayLink) -> Void)?

    func measure(seconds: CFTimeInterval, start: @escaping () -> Void,
                 isPresented: (() -> Bool)? = nil,
                 onFrame: ((CFTimeInterval) -> Void)? = nil) async throws -> String {
        var warmupIntervals = 0
        var previousWarmup: CFTimeInterval?
        var startTime: CFTimeInterval?
        var synchronousTime: CFTimeInterval = 0
        var firstCallback: CFTimeInterval?
        var firstPresented: CFTimeInterval?
        var arrivals: [CFTimeInterval] = []
        var scheduled: [CFTimeInterval] = []
        let log = Self.log
        let id = OSSignpostID(log: log)
        let completion = AsyncStream<Void>.makeStream()
        defer { completion.continuation.finish() }
        let timeout = Task {
            try await Task.sleep(for: .seconds(8))
            completion.continuation.finish()
        }
        defer { timeout.cancel() }
        var finished = false
        sample = { link in
            let now = CACurrentMediaTime()
            guard let started = startTime else {
                if warmupIntervals >= 3 {
                    os_signpost(.begin, log: log, name: "VideoPageFrameWindow", signpostID: id)
                    startTime = CACurrentMediaTime()
                    start()
                    synchronousTime = CACurrentMediaTime() - (startTime ?? now)
                    return
                }
                if let previousWarmup {
                    let duration = link.targetTimestamp - link.timestamp
                    let elapsed = now - previousWarmup
                    warmupIntervals = elapsed >= duration * 0.5 && elapsed <= duration * 1.5 ? warmupIntervals + 1 : 0
                }
                previousWarmup = now
                return
            }
            guard !finished else { return }
            let elapsed = now - started
            if firstCallback == nil { firstCallback = elapsed }
            if firstPresented == nil, isPresented?() == true { firstPresented = elapsed }
            if elapsed > seconds {
                finished = true
                os_signpost(.end, log: log, name: "VideoPageFrameWindow", signpostID: id)
                completion.continuation.finish()
            } else {
                arrivals.append(elapsed)
                scheduled.append(link.targetTimestamp - link.timestamp)
                onFrame?(elapsed)
            }
        }
        let link = FeedScrollProbe.makeDisplayLink(target: self, selector: #selector(tick(_:)))
        defer { link.invalidate(); sample = nil }
        for await _ in completion.stream {}
        guard finished, let firstCallback else { throw URLError(.timedOut) }
        let points = [0] + arrivals + [seconds]
        let gaps = zip(points, points.dropFirst()).map { ($1 - $0) * 1000 }.sorted()
        let nominal = scheduled.sorted()
        let scheduledMilliseconds: Double = nominal.isEmpty ? 0 : nominal[nominal.count / 2] * 1000
        let firstHostMilliseconds: Double = firstPresented.map { $0 * 1000 } ?? -1
        // The prefix and tail of the requested window are included in the gap distribution.
        // firstMs stays uncensored even if no callback occurs in that window.
        return String(format: "callbacks=%ld actionMs=%.2f firstMs=%.2f p95GapMs=%.2f maxGapMs=%.2f scheduledMs=%.2f firstObservedHostMs=%.2f",
                      arrivals.count, synchronousTime * 1000, firstCallback * 1000,
                      gaps[Int(Double(gaps.count - 1) * 0.95)], gaps.last ?? 0, scheduledMilliseconds,
                      firstHostMilliseconds)
    }

    @objc private func tick(_ link: CADisplayLink) {
        sample?(link)
    }
}
#endif
