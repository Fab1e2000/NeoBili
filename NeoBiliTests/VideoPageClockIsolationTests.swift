#if NEOBILI_REGRESSION
@testable import NeoBiliDomain
import SwiftUI
import XCTest
@testable import NeoBili

@MainActor
final class VideoPageClockIsolationTests: XCTestCase {
    func testPlaybackClockLeavesBothMountedListsAlone() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let suite = "neobili.page-clock.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: PlaybackWindowSettings.storageKey)
        let isolated = PlaybackDependencies.isolated(defaults: defaults)
        var services = isolated.services
        let detail = OfflineSelectionTests.detail("BVClockIsolation")
        let related = VideoSummary(bvid: "BVRelatedClock", aid: 2, cid: 12, title: "推荐",
            pic: "", desc: "", duration: 60, pubdate: 0, owner: detail.owner, stat: detail.stat)
        services.video.appRelatedPageOperation = { _, _, _, _, _, _ in
            AppRelatedPage(videos: [related], canLoadMore: false, hasRelatedModule: true)
        }
        let comment = try JSONDecoder().decode(Comment.self, from: Data(#"{"rpid":7,"ctime":1,"like":0,"rcount":0,"member":{"uname":"作者","avatar":""},"content":{"message":"时钟测试"}}"#.utf8))
        services.comment.commentsOperation = { _, _, _, _ in
            CommentPage(page: .init(num: 1, size: 20, count: 1), replies: [comment])
        }

        // Supply frames through the real session callback while media transport stays suspended.
        let mediaRequested = expectation(description: "Playback model entered its URL load")
        let (waiting, finish) = AsyncStream<Void>.makeStream()
        defer { finish.finish() }
        let cache = VideoPreparationCache(detailLoader: { _ in detail }, playbackLoader: { _, _ in
            mediaRequested.fulfill()
            for await _ in waiting {}
            throw CancellationError()
        }, scrollPrefetchEnabled: { false }, sessionProvider: services.session.currentID)
        let store = NowPlayingStore(defaults: defaults, dependencies: PlaybackDependencies(
            services: services, preparation: cache, progress: isolated.progress,
            likes: isolated.likes, systemMedia: isolated.systemMedia))
        defer { store.close() }
        store.open(VideoDetailRoute(bvid: detail.bvid, cid: detail.cid, aid: detail.aid), from: "fixture")
        store.videoPageDidAppear()
        store.section = .comments

        var updates: [VideoPageSection: Int] = [:]
        VideoPageListUpdateProbe.onUpdate = { updates[$0, default: 0] += 1 }
        defer { VideoPageListUpdateProbe.onUpdate = nil }
        let window = UIWindow(windowScene: scene)
        let previous = scene.keyWindow
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let host = UIHostingController(rootView: VideoPage().environment(store)
            .environment(AccountStore()).environment(ActionFeedback()).environment(\.applicationServices, services))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }

        let player = try XCTUnwrap(store.player)
        let send = try XCTUnwrap(player.session.onEvent)
        await fulfillment(of: [mediaRequested], timeout: 5)
        send(.firstFrame)
        send(.playing(true))
        await displayFrames(30) { _ in window.layoutIfNeeded() }
        XCTAssertNotNil(store.detailViewModel?.detail)
        XCTAssertEqual(store.detailViewModel?.related.count, 1)
        XCTAssertEqual(store.commentsViewModel?.rootRowModels.count, 1)
        XCTAssertGreaterThan(updates[.description, default: 0], 0)
        XCTAssertGreaterThan(updates[.comments, default: 0], 0)

        updates.removeAll()
        await displayFrames(122) { frame in
            if frame <= 120 {
                send(.position(Double(frame) / 10))
                send(.buffered(3))
            }
            window.layoutIfNeeded()
        }
        XCTAssertEqual(player.currentTime, 12)
        print("VideoPage probe: 120 playback ticks, description bridge updates=\(updates[.description, default: 0]), comments bridge updates=\(updates[.comments, default: 0])")
        XCTAssertEqual(updates[.description, default: 0], 0)
        XCTAssertEqual(updates[.comments, default: 0], 0)
    }

    /// Give SwiftUI an independent display transaction for every clock sample.
    private func displayFrames(_ count: Int, action: @escaping (Int) -> Void) async {
        let done = expectation(description: "Display processed \(count) callbacks")
        let driver = ClockDisplayDriver()
        var frame = 0
        driver.action = {
            guard frame < count else { return }
            frame += 1
            action(frame)
            if frame == count { done.fulfill() }
        }
        let link = CADisplayLink(target: driver, selector: #selector(ClockDisplayDriver.advance))
        link.add(to: .main, forMode: .common)
        defer { link.invalidate() }
        await fulfillment(of: [done], timeout: 20)
    }
}

@MainActor
private final class ClockDisplayDriver: NSObject {
    var action: (() -> Void)?
    @objc func advance() { action?() }
}
#endif
