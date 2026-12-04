@testable import NeoBiliData
@testable import NeoBiliDomain
import SwiftUI
import XCTest
@testable import NeoBili

@MainActor
final class HomeLargeCardTests: XCTestCase {
    private func video(_ id: Int, large: Bool = false, imageURL: String = "") -> VideoSummary {
        var v = VideoSummary(bvid: "fixture-\(id)",aid:id,cid:id,title:large ? "抹茶冰淇淋选购指南" : "普通推荐视频 \(id)",
            pic:imageURL,desc:"",duration:241,pubdate:0,owner:.init(mid:1,name:"测试 UP 主",face:imageURL),
            stat:.init(view:109000,danmaku:118,like:4598,favorite:0,coin:0,share:0,reply:0))
        v.isLargeRecommendationCard = large
        v.recommendationBadge = "4万点赞"
        v.playbackEntry = .recommendation(trackID:"fixture-track",reportFlowData:nil)
        return v
    }

    #if NEOBILI_REGRESSION
    func testUnchangedRowsSkipPreparationAndContentAndEnvironmentChangesReconfigure() throws {
        let collection = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout())
        let coordinator = HomeFeedCollection.Coordinator()
        coordinator.attach(collection)
        let source = try XCTUnwrap(collection.dataSource as? UICollectionViewDiffableDataSource<HomeFeedCollection.Section, String>)
        let videos = (0..<1_000).map { video($0) }
        let rows = HomeFeedRow.group(videos.map(HomeFeedItem.video))
        coordinator.apply(rows)
        XCTAssertEqual(coordinator.rowPreparationCount, 1)
        // Rebuild each input like HomeViewModel.feedRows does; do not benchmark
        // only Array's shared-buffer equality shortcut.
        let equivalentRows = (0..<100).map { _ in HomeFeedRow.group(videos.map(HomeFeedItem.video)) }
        let start = ProcessInfo.processInfo.systemUptime
        for input in equivalentRows { coordinator.apply(input) }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        XCTAssertEqual(coordinator.rowPreparationCount, 1, "Unrelated page updates must not rebuild the item index")
        XCTAssertEqual(source.snapshot().numberOfItems, 1_000)
        print("UNCHANGED_FEED_APPLY cards=1000 updates=100 preparations=0 elapsed=\(elapsed)")

        // The same IDs can carry new metadata or a different layout kind.
        var changed = videos
        changed[1].isLargeRecommendationCard = true
        changed[1].recommendationBadge = "更新后的标签"
        let changedRows = HomeFeedRow.group(changed.map(HomeFeedItem.video))
        coordinator.apply(changedRows)
        XCTAssertEqual(coordinator.rowPreparationCount, 2)
        XCTAssertEqual(source.snapshot().numberOfSections, 3)
        XCTAssertEqual(source.snapshot().itemIdentifiers,
            ([0, 2, 1] + Array(3..<1_000)).map { "video-fixture-\($0)" })

        coordinator.update(environment: EnvironmentValues(), hidesPortraitVideos: true)
        coordinator.apply(changedRows)
        XCTAssertEqual(coordinator.rowPreparationCount, 3, "Environment changes still reconfigure unchanged rows")
        coordinator.apply(changedRows)
        XCTAssertEqual(coordinator.rowPreparationCount, 3)
    }

    #endif

    #if NEOBILI_VIDEO_PAGE_PROBE && NEOBILI_REGRESSION && targetEnvironment(simulator)
    func testLongFeedPaginationWhileScrolling() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let suite = "home-scroll-probe.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let filtering = VideoFilterDependencies(duration: .init(defaults: defaults),
                                               metadata: .init(defaults: defaults, loader: { _ in nil }))
        let imageURL = "https://example.invalid/home-probe.jpg"
        let image = UIGraphicsImageRenderer(size: .init(width: 256, height: 192)).jpegData(withCompressionQuality: 0.8) {
            UIColor.systemTeal.setFill()
            $0.fill(.init(x: 0, y: 0, width: 256, height: 192))
        }
        let session = UUID()
        let seedCount = 1_000
        let pageSize = 20
        let videos = (0..<(seedCount + 3 * pageSize)).map { index in
            var card = video(index, large: index % 17 == 8, imageURL: imageURL)
            card.dimension = .init(width: 1280, height: 720, rotate: 0)
            return card
        }
        let seed = Array(videos.prefix(seedCount))
        let began = CACurrentMediaTime()
        var pendingChecks = 0
        for _ in 0..<100 where seed.hasPendingVideoDimensions(false, filtering: filtering) { pendingChecks += 1 }
        let elapsed = (CACurrentMediaTime() - began) * 1_000
        XCTAssertEqual(pendingChecks, 0)
        print("HOME_FILTER_PROBE cards=\(seed.count) checks=100 totalMs=\(elapsed)")
        let model = HomeViewModel(defaults: defaults, filtering: filtering,
            currentAccount: { .init(hasAppCredential: false) }, currentSessionID: { session },
            fetchRecommendations: { request in
                let end = min(seedCount + request.pageIndex * pageSize, videos.count)
                let start = request.pageIndex == 0 ? 0 : end - pageSize
                return .init(videos: Array(videos[start..<end]), nextRequest: end < videos.count ? request.next() : nil)
            })
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: HomeView(viewModel: model)
            .environment(AccountStore(monitorNetwork: false)).environment(NowPlayingStore()).environment(ActionFeedback())
            .environment(\.imagePipeline, BiliImagePipeline { _ in image }).defaultAppStorage(defaults))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        func feed(in view: UIView) -> HomeFeedCollectionView? {
            if let list = view as? HomeFeedCollectionView { return list }
            return view.subviews.lazy.compactMap { feed(in: $0) }.first
        }
        let deadline = CACurrentMediaTime() + 8
        while (feed(in: host.view)?.contentSize.height ?? 0) < 50_000 && CACurrentMediaTime() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let list = try XCTUnwrap(feed(in: host.view))
        let data = try XCTUnwrap(list.dataSource as? UICollectionViewDiffableDataSource<HomeFeedCollection.Section, String>)
        XCTAssertEqual(data.snapshot().numberOfItems, seedCount)
        for trial in 1...3 {
            let end = list.contentSize.height - list.bounds.height
            let start = end - 2_100
            list.setContentOffset(.init(x: 0, y: start), animated: false)
            list.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(350))
            let frames = try await PageFrameWindow().measure(seconds: 1.6, start: {}, onFrame: { elapsed in
                list.setContentOffset(.init(x: 0, y: min(end, start + elapsed * 1_500)), animated: false)
            })
            let count = data.snapshot().numberOfItems
            XCTAssertEqual(count, seedCount + trial * pageSize)
            print("HOME_PAGE_PROBE trial=\(trial) cards=\(count) \(frames)")
        }
    }
    #endif

    func testLargeTitleIsSingleLineAndBadgeSurvivesCardReuse() {
        let card = NativeHomeVideoCard.CardView(resolveAvatar: { _ in nil })
        card.frame = CGRect(x: 0, y: 0, width: 386, height: 278)
        for large in [true, false, true] {
            card.configure(video: video(1, large: large), titleWidth: 370, dynamicTypeSize: .large, scale: 3,
                           aspectRatio: large ? HomeCardLayout.largeCoverAspectRatio : HomeCardLayout.coverAspectRatio)
            card.layoutIfNeeded()
            let title = card.subviews.first { $0.accessibilityIdentifier == "home.card.title" } as? UILabel
            let badge = card.subviews.first { $0.accessibilityIdentifier == "home.recommendation.badge" } as? UILabel
            XCTAssertEqual(title?.numberOfLines, large ? 1 : 2)
            XCTAssertEqual(badge?.text, "4万点赞")
            XCTAssertEqual(badge?.isHidden, false)
        }
    }

    func testLargeCoverStatsPixelsDoNotMoveWhenPlaybackStarts() {
        let v = video(1, large: true)
        func render(_ playing: Bool) -> UIImage {
            let host = UIHostingController(rootView: HomeLargeCoverOverlay(video: v, isPlaying: playing))
            host.view.frame = CGRect(x: 0, y: 0, width: 386, height: 217)
            host.view.backgroundColor = .clear
            host.view.layoutIfNeeded()
            return UIGraphicsImageRenderer(bounds: host.view.bounds).image { context in
                host.view.layer.render(in: context.cgContext)
            }
        }
        let still = render(false), playing = render(true)
        let rect = CGRect(x: 0, y: 0, width: 250 * still.scale, height: 217 * still.scale)
        let a = still.cgImage?.cropping(to: rect), b = playing.cgImage?.cropping(to: rect)
        XCTAssertNotNil(a); XCTAssertNotNil(b)
        XCTAssertEqual(a.map { UIImage(cgImage: $0).pngData() }, b.map { UIImage(cgImage: $0).pngData() })
        for (name, image) in [("cover-idle", still), ("cover-playing", playing)] {
            let attachment = XCTAttachment(image: image)
            attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
        }
    }

    func testMixedCardRowsFillNormalPairsAndKeepLargeCardsAlone() {
        let items=[video(1),video(2,large:true),video(3),video(4),video(5,large:true)]
        let rows=HomeFeedRow.group(items.map(HomeFeedItem.video))
        XCTAssertEqual(HomeFeedRow.collectionItems(rows).map(\.id), [1, 3, 2, 5, 4].map { "video-fixture-\($0)" })
        let sizes=rows.compactMap { row -> Int? in if case .videos(let v)=row {return v.count};return nil }
        XCTAssertEqual(sizes,[2,1,1,1])
    }

    func testVisibleLayoutAndScreenshotsInLightDarkAndLandscape() async throws {
        let scene=try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap {$0 as? UIWindowScene}.first)
        let previous=scene.keyWindow
        let window=UIWindow(windowScene:scene)
        defer { window.isHidden=true;window.rootViewController=nil;previous?.makeKey() }
        let videos=[video(1,large:true),video(2),video(3),video(4,large:true),video(5)]
        let model=HomeViewModel(fetchRecommendations:{_ in .init(videos:[],nextRequest:nil)})
        let host=UIHostingController(rootView:HomeFeedCollection(rows:HomeFeedRow.group(videos.map(HomeFeedItem.video)),
            viewModel:model,hidesPortraitVideos:false,isRefreshing:false,isInteractionEnabled:true,
            refreshDistance:100,controller:HomeFeedScrollController(),onRefresh:{},onOpenLastSeen:{})
            .environment(AccountStore(monitorNetwork:false)).environment(NowPlayingStore()).environment(ActionFeedback()))
        window.rootViewController=host;window.makeKeyAndVisible()
        func find(_ view:UIView)->UICollectionView? {
            if let v=view as? UICollectionView {return v}
            return view.subviews.lazy.compactMap(find).first
        }
        for (name,size,style) in [("light",CGSize(width:402,height:874),UIUserInterfaceStyle.light),
                                  ("dark",CGSize(width:402,height:874),.dark),
                                  ("landscape",CGSize(width:874,height:402),.light)] {
            window.frame=CGRect(origin:.zero,size:size);window.overrideUserInterfaceStyle=style
            host.view.frame=window.bounds;window.layoutIfNeeded()
            try await Task.sleep(for:.milliseconds(250))
            let collection=try XCTUnwrap(find(host.view));collection.collectionViewLayout.invalidateLayout();collection.layoutIfNeeded()
            let big=try XCTUnwrap(collection.collectionViewLayout.layoutAttributesForItem(at:IndexPath(item:0,section:0)))
            let left=try XCTUnwrap(collection.collectionViewLayout.layoutAttributesForItem(at:IndexPath(item:0,section:1)))
            let right=try XCTUnwrap(collection.collectionViewLayout.layoutAttributesForItem(at:IndexPath(item:1,section:1)))
            XCTAssertEqual(big.frame.width,collection.bounds.width-16,accuracy:1)
            XCTAssertEqual(left.frame.width,right.frame.width,accuracy:1)
            XCTAssertLessThan(left.frame.width,big.frame.width*0.6)
            XCTAssertEqual(left.frame.minY,right.frame.minY,accuracy:1)
            XCTAssertGreaterThanOrEqual(left.frame.minY,big.frame.maxY)
            let image=UIGraphicsImageRenderer(bounds:window.bounds).image {_ in window.drawHierarchy(in:window.bounds,afterScreenUpdates:true)}
            let attachment=XCTAttachment(image:image);attachment.name="home-large-card-\(name)";attachment.lifetime = .keepAlways;add(attachment)
            let path=FileManager.default.temporaryDirectory.appendingPathComponent("home-large-card-\(name).png")
            try image.pngData()?.write(to:path)
        }
    }

    func testSilentPreviewDoesNotAcquireAudioOutputAndUsesInlineWatchSource() {
        var config=VideoPlaybackConfiguration.fastStart;config.silentPreview=true
        let options=Dictionary(uniqueKeysWithValues:MPVPlaybackOptions.make(configuration:config,isSimulator:true,httpHeaderFields:""))
        XCTAssertEqual(options["mute"],"yes");XCTAssertEqual(options["ao"],"null")
        XCTAssertNil(options["audio-exclusive"])
        XCTAssertNil(Dictionary(uniqueKeysWithValues:MPVPlaybackOptions.make(configuration:.fastStart,isSimulator:true,httpHeaderFields:"")).first { $0.key=="ao" })
        let report=PlaybackWatchReport(position:151,watchedTime:140,pausedTime:0,maximumPosition:151,duration:241,
            startTimestamp:0,sourceFields:["from":"76","spmid":"tm.recommend.0.0"],isInlinePreview:true)
        XCTAssertEqual(report.mobileParameters["auto_play"],"2")
        XCTAssertEqual(report.mobileParameters["from"],"76")
        XCTAssertEqual(report.mobileParameters["played_time"],"140")
        XCTAssertEqual(report.mobileParameters["last_play_progress_time"],"151")
    }

    func testScrollingMixedCardsKeepsVisibleIdentityAndGeometry() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        let videos = (0..<120).map { video($0, large: $0 % 17 == 8) }
        let model = HomeViewModel(fetchRecommendations: { _ in .init(videos: [], nextRequest: nil) })
        let host = UIHostingController(rootView: HomeFeedCollection(
            rows: HomeFeedRow.group(videos.map(HomeFeedItem.video)), viewModel: model,
            hidesPortraitVideos: false, isRefreshing: false, isInteractionEnabled: true,
            refreshDistance: 100, controller: HomeFeedScrollController(), onRefresh: {}, onOpenLastSeen: {})
            .environment(AccountStore(monitorNetwork: false)).environment(NowPlayingStore()).environment(ActionFeedback())
            .environment(\.videoCardAnimationOverrides, VideoCardAnimationOverrides(enter: false, exit: false)))
        window.rootViewController = host
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        func descendants<T: UIView>(_ view: UIView, of type: T.Type) -> [T] {
            (view as? T).map { [$0] } ?? view.subviews.flatMap { descendants($0, of: type) }
        }
        let collection = try XCTUnwrap(descendants(host.view, of: UICollectionView.self).first)
        let source = try XCTUnwrap(collection.dataSource as? UICollectionViewDiffableDataSource<HomeFeedCollection.Section, String>)
        XCTAssertEqual(source.snapshot().itemIdentifiers, videos.map { HomeFeedItem.video($0).id })
        XCTAssertEqual(collection.numberOfSections, 15, "Seven large cards separate eight runs of normal cards")
        let byID = Dictionary(uniqueKeysWithValues: videos.map { (HomeFeedItem.video($0).id, $0) })
        var observedCells = Set<ObjectIdentifier>()
        var observations = 0
        var transientMismatches = 0
        func inspect(assertStable: Bool) throws {
            for path in collection.indexPathsForVisibleItems {
                guard let id = source.itemIdentifier(for: path), let video = byID[id],
                      let cell = collection.cellForItem(at: path), cell.frame.intersects(collection.bounds) else { continue }
                observedCells.insert(ObjectIdentifier(cell))
                let cards = descendants(cell, of: NativeHomeVideoCard.CardView.self)
                let matches = cards.count == 1 && cards[0].accessibilityLabel?.hasPrefix(video.title + "，") == true
                    && abs(cards[0].bounds.width - cell.bounds.width) < 1
                    && abs(cards[0].bounds.height - cell.bounds.height) < 1
                observations += 1
                if !matches { transientMismatches += 1 }
                if assertStable { XCTAssertTrue(matches, "Visible card \(id) must match its cell immediately after rendering; card bounds \(cards.first?.bounds ?? .zero), cell \(cell.bounds)") }
            }
        }
        let start = ProcessInfo.processInfo.systemUptime
        let maximum = max(0, collection.contentSize.height - collection.bounds.height)
        let offsets = Array(stride(from: CGFloat(0), through: min(maximum, 6000), by: CGFloat(180)))
        for offset in offsets + offsets.reversed() {
            collection.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
            collection.layoutIfNeeded()
            try inspect(assertStable: false)
            // One frame, rather than waiting for a visibly broken cell to settle.
            try await Task.sleep(for: .milliseconds(16))
            try inspect(assertStable: true)
        }
        XCTAssertGreaterThan(observations, 100)
        XCTAssertEqual(transientMismatches, 0, "The immediate layout pass must not expose a previous card or size")
        XCTAssertLessThan(observedCells.count, videos.count, "Exercise cell reuse, not only initial creation")
        let metrics = "sections=\(collection.numberOfSections), uniqueCells=\(observedCells.count), observations=\(observations), transientMismatches=\(transientMismatches), elapsed=\(ProcessInfo.processInfo.systemUptime - start)"
        print("MIXED_FEED_SCROLL \(metrics)")
        let attachment = XCTAttachment(string: metrics)
        attachment.name = "mixed-feed-scroll-metrics"; attachment.lifetime = .keepAlways; add(attachment)
    }

    func testLeavingCardCancelsLateManifestAndNoPlaybackIsReported() async throws {
        let gate=PreviewGate()
        let preview=HomeInlinePreview(loader:{_,_,_ in await gate.wait();return (1,.init(video:.init(primary:URL(string:"https://example.invalid/video")!,backups:[]),audio:nil,duration:241))})
        preview.select(video(1,large:true))
        try await Task.sleep(for:.milliseconds(300))
        preview.stop();await gate.release()
        try await Task.sleep(for:.milliseconds(30))
        XCTAssertNil(preview.videoID);XCTAssertNil(preview.session)
        XCTAssertFalse(preview.hasFirstFrame)
    }

    func testSilentPreviewReportsOnlyAdvancingPlaybackAndFinishesOnce() async throws {
        var time=0.0
        let recorder=PreviewReports()
        let loaded=expectation(description:"preview manifest ready")
        let preview=HomeInlinePreview(loader:{_,_,_ in
            (1,.init(video:.init(primary:URL(string:"https://example.invalid/video")!,backups:[]),audio:nil,duration:241))
        },clock:{time},reporter:{await recorder.append($0)},opener:{_,_ in loaded.fulfill()})
        preview.select(video(1,large:true))
        await fulfillment(of:[loaded],timeout:2)
        let callback=try XCTUnwrap(preview.session?.onEvent)
        callback(.firstFrame);callback(.playing(true));callback(.position(30))
        time=1;callback(.position(31));time=2;callback(.position(32))
        preview.stop();preview.stop();callback(.position(40))
        let values=await recorder.waitForFinish()
        XCTAssertEqual(values.map(\.delivery),[.start,.finish])
        XCTAssertEqual(values.last?.watchedTime,2)
        XCTAssertEqual(values.last?.position,32)
        XCTAssertTrue(values.allSatisfy(\.isInlinePreview))
        XCTAssertEqual(values.last?.sourceFields["from"],"76")
        XCTAssertEqual(values.first?.playbackSession,values.last?.playbackSession)
    }
}

private actor PreviewGate {
    var continuation:CheckedContinuation<Void,Never>?
    func wait() async {await withCheckedContinuation {continuation=$0}}
    func release() {continuation?.resume();continuation=nil}
}

private actor PreviewReports {
    var values:[PlaybackWatchReport]=[]
    func append(_ v:PlaybackWatchReport) {values.append(v)}
    func waitForFinish() async->[PlaybackWatchReport] {
        for _ in 0..<100 {if values.last?.delivery == .finish {break};try? await Task.sleep(for:.milliseconds(10))}
        return values
    }
}
