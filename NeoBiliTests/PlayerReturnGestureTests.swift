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
}
