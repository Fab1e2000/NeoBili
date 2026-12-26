import NeoBiliDomain
import SwiftUI
import UIKit
import XCTest
@testable import NeoBili

@MainActor
final class NestedVideoZoomNavigationTests: XCTestCase {
    private struct PresenterHarness: View {
        @Environment(NowPlayingStore.self) private var store
        @Namespace private var ns

        var body: some View {
            Color.clear
                .videoPagePresenter(isActive: { true }, namespace: ns)
                .environment(\.videoTransitionNamespace, ns)
        }
    }

    private func makeDefaults() -> UserDefaults {
        let suite = "nested-zoom-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: PlaybackWindowSettings.storageKey)
        defaults.set(true, forKey: DetailPlaybackSettings.storageKey)
        return defaults
    }

    private func mountHarness(store: NowPlayingStore, defaults: UserDefaults) throws -> (UIWindow, VideoZoomNavigationController, VideoZoomNavigationCoordinator) {
        let root = PresenterHarness()
            .defaultAppStorage(defaults)
            .environment(store)
            .environment(AccountStore())
            .environment(ActionFeedback())
            .environment(AppUpdateStore(service: ApplicationServices.live.appUpdate))
            .environment(ThemeIconController(endpoint: .uiKit))

        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        let host = UIHostingController(rootView: root)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()

        func findZoomNav(in vc: UIViewController) -> VideoZoomNavigationController? {
            if let nav = vc as? VideoZoomNavigationController { return nav }
            for child in vc.children {
                if let found = findZoomNav(in: child) { return found }
            }
            return nil
        }

        let nav = try XCTUnwrap(findZoomNav(in: host))
        let coordinator = try XCTUnwrap(nav.delegate as? VideoZoomNavigationCoordinator)
        return (window, nav, coordinator)
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<60 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func makeDependencies(defaults: UserDefaults) -> PlaybackDependencies {
        let base = PlaybackDependencies.isolated(defaults: defaults)
        return PlaybackDependencies(
            services: base.services,
            preparation: VideoPreparationCache(
                detailLoader: { _ in throw URLError(.notConnectedToInternet) },
                playbackLoader: { _, _ in
                    // 模拟取流保持挂起，避免离线 fixture 立即抛错清空 session.onEvent。
                    try await Task.sleep(for: .seconds(30))
                    throw CancellationError()
                },
                scrollPrefetchEnabled: { false },
                sessionProvider: { UUID() }
            ),
            progress: base.progress,
            likes: base.likes,
            relations: base.relations,
            systemMedia: base.systemMedia
        )
    }

    func testEdgePopDoesNotPushMissingPageDuringSwiftUIUpdate() async throws {
        let defaults = makeDefaults()
        let store = NowPlayingStore(defaults: defaults, dependencies: makeDependencies(defaults: defaults))
        defer { store.closeAll() }
        let (window, nav, coordinator) = try mountHarness(store: store, defaults: defaults)
        defer { window.isHidden = true }
        store.open(VideoDetailRoute(bvid: "BV1EDGE", cid: 101, title: "视频", artist: "UP", aid: 1001),
                   from: "BV1EDGE")
        await waitUntil { nav.viewControllers.count == 2 && nav.transitionCoordinator == nil }
        let page = try XCTUnwrap(nav.topViewController as? VideoZoomPageController)

        // 模拟交互 pop 已从导航栈移除页面，但手指还没松开。跳过非交互 pop 的自动提交。
        let generation = try XCTUnwrap(page.onInteractivePopBegan?())
        page.isSuperseded = true
        nav.popViewController(animated: false)
        page.isSuperseded = false
        XCTAssertTrue(store.isVideoPageInteractionInProgress)
        coordinator.syncPresentationIfNeeded(in: nav)
        XCTAssertEqual(nav.viewControllers.count, 1)
        guard nav.viewControllers.count == 1 else { return }

        // 取消时 UIKit 放回原页，下一次同步不应创建新页面。
        nav.pushViewController(page, animated: false)
        page.onInteractivePopEnded?(generation, true)
        coordinator.syncPresentationIfNeeded(in: nav)
        XCTAssertTrue(nav.topViewController === page)
        XCTAssertFalse(store.isVideoPageInteractionInProgress)
        XCTAssertTrue(store.isExpanded)
    }

    func testNestedZoomFromSpaceSubpageRestoresAndAutoResumesPreviousVideo() async throws {
        let defaults = makeDefaults()
        let store = NowPlayingStore(defaults: defaults, dependencies: makeDependencies(defaults: defaults))
        defer { store.closeAll() }

        let (window, nav, _) = try mountHarness(store: store, defaults: defaults)
        defer { window.isHidden = true }

        // 1. 从首页卡片打开视频 A（第 1 层）。
        store.open(
            VideoDetailRoute(bvid: "BV1VIDEOA", cid: 101, title: "视频 A", artist: "UP A", aid: 1001),
            from: "BV1VIDEOA"
        )
        await waitUntil { nav.viewControllers.count == 2 && nav.transitionCoordinator == nil }
        XCTAssertEqual(nav.viewControllers.count, 2)
        let vc1 = try XCTUnwrap(nav.viewControllers[1] as? VideoZoomPageController)
        let layer1ID = vc1.layerID
        XCTAssertEqual(vc1.entrySourceID, "BV1VIDEOA")
        XCTAssertEqual(store.activeLayerID, layer1ID)
        store.videoPageDidAppear()

        // 2. 进入视频 A 内的 UP 主主页，并登记 UP 主主页内的视频 B 卡片容器。
        store.setLayerHasSubpage(layer1ID, hasSubpage: true)
        let spaceCardView = VideoZoomSourceContainerView(frame: CGRect(x: 12, y: 220, width: 369, height: 104))
        spaceCardView.homeSuperview = window
        window.addSubview(spaceCardView)
        vc1.childZoomSources.register(spaceCardView, for: "space-video-BV1VIDEOB")

        // 3. 点击 UP 主主页里的视频 B：挂起视频 A，压入第 2 层并以 UP 主卡片作为 zoom 来源。
        store.open(
            VideoDetailRoute(bvid: "BV1VIDEOB", cid: 202, title: "视频 B", artist: "UP A", aid: 2002),
            from: "space-video-BV1VIDEOB"
        )
        await waitUntil { nav.viewControllers.count == 3 && nav.transitionCoordinator == nil }
        XCTAssertEqual(nav.viewControllers.count, 3)
        let vc2 = try XCTUnwrap(nav.viewControllers[2] as? VideoZoomPageController)
        XCTAssertEqual(vc2.entrySourceID, "space-video-BV1VIDEOB")
        XCTAssertTrue(vc2.parentZoomSources === vc1.childZoomSources)
        XCTAssertTrue(vc2.parentZoomSources?.registeredView(for: "space-video-BV1VIDEOB") === spaceCardView)
        XCTAssertEqual(store.suspendedLayers.count, 1)
        XCTAssertEqual(store.suspendedLayers.first?.id, layer1ID)
        XCTAssertEqual(store.suspendedLayers.first?.route.bvid, "BV1VIDEOA")
        XCTAssertEqual(store.route?.bvid, "BV1VIDEOB")

        // 模拟视频 B 渲染首帧并处于播放态，退场后进入悬浮小窗。
        let playerB = try XCTUnwrap(store.player)
        playerB.session.onEvent?(.firstFrame)
        playerB.session.onEvent?(.playing(true))
        store.videoPageDidAppear()

        // 4. 退出视频 B：zoom 回 UP 主主页（第 1 层仍在栈顶），视频 B 落定后进入悬浮小窗。
        store.dismissVideoPage()
        await waitUntil { nav.viewControllers.count == 2 && !store.isVideoPageDismissalInProgress }
        XCTAssertEqual(nav.viewControllers.count, 2)
        XCTAssertTrue(nav.topViewController === vc1)
        XCTAssertEqual(store.suspendedLayers.count, 1)
        XCTAssertTrue(store.showsInAppMiniPlayer)

        // 5. 从 UP 主主页左滑返回视频 A：关闭视频 B 小窗，还原视频 A 并自动继续播放。
        store.setLayerHasSubpage(layer1ID, hasSubpage: false)
        store.restoreSuspendedLayerIfNeeded(layer1ID)
        XCTAssertEqual(nav.viewControllers.count, 2)
        XCTAssertTrue(store.isExpanded)
        XCTAssertEqual(store.activeLayerID, layer1ID)
        XCTAssertEqual(store.route?.bvid, "BV1VIDEOA")
        XCTAssertTrue(store.suspendedLayers.isEmpty)
        XCTAssertFalse(store.showsInAppMiniPlayer)
        XCTAssertFalse(store.isWaitingForPlayback)
        XCTAssertEqual(store.player?.bvid, "BV1VIDEOA")

        // 6. 再次退出视频 A：zoom 退回根页面。
        store.dismissVideoPage()
        await waitUntil { nav.viewControllers.count == 1 && !store.isVideoPageDismissalInProgress }
        XCTAssertEqual(nav.viewControllers.count, 1)
    }

    func testClosingMiniPlayerWhileOnSpaceKeepsSuspendedLayerIntact() async throws {
        let defaults = makeDefaults()
        let store = NowPlayingStore(defaults: defaults, dependencies: makeDependencies(defaults: defaults))
        defer { store.closeAll() }

        let (window, nav, _) = try mountHarness(store: store, defaults: defaults)
        defer { window.isHidden = true }

        store.open(VideoDetailRoute(bvid: "BV1PARENT", cid: 11, title: "父视频"), from: "BV1PARENT")
        await waitUntil { nav.viewControllers.count == 2 && nav.transitionCoordinator == nil }
        let vc1 = try XCTUnwrap(nav.viewControllers[1] as? VideoZoomPageController)
        store.videoPageDidAppear()
        store.setLayerHasSubpage(vc1.layerID, hasSubpage: true)

        store.open(VideoDetailRoute(bvid: "BV1CHILD", cid: 22, title: "子视频"), from: "space-video-BV1CHILD")
        await waitUntil { nav.viewControllers.count == 3 && nav.transitionCoordinator == nil }
        store.player?.session.onEvent?(.firstFrame)
        store.player?.session.onEvent?(.playing(true))
        store.videoPageDidAppear()

        store.dismissVideoPage()
        await waitUntil { nav.viewControllers.count == 2 && !store.isVideoPageDismissalInProgress }
        XCTAssertTrue(store.showsInAppMiniPlayer)

        // 在 UP 主主页点掉视频 B 的悬浮小窗，不能把当前停留在屏幕上的 UP 主主页层一并清掉。
        store.close()
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(nav.viewControllers.count, 2)
        XCTAssertEqual(store.suspendedLayers.count, 1)
        XCTAssertFalse(store.showsInAppMiniPlayer)
    }

    func testDismissAllVideoPagesAndSearchTabNavigationUnwindNestedStack() async throws {
        let defaults = makeDefaults()
        let store = NowPlayingStore(defaults: defaults, dependencies: .isolated(defaults: defaults))
        defer { store.closeAll() }

        let (window, nav, _) = try mountHarness(store: store, defaults: defaults)
        defer { window.isHidden = true }

        store.open(VideoDetailRoute(bvid: "BV1ROOTTAG", cid: 11, title: "根视频"), from: "BV1ROOTTAG")
        await waitUntil { nav.viewControllers.count == 2 }
        let vc1 = try XCTUnwrap(nav.viewControllers[1] as? VideoZoomPageController)
        store.videoPageDidAppear()
        store.setLayerHasSubpage(vc1.layerID, hasSubpage: true)

        store.open(VideoDetailRoute(bvid: "BV1NESTEDTAG", cid: 22, title: "嵌套视频"), from: "space-video-BV1NESTEDTAG")
        await waitUntil { nav.viewControllers.count == 3 }
        store.videoPageDidAppear()

        let searchNav = SearchTabNavigation()
        searchNav.search("  数码评测  ")
        XCTAssertEqual(searchNav.request?.keyword, "数码评测")

        store.dismissAllVideoPages()
        await waitUntil { nav.viewControllers.count == 1 }
        XCTAssertEqual(nav.viewControllers.count, 1)
        XCTAssertTrue(store.suspendedLayers.isEmpty)
    }
}


/// Read the namespace from a mounted view so SwiftUI supplies a stable identity.
struct ZoomNamespaceFixture: View {
    @Namespace private var namespace
    let capture: (Namespace.ID) -> Void
    var body: some View {
        let _ = capture(namespace)
        Color.clear
    }
}
