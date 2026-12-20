import Foundation
import SwiftUI
import UIKit
import WebKit
import XCTest
@testable import NeoBili
@testable import NeoBiliDomain

@MainActor
final class PlayerAndInteractionTests: XCTestCase {
    func testEpisodePickerRedrawKeepsWindowTintAndThemeStable() {
        let window = UIWindow()
        for theme in AppTheme.presets {
            window.tintColor = theme.uiAccentColor
            let redraw = AppTheme.selected(theme.id)
            XCTAssertEqual(window.tintColor, redraw.uiAccentColor, theme.id)
            XCTAssertEqual(theme.color, redraw.color, theme.id)
            XCTAssertEqual(theme.fillColor, redraw.fillColor, theme.id)
        }
    }

    func testSeasonSheetSwitchesEpisodesWithoutRewritingWindowTint() async throws {
        let suite = "season-switch-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = NowPlayingStore(defaults: defaults, dependencies: .isolated(defaults: defaults))
        defer { store.close() }
        let episodes = (1...3).map { index in
            UgcSeasonEpisode(episodeId: index, aid: index, cid: index, bvid: "BV\(index)",
                             title: "第\(index)集", arc: nil, pages: nil)
        }
        let season = UgcSeason(id: 1, title: "合集", cover: nil, mid: nil,
                               sections: [.init(id: 1, title: nil, episodes: episodes)])
        store.open(.init(bvid: "BV1", cid: 1), from: "card")
        store.videoPageDidAppear()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.tintColor = .systemTeal
        let host = UIHostingController(rootView: Color.clear.sheet(isPresented: .constant(true)) {
            UgcSeasonPlaybackSheet(season: season).environment(store).appTextSize()
        })
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(500))
        let sheet = try XCTUnwrap(host.presentedViewController)
        for episode in episodes.dropFirst() {
            store.openEpisode(episode)
            store.requestPlayback()
            await Task.yield()
            sheet.view.layoutIfNeeded()
            XCTAssertTrue(host.presentedViewController === sheet)
            XCTAssertEqual(store.player?.bvid, episode.bvid)
            XCTAssertEqual(window.tintColor, .systemTeal)
        }
    }

    // MARK: - Task 1: Single-Pass HTML Entity Decoding & Link Routing

    func testSinglePassHTMLEntityDecodingBeforeQueryParamParsing() throws {
        func link(_ raw: String) throws -> URL {
            let links = CommentLinks.links(in: "直达", metadata: ["直达": CommentJumpLink(url: raw)], includesTimes: false)
            return try XCTUnwrap(links.first?.url)
        }

        let video = "https://www.bilibili.com/video/BV1GJ411x7h7?p=2"
        let route = try XCTUnwrap(CommentLinks.videoRoute(link(video + "&amp;t=90")))
        XCTAssertEqual(route.bvid, "BV1GJ411x7h7")
        XCTAssertEqual(route.initialPart, 2)
        XCTAssertEqual(route.initialStartTime, 90)

        let escapedSearch = try link("https://search.bilibili.com/all?from_source=desc&amp;keyword=Swift+6")
        XCTAssertEqual(CommentLinks.destination(escapedSearch), .search(keyword: "Swift 6"))

        let literal = try link(video + "&amp;amp;t=90")
        XCTAssertEqual(literal.absoluteString, video + "&amp;t=90")
        guard case let .video(destination) = CommentLinks.destination(literal) else {
            return XCTFail("应打开视频")
        }
        XCTAssertNil(destination.initialStartTime)

        let liveDecoded = LiveRoomText.readable("测试 &amp;lt;标签&amp;gt; 与 &amp;amp; 和 &lt;br&gt; 换行")
        XCTAssertEqual(liveDecoded, "测试 &lt;标签&gt; 与 &amp; 和 <br> 换行")
    }

    func testVideoIntroductionDecodesEntitiesSinglePassAndPreservesDynamicColorsAcrossLightDark() throws {
        let rubyTheme = AppTheme.selected("ruby")
        let view = NativeVideoIntroductionCard.IntroductionView()
        view.frame = CGRect(x: 0, y: 0, width: 358, height: 320)

        let rawDesc = "直达分P https://www.bilibili.com/video/BV1GJ411x7h7?p=2&amp;t=90 转义示例 &amp;#34;"
        view.configure(
            title: "测试简介富文本与深浅色动态颜色",
            metadata: "1万播放 · 100弹幕 · 刚刚",
            bvid: "BV1GJ411x7h7",
            description: rawDesc,
            expanded: true,
            typeSize: .large,
            accentColor: rubyTheme.uiAccentColor
        )
        view.layoutIfNeeded()

        let attributed = try XCTUnwrap(view.currentDescriptionAttributedText)
        let plainText = attributed.string
        XCTAssertTrue(plainText.contains("?p=2&t=90"), "HTML `&amp;` 应单遍解码为 `&`")
        XCTAssertTrue(plainText.contains("&#34;"), "`&amp;#34;` 单遍解码后应保留字面 `&#34;`")

        var foundLinkURL: URL?
        var foundLinkColor: UIColor?
        var foundBodyColor: UIColor?
        attributed.enumerateAttributes(in: NSRange(location: 0, length: attributed.length)) { attrs, _, _ in
            if let link = attrs[.link] as? URL {
                foundLinkURL = link
                foundLinkColor = attrs[.foregroundColor] as? UIColor
            } else if foundBodyColor == nil, let fg = attrs[.foregroundColor] as? UIColor {
                foundBodyColor = fg
            }
        }

        let parsedRoute = try XCTUnwrap(foundLinkURL.flatMap(CommentLinks.videoRoute))
        XCTAssertEqual(parsedRoute.initialPart, 2)
        XCTAssertEqual(parsedRoute.initialStartTime, 90)

        let lightTraits = UITraitCollection(userInterfaceStyle: .light)
        let darkTraits = UITraitCollection(userInterfaceStyle: .dark)
        let linkColor = try XCTUnwrap(foundLinkColor)
        let bodyColor = try XCTUnwrap(foundBodyColor)

        XCTAssertEqual(linkColor.resolvedColor(with: lightTraits), rubyTheme.uiAccentColor.resolvedColor(with: lightTraits))
        XCTAssertEqual(linkColor.resolvedColor(with: darkTraits), rubyTheme.uiAccentColor.resolvedColor(with: darkTraits))
        XCTAssertNotEqual(linkColor.resolvedColor(with: lightTraits), linkColor.resolvedColor(with: darkTraits),
                          "宝石红主题链接色在浅色与深色模式下应动态解析为不同明度")
        XCTAssertNotEqual(bodyColor.resolvedColor(with: lightTraits), bodyColor.resolvedColor(with: darkTraits),
                          "简介正文颜色在浅色与深色模式下应保持动态 UIColor")
    }

    func testIntroductionCollectionCellPreservesFallbackLinkHandlerAfterExpandToggle() {
        var isExpanded = false
        let card = VideoIntroductionCard(
            title: "测试折叠后再展开不会丢失链接处理器",
            metadata: "100播放 · 1弹幕 · 刚刚",
            bvid: "BV1GJ411x7h7",
            desc: "看这里 https://b23.tv/abc1234",
            isExpanded: Binding(get: { isExpanded }, set: { isExpanded = $0 })
        )
        let cell = IntroductionCollectionCell(frame: CGRect(x: 0, y: 0, width: 390, height: 200))
        var openedURL: URL?
        cell.configure(card, typeSize: .large, bottomSpacing: 10) { url in
            openedURL = url
        }

        // 模拟用户轻点展开简介：onToggle 重配后 fallbackOpenLink 仍须生效。
        cell.introductionView.onToggle?()
        XCTAssertTrue(isExpanded)
        let sampleURL = URL(string: "https://b23.tv/abc1234")!
        cell.introductionView.onOpenLink?(sampleURL)
        XCTAssertEqual(openedURL, sampleURL)
    }

    // MARK: - Task 2: Glass Menu Auto-Hide, Gestures & Buffered Scrubber

    func testPlayerControlsAutoHideResumesAfterMenuDismissal() async {
        let controller = PlayerControlsAutoHideController(delay: .milliseconds(40))
        var isVisible = false

        controller.beginMenuInteraction { isVisible = true }
        XCTAssertTrue(isVisible)
        XCTAssertTrue(controller.keepsControlsForMenu)

        // 菜单打开期间即使尝试调度也不会自动隐藏。
        controller.schedule(afterInteraction: false, canAutoHide: true) { isVisible = false }
        try? await Task.sleep(for: .milliseconds(70))
        XCTAssertTrue(isVisible)

        // 点击空白处收起玻璃菜单后恢复计时并自动隐藏。
        controller.endMenuInteraction(canAutoHide: true) { isVisible = false }
        XCTAssertFalse(controller.keepsControlsForMenu)
        for _ in 0..<20 where isVisible {
            try? await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertFalse(isVisible)
    }

    func testUnifiedVerticalGestureSensitivityAndFullscreenSwipeThreshold() {
        let height: CGFloat = 240
        let brightnessAfter = PlayerVerticalGestureLayer.adjustedVerticalValue(
            current: 0.5, deltaY: -48, viewportHeight: height
        )
        let volumeAfter = PlayerVerticalGestureLayer.adjustedVerticalValue(
            current: 0.5, deltaY: -48, viewportHeight: height
        )
        XCTAssertEqual(brightnessAfter, volumeAfter, accuracy: 0.0001,
                       "左右垂直滑动的亮度与音量灵敏度应完全一致")
        XCTAssertGreaterThan(brightnessAfter, 0.75)

        let threshold = PlayerVerticalGestureLayer.fullscreenSwipeThreshold(for: height)
        XCTAssertGreaterThanOrEqual(threshold, 48, "中区全屏触发阈值应显著高于 18pt 锁区距离以避免误触")
        XCTAssertLessThanOrEqual(threshold, 76)
    }

    func testVideoScrubberBufferedFractionClamping() {
        XCTAssertEqual(VideoScrubber.bufferedFraction(buffered: 0, duration: 120), 0)
        XCTAssertEqual(VideoScrubber.bufferedFraction(buffered: 45, duration: 180), 0.25, accuracy: 0.0001)
        XCTAssertEqual(VideoScrubber.bufferedFraction(buffered: 220, duration: 180), 1.0, accuracy: 0.0001)
        XCTAssertEqual(VideoScrubber.bufferedFraction(buffered: .nan, duration: 180), 0)
        XCTAssertEqual(VideoScrubber.bufferedFraction(buffered: 30, duration: 0), 0)
    }

    // MARK: - Task 3: Deduplication, Weak WebKit Proxy, Window Gesture Pool & Live Danmaku Scroll

    func testCollectionDeduplicationRemovesDuplicateIDsPreservingFirstOrder() throws {
        func makeRow(id: Int, text: String) throws -> CommentRowModel {
            let json = #"{"rpid":\#(id),"ctime":1,"like":0,"rcount":0,"member":{"uname":"U","avatar":""},"content":{"message":"\#(text)"}}"#
            let comment = try JSONDecoder().decode(Comment.self, from: Data(json.utf8))
            return CommentRowModel(
                comment: comment, root: nil, showsReplies: false, isUploader: false,
                isPinned: false, isDeleting: false, isExpanded: false, isLiked: false,
                likeCount: 0, replyCount: 0, previewReplies: [], showsAllReplies: false
            )
        }

        let rows = try [makeRow(id: 10, text: "A"), makeRow(id: 20, text: "B"), makeRow(id: 10, text: "A-dup")]
        let uniqueRows = CommentCollectionView.deduplicatedRows(rows)
        XCTAssertEqual(uniqueRows.map(\.comment.id), [10, 20])
        XCTAssertEqual(uniqueRows.first?.comment.message, "A")

        let items: [CommentCollectionView.ItemID] = [.header, .comment(10), .comment(10), .comment(20), .footer, .footer]
        XCTAssertEqual(CommentCollectionView.deduplicatedItems(items), [.header, .comment(10), .comment(20), .footer])

        let summaryA = VideoSummary(
            bvid: "BV1DUPA", aid: 1, cid: 1, title: "首条", pic: "", desc: "", duration: 10, pubdate: 0,
            owner: VideoOwner(mid: 1, name: "UP", face: ""),
            stat: VideoStat(view: 1, danmaku: 0, like: 0, favorite: 0, coin: 0, share: 0, reply: 0)
        )
        let summaryADup = VideoSummary(
            bvid: "BV1DUPA", aid: 1, cid: 1, title: "重复", pic: "", desc: "", duration: 10, pubdate: 0,
            owner: VideoOwner(mid: 1, name: "UP", face: ""),
            stat: VideoStat(view: 2, danmaku: 0, like: 0, favorite: 0, coin: 0, share: 0, reply: 0)
        )
        let dedupedVideos = VideoDescriptionCollection.deduplicatedVideos([summaryA, summaryADup])
        XCTAssertEqual(dedupedVideos.count, 1)
        XCTAssertEqual(dedupedVideos.first?.title, "首条")
    }

    func testGeetestCoordinatorWeakScriptMessageHandlerBreaksRetainCycle() {
        weak var weakCoordinator: GeetestView.Coordinator?
        var retainedWebView: WKWebView?

        do {
            let coordinator = GeetestView.Coordinator(onFinish: { _ in })
            weakCoordinator = coordinator
            retainedWebView = coordinator.makeWebView()
            XCTAssertNotNil(weakCoordinator)
            // Clear navigationDelegate (which is unowned/weak in WebKit) or verify userContentController alone doesn't retain it.
            retainedWebView?.navigationDelegate = nil
        }

        XCTAssertNotNil(retainedWebView)
        XCTAssertNil(weakCoordinator, "WKUserContentController 必须通过弱代理持有 Coordinator，不得产生强引用环")
        retainedWebView?.configuration.userContentController.removeScriptMessageHandler(forName: "geetest")
    }

    func testResolvedContextMenuSharesSingleWindowLongPressAndCleansUpOnUnmount() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        XCTAssertEqual(WindowStationaryLongPressPool.recognizerCount(on: window), 0)

        let scroll1 = UIScrollView(frame: window.bounds)
        let scroll2 = UIScrollView(frame: window.bounds)
        let scroll3 = UIScrollView(frame: window.bounds)
        window.addSubview(scroll1)
        window.addSubview(scroll2)
        window.addSubview(scroll3)

        let reg1 = ResolvedMenuRegistry<Int>()
        let reg2 = ResolvedMenuRegistry<Int>()
        let reg3 = ResolvedMenuRegistry<Int>()
        let coord1 = ResolvedMenuInstaller<Int>.Coordinator(registry: reg1)
        let coord2 = ResolvedMenuInstaller<Int>.Coordinator(registry: reg2)
        let coord3 = ResolvedMenuInstaller<Int>.Coordinator(registry: reg3)

        let host1 = ResolvedMenuInstaller<Int>.Host()
        host1.coordinator = coord1
        let host2 = ResolvedMenuInstaller<Int>.Host()
        host2.coordinator = coord2
        let host3 = ResolvedMenuInstaller<Int>.Host()
        host3.coordinator = coord3

        scroll1.addSubview(host1)
        scroll2.addSubview(host2)
        scroll3.addSubview(host3)

        XCTAssertEqual(WindowStationaryLongPressPool.recognizerCount(on: window), 1,
                       "多个列表同时挂载在同一 UIWindow 时最多只能安装 1 个共享长按手势")

        // 移除前两个列表后，剩余列表仍持有该共享手势；最后一个离窗时自动归零。
        scroll1.removeFromSuperview()
        host1.attachIfNeeded()
        scroll2.removeFromSuperview()
        host2.attachIfNeeded()
        XCTAssertEqual(WindowStationaryLongPressPool.recognizerCount(on: window), 1)

        scroll3.removeFromSuperview()
        host3.attachIfNeeded()
        XCTAssertEqual(WindowStationaryLongPressPool.recognizerCount(on: window), 0,
                       "全部列表宿主离窗后必须从 UIWindow 移除长按手势")
    }

    func testLiveDanmakuScrollPolicyOnlyPinsNearBottom() {
        // 内容不足一屏时始终视作贴底。
        XCTAssertTrue(LiveDanmakuScrollPolicy.isNearBottom(
            contentOffsetY: 0, contentHeight: 120, containerHeight: 240
        ))

        // 长列表停在距底部 40pt（<= 72pt 阈值）：继续跟随新弹幕。
        XCTAssertTrue(LiveDanmakuScrollPolicy.isNearBottom(
            contentOffsetY: 720, contentHeight: 1000, containerHeight: 240
        ))

        // 用户上滑回看历史（距底部 260pt > 72pt 阈值）：暂停自动滚底。
        XCTAssertFalse(LiveDanmakuScrollPolicy.isNearBottom(
            contentOffsetY: 500, contentHeight: 1000, containerHeight: 240
        ))
    }
}
