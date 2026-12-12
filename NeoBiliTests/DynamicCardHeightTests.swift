@testable import NeoBiliDomain
import SwiftUI
import UIKit
import XCTest
@testable import NeoBili

@Observable
@MainActor
private final class DynamicCardLikeHarnessState {
    var isLiked: Bool
    var likeCount: Int

    init(isLiked: Bool, likeCount: Int) {
        self.isLiked = isLiked
        self.likeCount = likeCount
    }
}

private struct DynamicCardLikeHarness: View {
    let entry: DynamicEntry
    let state: DynamicCardLikeHarnessState
    let onRender: () -> Void
    let onHeightChange: (CGFloat) -> Void

    var body: some View {
        let isLiked = state.isLiked
        let likeCount = state.likeCount
        let _ = onRender()

        VStack(spacing: 0) {
            DynamicCard(
                entry: entry,
                isLiked: isLiked,
                likeCount: likeCount,
                onOpenVideo: {},
                onOpenAuthor: nil,
                onLike: {},
                onOpenDetail: {}
            )
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                onHeightChange($0)
            }
            Spacer(minLength: 0)
        }
        .frame(width: 374, alignment: .top)
    }
}

@MainActor
final class DynamicCardHeightTests: XCTestCase {
    private func makeEntry(forwardCount: Int, commentCount: Int, likeCount: Int) -> DynamicEntry {
        DynamicEntry(
            id: "test-dynamic-1",
            authorMid: 1,
            authorName: "测试 UP 主",
            authorFace: "",
            publishedText: "刚刚",
            text: "这是一条用于验证点赞后卡片高度保持不变的动态正文。",
            images: [],
            video: nil,
            likeCount: likeCount,
            commentCount: commentCount,
            forwardCount: forwardCount,
            isLikedByServer: false,
            commentOid: 1,
            commentType: 17
        )
    }

    private func assertLikeToggleKeepsCardHeightStable(
        forwardCount: Int,
        commentCount: Int,
        initialLikes: Int,
        dynamicTypeSize: DynamicTypeSize = .large,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let entry = makeEntry(forwardCount: forwardCount, commentCount: commentCount, likeCount: initialLikes)
        let state = DynamicCardLikeHarnessState(isLiked: false, likeCount: initialLikes)
        var renderCount = 0
        var latestHeight: CGFloat = 0

        let root = DynamicCardLikeHarness(
            entry: entry,
            state: state,
            onRender: { renderCount += 1 },
            onHeightChange: { latestHeight = $0 }
        )
        .environment(\.dynamicTypeSize, dynamicTypeSize)

        let host = UIHostingController(rootView: root)
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            XCTFail("缺少活跃的 UIWindowScene", file: file, line: line)
            return
        }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        func settle() async {
            for _ in 0..<5 {
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
                try? await Task.sleep(for: .milliseconds(25))
            }
        }

        await settle()
        let unlikedHeight = latestHeight
        let rendersBeforeLike = renderCount
        XCTAssertGreaterThan(unlikedHeight, 40, "初始动态卡片高度无效", file: file, line: line)

        state.isLiked = true
        state.likeCount = initialLikes + 1
        await settle()
        let likedHeight = latestHeight
        let rendersAfterLike = renderCount

        XCTAssertGreaterThan(rendersAfterLike, rendersBeforeLike, "点赞状态变化后卡片未重新渲染", file: file, line: line)
        XCTAssertEqual(
            likedHeight,
            unlikedHeight,
            accuracy: 0.01,
            "点赞后卡片高度变化：\(unlikedHeight) -> \(likedHeight)",
            file: file,
            line: line
        )

        state.isLiked = false
        state.likeCount = initialLikes
        await settle()
        let restoredHeight = latestHeight

        XCTAssertGreaterThan(renderCount, rendersAfterLike, "取消点赞后卡片未重新渲染", file: file, line: line)
        XCTAssertEqual(
            restoredHeight,
            unlikedHeight,
            accuracy: 0.01,
            "取消点赞后卡片高度未还原：\(unlikedHeight) -> \(restoredHeight)",
            file: file,
            line: line
        )
    }

    func testLikingZeroToOneKeepsCardHeightInvariant() async {
        await assertLikeToggleKeepsCardHeightStable(forwardCount: 12, commentCount: 8, initialLikes: 0)
    }

    func testLikingNonZeroCountKeepsCardHeightInvariant() async {
        await assertLikeToggleKeepsCardHeightStable(forwardCount: 12, commentCount: 8, initialLikes: 10)
    }

    func testLikingAllZeroCountersKeepsCardHeightInvariant() async {
        await assertLikeToggleKeepsCardHeightStable(forwardCount: 0, commentCount: 0, initialLikes: 0)
    }

    func testLikingWithLargeDynamicTypeKeepsCardHeightInvariant() async {
        await assertLikeToggleKeepsCardHeightStable(
            forwardCount: 12,
            commentCount: 8,
            initialLikes: 10,
            dynamicTypeSize: .xxxLarge
        )
    }
}
