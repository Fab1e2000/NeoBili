import NeoBiliDomain
import SwiftUI
import UIKit
import XCTest
@testable import NeoBili

@MainActor
final class FollowingUpStripLayoutTests: XCTestCase {
    func testStripKeepsCompactHeightInsideTopSafeAreaBar() async {
        let items: [FollowingSelection] = [
            .all,
            .up(FollowedUp(mid: 1, uname: "示例 UP 主", face: "", hasUpdate: true)),
            .up(FollowedUp(mid: 2, uname: "直播中 UP 主", face: "", hasUpdate: false, liveRoomID: 100)),
        ]

        var stripHeight: CGFloat = 0
        var contentMinY: CGFloat = 0

        let root = NavigationStack {
            ScrollView {
                Color.red
                    .frame(height: 120)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { value in
                        contentMinY = value
                    }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaBar(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    FollowingUpStrip(
                        items: items,
                        selectedID: .all,
                        onSelect: { _ in },
                        onOpenLive: { _ in },
                        onOpenAll: {}
                    )
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { value in
                    stripHeight = value
                }
            }
            .navigationTitle("关注")
        }

        let host = UIHostingController(rootView: root)
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            XCTFail("缺少活跃的 UIWindowScene")
            return
        }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.rootViewController = host
        window.makeKeyAndVisible()

        for _ in 0..<10 {
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            if stripHeight > 0 && contentMinY > 0 { break }
            try? await Task.sleep(for: .milliseconds(50))
        }

        XCTAssertGreaterThan(stripHeight, 60, "头像条高度不应塌陷")
        XCTAssertLessThan(stripHeight, 140, "头像条不应把顶部 safeAreaBar 纵向撑满整屏，实际高度为 \(stripHeight)")
        XCTAssertGreaterThan(contentMinY, stripHeight, "内容区应位于导航栏和头像条下方")
        XCTAssertLessThan(contentMinY, 320, "内容区不应被顶部空白推到屏幕底部，实际起点 Y 为 \(contentMinY)")

        window.isHidden = true
    }
}
