@testable import NeoBiliDomain
@testable import NeoBili
import SwiftUI
import UIKit
import XCTest

@MainActor
final class CommentComposerHitTestTests: XCTestCase {
    func testScrolledVideoCommentsComposerIsNotInterceptedByUnderlyingCollection() async throws {
        let comments = (1...20).map { index -> Comment in
            let json = """
            {
              "rpid": \(1000 + index),
              "ctime": 1700000000,
              "like": 10,
              "rcount": 2,
              "member": { "mid": \(index), "uname": "用户\(index)", "avatar": "" },
              "content": { "message": "第 \(index) 条评论内容，包含一段文字和链接 https://www.bilibili.com/video/BV1GJ411x7h7" }
            }
            """
            return try! JSONDecoder().decode(Comment.self, from: Data(json.utf8))
        }
        let detailJSON = """
        {
          "bvid": "BV1GJ411x7h7",
          "aid": 170001,
          "cid": 279786,
          "title": "测试视频",
          "desc": "测试简介",
          "pic": "",
          "duration": 120,
          "pubdate": 1700000000,
          "owner": { "mid": 1, "name": "UP主", "face": "" },
          "stat": { "view": 100, "danmaku": 10, "reply": 20, "favorite": 5, "coin": 3, "share": 1, "like": 50 },
          "pages": [{ "cid": 279786, "page": 1, "part": "P1", "duration": 120 }]
        }
        """
        let detail = try JSONDecoder().decode(VideoDetail.self, from: Data(detailJSON.utf8))

        var services = ApplicationServices.live
        services.comment = CommentService(
            commentsOperation: { _, _, _, _ in CommentPage(page: CommentPageInfo(num: 1, size: 20, count: 20), replies: comments) }
        )
        services.video = VideoService(videoDetailOperation: { _ in detail })

        let defaults = UserDefaults(suiteName: "neobili.composer.hittest.\(UUID().uuidString)")!
        let account = AccountStore(
            client: .init(
                credentials: { .init(hasCredentials: true, accountID: 42) },
                save: { _, _ in },
                clear: {},
                profile: { throw URLError(.notConnectedToInternet) },
                saveAppAuthorization: { _, _ in }
            ),
            defaults: defaults,
            monitorNetwork: false
        )
        await account.restoreSessionIfNeeded()
        let feedback = ActionFeedback()
        var deps = PlaybackDependencies.isolated(defaults: defaults, video: services.video)
        deps = PlaybackDependencies(
            services: services,
            preparation: VideoPreparationCache(
                detailLoader: { _ in detail },
                playbackLoader: { _, _ in throw URLError(.notConnectedToInternet) },
                scrollPrefetchEnabled: { false }, sessionProvider: { UUID() }
            ),
            progress: deps.progress, likes: deps.likes, relations: deps.relations, systemMedia: deps.systemMedia
        )
        let nowPlaying = NowPlayingStore(defaults: defaults, dependencies: deps)
        nowPlaying.open(VideoDetailRoute(bvid: detail.bvid, cid: detail.cid, title: detail.title, aid: detail.aid), from: "test")
        nowPlaying.videoPageDidAppear()
        nowPlaying.section = .description

        let root = VideoPage()
            .environment(account)
            .environment(feedback)
            .environment(nowPlaying)
            .environment(\.applicationServices, services)

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        let controller = UIHostingController(rootView: root)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))

        nowPlaying.section = .comments
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(500))
        window.layoutIfNeeded()

        let collection = try XCTUnwrap(findSubview(of: CommentCollectionScrollView.self, in: window))
        collection.contentOffset = CGPoint(x: 0, y: 300)
        collection.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(250))

        let textView = try XCTUnwrap(findSubview(of: UITextView.self, in: window))
        let textFrame = textView.convert(textView.bounds, to: window)
        let inputHost = try XCTUnwrap(findAncestor(named: "NativeCommentInputBar", from: textView))
        let inputFrame = inputHost.convert(inputHost.bounds, to: window)

        // 文本输入区中央的任意点必须命中 UITextView，不能穿透到下方评论列表。
        for x in [60.0, 196.0, 340.0] {
            let centerPoint = CGPoint(x: x, y: textFrame.midY)
            let hit = try XCTUnwrap(window.hitTest(centerPoint, with: nil))
            XCTAssertTrue(hit.isDescendant(of: textView), "Point \(centerPoint) hit \(type(of: hit)) instead of textView")
            XCTAssertFalse(hit.isDescendant(of: collection), "Point \(centerPoint) leaked into comments collection")
        }

        // 胶囊上下内边距区域也必须落在输入栏宿主内，不能被底部 36pt 裁切或穿透到列表。
        for y in [inputFrame.minY + 10, inputFrame.maxY - 6] {
            let point = CGPoint(x: 196, y: y)
            let hit = try XCTUnwrap(window.hitTest(point, with: nil))
            XCTAssertTrue(hit.isDescendant(of: inputHost), "Point \(point) hit \(type(of: hit)) instead of inputHost")
            XCTAssertFalse(hit.isDescendant(of: collection), "Point \(point) leaked into comments collection")
        }

        // 输入栏下方的列表可见区域不应因顶部模糊补偿而被裁切失效。
        let belowComposer = CGPoint(x: 196, y: min(window.bounds.maxY - 4, inputFrame.maxY + 4))
        let hitBelow = try XCTUnwrap(window.hitTest(belowComposer, with: nil))
        XCTAssertTrue(hitBelow.isDescendant(of: collection), "Bottom area \(belowComposer) was clipped and hit \(type(of: hitBelow))")

        // 聚焦展开输入框后：点击评论列表或上方视频区必须由收起遮罩截获，而不是触发下方内容；
        // 点击输入栏本身仍需穿透到输入框。
        textView.becomeFirstResponder()
        try await Task.sleep(for: .milliseconds(250))
        window.layoutIfNeeded()

        let shield = try XCTUnwrap(findSubview(of: ComposerDismissShieldView.self, in: window))
        let commentPoint = CGPoint(x: 196, y: 450)
        let videoPoint = CGPoint(x: 196, y: 150)
        XCTAssertTrue(window.hitTest(commentPoint, with: nil) === shield, "Active composer should intercept comment list taps")
        XCTAssertTrue(window.hitTest(videoPoint, with: nil) === shield, "Active composer should intercept video player taps")

        let activeTextFrame = textView.convert(textView.bounds, to: window)
        let activeInputHit = try XCTUnwrap(window.hitTest(CGPoint(x: 196, y: activeTextFrame.midY), with: nil))
        XCTAssertTrue(activeInputHit.isDescendant(of: textView), "Active composer must keep input bar interactive")

        // 收起后遮罩立刻移除，下方评论列表恢复正常响应。
        shield.onDismiss?()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(findSubview(of: ComposerDismissShieldView.self, in: window))
        let restoredHit = try XCTUnwrap(window.hitTest(commentPoint, with: nil))
        XCTAssertTrue(restoredHit.isDescendant(of: collection))
    }

    private func findSubview<T: UIView>(of type: T.Type, in view: UIView) -> T? {
        if let match = view as? T { return match }
        for sub in view.subviews {
            if let found = findSubview(of: type, in: sub) { return found }
        }
        return nil
    }

    private func findAncestor(named fragment: String, from view: UIView) -> UIView? {
        var current: UIView? = view
        while let candidate = current {
            if "\(type(of: candidate))".contains(fragment) { return candidate }
            current = candidate.superview
        }
        return nil
    }
}
