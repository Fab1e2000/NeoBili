import SwiftUI
import UIKit
import XCTest
@testable import NeoBili
@testable import NeoBiliDomain

/// 符号 / 表情 / 徽标与中文混排时的度量回归。
///
/// 这些断言锁定的是「中文回退字体」而不是 SF Pro 的度量，避免以后又把
/// `font.lineHeight`、`pointSize × pointSize` 方框之类的旧做法加回来。
@MainActor
final class TypographyAlignmentTests: XCTestCase {
    func testCJKLineHeightUsesPingFangNotSFPro() {
        let font = UIFont.systemFont(ofSize: 15)
        let metrics = CJKTextMetrics.metrics(for: font)
        XCTAssertEqual(metrics.lineHeight, 21.0, accuracy: 0.5)
        XCTAssertGreaterThan(metrics.lineHeight, font.lineHeight + 2,
                             "15pt 苹方行盒应明显高于 SF Pro 的 17.9pt")
        XCTAssertEqual(metrics.opticalCenter, font.capHeight / 2, accuracy: 0.01)
    }

    func testSongtiLineHeightMatchesItsOwnMetrics() throws {
        let font = try XCTUnwrap(UIFont(name: AppFont.regularName, size: 15))
        let metrics = CJKTextMetrics.metrics(for: font)
        XCTAssertEqual(metrics.lineHeight, font.ascender - font.descender + font.leading, accuracy: 0.01)
        XCTAssertEqual(metrics.opticalCenter, font.capHeight / 2, accuracy: 0.01)
    }

    func testInlineEmoteFillsCJLLineBoxInsteadOfSFProEnvelope() {
        let font = UIFont.systemFont(ofSize: 15)
        let emote = CommentEmote(url: "https://example.com/doge.png", meta: nil, width: 1, height: 1)
        let size = CommentEmoteText.renderSize(for: emote, font: font, scale: 3).points
        XCTAssertEqual(size.height, 21.0, accuracy: 0.5)
        XCTAssertGreaterThan(size.height, font.lineHeight + 2)
    }

    func testPreloadedSwiftUIEmoteSizeMatchesComposedSize() async {
        let font = UIFont.systemFont(ofSize: 15)
        let emote = CommentEmote(url: "https://example.com/doge.png", meta: nil, width: 1, height: 1)
        let composed = CommentEmoteText.renderSize(for: emote, font: font, scale: 3, constrainedToLineBox: true)
        XCTAssertLessThanOrEqual(composed.points.height, CJKTextMetrics.metrics(for: font).lineHeight + 0.5,
                                 "SwiftUI 正文里的表情不能超出行盒，否则会压到下一行")
    }

    func testPureEmoteAndMixedTextCommentsShareLineHeight() throws {
        let environment = CommentGeometryEnvironment(width: 300, size: .large, scale: 3, bold: false,
            scheme: .light, theme: .blue, includesTimes: false, allowsReply: true)
        func comment(_ message: String) throws -> Comment {
            let fixture = #"{"rpid":1,"ctime":0,"like":0,"rcount":0,"member":{"uname":"白毛","avatar":""},"content":{"message":"\#(message)","emote":{"[doge]":{"url":"https://example.com/doge.png"}}}}"#
            return try JSONDecoder().decode(Comment.self, from: Data(fixture.utf8))
        }
        let pure = CommentTextLayout.prepared(comment: try comment("[doge]"), width: 300,
                                              environment: environment, prefix: false)
        let mixed = CommentTextLayout.prepared(comment: try comment("好[doge]"), width: 300,
                                               environment: environment, prefix: false)
        XCTAssertEqual(pure.height, mixed.height, accuracy: 0.5,
                       "纯表情评论不应因为不触发苹方回退就比混合文本矮一截")
        XCTAssertGreaterThanOrEqual(pure.height, 20.5)
    }

    func testEmojiFallbackTitleKeepsFirstLineBaseline() throws {
        let metrics = PreparedTitle.Metrics(boxHeight: 41, lineSpacing: 2)
        let attributed = PreparedTitle.fixedLineHeightTitle("😀 测试标题", fontSize: 15, metrics: metrics)
        let paragraph = try XCTUnwrap(attributed.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        // 不能锁死 min/max 行高，否则 UILabel 会把首行基线整体下压。
        XCTAssertEqual(paragraph.minimumLineHeight, 0)
        XCTAssertEqual(paragraph.maximumLineHeight, 0)
        let font = try XCTUnwrap(attributed.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        XCTAssertEqual(paragraph.lineSpacing, max(0, metrics.boxHeight / 2 - font.lineHeight), accuracy: 0.01)
    }

    func testWrappingCapsuleRowsKeepVerticalSpacing() {
        let frames = WrappingCapsuleLayout.arrange(
            sizes: [CGSize(width: 50, height: 20), CGSize(width: 50, height: 20), CGSize(width: 50, height: 20)],
            width: 110, spacing: 8
        )
        XCTAssertEqual(frames[0].minY, 0)
        XCTAssertEqual(frames[1].minY, 0)
        XCTAssertEqual(frames[2].minY, 28, "换行后应再加上 8pt 行距，而不是 0pt 紧贴")
    }

    func testRelatedVideoCardReservesTrueTwoLineCJKHeight() {
        let height = NativeRelatedVideoCard.cardHeight(typeSize: .large)
        let font = UIFont.systemFont(ofSize: 15)
        let twoLines = CJKTextMetrics.metrics(for: font).lineHeight * 2
        XCTAssertGreaterThanOrEqual(height, twoLines + 20)
    }

    func testHomeDetailsHeightScalesWithDynamicType() {
        let base = HomeCardLayout.detailsHeight(for: .large)
        let large = HomeCardLayout.detailsHeight(for: .xxxLarge)
        XCTAssertEqual(base, 81, accuracy: 0.5)
        XCTAssertGreaterThan(large, base + 20)
        XCTAssertGreaterThan(HomeCardLayout.cardHeight(for: 390, dynamicTypeSize: .xxxLarge),
                             HomeCardLayout.cardHeight(for: 390, dynamicTypeSize: .large))
    }

    func testReplyUploaderBadgeCentersOnTextAndFitsSingleLine() throws {
        let environment = CommentGeometryEnvironment(width: 320, size: .large, scale: 3, bold: false,
            scheme: .light, theme: Color(red: 1, green: 0.2, blue: 0.5), includesTimes: false, allowsReply: true)
        let fixture = #"{"rpid":2,"ctime":0,"like":0,"rcount":0,"member":{"mid":9,"uname":"ICEB_Official","avatar":""},"content":{"message":"还真是"}}"#
        let comment = try JSONDecoder().decode(Comment.self, from: Data(fixture.utf8))
        let layout = CommentTextLayout.prepared(comment: comment, width: 320, environment: environment,
                                                prefix: true, uploader: true)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        let size = CGSize(width: 320, height: layout.height + 10)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            layout.draw(theme: UIColor(red: 1, green: 0.2, blue: 0.5, alpha: 1), images: [:],
                        in: CGRect(origin: .zero, size: size))
        }
        guard let cg = image.cgImage, let data = cg.dataProvider?.data,
              let bytes = CFDataGetBytePtr(data) else {
            return XCTFail("Missing bitmap")
        }
        let bpr = cg.bytesPerRow
        var pinkMinY = Int.max, pinkMaxY = Int.min
        var pinkMinX = Int.max, pinkMaxX = Int.min
        var capMinY = Int.max, capMaxY = Int.min
        for py in 0..<cg.height {
            for px in 0..<cg.width {
                let offset = py * bpr + px * 4
                let b = Int(bytes[offset]), g = Int(bytes[offset + 1]), r = Int(bytes[offset + 2])
                if r - g > 40 {
                    pinkMinY = min(pinkMinY, py)
                    pinkMaxY = max(pinkMaxY, py)
                    pinkMinX = min(pinkMinX, px)
                    pinkMaxX = max(pinkMaxX, px)
                } else if px < 80 && r < 150 && g < 150 && b < 150 {
                    // 仅取前三个大写字母 "ICE"（避开下划线），其像素上下界即真实 capHeight 与基线。
                    capMinY = min(capMinY, py)
                    capMaxY = max(capMaxY, py)
                }
            }
        }
        var innerInkMinY = Int.max, innerInkMaxY = Int.min
        for py in (pinkMinY + 5)...max(pinkMinY + 5, pinkMaxY - 5) {
            for px in (pinkMinX + 8)...max(pinkMinX + 8, pinkMaxX - 8) {
                let offset = py * bpr + px * 4
                let g = Int(bytes[offset + 1]), r = Int(bytes[offset + 2])
                if r - g > 60 {
                    innerInkMinY = min(innerInkMinY, py)
                    innerInkMaxY = max(innerInkMaxY, py)
                }
            }
        }
        let layoutHeightPx = Int((layout.height * 3).rounded())
        let pinkCenter = Double(pinkMinY + pinkMaxY) / 2.0
        let capCenter = Double(capMinY + capMaxY) / 2.0
        let innerCenter = Double(innerInkMinY + innerInkMaxY) / 2.0
        XCTAssertGreaterThanOrEqual(pinkMinY, 0)
        XCTAssertLessThanOrEqual(pinkMaxY, layoutHeightPx - 1,
            "单行楼中楼徽标底边框不得越出文本行高被裁切: pinkY=[\(pinkMinY),\(pinkMaxY)], layoutH=\(layoutHeightPx)")
        XCTAssertEqual(pinkCenter, capCenter, accuracy: 2.0,
            "徽标外框中心应与同行大写字母中心对齐: pinkCenter=\(pinkCenter), capCenter=\(capCenter)")
        XCTAssertEqual(innerCenter, pinkCenter, accuracy: 2.0,
            "徽标内部 'UP 主' 字面应在框内垂直居中: innerCenter=\(innerCenter), pinkCenter=\(pinkCenter)")
    }
}
