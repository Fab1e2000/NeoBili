import CoreGraphics
import UIKit
import XCTest
@testable import NeoBili

@MainActor
final class ImageViewerExperienceTests: XCTestCase {
    private func makeImage(width: CGFloat, height: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { ctx in
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(origin: .zero, size: CGSize(width: width, height: height)))
        }
    }

    func testLongImageDetectionAndAlignmentRect() {
        let viewport = CGSize(width: 393, height: 852)

        XCTAssertFalse(ViewerZoomScrollView.isLongImage(imageSize: CGSize(width: 1200, height: 900), viewport: viewport))
        XCTAssertFalse(ViewerZoomScrollView.isLongImage(imageSize: CGSize(width: 1080, height: 1920), viewport: viewport))
        XCTAssertFalse(ViewerZoomScrollView.isLongImage(imageSize: CGSize(width: 1080, height: 2340), viewport: viewport))
        XCTAssertTrue(ViewerZoomScrollView.isLongImage(imageSize: CGSize(width: 1000, height: 6000), viewport: viewport))

        let normalRect = ViewerZoomScrollView.alignmentRect(imageSize: CGSize(width: 1000, height: 500), viewport: viewport)
        XCTAssertNotNil(normalRect)
        if let normalRect {
            XCTAssertEqual(normalRect.width, 393, accuracy: 0.5)
            XCTAssertEqual(normalRect.height, 196.5, accuracy: 0.5)
            XCTAssertEqual(normalRect.midY, viewport.height / 2, accuracy: 0.5)
        }

        let longRect = ViewerZoomScrollView.alignmentRect(imageSize: CGSize(width: 1000, height: 6000), viewport: viewport)
        XCTAssertNotNil(longRect)
        if let longRect {
            XCTAssertEqual(longRect, CGRect(x: 0, y: 0, width: 393, height: 852))
        }
    }

    func testInteractiveDismissRespectsZoomAndLongImageScrollPosition() {
        let scrollView = ViewerZoomScrollView()
        scrollView.frame = CGRect(x: 0, y: 0, width: 393, height: 852)

        // 普通图片：未放大时允许下拉退回，放大后禁止误退。
        scrollView.display(makeImage(width: 800, height: 600))
        scrollView.layoutIfNeeded()
        XCTAssertFalse(scrollView.isLongImage)
        XCTAssertTrue(scrollView.canBeginInteractiveDismiss(velocity: CGVector(dx: 0, dy: 400)))

        scrollView.setZoomScale(2.5, animated: false)
        XCTAssertFalse(scrollView.canBeginInteractiveDismiss(velocity: CGVector(dx: 0, dy: 400)))

        // 超长图：铺满屏幕宽度并置顶；顶部下拉可退回，向上滑或滚动中不拦截。
        scrollView.display(makeImage(width: 400, height: 2400))
        scrollView.layoutIfNeeded()
        XCTAssertTrue(scrollView.isLongImage)
        XCTAssertTrue(scrollView.isScrollEnabled)
        XCTAssertEqual(scrollView.imageView.frame.width, 393, accuracy: 0.5)
        XCTAssertEqual(scrollView.imageView.frame.origin.y, 0, accuracy: 0.5)
        XCTAssertEqual(scrollView.contentOffset.y, 0, accuracy: 0.5)

        XCTAssertTrue(scrollView.canBeginInteractiveDismiss(velocity: CGVector(dx: 10, dy: 300)))
        XCTAssertFalse(scrollView.canBeginInteractiveDismiss(velocity: CGVector(dx: 0, dy: -300)))

        scrollView.contentOffset = CGPoint(x: 0, y: 180)
        XCTAssertFalse(scrollView.canBeginInteractiveDismiss(velocity: CGVector(dx: 0, dy: 300)))
    }

    func testSameRatioHighResReplacementKeepsZoomScale() {
        let scrollView = ViewerZoomScrollView()
        scrollView.frame = CGRect(x: 0, y: 0, width: 393, height: 852)

        scrollView.display(makeImage(width: 400, height: 300))
        scrollView.layoutIfNeeded()
        scrollView.setZoomScale(2.0, animated: false)

        // 同比例高清图到达后原地替换，不重置用户缩放状态。
        scrollView.display(makeImage(width: 1200, height: 900))
        scrollView.layoutIfNeeded()
        XCTAssertEqual(scrollView.zoomScale, 2.0, accuracy: 0.01)
    }

    func testLongImageUsesOriginalPreviewAndHigherDecodeCap() {
        let baseURL = URL(string: "https://i0.hdslb.com/bfs/new_dyn/demo.jpg")!
        let longImg = ViewerImage(url: baseURL, pixelWidth: 800, pixelHeight: 4800)
        XCTAssertTrue(longImg.isLongImage)
        XCTAssertEqual(longImg.previewURL, longImg.originalURL)
        XCTAssertEqual(longImg.gridThumbnailURL?.absoluteString, "https://i0.hdslb.com/bfs/new_dyn/demo.jpg@960w_960h_1e_1c_75q.webp")

        let normalImg = ViewerImage(url: baseURL, pixelWidth: 1200, pixelHeight: 900)
        XCTAssertFalse(normalImg.isLongImage)
        XCTAssertEqual(normalImg.previewURL?.absoluteString, "https://i0.hdslb.com/bfs/new_dyn/demo.jpg@960w_960h_1e_75q.webp")
        XCTAssertEqual(normalImg.originalURL, baseURL)

        XCTAssertGreaterThan(
            ViewerImageFrames.optimalPixelCap(width: 1000, height: 6000, baseMaximum: 4096, isAnimated: false),
            4096
        )
        XCTAssertEqual(
            ViewerImageFrames.optimalPixelCap(width: 1000, height: 6000, baseMaximum: 1600, isAnimated: true),
            1600
        )
    }
}
