// Opt in on Simulator with OTHER_SWIFT_FLAGS='$(inherited) -DNEOBILI_VIDEO_PAGE_PROBE'.
// Timing experiments are excluded from ordinary Regression test discovery.
#if NEOBILI_VIDEO_PAGE_PROBE && targetEnvironment(simulator)
import AVFoundation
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

    func testLocalMPVWhileBrowsingDetail() async throws {
        guard !RuntimePolicy.isRegression else { throw XCTSkip("Use the isolated Debug probe command") }
        XCTAssertEqual(Bundle.main.bundleIdentifier, "com.elsterlee.NeoBili.probe")
        guard Bundle.main.bundleIdentifier == "com.elsterlee.NeoBili.probe" else { return }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        defer { previous?.makeKey() }
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "offline-video", withExtension: "mp4"))
        let file = FileManager.default.temporaryDirectory.appending(path: "detail-probe-\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: file) }
        try await extendClip(fixture, to: file)
        let cover = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 180)).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
        }
        let coverData = try XCTUnwrap(cover.jpegData(compressionQuality: 0.8))

        for trial in 1...3 {
            let suite = "neobili.native-video-page-probe.\(UUID())"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(true, forKey: DanmakuSettings.videoEnabledKey)
            defaults.set(false, forKey: PlaybackModeSettings.autoAdvanceEnabledKey)
            defaults.set(false, forKey: DetailPlaybackSettings.storageKey)
            let tags = AsyncStream<Void>.makeStream()
            tags.continuation.finish()
            let graph = try graph(defaults: defaults, tags: tags.stream, localVideo: file)
            let store = NowPlayingStore(defaults: defaults, dependencies: graph)
            let pipeline = BiliImagePipeline { _ in coverData }
            let emotes = CommentEmoteStore(notifications: NotificationCenter()) { _ in cover }
            let accountClient = AccountSessionClient(credentials: { .init(hasCredentials: false) }, save: { _, _ in },
                clear: {}, profile: { throw URLError(.notConnectedToInternet) })
            let account = AccountStore(client: accountClient, defaults: defaults, likeStore: graph.likes, monitorNetwork: false)
            let window = UIWindow(windowScene: scene)
            let host = UIHostingController(rootView: ProbeSource {
                store.open(ProbeSource.route, from: "probe-card")
            }.environment(store).environment(account).environment(ActionFeedback())
                .environment(\.applicationServices, graph.services).environment(\.videoPreparation, graph.preparation)
                .environment(\.imagePipeline, pipeline).environment(\.commentEmoteStore, emotes)
                .defaultAppStorage(defaults))
            window.rootViewController = host
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            defer {
                store.close()
                window.isHidden = true
                window.rootViewController = nil
            }
            try await Task.sleep(for: .milliseconds(200))
            store.open(ProbeSource.route, from: "probe-card")
            let model = try XCTUnwrap(store.commentsViewModel)
            // Start timing with an already populated page, even when the
            // asynchronous first request is still warming the fixture.
            let firstPage = try await graph.services.comment.comments(oid: model.oid, type: model.type, page: 1)
            for comment in (firstPage.replies ?? []).reversed() where model.comments.count < 120 {
                model.acceptSubmission(comment, root: nil)
            }
            XCTAssertEqual(model.rootRowModels.count, 120)
            try await waitUntil("native detail presentation", timeout: 15) {
                host.presentedViewController != nil && !store.awaitsPageEntrance
            }
            store.section = .comments
            store.requestPlayback()
            let player = try XCTUnwrap(store.player)
            do {
                try await waitUntil("real playback, visible danmaku and loaded comments", timeout: 15) {
                    guard player.hasRenderedFirstFrame, player.isPlaying,
                          player.currentTime > 0, let engine = player.danmaku?.engine,
                          engine.layer.sublayers?.isEmpty == false,
                          let list = self.commentCollection(in: window) else { return false }
                    list.layoutIfNeeded()
                    let frame = list.convert(list.bounds, to: window)
                    return window.bounds.contains(CGPoint(x: frame.midX, y: frame.midY))
                        && list.numberOfSections > 0 && list.numberOfItems(inSection: 0) >= 120
                        && list.contentSize.height > 5000
                }
            } catch {
                let engine = player.danmaku?.engine
                let list = commentCollection(in: window)
                let model = store.commentsViewModel
                let items = list.flatMap { $0.numberOfSections > 0 ? $0.numberOfItems(inSection: 0) : nil }
                print("VIDEO_PAGE_NATIVE setup: frame=\(player.hasRenderedFirstFrame) playing=\(player.isPlaying) time=\(player.currentTime) layers=\(engine?.layer.sublayers?.count ?? 0) section=\(store.section) commentHeight=\(list?.contentSize.height ?? -1) stagedHeight=\((list?.collectionViewLayout as? CommentCollectionLayout)?.contentHeight ?? -1) bounds=\(String(describing: list?.bounds)) items=\(items ?? -1) rows=\(model?.rootRowModels.count ?? -1) error=\(model?.errorMessage ?? "-")")
                throw error
            }
            let comments = try XCTUnwrap(commentCollection(in: window))
            let probe = PageFrameWindow()
            try await measurePlayback("comments", trial: trial, player: player, probe: probe, list: comments)

            let cell = try XCTUnwrap(comments.visibleCells.compactMap { $0 as? NativeCommentCell }.first { cell in
                cell.accessibilityElements?.contains { ($0 as? UIView)?.accessibilityLabel?.hasPrefix("查看全部") == true } == true
            })
            let button = try XCTUnwrap(cell.accessibilityElements?.compactMap { $0 as? UIView }.first {
                $0.accessibilityLabel?.hasPrefix("查看全部") == true
            })
            let page: UIViewController = try XCTUnwrap(host.presentedViewController)
            let repliesAreReady = {
                guard let replies = page.presentedViewController?.viewIfLoaded.flatMap(self.commentCollection(in:)),
                      replies.numberOfSections > 0 else { return false }
                return replies.numberOfItems(inSection: 0) >= 25 && replies.contentSize.height > 2000
            }
            let sheet = try await probe.measure(seconds: 0.6, start: {
                XCTAssertTrue(button.accessibilityActivate())
            }, isPresented: repliesAreReady)
            print("VIDEO_PAGE_NATIVE trial=\(trial) replies_open \(sheet)")
            try await waitUntil("reply sheet and loaded replies", repliesAreReady)
            let replies = try XCTUnwrap(page.presentedViewController?.viewIfLoaded.flatMap(commentCollection(in:)))
            try await measurePlayback("replies", trial: trial, player: player, probe: probe, list: replies)
            await withCheckedContinuation { continuation in
                page.dismiss(animated: false) { continuation.resume() }
            }
            try await measureSwitch(to: .description, trial: trial, store: store, player: player, probe: probe)
            try await waitUntil("introduction and recommendations") { self.descriptionCollection(in: window) != nil }
            let description = try XCTUnwrap(descriptionCollection(in: window))
            try await measurePlayback("description", trial: trial, player: player, probe: probe, list: description)
            try await measureSwitch(to: .comments, trial: trial, store: store, player: player, probe: probe)
        }
    }

    private func measureSwitch(to section: VideoPageSection, trial: Int, store: NowPlayingStore,
                               player: PlayerViewModel, probe: PageFrameWindow) async throws {
        let frameWindow = try await probe.measure(seconds: 0.6, start: {
            withAnimation(.easeInOut(duration: 0.25)) { store.section = section }
        })
        XCTAssertTrue(player.isPlaying)
        XCTAssertEqual(store.section, section)
        let phase = section == .description ? "switch_to_description" : "switch_to_comments"
        print("VIDEO_PAGE_NATIVE trial=\(trial) \(phase) \(frameWindow)")
    }

    private func measurePlayback(_ phase: String, trial: Int, player: PlayerViewModel, probe: PageFrameWindow,
                                 list: UICollectionView) async throws {
        let initialY = list.contentOffset.y
        let startTime = player.currentTime
        let scroll = try await probe.measure(seconds: 1.4, start: {}, onFrame: { elapsed in
            list.setContentOffset(CGPoint(x: 0, y: initialY + elapsed * 900), animated: false)
        })
        let travel = list.contentOffset.y - initialY
        XCTAssertGreaterThan(travel, 450)
        XCTAssertTrue(player.isPlaying)
        XCTAssertGreaterThan(player.currentTime - startTime, 0.6)
        print("VIDEO_PAGE_NATIVE trial=\(trial) \(phase) \(scroll) travel=\(Int(travel)) playbackDelta=\(player.currentTime - startTime)")
    }

    private func extendClip(_ fixture: URL, to output: URL) async throws {
        let asset = AVURLAsset(url: fixture)
        let source = try await asset.loadTracks(withMediaType: .video)
        let sourceTrack = try XCTUnwrap(source.first)
        let duration = try await asset.load(.duration)
        let composition = AVMutableComposition()
        let track = try XCTUnwrap(composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid))
        let range = CMTimeRange(start: .zero, duration: duration)
        for _ in 0..<6 {
            try track.insertTimeRange(range, of: sourceTrack, at: composition.duration)
        }
        let export = try XCTUnwrap(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
        try await export.export(to: output, as: .mp4)
    }

    private func graph(defaults: UserDefaults, tags: AsyncStream<Void>, localVideo: URL? = nil) throws -> PlaybackDependencies {
        let isolated = PlaybackDependencies.isolated(defaults: defaults)
        var services = isolated.services
        let route = ProbeSource.route
        let author = VideoOwner(mid: 5, name: route.artist ?? "", face: "")
        let stat = VideoStat(view: 70, danmaku: 0, like: 8, favorite: 2, coin: 1, share: 0, reply: 120)
        let parts = localVideo == nil ? [] : (1...8).map { VideoPart(cid: $0 + 6, page: $0, part: "第 \($0) 段", duration: 6) }
        let season: UgcSeason? = localVideo.map { _ in
            let first = UgcSeasonEpisode(episodeId: 1, aid: 9, cid: 7, bvid: route.bvid,
                                         title: "第一集", arc: nil, pages: parts)
            let second = UgcSeasonEpisode(episodeId: 2, aid: 10, cid: 15, bvid: "BVProbeSecond",
                                          title: "第二集", arc: nil, pages: nil)
            return UgcSeason(id: 1, title: "本地合集", cover: nil, mid: nil, sections: [
                UgcSeasonSection(id: 1, title: "本地分组", episodes: [first, second])
            ])
        }
        var detail = VideoDetail(bvid: "BVProbe", aid: 9, cid: 7, title: route.title ?? "", desc: "详情与列表测试",
            pic: route.cover ?? "", duration: 60, pubdate: 1, owner: author, stat: stat, pages: parts,
            tname: nil, copyright: nil, ugcSeason: season)
        #if NEOBILI_VIDEO_PAGE_CARD_SOURCE
        detail.dimension = VideoDimension(width: 1920, height: 1080)
        #endif
        let preparedDetail = detail
        let related = (1...25).map { n in
            VideoSummary(bvid: "BVRelated\(n)", aid: 100 + n, cid: n, title: "相关推荐 \(n)",
                         pic: localVideo == nil ? "" : "https://example.invalid/card-\(n).jpg",
                         desc: "", duration: 60, pubdate: 0, owner: author, stat: stat)
        }
        let comments = try (1...120).map { n in
            if localVideo != nil {
                return try JSONDecoder().decode(Comment.self, from: Data(commentJSON(id: n, isRoot: true).utf8))
            }
            return try JSONDecoder().decode(Comment.self, from: Data("""
            {"rpid":\(n),"ctime":1,"like":3,"rcount":1,"member":{"uname":"读者\(n)","avatar":""},
             "content":{"message":"00:34 这个片段值得反复看。评论第 \(n) 条。"},
             "replies":[{"rpid":\(1000+n),"ctime":2,"like":1,"rcount":0,"member":{"uname":"回复","avatar":""},
                         "content":{"message":"02:15 这里也有同样的细节。"}}]}
            """.utf8))
        }
        services.comment.commentsOperation = { _, _, _, _ in
            CommentPage(page: .init(num: 1, size: comments.count, count: comments.count), replies: comments)
        }
        if localVideo != nil {
            let replies = (1...25).map { commentJSON(id: 3_000 + $0, isRoot: false) }.joined(separator: ",")
            let replyPage = try JSONDecoder().decode(CommentReplyPage.self, from: Data("""
            {"page":{"num":1,"size":25,"count":25},"replies":[\(replies)]}
            """.utf8))
            services.comment.commentRepliesOperation = { _, _, _, _ in replyPage }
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
        {"quality":32,"durl":[{"url":"\(localVideo?.absoluteString ?? "https://example.invalid/probe.mp4")","length":\(localVideo == nil ? 60_000 : 36_000)}]}
        """.utf8))
        let sessionID = services.session.currentID()
        let cache = VideoPreparationCache(detailLoader: { _ in preparedDetail }, playbackLoader: { _, _ in payload },
                                         scrollPrefetchEnabled: { false }, sessionProvider: { sessionID })
        var graph = PlaybackDependencies(services: services, preparation: cache, progress: isolated.progress,
                                         likes: isolated.likes, systemMedia: isolated.systemMedia)
        if localVideo != nil {
            graph.loadDanmaku = { _ in
                (0..<720).map { index in
                    DanmakuItem(time: Double(index) * 0.05, text: "本地弹幕 \(index) 空间与时间",
                                mode: 1, color: index.isMultiple(of: 2) ? 0xFFFFFF : 0xF0C458)
                }
            }
        }
        return graph
    }

    private func waitUntil(_ milestone: String = "page readiness", timeout: TimeInterval = 6,
                           _ condition: () -> Bool) async throws {
        let deadline = CACurrentMediaTime() + timeout
        while !condition() {
            guard CACurrentMediaTime() < deadline else {
                XCTFail("Timed out waiting for \(milestone)")
                throw URLError(.timedOut, userInfo: [NSLocalizedDescriptionKey: "Timed out waiting for \(milestone)"])
            }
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

    private func descriptionCollection(in view: UIView) -> UICollectionView? {
        if let list = view as? UICollectionView, list.collectionViewLayout is UICollectionViewCompositionalLayout,
           list.numberOfSections == 3, list.numberOfItems(inSection: 1) == 25 { return list }
        for child in view.subviews {
            if let list = descriptionCollection(in: child) { return list }
        }
        return nil
    }

    private func commentJSON(id: Int, isRoot: Bool) -> String {
        let replies = isRoot ? """
            ,"replies":[\(commentJSON(id: id + 1_000, isRoot: false)),\(commentJSON(id: id + 2_000, isRoot: false))]
            """ : ""
        return """
        {"rpid":\(id),"ctime":1,"like":3,"rcount":\(isRoot ? 25 : 0),
         "member":{"mid":\(id),"uname":"读者\(id)","avatar":"https://i0.hdslb.com/fixture/avatar-\(id % 8).jpg"},
         "content":{"message":"00:34 这个片段值得反复看。[探针] 评论第 \(id) 条。[探针]",
                    "emote":{"[探针]":{"url":"https://i0.hdslb.com/fixture/emote-\(id % 4).png","meta":{"size":1}}},
                    "pictures":[{"img_src":"https://i0.hdslb.com/fixture/image-\(id % 12).jpg","img_width":320,"img_height":180}]}
         \(replies)}
        """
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
        var startPeriod: CFTimeInterval = 0
        var synchronousTime: CFTimeInterval = 0
        var firstCallback: CFTimeInterval?
        var firstPresented: CFTimeInterval?
        var arrivals: [CFTimeInterval] = []
        var scheduled: [CFTimeInterval] = []
        var endTime: CFTimeInterval = 0
        var finished = false
        var stalls: [Int] = []
        let stallMonitor = StallMonitor { event in
            if startTime != nil && !finished { stalls.append(event.durationMs) }
        }
        stallMonitor.setActive(true)
        defer { stallMonitor.setActive(false) }
        let log = Self.log
        let id = OSSignpostID(log: log)
        let completion = AsyncStream<Void>.makeStream()
        defer { completion.continuation.finish() }
        let timeout = Task {
            try await Task.sleep(for: .seconds(8))
            completion.continuation.finish()
        }
        defer { timeout.cancel() }
        sample = { link in
            let now = CACurrentMediaTime()
            guard let started = startTime else {
                if warmupIntervals >= 3 {
                    os_signpost(.begin, log: log, name: "VideoPageFrameWindow", signpostID: id)
                    startTime = CACurrentMediaTime()
                    startPeriod = link.targetTimestamp - link.timestamp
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
                endTime = elapsed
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
        let points = [0] + arrivals + [endTime]
        let gaps = zip(points, points.dropFirst()).map { ($1 - $0) * 1000 }.sorted()
        let nominal = scheduled.sorted()
        let scheduledMilliseconds = (nominal.isEmpty ? startPeriod : nominal[nominal.count / 2]) * 1000
        let firstHostMilliseconds: Double = firstPresented.map { $0 * 1000 } ?? -1
        let late = gaps.count { $0 > 1.5 * scheduledMilliseconds }
        // Include the final callback's real arrival even when the operation
        // takes longer than the whole requested window.
        return String(format: "callbacks=%ld actionMs=%.2f firstMs=%.2f p95GapMs=%.2f maxGapMs=%.2f scheduledMs=%.2f firstObservedHostMs=%.2f lateGaps=%ld stalls=%ld stallTotalMs=%ld",
                      arrivals.count, synchronousTime * 1000, firstCallback * 1000,
                      gaps[Int(Double(gaps.count - 1) * 0.95)], gaps.last ?? 0, scheduledMilliseconds,
                      firstHostMilliseconds, late, stalls.count, stalls.reduce(0, +))
    }

    @objc private func tick(_ link: CADisplayLink) {
        sample?(link)
    }
}
#endif
