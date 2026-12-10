import NeoBiliDomain
import SwiftUI
import UIKit
import XCTest
@testable import NeoBili

@MainActor
final class PlayerReturnGestureTests: XCTestCase {
    func testLeadingBandBoundsAndDefaultWidth() {
        let width = VideoZoomDismissPolicy.defaultLeadingReturnWidth
        XCTAssertEqual(width, 42, accuracy: 0.01)

        let rect = CGRect(x: 0, y: 0, width: 390, height: 220)
        XCTAssertTrue(VideoZoomDismissPolicy.isInLeadingBand(
            point: CGPoint(x: 0, y: 100), rect: rect, width: width
        ))
        XCTAssertTrue(VideoZoomDismissPolicy.isInLeadingBand(
            point: CGPoint(x: width, y: 100), rect: rect, width: width
        ))
        XCTAssertFalse(VideoZoomDismissPolicy.isInLeadingBand(
            point: CGPoint(x: width + 1, y: 100), rect: rect, width: width
        ))
        XCTAssertFalse(VideoZoomDismissPolicy.isInLeadingBand(
            point: CGPoint(x: 10, y: 100), rect: rect, width: 0
        ))
        XCTAssertTrue(VideoZoomDismissPolicy.isInLeadingBand(
            point: CGPoint(x: 360, y: 100), rect: rect, width: width, isRightToLeft: true
        ))
        XCTAssertFalse(VideoZoomDismissPolicy.isInLeadingBand(
            point: CGPoint(x: 10, y: 100), rect: rect, width: width, isRightToLeft: true
        ))
    }

    func testVideoRegionDismissPolicyAllowsLeadingRightwardAndBlocksBodyOrPinchOrSlider() {
        let videoFrame = CGRect(x: 0, y: 59, width: 390, height: 220)
        let width = VideoZoomDismissPolicy.defaultLeadingReturnWidth

        // 左缘 42pt 内向右滑（含轻微单手弧度）：放行。
        XCTAssertTrue(VideoZoomDismissPolicy.allowsVideoRegionDismiss(
            anchorPoint: CGPoint(x: 20, y: 160),
            videoFrame: videoFrame,
            leadingReturnWidth: width,
            velocity: CGVector(dx: 240, dy: 0),
            willBegin: true,
            activeTouchCount: 1,
            isInsideSlider: false
        ))
        XCTAssertTrue(VideoZoomDismissPolicy.allowsVideoRegionDismiss(
            anchorPoint: CGPoint(x: 36, y: 160),
            videoFrame: videoFrame,
            leadingReturnWidth: width,
            velocity: CGVector(dx: 160, dy: 180),
            willBegin: true,
            activeTouchCount: 1,
            isInsideSlider: false
        ))

        // 左缘 42pt 内纯纵向或向左滑：拒绝。
        XCTAssertFalse(VideoZoomDismissPolicy.allowsVideoRegionDismiss(
            anchorPoint: CGPoint(x: 15, y: 160),
            videoFrame: videoFrame,
            leadingReturnWidth: width,
            velocity: CGVector(dx: 20, dy: 260),
            willBegin: true,
            activeTouchCount: 1,
            isInsideSlider: false
        ))
        XCTAssertFalse(VideoZoomDismissPolicy.allowsVideoRegionDismiss(
            anchorPoint: CGPoint(x: 15, y: 160),
            videoFrame: videoFrame,
            leadingReturnWidth: width,
            velocity: CGVector(dx: -240, dy: 0),
            willBegin: true,
            activeTouchCount: 1,
            isInsideSlider: false
        ))

        // 视频主体区（超过 42pt）：拒绝。
        XCTAssertFalse(VideoZoomDismissPolicy.allowsVideoRegionDismiss(
            anchorPoint: CGPoint(x: 60, y: 160),
            videoFrame: videoFrame,
            leadingReturnWidth: width,
            velocity: CGVector(dx: 300, dy: 0),
            willBegin: true,
            activeTouchCount: 1,
            isInsideSlider: false
        ))

        // 双指捏合、滑杆上、或全屏（width = 0）：拒绝。
        XCTAssertFalse(VideoZoomDismissPolicy.allowsVideoRegionDismiss(
            anchorPoint: CGPoint(x: 15, y: 160),
            videoFrame: videoFrame,
            leadingReturnWidth: width,
            velocity: CGVector(dx: 300, dy: 0),
            willBegin: true,
            activeTouchCount: 2,
            isInsideSlider: false
        ))
        XCTAssertFalse(VideoZoomDismissPolicy.allowsVideoRegionDismiss(
            anchorPoint: CGPoint(x: 15, y: 250),
            videoFrame: videoFrame,
            leadingReturnWidth: width,
            velocity: CGVector(dx: 300, dy: 0),
            willBegin: true,
            activeTouchCount: 1,
            isInsideSlider: true
        ))
        XCTAssertFalse(VideoZoomDismissPolicy.allowsVideoRegionDismiss(
            anchorPoint: CGPoint(x: 15, y: 160),
            videoFrame: videoFrame,
            leadingReturnWidth: 0,
            velocity: CGVector(dx: 300, dy: 0),
            willBegin: true,
            activeTouchCount: 1,
            isInsideSlider: false
        ))
    }

    func testContentRegionDismissPolicySeparatesHorizontalFromVerticalScroll() {
        let hostBounds = CGRect(x: 0, y: 0, width: 390, height: 844)

        // 内容区任意位置向右横滑：放行。
        XCTAssertTrue(VideoZoomDismissPolicy.allowsContentRegionDismiss(
            anchorPoint: CGPoint(x: 120, y: 500),
            hostBounds: hostBounds,
            velocity: CGVector(dx: 280, dy: 40)
        ))
        // 内容区左缘带轻微向下弧度右滑：放行。
        XCTAssertTrue(VideoZoomDismissPolicy.allowsContentRegionDismiss(
            anchorPoint: CGPoint(x: 12, y: 500),
            hostBounds: hostBounds,
            velocity: CGVector(dx: 140, dy: 200)
        ))
        // 内容区纵向滚动/下拉：拒绝。
        XCTAssertFalse(VideoZoomDismissPolicy.allowsContentRegionDismiss(
            anchorPoint: CGPoint(x: 120, y: 500),
            hostBounds: hostBounds,
            velocity: CGVector(dx: 30, dy: 300)
        ))
    }

    func testDismissPolicyUsesStartPointEvenAfterHorizontalTravel() throws {
        let hostWindow = try XCTUnwrap(
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first { !$0.isHidden }
        )
        let hostView = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let videoView = UIView(frame: CGRect(x: 0, y: 59, width: 390, height: 220))
        hostView.addSubview(videoView)
        hostWindow.addSubview(hostView)
        defer { hostView.removeFromSuperview() }

        let policy = VideoZoomDismissPolicy()
        policy.videoRegionView = videoView

        // 起手在 x = 35（42pt 内），系统回调时手指已滑到 x = 58，仍按起手点放行。
        XCTAssertTrue(policy.shouldBeginDismiss(
            location: CGPoint(x: 58, y: 160),
            startLocation: CGPoint(x: 35, y: 160),
            velocity: CGVector(dx: 320, dy: 10),
            willBegin: true,
            activeTouchCount: 1,
            in: hostView
        ))

        // 推入二级页或全屏标记 isDismissBlocked 时，全区域拒绝。
        policy.isDismissBlocked = true
        XCTAssertFalse(policy.shouldBeginDismiss(
            location: CGPoint(x: 58, y: 160),
            startLocation: CGPoint(x: 12, y: 160),
            velocity: CGVector(dx: 320, dy: 10),
            willBegin: true,
            activeTouchCount: 1,
            in: hostView
        ))
    }

    func testSourceRegistryTracksVisibleMountedViewsOnly() throws {
        let hostWindow = try XCTUnwrap(
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first { !$0.isHidden }
        )
        let registry = VideoZoomSourceRegistry()
        let anchor = UIView(frame: CGRect(x: 16, y: 120, width: 180, height: 112))
        registry.register(anchor, for: "BV1TEST")

        // 尚未挂载到 window 时不返回。
        XCTAssertNil(registry.sourceView(for: "BV1TEST"))

        hostWindow.addSubview(anchor)
        defer { anchor.removeFromSuperview() }
        XCTAssertTrue(registry.sourceView(for: "BV1TEST") === anchor)

        anchor.isHidden = true
        XCTAssertNil(registry.sourceView(for: "BV1TEST"))

        anchor.isHidden = false
        registry.unregister(anchor, for: "BV1TEST")
        XCTAssertNil(registry.sourceView(for: "BV1TEST"))
    }

    func testZoomSourceContainerRestoresDisplacedGeometryAfterTransition() {
        let home = UIView(frame: CGRect(x: 0, y: 0, width: 180, height: 210))
        let other = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let container = VideoZoomSourceContainerView(frame: home.bounds)
        container.homeSuperview = home
        home.addSubview(container)

        let childHost = UIView(frame: container.bounds)
        container.addSubview(childHost)

        let registry = VideoZoomSourceRegistry()
        registry.register(container, for: "BV1DISPLACED")
        // 子视图随后尝试以同一 ID 登记时，绝不能把外层隔离容器降级覆写为内部宿主视图。
        registry.register(childHost, for: "BV1DISPLACED")
        XCTAssertTrue(registry.registeredView(for: "BV1DISPLACED") === container)

        // 模拟 UIKit 缩放转场把容器移到转场层且遗留位移、缩放与隐藏状态。
        other.addSubview(container)
        container.transform = CGAffineTransform(scaleX: 1.5, y: 1.5)
        container.frame = CGRect(x: 12, y: 240, width: 180, height: 210)
        container.alpha = 0
        container.isHidden = true
        childHost.alpha = 0
        childHost.isHidden = true

        registry.restoreAllSourceGeometries(reattachIfNeeded: true)

        XCTAssertTrue(container.superview === home)
        XCTAssertEqual(container.transform, .identity)
        XCTAssertEqual(container.frame, home.bounds)
        XCTAssertEqual(container.alpha, 1, accuracy: 0.001)
        XCTAssertFalse(container.isHidden)
        XCTAssertEqual(childHost.alpha, 1, accuracy: 0.001)
        XCTAssertFalse(childHost.isHidden)
        XCTAssertEqual(childHost.frame, container.bounds)
    }

    func testPlayerGestureInputReservesLeadingEdgeForReturnWhileKeepingTap() {
        let input = PlayerGestureInputView()
        input.frame = CGRect(x: 0, y: 0, width: 390, height: 220)
        input.leadingReturnEdgeWidth = VideoZoomDismissPolicy.defaultLeadingReturnWidth

        let edgePoint = CGPoint(x: 38, y: 110)
        let bodyPoint = CGPoint(x: 43, y: 110)

        XCTAssertFalse(input.shouldReceiveTouch(for: input.pan, at: edgePoint))
        XCTAssertFalse(input.shouldReceiveTouch(for: input.hold, at: edgePoint))
        XCTAssertTrue(input.shouldReceiveTouch(for: input.tap, at: edgePoint))

        XCTAssertTrue(input.shouldReceiveTouch(for: input.pan, at: bodyPoint))
        XCTAssertTrue(input.shouldReceiveTouch(for: input.hold, at: bodyPoint))
        XCTAssertTrue(input.shouldReceiveTouch(for: input.tap, at: bodyPoint))

        input.leadingReturnEdgeWidth = 0
        XCTAssertTrue(input.shouldReceiveTouch(for: input.pan, at: edgePoint))
        XCTAssertTrue(input.shouldReceiveTouch(for: input.hold, at: edgePoint))
    }

    private struct ColdLaunchHomeHarness: View {
        let viewModel: HomeViewModel
        @Environment(NowPlayingStore.self) private var nowPlaying
        @State private var selectedTab = 0
        @Namespace private var ns

        var body: some View {
            TabView(selection: $selectedTab) {
                Tab("推荐", systemImage: "house", value: 0) {
                    HomeView(isSelected: true, viewModel: viewModel)
                }
            }
            .tabMiniPlayerHost(isActive: { true }, transitionNamespace: ns)
            .videoPagePresenter(isActive: { true }, namespace: ns)
            .environment(\.videoTransitionNamespace, ns)
        }
    }

    func testColdLaunchFirstExitKeepsZoomSourceContainersAndVisibleCards() async throws {
        let suiteName = "cold-launch-first-exit-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(true, forKey: PlaybackWindowSettings.storageKey)

        let videos: [VideoSummary] = (1...6).map { index in
            VideoSummary(
                bvid: "BV1COLD000\(index)",
                aid: index,
                cid: index * 10,
                title: "冷启动测试视频卡片标题 \(index)",
                pic: "",
                desc: "",
                duration: 120,
                pubdate: 0,
                owner: VideoOwner(mid: index, name: "UP 主 \(index)", face: ""),
                stat: VideoStat(view: 1000 * index, danmaku: 10, like: 0, favorite: 0, coin: 0, share: 0, reply: 5),
                isLargeRecommendationCard: index == 1
            )
        }

        let homeVM = HomeViewModel(
            defaults: defaults,
            source: .web,
            fetchRecommendations: { _ in
                RecommendationBatch(videos: videos, nextRequest: nil)
            }
        )
        let store = NowPlayingStore(defaults: defaults, dependencies: .isolated(defaults: defaults))
        defer { store.close() }

        let root = ColdLaunchHomeHarness(viewModel: homeVM)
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
        defer { window.isHidden = true }

        try? await Task.sleep(for: .milliseconds(800))
        host.view.layoutIfNeeded()

        func findCollectionView(in view: UIView) -> UICollectionView? {
            if let cv = view as? UICollectionView { return cv }
            for sub in view.subviews {
                if let found = findCollectionView(in: sub) { return found }
            }
            return nil
        }

        func findZoomNav(in vc: UIViewController) -> VideoZoomNavigationController? {
            if let nav = vc as? VideoZoomNavigationController { return nav }
            for child in vc.children {
                if let found = findZoomNav(in: child) { return found }
            }
            return nil
        }

        let nav = try XCTUnwrap(findZoomNav(in: host))
        let coordinator = try XCTUnwrap(nav.delegate as? VideoZoomNavigationCoordinator)
        let cv = try XCTUnwrap(findCollectionView(in: window))

        let first = videos[0]
        store.open(
            VideoDetailRoute(bvid: first.bvid, cid: first.cid, cover: first.pic, title: first.title, artist: first.owner.name, aid: first.aid),
            from: first.bvid
        )
        for _ in 0..<40 {
            if nav.viewControllers.count == 2,
               store.activeTransitionSourceID == NowPlayingStore.miniPlayerTransitionSourceID {
                break
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(nav.viewControllers.count, 2)
        XCTAssertEqual(store.activeTransitionSourceID, NowPlayingStore.miniPlayerTransitionSourceID)

        store.dismissVideoPage()
        for _ in 0..<40 {
            if nav.viewControllers.count == 1, !store.isVideoPageDismissalInProgress {
                break
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        host.view.layoutIfNeeded()

        XCTAssertEqual(nav.viewControllers.count, 1)
        XCTAssertGreaterThan(cv.visibleCells.count, 0)
        for cell in cv.visibleCells {
            XCTAssertFalse(cell.isHidden)
            XCTAssertGreaterThan(cell.alpha, 0.99)
            XCTAssertGreaterThan(cell.contentView.alpha, 0.99)
            let container = try XCTUnwrap(cell.contentView.subviews.first as? VideoZoomSourceContainerView)
            XCTAssertFalse(container.isHidden)
            XCTAssertGreaterThan(container.alpha, 0.99)
            XCTAssertEqual(container.frame, cell.contentView.bounds)
        }

        // 退出后卡片重新入窗时，AnchorView 绝不能把登记源降级为 _UIHostingView。
        let mirror = Mirror(reflecting: coordinator)
        if let registry = mirror.children.first(where: { $0.label == "zoomSources" })?.value as? VideoZoomSourceRegistry {
            for index in 1...4 {
                let registered = registry.registeredView(for: "BV1COLD000\(index)")
                XCTAssertTrue(registered is VideoZoomSourceContainerView,
                              "BV1COLD000\(index) 应保持为 VideoZoomSourceContainerView，实际为 \(String(describing: registered))")
            }
        }
    }
}
