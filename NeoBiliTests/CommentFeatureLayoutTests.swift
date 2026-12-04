@testable import NeoBiliDomain
import SwiftUI
import UIKit
import XCTest
@testable import NeoBili

@MainActor
final class CommentFeatureLayoutTests: XCTestCase {
    func testLightweightBadgePinAndInteractionsAtLargeTextSizes() async throws {
        let root = try comment(1, replies: true)
        let model = CommentsViewModel(oid: 1, type: 1, uploaderID: 42, fetchComments: { _, _, _, _ in
            .init(page: .init(num: 1, size: 20, count: 1), replies: [root], pinnedReplies: [root])
        })
        await model.loadInitial()
        XCTAssertFalse(model.isWaitingForFirstReplies(root), "Existing preview replies must remain visible")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        defer { previous?.makeKey() }
        var heights: [CGFloat] = []
        for scheme in [ColorScheme.light, .dark] {
            for size in [DynamicTypeSize.large, .accessibility3] {
                let content = VStack(alignment: .leading, spacing: 0) {
                    CommentSortHeader(viewModel: model)
                    SnapshotCommentRow(comment: root, viewModel: model)
                        .padding(16)
                    Divider()
                    SnapshotCommentRow(comment: root.replies![0], viewModel: model, showsReplies: false, root: root)
                        .padding(16)
                }
                .frame(width: 390)
                .background(Color(uiColor: .systemBackground))
                .environment(AccountStore())
                .environment(\.colorScheme, scheme)
                .environment(\.dynamicTypeSize, size)
                // Menu is UIKit-backed and cannot be captured by ImageRenderer.
                let window = UIWindow(windowScene: scene)
                let host = UIHostingController(rootView: content)
                host.safeAreaRegions = []
                let fitting = host.sizeThatFits(in: CGSize(width: 390, height: 5000))
                window.frame = CGRect(x: 0, y: 0, width: 390, height: fitting.height)
                window.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
                window.rootViewController = host
                window.makeKeyAndVisible()
                try await Task.sleep(for: .milliseconds(150))
                window.layoutIfNeeded()
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                window.isHidden = true
                window.rootViewController = nil
                XCTAssertEqual(image.size.width, 390, "Long names and badges must fit the viewport")
                XCTAssertGreaterThan(image.size.height, 350)
                heights.append(image.size.height)
                let attachment = XCTAttachment(image: image)
                attachment.name = "comment-A-\(scheme)-\(size)"
                attachment.lifetime = .keepAlways
                add(attachment)
                let badge = try XCTUnwrap(CommentUPBadge.inlineImage(size: size, scale: 2, color: .pink, scheme: scheme))
                let badgeRenderer = ImageRenderer(content: badge)
                XCTAssertNotNil(badgeRenderer.uiImage, "Inline preview must use the same rendered badge")
            }
        }
        XCTAssertGreaterThan(heights[1], heights[0])
        XCTAssertGreaterThan(heights[3], heights[2])
    }

    func testProfileNavigationReturnsToSameCommentsAndDraft() async throws {
        let rows = try (1...35).map { try comment($0) }
        let session = UUID()
        let services = ApplicationServices(session: .init(currentID: { session }, homeAccount: { .init(accountID: nil, hasAppCredential: false) }))
        let model = CommentsViewModel(oid: 1, type: 1, uploaderID: 42, services: services,
            fetchComments: { _, _, _, _ in .init(page: .init(num: 1, size: 35, count: 35), replies: rows) })
        await model.loadInitial()
        model.commentDraft(root: 0).text = "主页返回后继续写 [doge]"
        let probe = AuthorNavigationProbe()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: AuthorNavigationFixture(model: model, probe: probe)
            .environment(AccountStore()).environment(ActionFeedback()).environment(NowPlayingStore())
            .environment(\.applicationServices, services))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        try await Task.sleep(for: .milliseconds(300))
        let scroll = try XCTUnwrap(descendants(host.view).compactMap { $0 as? UIScrollView }.first { $0.contentSize.height > 1500 })
        XCTAssertNotNil(scroll.refreshControl, "The real comment list needs native pull to refresh")
        scroll.setContentOffset(CGPoint(x: 0, y: 350), animated: false)
        try await Task.sleep(for: .milliseconds(100))
        let offset = scroll.contentOffset.y
        try XCTUnwrap(probe.open)(rows[0].member)
        try await Task.sleep(for: .milliseconds(450))
        let navigation = try XCTUnwrap(controllers(host).compactMap { $0 as? UINavigationController }.first)
        XCTAssertEqual(navigation.viewControllers.count, 2, "Author routing must push the existing SpaceView")
        XCTAssertTrue(navigation.topViewController?.navigationItem.title?.contains("很长") == true)
        navigation.popViewController(animated: false)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(navigation.viewControllers.count, 1)
        XCTAssertEqual(model.commentDraft(root: 0).text, "主页返回后继续写 [doge]")
        XCTAssertEqual(model.comments.map(\.id), rows.map(\.id))
        XCTAssertEqual(scroll.contentOffset.y, offset, accuracy: 1)
    }

    func testRootAndReplyResolveSeparateCopyActionsInOneListMenu() async throws {
        let root = try comment(1, replies: true)
        let model = CommentsViewModel(oid: 1, type: 1, fetchComments: { _, _, _, _ in
            .init(page: .init(num: 1, size: 20, count: 1), replies: [root])
        })
        await model.loadInitial()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: AuthorNavigationFixture(model: model, probe: AuthorNavigationProbe())
            .environment(AccountStore(monitorNetwork: false)).environment(ActionFeedback()).environment(NowPlayingStore()))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        try await TestWindowTransition.wait(for: host)
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        let list = try XCTUnwrap(descendants(host.view).compactMap { $0 as? UICollectionView }.first { $0.refreshControl != nil })
        let interactions = list.interactions.compactMap { $0 as? UIContextMenuInteraction }.filter {
            $0.delegate is ResolvedMenuInstaller<CommentMenuTarget>.Coordinator
        }
        XCTAssertEqual(interactions.count, 1)
        let coordinator = try XCTUnwrap(interactions.first?.delegate as? ResolvedMenuInstaller<CommentMenuTarget>.Coordinator)
        let markers = descendants(list).compactMap { $0 as? ResolvedMenuMarkerView<CommentMenuTarget> }
        for comment in [root, try XCTUnwrap(root.replies?.first)] {
            let marker = try XCTUnwrap(markers.first { $0.id?.comment.id == comment.id })
            let point = marker.convert(CGPoint(x: marker.bounds.midX, y: marker.bounds.midY), to: list)
            let target = try XCTUnwrap(coordinator.registry.marker(at: point, in: list)?.id)
            XCTAssertEqual(target.comment.id, comment.id)
            let actions = coordinator.registry.menu(target).children.compactMap { $0 as? UIAction }
            XCTAssertEqual(actions.map(\.accessibilityIdentifier), ["comment.copy.\(comment.id)"])
        }
    }

    func testNativeReplyListPaginatesWithoutTakingOverTheTopPullGesture() async throws {
        let root = try comment(1, replies: true)
        let replies = try [comment(10), comment(11)]
        var pages: [Int] = []
        let session = UUID()
        var services = ApplicationServices(session: .init(
            currentID: { session }, homeAccount: { .init(accountID: 42, hasAppCredential: false) }))
        services.comment.deleteCommentOperation = { _, _, _, _ in }
        let model = CommentsViewModel(oid: 1, type: 1, services: services, fetchReplies: { _, _, _, page in
            pages.append(page)
            return .init(page: .init(num: page, size: 1, count: 2), replies: [replies[page - 1]])
        }, fetchComments: { _, _, _, _ in
            .init(page: .init(num: 1, size: 20, count: 1, allCount: 3), replies: [root])
        })
        await model.loadInitial()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: CommentThreadView(root: root, viewModel: model, showsLoadingSkeleton: true)
            .environment(AccountStore(monitorNetwork: false)).environment(ActionFeedback()).environment(NowPlayingStore()))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        try await TestWindowTransition.wait(for: host)
        for _ in 0..<60 where model.allReplies(for: root).count < 2 { try await Task.sleep(for: .milliseconds(20)) }
        window.layoutIfNeeded()
        let list = try XCTUnwrap(descendants(host.view).compactMap { $0 as? CommentCollectionScrollView }.first)
        let edge = try composerEdge(targeting: list, in: host.view)
        XCTAssertNil(list.refreshControl)
        XCTAssertEqual(list.topEdgeEffect.style, .soft)
        XCTAssertFalse(list.bottomEdgeEffect.isHidden)
        XCTAssertEqual(list.selfSizingInvalidation, .disabled)
        XCTAssertEqual(pages, [1, 2])
        XCTAssertEqual(model.allReplies(for: root).map(\.id), [10, 11])
        let cells = list.visibleCells.compactMap { $0 as? NativeCommentCell }
        XCTAssertTrue(cells.contains { $0.commentID == root.id })
        XCTAssertTrue(cells.contains { $0.commentID == 10 })
        let initialInset = list.adjustedContentInset.bottom
        XCTAssertEqual(list.verticalScrollIndicatorInsets.bottom, initialInset, accuracy: 1)
        model.commentDraft(root: root.id).text = "第一行\n第二行\n第三行\n第四行"
        try await waitForCommentLayout("four-line reply draft inset", in: window) {
            list.adjustedContentInset.bottom > initialInset + 1
        }
        XCTAssertEqual(list.verticalScrollIndicatorInsets.bottom, list.adjustedContentInset.bottom, accuracy: 1)
        XCTAssertTrue(try composerEdge(targeting: list, in: host.view) === edge)
        try assertComposerOverlapsListButLeavesLastCommentVisible(edge: edge, list: list, window: window)

        let markers = descendants(list).compactMap { $0 as? ResolvedMenuMarkerView<CommentMenuTarget> }
        let target = try XCTUnwrap(markers.first { $0.id?.comment.id == root.id }?.id)
        XCTAssertNil(target.root, "The native sheet's top row must target a root deletion")
        XCTAssertTrue(markers.contains { $0.id?.comment.id == 10 && $0.id?.root?.id == root.id })
        let deletion = try XCTUnwrap(model.deletion(for: target.comment, root: target.root, accountID: 42, isLoggedIn: true))
        await model.delete(deletion, accountID: 42, isLoggedIn: true)
        XCTAssertTrue(model.comments.isEmpty)
        XCTAssertTrue(model.rootRowModels.isEmpty)
        XCTAssertEqual(model.displayCount, 0)
    }

    func testVideoCommentComposerKeepsKeyboardFocusAndUsesASeparateReplyScrollEdge() async throws {
        let root = try comment(1, replies: true)
        let rows = try [root] + (2...24).map { try comment($0) }
        let replies = try [comment(30), comment(31)]
        let session = UUID()
        let services = ApplicationServices(session: .init(currentID: { session },
            homeAccount: { .init(accountID: nil, hasAppCredential: false) }))
        let model = CommentsViewModel(oid: 1, type: 1, services: services, fetchReplies: { _, _, _, _ in
            .init(page: .init(num: 1, size: 20, count: replies.count), replies: replies)
        }, fetchComments: { _, _, _, _ in
            .init(page: .init(num: 1, size: rows.count, count: rows.count), replies: rows)
        })
        await model.loadInitial()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .dark
        let host = UIHostingController(rootView: AuthorNavigationFixture(model: model, probe: AuthorNavigationProbe())
            .environment(AccountStore(monitorNetwork: false)).environment(ActionFeedback()).environment(NowPlayingStore())
            .environment(\.applicationServices, services)
            .environment(\.dynamicTypeSize, .accessibility1))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        try await TestWindowTransition.wait(for: host)
        try await waitForCommentLayout("video comments and the first comment's controls", in: window) {
            self.commentList(in: host.view)?.visibleCells.contains {
                ($0 as? NativeCommentCell)?.commentID == root.id
            } == true
        }
        let list = try XCTUnwrap(commentList(in: host.view))
        XCTAssertNotNil(list.refreshControl)
        XCTAssertFalse(list.bottomEdgeEffect.isHidden)
        XCTAssertGreaterThan(list.contentSize.height, list.bounds.height)
        let videoEdge = try composerEdge(targeting: list, in: host.view)
        let composer = try XCTUnwrap(videoEdge.view)
        let input = try composerInput(for: videoEdge)
        func composerBottom() -> CGFloat { composer.convert(composer.bounds, to: window).maxY }
        let composerBottomBeforeKeyboard = composerBottom()
        let firstCell = try XCTUnwrap(list.visibleCells.compactMap { $0 as? NativeCommentCell }
            .first { $0.commentID == root.id })
        let reply = try XCTUnwrap(accessibilityItem(in: firstCell) {
            $0.accessibilityLabel == "回复评论" && $0.accessibilityTraits.contains(.button)
        })

        let keyboardShown = expectation(description: "The comment composer brings up the keyboard")
        keyboardShown.assertForOverFulfill = false
        let keyboardObserver = NotificationCenter.default.addObserver(
            forName: UIResponder.keyboardDidShowNotification, object: nil, queue: .main
        ) { _ in keyboardShown.fulfill() }
        defer { NotificationCenter.default.removeObserver(keyboardObserver) }
        let keyboard = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 216))
        (input as? UITextView)?.inputView = keyboard
        (input as? UITextField)?.inputView = keyboard
        input.reloadInputViews()
        XCTAssertTrue(reply.accessibilityActivate())
        await fulfillment(of: [keyboardShown], timeout: 5)
        XCTAssertTrue(input.isFirstResponder)
        XCTAssertLessThan(composerBottom(), composerBottomBeforeKeyboard - 100)
        XCTAssertEqual(model.commentDraft(root: 0).target?.parent, root.id)

        let initialInset = list.adjustedContentInset.bottom
        let draft = "第一行\n第二行\n第三行\n第四行"
        (input as? UITextView)?.insertText(draft)
        (input as? UITextField)?.insertText(draft)
        try await waitForCommentLayout("the focused composer grows with a four-line draft", in: window) {
            model.commentDraft(root: 0).text == draft && list.adjustedContentInset.bottom > initialInset + 1
        }
        XCTAssertTrue(try composerInput(for: videoEdge) === input)
        XCTAssertTrue(input.isFirstResponder)
        let startOffset = -list.adjustedContentInset.top
        let endOffset = list.contentSize.height - list.bounds.height + list.adjustedContentInset.bottom
        let middleOffset = (startOffset + endOffset) / 2
        list.setContentOffset(CGPoint(x: 0, y: middleOffset), animated: false)
        window.layoutIfNeeded()
        let attachment = XCTAttachment(image: UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        })
        attachment.name = "comment-composer-focused-dark-accessibility1"
        attachment.lifetime = .keepAlways
        add(attachment)
        try assertComposerOverlapsListButLeavesLastCommentVisible(edge: videoEdge, list: list, window: window)

        let dismissInput = try XCTUnwrap(accessibilityItem(in: window) { $0.accessibilityLabel == "收起评论输入" })
        XCTAssertTrue(dismissInput.accessibilityActivate())
        try await waitForCommentLayout("the keyboard closes and the composer returns to the bottom", in: window) {
            !input.isFirstResponder && abs(composerBottom() - composerBottomBeforeKeyboard) < 1
        }
        list.setContentOffset(CGPoint(x: 0, y: -list.adjustedContentInset.top), animated: false)
        let findReplies = {
            accessibilityItem(in: list) {
                $0.accessibilityTraits.contains(.button) && $0.accessibilityLabel?.hasPrefix("查看全部") == true
            }
        }
        try await waitForCommentLayout("reply sheet entry is visible again", in: window) { findReplies() != nil }
        XCTAssertTrue(try XCTUnwrap(findReplies()).accessibilityActivate())
        try await waitForCommentLayout("reply sheet and its own collection", in: window) {
            host.presentedViewController.flatMap { self.commentList(in: $0.view) } != nil
        }
        let replyList: CommentCollectionScrollView
        let replyEdge: UIScrollEdgeElementContainerInteraction
        do {
            let sheet = try XCTUnwrap(host.presentedViewController)
            try await TestWindowTransition.wait(for: sheet)
            replyList = try XCTUnwrap(commentList(in: sheet.view))
            replyEdge = try composerEdge(targeting: replyList, in: sheet.view)
            XCTAssertFalse(replyEdge === videoEdge)
            XCTAssertTrue(videoEdge.scrollView === list)
            XCTAssertNil(replyList.refreshControl)
            sheet.dismiss(animated: true)
        }
        try await waitForCommentLayout("reply sheet dismisses and releases its scroll edge", in: window) {
            host.presentedViewController == nil && replyList.window == nil
                && replyEdge.view == nil && replyEdge.scrollView == nil
        }
        XCTAssertTrue(try composerEdge(targeting: list, in: host.view) === videoEdge)
        XCTAssertEqual(model.commentDraft(root: 0).text, draft)
    }

    private func assertComposerOverlapsListButLeavesLastCommentVisible(
        edge: UIScrollEdgeElementContainerInteraction, list: UIScrollView, window: UIWindow,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let input = try composerInput(for: edge)
        let inputTop = input.convert(input.bounds, to: window).minY
        XCTAssertGreaterThan(list.convert(list.bounds, to: window).maxY, inputTop, file: file, line: line)
        let bottomOffset = max(-list.adjustedContentInset.top,
                               list.contentSize.height - list.bounds.height + list.adjustedContentInset.bottom)
        list.setContentOffset(CGPoint(x: 0, y: bottomOffset), animated: false)
        window.layoutIfNeeded()
        let contentBottom = list.convert(CGPoint(x: 0, y: list.contentSize.height), to: window).y
        XCTAssertLessThanOrEqual(contentBottom, inputTop + 1, file: file, line: line)
    }

    private func composerEdge(targeting list: UIScrollView, in view: UIView) throws -> UIScrollEdgeElementContainerInteraction {
        let edges = descendants(view).flatMap(\.interactions)
            .compactMap { $0 as? UIScrollEdgeElementContainerInteraction }
            .filter { $0.scrollView === list && $0.edge == .bottom }
        XCTAssertEqual(edges.count, 1, "The comment list must have exactly one bottom edge registered by its composer")
        return try XCTUnwrap(edges.first)
    }

    private func composerInput(for edge: UIScrollEdgeElementContainerInteraction) throws -> UIView {
        let container = try XCTUnwrap(edge.view)
        return try XCTUnwrap(descendants(container).first { $0 is UITextView || $0 is UITextField },
                             "The registered container must host the actual input")
    }

    private func commentList(in view: UIView) -> CommentCollectionScrollView? {
        descendants(view).compactMap { $0 as? CommentCollectionScrollView }.first
    }

    private func waitForCommentLayout(_ event: String, in window: UIWindow, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting for \(event)")
                throw URLError(.timedOut)
            }
            try await Task.sleep(for: .milliseconds(20))
            window.layoutIfNeeded()
        }
    }

    private func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
    private func controllers(_ controller: UIViewController) -> [UIViewController] {
        [controller] + controller.children.flatMap(controllers)
    }
    private func comment(_ id: Int, replies: Bool = false) throws -> Comment {
        let reply: [[String: Any]] = replies ? [["rpid": 100, "ctime": 1, "like": 0, "rcount": 0,
            "member": ["mid": "42", "uname": "一个很长很长的UP主昵称🌿", "avatar": ""],
            "content": ["message": "谢谢分享！这里是 UP 主的回复 [doge]。"]]] : []
        let data: [String: Any] = ["rpid": id, "ctime": 1, "like": 12, "rcount": reply.count,
            "member": ["mid": 42, "uname": "一个很长很长的UP主昵称🌿", "avatar": ""],
            "content": ["message": "这是一条评论，展示轻量 UP 标识、置顶和互动信息。\n原始链接 https://example.invalid/video [doge]"],
            "up_action": ["like": true, "reply": true], "replies": reply]
        return try JSONDecoder().decode(Comment.self, from: JSONSerialization.data(withJSONObject: data))
    }
}

@MainActor private final class AuthorNavigationProbe { var open: EnvironmentAction<CommentMember>? }
private struct AuthorNavigationFixture: View {
    let model: CommentsViewModel
    let probe: AuthorNavigationProbe
    @State private var position = ScrollPosition(edge: .top)
    var body: some View {
        NavigationStack {
            CommentsView(viewModel: model, scrollPosition: $position)
                .background(AuthorActionProbe(probe: probe))
                .commentAuthorHost()
                .navigationTitle("评论")
        }
    }
}
private struct AuthorActionProbe: View {
    let probe: AuthorNavigationProbe
    @Environment(\.openCommentAuthor) private var open
    var body: some View { Color.clear.onAppear { probe.open = open } }
}
