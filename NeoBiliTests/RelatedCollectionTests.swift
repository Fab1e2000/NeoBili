@testable import NeoBiliData
@testable import NeoBiliDomain
import SwiftUI
import UIKit
import XCTest
@testable import NeoBili

@MainActor
final class RelatedCollectionTests: XCTestCase {
    func testVideoDetailSkeletonsFitInLightDarkAndLargeText() throws {
        var regularHeight: CGFloat = 0
        for (scheme, typeSize) in [(ColorScheme.light, DynamicTypeSize.large), (.dark, .accessibility3)] {
            let related = RelatedVideosSkeleton()
                .frame(width: 320)
                .environment(\.dynamicTypeSize, typeSize)
            let relatedHeight = try XCTUnwrap(ImageRenderer(content: related).uiImage).size.height
            XCTAssertEqual(relatedHeight, 2 * (NativeRelatedVideoCard.cardHeight(typeSize: typeSize)
                + 2 * NativeRelatedVideoCard.verticalInset) + 16, accuracy: 1)

            let content = VStack(spacing: 0) {
                VideoIntroductionSkeleton()
                RelatedVideosSkeleton()
                VideoCommentSkeleton(rowCount: 3, label: "正在加载评论")
            }
            .frame(width: 320)
            .background(Color(uiColor: .systemBackground))
            .environment(\.colorScheme, scheme)
            .environment(\.dynamicTypeSize, typeSize)
            let image = try XCTUnwrap(ImageRenderer(content: content).uiImage)
            XCTAssertEqual(image.size.width, 320)
            if typeSize == .large { regularHeight = image.size.height }
            else { XCTAssertGreaterThan(image.size.height, regularHeight) }
            let attachment = XCTAttachment(image: image)
            attachment.name = "video-loading-skeletons-\(scheme)-\(typeSize)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    func testPickerEntryUpdatesOnlyForVisibleSummaryChanges() throws {
        func entries(_ detail: VideoDetail, index: Int?) -> [VideoDescriptionComponent] {
            VideoDescriptionComponents(viewModel: nil, contentInset: 16, descriptionExpanded: .constant(false),
                currentEpisodeIndex: { _ in index }, currentPartIndex: { _ in index },
                onToggleFollow: {}, onOpenSpace: {}, onOpenTag: { _ in }, onShowSeason: {}, onShowParts: {},
                actionBar: { _ in EmptyView() }).make(detail).filter { ["season", "parts"].contains($0.id) }
        }
        let original = entries(pickerDetail(), index: 1)
        let hiddenChanges = entries(pickerDetail(hiddenTitle: "后台更新的另一集"), index: 1)
        XCTAssertEqual(original.map(\.revision), hiddenChanges.map(\.revision),
                       "Offscreen episode metadata must not rebind or remeasure the collapsed entries")
        XCTAssertNotEqual(original.map(\.revision), entries(pickerDetail(), index: 2).map(\.revision))
        XCTAssertNotEqual(original.map(\.revision), entries(pickerDetail(count: 21), index: 1).map(\.revision))
        XCTAssertNotEqual(original.last?.revision, entries(pickerDetail(currentTitle: "新分P名称"), index: 1).last?.revision)
        XCTAssertEqual(entries(pickerDetail(count: 0), index: nil).count, 0)
        XCTAssertEqual(entries(pickerDetail(count: 1), index: nil).map(\.id), ["season"])
    }

    func testLongSeasonDescriptionAssemblyPerformance() {
        let detail = pickerDetail(count: 1000)
        let builder = VideoDescriptionComponents(viewModel: nil, contentInset: 16, descriptionExpanded: .constant(false),
            currentEpisodeIndex: { _ in 1 }, currentPartIndex: { _ in 1 },
            onToggleFollow: {}, onOpenSpace: {}, onOpenTag: { _ in }, onShowSeason: {}, onShowParts: {},
            actionBar: { _ in EmptyView() })
        measure {
            for _ in 0..<200 {
                XCTAssertEqual(builder.make(detail).count, 5)
            }
        }
    }

    private func pickerDetail(count: Int = 20, hiddenTitle: String = "另一集", currentTitle: String = "当前集") -> VideoDetail {
        let episodes = (0..<count).map { index in
            UgcSeasonEpisode(episodeId: index, aid: index, cid: index, bvid: "BVFixture\(index)",
                title: index == 0 ? currentTitle : hiddenTitle, arc: nil, pages: nil)
        }
        let parts = (0..<count).map { index in
            VideoPart(cid: index, page: index + 1, part: index == 0 ? currentTitle : hiddenTitle, duration: 120)
        }
        return VideoDetail(bvid: "BVFixture0", aid: 1, cid: 0, title: "视频", desc: "正文", pic: "", duration: 120, pubdate: 0,
            owner: .init(mid: 1, name: "UP", face: ""),
            stat: .init(view: 0, danmaku: 0, like: 0, favorite: 0, coin: 0, share: 0, reply: 0),
            pages: parts, tname: nil, copyright: nil,
            ugcSeason: UgcSeason(id: 1, title: "合集", cover: nil, mid: nil,
                sections: [UgcSeasonSection(id: 1, title: nil, episodes: episodes)]))
    }

    private func video(_ id: Int) -> VideoSummary { video(id, duration: 60) }

    private func video(_ id: Int, duration: Int) -> VideoSummary {
        VideoSummary(bvid: "BV-related-test-\(id)", aid: id, cid: 0, title: "推荐视频 \(id)",
                     pic: "", desc: "", duration: duration, pubdate: 0,
                     owner: VideoOwner(mid: 1, name: "UP \(id)", face: ""),
                     stat: VideoStat(view: id, danmaku: 0, like: 0, favorite: 0, coin: 0, share: 0, reply: 0))
    }

    #if NEOBILI_REGRESSION
    func testRelatedFilteringReusesCompleteSummariesAndExpiresLookedUpDurations() async throws {
        let suite = "related-filter.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var now = Date(timeIntervalSince1970: 1000)
        let filtering = VideoFilterDependencies(duration: .init(defaults: defaults),
            metadata: PortraitVideoStore(defaults: defaults, now: { now }, metadataLoader: { _ in
                .init(dimension: nil, durationSeconds: 180)
            }))
        filtering.duration.minimumMinutes = 2
        let short = video(1), long = video(2, duration: 180)
        let secondLong = video(3, duration: 240), unknown = video(4, duration: 0)
        let model = VideoDetailViewModel(bvid: "BVFixture", relatedPageLoader: { cursor in
            switch cursor?.first {
            case 1: AppRelatedPage(videos: [secondLong], pagination: Data([2]), canLoadMore: true, hasRelatedModule: true)
            case 2: AppRelatedPage(videos: [unknown], canLoadMore: false, hasRelatedModule: true)
            default: AppRelatedPage(videos: [short, long], pagination: Data([1]), canLoadMore: true, hasRelatedModule: true)
            }
        })

        await model.loadRelated()
        for _ in 0..<10 {
            XCTAssertEqual(model.filteredRelated(hidesPortraitVideos: false, filtering: filtering).videos, [long])
        }
        XCTAssertEqual(model.relatedFilterRecomputationCount, 1)

        await model.loadMoreRelated()
        XCTAssertEqual(model.filteredRelated(hidesPortraitVideos: false, filtering: filtering).videos, [long, secondLong])
        XCTAssertEqual(model.relatedFilterRecomputationCount, 2)

        await model.loadMoreRelated()
        await filtering.metadata.resolve([unknown.bvid], requiringDuration: true)
        XCTAssertEqual(model.filteredRelated(hidesPortraitVideos: false, filtering: filtering).videos, [long, secondLong, unknown])
        let revision = filtering.metadata.metadataRevision
        now = now.addingTimeInterval(301)
        XCTAssertEqual(filtering.metadata.metadataRevision, revision)
        XCTAssertEqual(model.filteredRelated(hidesPortraitVideos: false, filtering: filtering).videos, [long, secondLong])
    }
    #endif

    func testFilteredFirstRelatedPageAdvancesWithoutAnyVisibleVideoCell() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        let filtering = VideoFilterDependencies(duration: .init(defaults: defaults),
            metadata: PortraitVideoStore(defaults: defaults, metadataLoader: { _ in throw URLError(.notConnectedToInternet) }))
        filtering.duration.minimumMinutes = 2
        let short = video(1), long = video(2, duration: 180)
        var requested: [Data?] = []
        let model = VideoDetailViewModel(bvid: "BVFixture", relatedPageLoader: { cursor in
            requested.append(cursor)
            return AppRelatedPage(videos: cursor == nil ? [short] : [long], pagination: cursor == nil ? Data([1]) : nil,
                                  canLoadMore: cursor == nil, hasRelatedModule: true)
        })
        await model.loadRelated()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let content = VideoDescriptionContent(store: NowPlayingStore(), viewModel: model, components: [],
            consume: { _ in 0 }, end: {}, canConsume: { _ in false }, canContinue: { false })
            .environment(\.hidesPortraitVideos, false)
            .environment(\.videoFiltering, filtering)
        let host = UIHostingController(rootView: content)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }
        func collection(_ view: UIView) -> UICollectionView? {
            if let list = view as? UICollectionView { return list }
            return view.subviews.compactMap(collection).first
        }
        host.view.layoutIfNeeded()
        let list = try XCTUnwrap(collection(host.view))
        for _ in 0..<100 where list.numberOfItems(inSection: 1) == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        list.layoutIfNeeded()
        XCTAssertEqual(requested, [nil, Data([1])])
        XCTAssertEqual(list.numberOfItems(inSection: 1), 1)
        XCTAssertEqual(list.cellForItem(at: IndexPath(item: 0, section: 1))?.accessibilityIdentifier, "related." + long.bvid)
    }

    func testRelatedFailureIsVisibleAndClearsAfterRetry() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        var shouldFail = true
        let page = try AppRelatedPage(payload: Data(), isView: false, accountSession: UUID())
        let model = VideoDetailViewModel(bvid: "BVFixture", relatedPageLoader: { _ in
            if shouldFail { throw URLError(.secureConnectionFailed) }
            return page
        })
        XCTAssertTrue(model.isWaitingForFirstRelated)
        await model.loadRelated()
        XCTAssertFalse(model.isWaitingForFirstRelated)
        XCTAssertEqual(model.relatedErrorMessage, String(localized: "暂时无法与哔哩哔哩建立安全连接，请稍后重试。"))
        let store = NowPlayingStore()
        let content = VideoDescriptionContent(store: store, viewModel: model, components: [],
            consume: { _ in 0 }, end: {}, canConsume: { _ in false }, canContinue: { false })
        let host = UIHostingController(rootView: content)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }
        func collection(_ view: UIView) -> UICollectionView? {
            if let list = view as? UICollectionView { return list }
            return view.subviews.compactMap(collection).first
        }
        for style in [UIUserInterfaceStyle.light, .dark] {
            window.overrideUserInterfaceStyle = style
            try await Task.sleep(for: .milliseconds(150))
            host.view.layoutIfNeeded()
            let list = try XCTUnwrap(collection(host.view))
            // 相关视频没有分区标题，状态行直接是第一项。
            let status = try XCTUnwrap(list.cellForItem(at: IndexPath(item: 0, section: 0)))
            XCTAssertEqual(status.accessibilityIdentifier, "description.status")
            XCTAssertGreaterThan(status.bounds.height, 60, "Error message and retry action need visible space")
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = "Related failure \(style == .dark ? "dark" : "light")"
            attachment.lifetime = .keepAlways
            add(attachment)
            try assertRetryIsCentered(in: status.convert(status.bounds, to: window), image: image)
        }
        shouldFail = false
        await model.retryRelated()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertNil(model.relatedErrorMessage)
        XCTAssertFalse(model.isLoadingRelated)
        XCTAssertFalse(model.isWaitingForFirstRelated)
    }

    private func assertRetryIsCentered(in status: CGRect, image: UIImage) throws {
        let scale = image.scale
        // Sample through the lower half of the bordered button, below the description.
        let row = CGRect(x: round(status.minX * scale), y: round((status.maxY - 26) * scale),
                         width: round(status.width * scale), height: 1)
        let strip = try XCTUnwrap(image.cgImage?.cropping(to: row))
        let width = strip.width
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: 1, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                             bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(strip, in: CGRect(x: 0, y: 0, width: width, height: 1))
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        let background = Int(pixels[0])
        let buttonPixels = (0..<width).filter { abs(Int(pixels[$0]) - background) > 7 }
        let left = try XCTUnwrap(buttonPixels.first)
        let right = try XCTUnwrap(buttonPixels.last)
        XCTAssertGreaterThan(CGFloat(right - left) / scale, 30)
        XCTAssertEqual(CGFloat(left + right) / (2 * scale), status.width / 2, accuracy: 2)
    }

    func testPaginationRetryIsAfterRetainedRowsAndCanBeRemoved() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let state = VideoDescriptionScrollState()
        func content(_ failed: Bool) -> VideoDescriptionCollection {
            VideoDescriptionCollection(videos: (1...12).map(video), components: [],
                footers: failed ? [VideoDescriptionComponent("retry", revision: []) { Button("重试") {}.padding() }] : [],
                scrollState: state, onSelect: { _ in }, consume: { _ in 0 }, end: {},
                canConsume: { _ in false }, canContinue: { false })
        }
        let host = UIHostingController(rootView: content(true))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        try await Task.sleep(for: .milliseconds(150))
        func collection(_ view: UIView) -> UICollectionView? {
            if let list = view as? UICollectionView { return list }
            return view.subviews.compactMap(collection).first
        }
        let list = try XCTUnwrap(collection(host.view))
        list.layoutIfNeeded()
        list.scrollToItem(at: IndexPath(item: 0, section: 2), at: .bottom, animated: false)
        list.layoutIfNeeded()
        let footer = try XCTUnwrap(list.cellForItem(at: IndexPath(item: 0, section: 2)))
        let last = try XCTUnwrap(list.layoutAttributesForItem(at: IndexPath(item: 11, section: 1)))
        XCTAssertGreaterThanOrEqual(footer.frame.minY, last.frame.maxY)
        XCTAssertEqual(footer.accessibilityIdentifier, "description.retry")
        host.rootView = content(false)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(list.numberOfItems(inSection: 1), 12)
        XCTAssertEqual(list.numberOfItems(inSection: 2), 0)
    }

    func testRelatedCardAccommodatesEveryDynamicTypeSizeWithoutOverlappingLabels() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        host.view.backgroundColor = .systemBackground
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        for size in DynamicTypeSize.allCases {
            let height = NativeRelatedVideoCard.cardHeight(typeSize: size)
            let row = NativeRelatedVideoCard.CardView(frame: CGRect(x: 0, y: 0, width: 360, height: height))
            row.frame.origin = CGPoint(x: 16, y: window.safeAreaInsets.top + 16)
            host.view.addSubview(row)
            row.configure(video(1), typeSize: size, scale: 2)
            window.layoutIfNeeded()
            row.layoutIfNeeded()
            let labels = row.subviews.compactMap { $0 as? UILabel }.sorted { $0.frame.minY < $1.frame.minY }
            XCTAssertEqual(labels.count, 3)
            for label in labels {
                XCTAssertGreaterThanOrEqual(label.frame.height, ceil(label.font.lineHeight), "字号 \(size)")
                XCTAssertLessThanOrEqual(label.frame.maxY, height, "字号 \(size)")
            }
            for (earlier, later) in zip(labels, labels.dropFirst()) {
                XCTAssertLessThanOrEqual(earlier.frame.maxY, later.frame.minY, "字号 \(size)")
            }
            if size.isAccessibilitySize {
                XCTAssertGreaterThan(height, 102)
                for scheme in [UIUserInterfaceStyle.light, .dark] {
                    window.overrideUserInterfaceStyle = scheme
                    try await Task.sleep(for: .milliseconds(50))
                    window.layoutIfNeeded()
                    row.layoutIfNeeded()
                    XCTAssertTrue(window.isKeyWindow)
                    XCTAssertTrue(row.window === window)
                    XCTAssertEqual(row.traitCollection.userInterfaceStyle, scheme)
                    let background = try XCTUnwrap(row.backgroundColor).resolvedColor(with: row.traitCollection)
                    XCTAssertEqual(background, UIColor.systemBackground.resolvedColor(with: row.traitCollection))
                    for label in labels {
                        let foreground = label.textColor.resolvedColor(with: label.traitCollection)
                        XCTAssertGreaterThan(contrast(foreground, over: background), 1.25,
                            "标题、UP 与元信息应在 \(scheme) 背景上可见")
                    }
                    let format = UIGraphicsImageRendererFormat()
                    format.scale = row.traitCollection.displayScale
                    format.opaque = false
                    let renderer = UIGraphicsImageRenderer(size: row.bounds.size, format: format)
                    var rendered = false
                    let image = renderer.image { _ in
                        rendered = row.drawHierarchy(in: row.bounds, afterScreenUpdates: true)
                    }
                    XCTAssertTrue(rendered, "必须截取已挂载窗口中的实际卡片")
                    // 封面与标题之间的空白随卡片抬起时必须仍有不透明的底色。
                    let sample = CGRect(x: 165 * image.scale, y: image.size.height * image.scale / 2,
                                        width: 1, height: 1)
                    let pixel = try XCTUnwrap(image.cgImage?.cropping(to: sample))
                    let rgba = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
                    let probe = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                        bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: rgba))
                    probe.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                    XCTAssertEqual(probe.data?.load(fromByteOffset: 3, as: UInt8.self), 255, "\(size) / \(scheme)")
                    let attachment = XCTAttachment(image: image)
                    attachment.name = "related-card-\(size)-\(scheme.rawValue)"
                    attachment.lifetime = .keepAlways
                    add(attachment)
                }
            }
            row.removeFromSuperview()
        }
    }

    private func contrast(_ foreground: UIColor, over background: UIColor) -> CGFloat {
        var fr: CGFloat = 0, fg: CGFloat = 0, fb: CGFloat = 0, fa: CGFloat = 0
        var br: CGFloat = 0, bg: CGFloat = 0, bb: CGFloat = 0, ba: CGFloat = 0
        XCTAssertTrue(foreground.getRed(&fr, green: &fg, blue: &fb, alpha: &fa))
        XCTAssertTrue(background.getRed(&br, green: &bg, blue: &bb, alpha: &ba))
        func linear(_ component: CGFloat) -> CGFloat {
            component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
        }
        let base = 0.2126 * linear(br) + 0.7152 * linear(bg) + 0.0722 * linear(bb)
        let ink = 0.2126 * linear(fr * fa + br * (1 - fa))
            + 0.7152 * linear(fg * fa + bg * (1 - fa))
            + 0.0722 * linear(fb * fa + bb * (1 - fa))
        return (max(base, ink) + 0.05) / (min(base, ink) + 0.05)
    }

    func testNativeRowRebindingAndSimpleCoinSymbol() {
        let row = NativeRelatedVideoCard.CardView(frame: CGRect(x: 0, y: 0, width: 360, height: 110))
        row.configure(video(1), typeSize: .large, scale: 3)
        row.layoutIfNeeded()
        XCTAssertTrue(row.accessibilityLabel?.contains("推荐视频 1") == true)
        row.configure(video(2), typeSize: .large, scale: 3)
        XCTAssertTrue(row.accessibilityLabel?.contains("推荐视频 2") == true)
        XCTAssertFalse(row.accessibilityLabel?.contains("UP 1") == true)
        XCTAssertNotNil(UIImage(systemName: "b.circle"))
        XCTAssertNotNil(UIImage(systemName: "b.circle.fill"))
    }

    func testVisibleRelatedPrefetchStartsOnePageAndDismantleCancelsIt() async {
        let list = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout())
        let coordinator = VideoDescriptionCollection.Coordinator()
        coordinator.videos = (1...12).map(video)
        let started = expectation(description: "UIKit tail prefetch starts the next page")
        let cancelled = expectation(description: "Leaving the video cancels its suspended page")
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        defer { continuation.finish() }
        coordinator.onReachEnd = { _ in
            started.fulfill()
            for await _ in stream {}
            if Task.isCancelled { cancelled.fulfill() }
        }
        coordinator.selected = false
        let tail = [IndexPath(item: 10, section: 1)]
        coordinator.collectionView(list, prefetchItemsAt: tail)
        coordinator.selected = true
        coordinator.collectionView(list, prefetchItemsAt: tail)
        coordinator.collectionView(list, prefetchItemsAt: tail)
        await fulfillment(of: [started], timeout: 2)
        VideoDescriptionCollection.dismantleUIView(list, coordinator: coordinator)
        await fulfillment(of: [cancelled], timeout: 2)
    }

    #if NEOBILI_REGRESSION
    func testAppendingRelatedPageKeepsVisibleCellsAndOffset() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let state = VideoDescriptionScrollState()
        func content(_ count: Int) -> VideoDescriptionCollection {
            VideoDescriptionCollection(videos: (1...count).map(video), components: [],
                scrollState: state, onSelect: { _ in }, consume: { _ in 0 }, end: {},
                canConsume: { _ in false }, canContinue: { false })
        }
        let host = UIHostingController(rootView: content(60))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }
        func collection(_ view: UIView) -> UICollectionView? {
            if let list = view as? UICollectionView { return list }
            return view.subviews.compactMap(collection).first
        }
        host.view.layoutIfNeeded()
        let list = try XCTUnwrap(collection(host.view))
        list.scrollToItem(at: IndexPath(item: 15, section: 1), at: .top, animated: false)
        list.layoutIfNeeded()
        let offset = list.contentOffset.y
        let visible = Set(list.indexPathsForVisibleItems.compactMap { list.cellForItem(at: $0)?.accessibilityIdentifier })
        XCTAssertFalse(visible.isEmpty)
        let coordinator = try XCTUnwrap(list.dataSource as? VideoDescriptionCollection.Coordinator)
        var configs: [String] = []
        coordinator.onConfigureRelated = { configs.append("related." + $0) }

        // Exercise the former section reload against the same visible UIKit cells.
        UIView.performWithoutAnimation { list.reloadSections(IndexSet(integer: 1)); list.layoutIfNeeded() }
        let baseline = configs.filter(visible.contains).count
        XCTAssertGreaterThan(baseline, 0)
        configs.removeAll()
        host.rootView = content(80)
        for _ in 0..<100 where list.numberOfItems(inSection: 1) != 80 {
            try await Task.sleep(for: .milliseconds(10))
        }
        list.layoutIfNeeded()
        let rebound = configs.filter(visible.contains).count
        print("Related append: visible row configurations full=\(baseline) incremental=\(rebound)")
        XCTAssertEqual(list.numberOfItems(inSection: 1), 80)
        XCTAssertEqual(rebound, 0)
        XCTAssertEqual(list.contentOffset.y, offset, accuracy: 0.5)
    }
    #endif

    func testCollectionVirtualizesRowsAndSizesHeaderWithoutExtraGap() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let state = VideoDescriptionScrollState()
        let content = VideoDescriptionCollection(videos: (1...80).map(video), components: [VideoDescriptionComponent("fixture", revision: [1]) { Color.clear.frame(height: 180) }],
                                                scrollState: state, onSelect: { _ in },
                                                consume: { _ in 0 }, end: {}, canConsume: { _ in false }, canContinue: { false })
        let host = UIHostingController(rootView: content)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }
        try await Task.sleep(for: .milliseconds(150))
        host.view.layoutIfNeeded()
        func collection(in view: UIView) -> UICollectionView? {
            if let view = view as? UICollectionView { return view }
            return view.subviews.compactMap { collection(in: $0) }.first
        }
        let list = try XCTUnwrap(collection(in: host.view))
        list.layoutIfNeeded()
        XCTAssertEqual(list.numberOfItems(inSection: 1), 80)
        XCTAssertLessThan(list.visibleCells.count, 15, "Only visible cards should have live hosts")
        let header = try XCTUnwrap(list.layoutAttributesForItem(at: IndexPath(item: 0, section: 0)))
        let first = try XCTUnwrap(list.layoutAttributesForItem(at: IndexPath(item: 0, section: 1)))
        let second = try XCTUnwrap(list.layoutAttributesForItem(at: IndexPath(item: 1, section: 1)))
        XCTAssertEqual(header.size.height, 180, accuracy: 1)
        XCTAssertEqual(first.frame.minY, header.frame.maxY + 6, accuracy: 1)
        XCTAssertEqual(first.size.height, 90, accuracy: 1)
        XCTAssertEqual(second.frame.minY - first.frame.maxY, 12, accuracy: 1)
        let gap = CGPoint(x: first.frame.midX, y: (first.frame.maxY + second.frame.minY) / 2)
        XCTAssertNil(list.indexPathForItem(at: gap))
    }
    func testIntroductionExpansionKeepsOwnerCellAnchored() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let scroll = VideoDescriptionScrollState()
        func content(expanded: Bool) -> VideoDescriptionCollection {
            VideoDescriptionCollection(videos: [], components: [
                VideoDescriptionComponent("owner", revision: [1]) { Color.gray.frame(height: 80) },
                VideoDescriptionComponent(introduction:
                    VideoIntroductionCard(title: "测试简介", stat: video(1).stat, pubdate: 0,
                                          desc: Array(repeating: "展开后所有组件应保持一致的移动。", count: 4).joined(separator: "\n"),
                                          isExpanded: .constant(expanded))),
                VideoDescriptionComponent("actions", revision: [1]) { Color.blue.frame(height: 60) }
            ], scrollState: scroll, onSelect: { _ in }, consume: { _ in 0 }, end: {},
               canConsume: { _ in false }, canContinue: { false })
        }
        let host = UIHostingController(rootView: content(expanded: false))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }
        try await Task.sleep(for: .milliseconds(150))
        func collection(_ view: UIView) -> UICollectionView? {
            if let list = view as? UICollectionView { return list }
            return view.subviews.compactMap(collection).first
        }
        let list = try XCTUnwrap(collection(host.view))
        let ownerPath = IndexPath(item: 0, section: 0)
        let titlePath = IndexPath(item: 1, section: 0)
        let actionsPath = IndexPath(item: 2, section: 0)
        let owner = try XCTUnwrap(list.cellForItem(at: ownerPath))
        let ownerY = owner.frame.minY
        let originalHeight = try XCTUnwrap(list.layoutAttributesForItem(at: titlePath)).size.height
        let initialActionsY = try XCTUnwrap(list.cellForItem(at: actionsPath)).frame.minY
        var movementSamples: [CGFloat] = []
        host.rootView = content(expanded: true)
        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(30))
            XCTAssertTrue(list.cellForItem(at: ownerPath) === owner)
            XCTAssertEqual(owner.layer.presentation()?.frame.minY ?? owner.frame.minY, ownerY, accuracy: 0.5)
            let title = try XCTUnwrap(list.cellForItem(at: titlePath))
            let actions = try XCTUnwrap(list.cellForItem(at: actionsPath))
            let titleFrame = title.layer.presentation()?.frame ?? title.frame
            let actionFrame = actions.layer.presentation()?.frame ?? actions.frame
            movementSamples.append(actionFrame.minY)
            XCTAssertEqual(actionFrame.minY, titleFrame.maxY, accuracy: 1, "Title resizing and following component movement must share one animation")
        }
        let expanded = try XCTUnwrap(list.layoutAttributesForItem(at: titlePath))
        let actions = try XCTUnwrap(list.layoutAttributesForItem(at: actionsPath))
        XCTAssertGreaterThan(expanded.size.height, originalHeight + 40)
        XCTAssertEqual(actions.frame.minY, expanded.frame.maxY, accuracy: 1)
        XCTAssertTrue(movementSamples.contains { $0 > initialActionsY + 1 && $0 < actions.frame.minY - 1 }, "Expansion should interpolate rather than jump directly to its final layout")
        host.rootView = content(expanded: false)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(try XCTUnwrap(list.layoutAttributesForItem(at: titlePath)).size.height, originalHeight, accuracy: 1)
        XCTAssertEqual(owner.frame.minY, ownerY, accuracy: 0.5)
    }

    func testDetailAndRecommendationsCanArriveTogetherOrInEitherOrder() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let scroll = VideoDescriptionScrollState()
        func content(detail: Bool, recommendations: Bool) -> VideoDescriptionCollection {
            var components: [VideoDescriptionComponent] = []
            if detail {
                for id in ["owner", "introduction", "actions"] {
                    components.append(VideoDescriptionComponent(id, revision: [1]) { Color.clear.frame(height: 70) })
                }
            } else {
                components.append(VideoDescriptionComponent("introduction-loading", revision: []) { VideoIntroductionSkeleton() })
            }
            if !recommendations {
                components.append(VideoDescriptionComponent("loading", revision: []) { RelatedVideosSkeleton() })
            }
            return VideoDescriptionCollection(videos: recommendations ? (1...8).map(video) : [], components: components,
                                              scrollState: scroll, onSelect: { _ in }, consume: { _ in 0 }, end: {},
                                              canConsume: { _ in false }, canContinue: { false })
        }
        let host = UIHostingController(rootView: content(detail: false, recommendations: false))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }
        func collection(_ view: UIView) -> UICollectionView? {
            if let list = view as? UICollectionView { return list }
            return view.subviews.compactMap(collection).first
        }
        try await Task.sleep(for: .milliseconds(100))
        let list = try XCTUnwrap(collection(host.view))
        // Together, then details first, then recommendations first. Include
        // returning to loading so both insertion and removal are exercised.
        for (detail, recommendations) in [(true, true), (false, false), (true, false), (true, true),
                                         (false, false), (false, true), (true, true)] {
            if !recommendations, list.numberOfItems(inSection: 1) > 0 {
                let last = IndexPath(item: list.numberOfItems(inSection: 1) - 1, section: 1)
                let frame = try XCTUnwrap(list.layoutAttributesForItem(at: last)).frame
                list.contentOffset.y = frame.maxY - list.bounds.height
                // UIKit can request the previous list's tail cells while entering the batch.
                list.collectionViewLayout.invalidateLayout()
            }
            host.rootView = content(detail: detail, recommendations: recommendations)
            try await Task.sleep(for: .milliseconds(100))
            list.layoutIfNeeded()
            XCTAssertEqual(list.numberOfItems(inSection: 0), (detail ? 3 : 1) + (recommendations ? 0 : 1))
            XCTAssertEqual(list.numberOfItems(inSection: 1), recommendations ? 8 : 0)
            if !recommendations { XCTAssertFalse(list.indexPathsForVisibleItems.contains { $0.section == 1 }) }
        }
    }

    func testBoundIntroductionExpandsWithoutRebindingItsComponent() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let state = IntroductionExpansionState()
        let host = UIHostingController(rootView: ReactiveIntroductionFixture(state: state, stat: video(1).stat))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }
        try await Task.sleep(for: .milliseconds(150))
        func collection(_ view: UIView) -> UICollectionView? {
            if let list = view as? UICollectionView { return list }
            return view.subviews.compactMap(collection).first
        }
        let list = try XCTUnwrap(collection(host.view))
        let path = IndexPath(item: 0, section: 0)
        let originalHeight = try XCTUnwrap(list.layoutAttributesForItem(at: path)).size.height
        func nativeTitle(_ view: UIView) -> UILabel? {
            if let label = view as? UILabel, label.accessibilityIdentifier == "video.introduction.title" { return label }
            return view.subviews.compactMap(nativeTitle).first
        }
        let label = try XCTUnwrap(nativeTitle(host.view))
        let initialFrame = label.convert(label.bounds, to: nil)
        let originalText = label.text
        let originalLayerY = try XCTUnwrap(label.layer.presentation()).convert(.zero, to: window.layer.presentation()).y
        func activateTitle() throws {
            let action = try XCTUnwrap(label.accessibilityCustomActions?.first)
            let target = try XCTUnwrap(action.target as? NSObject)
            XCTAssertTrue(target.responds(to: action.selector))
            _ = target.perform(action.selector)
        }
        try activateTitle()
        XCTAssertTrue(state.expanded, "The title's real action must update the binding")
        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(30))
            XCTAssertTrue(nativeTitle(host.view) === label)
            XCTAssertEqual(label.text, originalText)
            let textLayer = try XCTUnwrap(label.layer.presentation())
            XCTAssertEqual(textLayer.convert(.zero, to: window.layer.presentation()).y, originalLayerY, accuracy: 0.5,
                           "Measure the actual native text layer, not its SwiftUI layout box")
            let current = label.convert(label.bounds, to: nil)
            XCTAssertEqual(current.minY, initialFrame.minY, accuracy: 1)
            XCTAssertEqual(current.height, initialFrame.height, accuracy: 1)
        }
        XCTAssertGreaterThan(try XCTUnwrap(list.layoutAttributesForItem(at: path)).size.height, originalHeight + 60)
        try activateTitle()
        XCTAssertFalse(state.expanded, "The same title action must collapse the body")
        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(30))
            let textLayer = try XCTUnwrap(label.layer.presentation())
            XCTAssertEqual(textLayer.convert(.zero, to: window.layer.presentation()).y, originalLayerY, accuracy: 0.5)
        }
        XCTAssertEqual(try XCTUnwrap(list.layoutAttributesForItem(at: path)).size.height, originalHeight, accuracy: 1)
        for _ in 0..<6 {
            try activateTitle()
            try await Task.sleep(for: .milliseconds(45))
            let textLayer = try XCTUnwrap(label.layer.presentation())
            XCTAssertEqual(textLayer.convert(.zero, to: window.layer.presentation()).y, originalLayerY, accuracy: 0.5)
        }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertFalse(state.expanded)
        XCTAssertEqual(try XCTUnwrap(list.layoutAttributesForItem(at: path)).size.height, originalHeight, accuracy: 1)
    }

    func testHistoryCapsulesKeepNaturalWidthsAndWrap() {
        let frames = WrappingCapsuleLayout.arrange(sizes: [CGSize(width: 20, height: 40), CGSize(width: 60, height: 40),
                                                         CGSize(width: 40, height: 40), CGSize(width: 180, height: 40)],
                                                  width: 100, spacing: 8)
        XCTAssertEqual(frames.map(\.width), [20, 60, 40, 100])
        XCTAssertEqual(frames.map(\.minX), [0, 28, 0, 0])
        XCTAssertEqual(frames.map(\.minY), [0, 0, 40, 80])
    }

}

@MainActor @Observable private final class IntroductionExpansionState {
    var expanded = false
}


private struct ReactiveIntroductionFixture: View {
    let state: IntroductionExpansionState
    let stat: VideoStat
    @State private var scroll = VideoDescriptionScrollState()
    var body: some View {
        let card = VideoIntroductionCard(title: "标题的位置在展开和收起过程中应当保持不变", stat: stat, pubdate: 0,
            desc: Array(repeating: "展开的正文应向下延伸，不推动标题。", count: 5).joined(separator: "\n"),
            isExpanded: Binding(get: { state.expanded }, set: { state.expanded = $0 }))
        VideoDescriptionCollection(videos: [], components: [VideoDescriptionComponent(introduction: card)],
            scrollState: scroll, onSelect: { _ in }, consume: { _ in 0 }, end: {},
            canConsume: { _ in false }, canContinue: { false })
    }
}
