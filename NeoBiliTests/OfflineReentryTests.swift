import NeoBiliDomain
import SwiftUI
import Synchronization
import UIKit
import XCTest
@testable import NeoBili

@MainActor
final class OfflineReentryTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        let name = "offline-reentry-\(UUID())"
        let value = UserDefaults(suiteName: name)!
        addTeardownBlock { value.removePersistentDomain(forName: name) }
        return value
    }

    private func makeDescriptor(idSuffix: String = "1", cid: Int = 1) -> OfflinePlaybackDescriptor {
        let item = OfflineVideo(
            bvid: "BV-offline-\(idSuffix)", cid: cid, aid: cid,
            title: "离线测试 \(idSuffix)", partTitle: "", author: "NeoBili",
            cover: nil, duration: 10, groupID: "fixture-\(idSuffix)", groupTitle: "离线测试", order: 0
        )
        var entry = OfflineCacheEntry(video: item, quality: 80, accountID: nil)
        entry.state = .completed
        entry.width = 320
        entry.height = 180
        return .init(
            leaseID: UUID(), entry: entry,
            videoURLs: [URL(fileURLWithPath: "/offline/video-\(idSuffix).mp4")],
            audioURL: nil, coverURL: nil, danmaku: [], subtitles: []
        )
    }

    private struct HarnessView: View {
        @Environment(NowPlayingStore.self) private var store
        @Namespace private var ns

        var body: some View {
            NavigationStack {
                Color.blue
                    .overlay { Text("Offline List") }
            }
            .environment(\.videoTransitionNamespace, ns)
            .videoPagePresenter(namespace: ns)
        }
    }

    /// 复现退出离线视频后短时间重入：占位图在 `.aspectRatio(contentMode: .fit)` 下先测得正方形尺寸 `S1`，
    /// 命中内存缓存后变成 16:9 封面撑宽到 `S2`，`S2` 未命中若回退占位并把测量尺寸缩回 `S1`，就会在
    /// `S1 <-> S2` 之间陷入主线程布局死循环。单调扩大的测量策略应快速收敛并正常显示完整封面。
    func testCachedFitImageDoesNotOscillateLayoutOnReentry() async throws {
        let containerSize = CGSize(width: 393, height: 221)
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: containerSize)
        let scale = scene.screen.scale
        let coverURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("offline-cover-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: coverURL) }

        let coverImage = UIGraphicsImageRenderer(size: CGSize(width: 640, height: 360)).image { ctx in
            UIColor.systemPink.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 640, height: 360))
        }
        try XCTUnwrap(coverImage.pngData()).write(to: coverURL)

        // 预热占位图在 .fit 下首次测得的正方形尺寸缓存，复现首次退出后短时间内重入的缓存状态。
        let squarePixelSize = try XCTUnwrap(ImagePixelSize(points: CGSize(width: containerSize.height, height: containerSize.height), scale: scale))
        BiliImageMemoryCache.insert(coverImage, for: coverURL, pixelSize: squarePixelSize)

        var fittedWidth: CGFloat = 0
        let root = ZStack {
            Color.black
            OfflineArtwork(url: coverURL)
                .aspectRatio(contentMode: .fit)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { fittedWidth = $0 }
        }
        .frame(width: containerSize.width, height: containerSize.height)

        let host = UIHostingController(rootView: root)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        let start = ContinuousClock.now
        for _ in 0..<15 {
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            if fittedWidth > 350 { break }
            try? await Task.sleep(for: .milliseconds(30))
        }
        let elapsed = ContinuousClock.now - start

        XCTAssertLessThan(elapsed, .seconds(1), "命中缓存的离线封面不应触发主线程布局死循环")
        XCTAssertGreaterThan(fittedWidth, 350, "应收敛并按 16:9 完整宽度显示封面，实际宽度为 \(fittedWidth)")
    }

    func testReenterSameOfflineVideoDuringDismissalWindow() async throws {
        let defaults = makeDefaults()
        defaults.set(false, forKey: PlaybackWindowSettings.storageKey)
        let store = NowPlayingStore(defaults: defaults, dependencies: .isolated(defaults: defaults))
        defer { store.close() }
        let descriptor = makeDescriptor()
        let service = OfflineCacheService(playback: { _ in descriptor })

        let root = HarnessView()
            .environment(store)
            .environment(AccountStore())
            .environment(ActionFeedback())

        let host = UIHostingController(rootView: root)
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        defer { window.isHidden = true }

        try await store.openOffline(descriptor.entry.id, service: service, from: "offline-\(descriptor.entry.id)")
        try? await Task.sleep(for: .milliseconds(500))

        store.dismissVideoPage()
        try? await Task.sleep(for: .milliseconds(100))

        try await store.openOffline(descriptor.entry.id, service: service, from: "offline-\(descriptor.entry.id)")
        try? await Task.sleep(for: .milliseconds(600))

        XCTAssertTrue(store.isExpanded, "重入后应处于展开态")
        XCTAssertFalse(store.isVideoPageDismissalInProgress, "重入后不应残留在退出中状态")
        XCTAssertTrue(containsPresentedVideoPage(in: host), "重入后视频页应呈现在屏幕上")

        // 再次退出仍可正常触发，不被旧退出状态卡住。
        store.dismissVideoPage()
        XCTAssertFalse(store.isExpanded)
        XCTAssertTrue(store.isVideoPageDismissalInProgress)
    }

    private func containsPresentedVideoPage(in controller: UIViewController) -> Bool {
        if controller.presentedViewController != nil { return true }
        if let nav = controller as? VideoZoomNavigationController,
           nav.topViewController is VideoZoomPageController {
            return true
        }
        return controller.children.contains { containsPresentedVideoPage(in: $0) }
    }

    func testFinishDismissalDoesNotCancelInFlightOpenOfflineForAnotherEntry() async throws {
        let defaults = makeDefaults()
        defaults.set(false, forKey: PlaybackWindowSettings.storageKey)
        let store = NowPlayingStore(defaults: defaults, dependencies: .isolated(defaults: defaults))
        defer { store.close() }
        let first = makeDescriptor(idSuffix: "first", cid: 1)
        let second = makeDescriptor(idSuffix: "second", cid: 2)
        let resumeSecond = Mutex<CheckedContinuation<OfflinePlaybackDescriptor, Never>?>(nil)

        let service = OfflineCacheService(playback: { id in
            if id == first.entry.id { return first }
            return await withCheckedContinuation { continuation in
                resumeSecond.withLock { $0 = continuation }
            }
        })

        try await store.openOffline(first.entry.id, service: service, from: "offline-first")
        store.dismissVideoPage()

        let openSecond = Task {
            try await store.openOffline(second.entry.id, service: service, from: "offline-second")
        }
        while resumeSecond.withLock({ $0 == nil }) { await Task.yield() }

        // 旧页面退出完成并清理，不应取消正在打开的新离线视频。
        store.finishDismissal()
        resumeSecond.withLock({ $0 })?.resume(returning: second)
        try await openSecond.value

        XCTAssertEqual(store.offline?.entry.id, second.entry.id)
        XCTAssertTrue(store.isExpanded)
    }
}
