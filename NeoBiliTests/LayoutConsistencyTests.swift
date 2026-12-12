import NeoBiliDomain
import SwiftUI
import UIKit
import XCTest
@testable import NeoBili

@MainActor
final class LayoutConsistencyTests: XCTestCase {
    func testUnifiedLayoutScaleTokensAreConsistentAcrossCards() {
        XCTAssertEqual(VideoListCardLayout.pageHorizontalInset, AppLayout.compactPageInset)
        XCTAssertEqual(HomeCardLayout.horizontalInset, AppLayout.compactPageInset)
        XCTAssertEqual(DynamicCardLayout.pageHorizontalInset, AppLayout.compactPageInset)
        XCTAssertEqual(CommentLayout.pageHorizontalInset, AppLayout.standardPageInset)

        XCTAssertEqual(VideoListCardLayout.cardCornerRadius, AppLayout.mediumCornerRadius)
        XCTAssertEqual(HomeCardLayout.cardCornerRadius, AppLayout.mediumCornerRadius)
        XCTAssertEqual(DynamicCardLayout.cardCornerRadius, AppLayout.mediumCornerRadius)
        XCTAssertEqual(OfflineCacheStyle.radius, AppLayout.mediumCornerRadius)
        XCTAssertEqual(CommentLayout.replyCornerRadius, AppLayout.mediumCornerRadius)

        XCTAssertEqual(VideoListCardLayout.imageCornerRadius, AppLayout.smallCornerRadius)
        XCTAssertEqual(DynamicCardLayout.imageCornerRadius, AppLayout.smallCornerRadius)
    }

    func testCommentLikeAndReplyButtonsStayTrailingAlignedRegardlessOfMetadataWidth() throws {
        let env = CommentGeometryEnvironment(
            width: 390, size: .large, scale: 3, bold: false,
            scheme: .light, theme: .pink, includesTimes: false, allowsReply: true
        )

        func makeComment(id: Int, ctime: Int, location: String?, message: String = "测试评论") throws -> Comment {
            let replyControl = location.map { #","reply_control":{"location":"\#($0)"}"# } ?? ""
            let fixture = #"{"rpid":\#(id),"ctime":\#(ctime),"like":18,"rcount":0,"member":{"uname":"测试用户","avatar":""},"content":{"message":"\#(message)"}\#(replyControl)}"#
            return try JSONDecoder().decode(Comment.self, from: Data(fixture.utf8))
        }

        let now = Int(Date().timeIntervalSince1970)
        let shortMetaComment = try makeComment(id: 1, ctime: now - 10, location: nil)
        let longMetaComment = try makeComment(id: 2, ctime: 1_700_000_000, location: "新疆维吾尔自治区")

        let shortRow = CommentRowModel(
            comment: shortMetaComment, root: nil, showsReplies: false,
            isUploader: false, isPinned: false, isDeleting: false,
            isExpanded: false, isLiked: false, likeCount: 18,
            replyCount: 0, previewReplies: [], showsAllReplies: false
        )
        let longRow = CommentRowModel(
            comment: longMetaComment, root: nil, showsReplies: false,
            isUploader: false, isPinned: false, isDeleting: false,
            isExpanded: false, isLiked: false, likeCount: 18,
            replyCount: 0, previewReplies: [], showsAllReplies: false
        )

        let shortGeom = CommentRowGeometry.prepared(shortRow, environment: env)
        let longGeom = CommentRowGeometry.prepared(longRow, environment: env)

        let expectedTrailing: CGFloat = 390 - CommentLayout.pageHorizontalInset
        let tolerance: CGFloat = 0.5
        XCTAssertEqual(try XCTUnwrap(shortGeom.reply).frame.maxX, expectedTrailing, accuracy: tolerance,
                       "回复按钮右缘应严格对齐右侧页边距基准线")
        XCTAssertEqual(try XCTUnwrap(longGeom.reply).frame.maxX, expectedTrailing, accuracy: tolerance,
                       "长属地评论的回复按钮右缘也应保持在同一右侧基准线上")
        XCTAssertEqual(shortGeom.like.frame.maxX, longGeom.like.frame.maxX, accuracy: tolerance,
                       "不同时间属地长度不应导致点赞按钮左右折线跳动")
        XCTAssertLessThanOrEqual(longGeom.metadata.frame.maxX, longGeom.like.frame.minX - 6,
                                 "长属地文字应自动避让右侧按钮，不发生重叠")
    }

    func testCommentExpandButtonSitsTightBelowMessageAndReplyBoxHasSymmetricPadding() throws {
        let env = CommentGeometryEnvironment(
            width: 390, size: .large, scale: 3, bold: false,
            scheme: .light, theme: .pink, includesTimes: false, allowsReply: true
        )
        let longBody = Array(repeating: "这是一段超过六行的长评论正文用于测试展开按钮紧贴正文且不悬空。", count: 8).joined()
        let longReply = Array(repeating: "这是一条超长的楼中楼回复用于验证预览最多三行截断不会撑爆列表。", count: 10).joined()

        let rootFixture = #"{"rpid":100,"ctime":0,"like":0,"rcount":5,"member":{"uname":"主评","avatar":""},"content":{"message":"\#(longBody)"}}"#
        let replyFixture = #"{"rpid":101,"ctime":0,"like":0,"rcount":0,"member":{"uname":"层主","avatar":""},"content":{"message":"\#(longReply)"}}"#

        let rootComment = try JSONDecoder().decode(Comment.self, from: Data(rootFixture.utf8))
        let replyComment = try JSONDecoder().decode(Comment.self, from: Data(replyFixture.utf8))

        let previewModel = CommentRowModel.Reply(
            comment: replyComment,
            isUploader: false,
            isDeleting: false
        )
        let rootModel = CommentRowModel(
            comment: rootComment, root: nil, showsReplies: true,
            isUploader: false, isPinned: false, isDeleting: false,
            isExpanded: false, isLiked: false, likeCount: 0,
            replyCount: 5, previewReplies: [previewModel], showsAllReplies: true
        )

        let geom = CommentRowGeometry.prepared(rootModel, environment: env)
        let expansion = try XCTUnwrap(geom.expansion)
        XCTAssertLessThanOrEqual(expansion.frame.minY - geom.message.frame.maxY, 6,
                                 "展开按钮应紧贴截断正文下方，不应出现悬空空白")
        XCTAssertLessThan(expansion.frame.height, 26,
                          "展开按钮布局盒应使用真实行高而非 44pt 空白盒")

        let replyBlock = try XCTUnwrap(geom.replyBlock)
        let firstPreview = try XCTUnwrap(geom.previews.first)
        let allReplies = try XCTUnwrap(geom.allReplies)

        let topPadding: CGFloat = firstPreview.frame.minY - replyBlock.minY
        let bottomPadding: CGFloat = replyBlock.maxY - allReplies.frame.maxY
        let tolerance: CGFloat = 0.5
        XCTAssertEqual(topPadding, CommentLayout.replyVerticalPadding, accuracy: tolerance)
        XCTAssertEqual(bottomPadding, CommentLayout.replyVerticalPadding, accuracy: tolerance,
                       "楼中楼灰框底部内边距应与顶部内边距对称")

        let singlePreviewLineHeight = CJKTextMetrics.metrics(for: env.font(.footnote)).lineHeight
        XCTAssertLessThanOrEqual(firstPreview.frame.height,
                                 singlePreviewLineHeight * CGFloat(CommentLayout.previewReplyMaxLines) + 2,
                                 "超长楼中楼预览应限制在最多 \(CommentLayout.previewReplyMaxLines) 行高度以内")
    }

    func testVideoIntroductionFoldsLongTitleToTwoLinesAndShowsBvidWhenExpanded() {
        let view = NativeVideoIntroductionCard.IntroductionView()
        view.frame = CGRect(x: 0, y: 0, width: 358, height: 400)
        let longTitle = "这是一个非常非常长的测试视频标题用来验证未展开时最多只显示两行并且点击展开之后可以显示完整的全部标题文字与稿件编号"
        let desc = "第一段视频简介内容，包含时间点 01:23 和链接。\n第二段视频简介内容，检查段落间距。"

        view.configure(title: longTitle, metadata: "1.2万播放 · 340弹幕 · 9月4日",
                       bvid: "BV1xx411c7mD", description: desc, expanded: false, typeSize: .large)
        view.layoutIfNeeded()
        let collapsedHeight = view.height(for: 358)
        XCTAssertEqual(view.titleLabel.numberOfLines, 2, "收起态标题应限制为最多 2 行")

        view.configure(title: longTitle, metadata: "1.2万播放 · 340弹幕 · 9月4日",
                       bvid: "BV1xx411c7mD", description: desc, expanded: true, typeSize: .large)
        view.layoutIfNeeded()
        let expandedHeight = view.height(for: 358)
        XCTAssertEqual(view.titleLabel.numberOfLines, 0, "展开态标题应完整显示不截断")
        XCTAssertGreaterThan(expandedHeight, collapsedHeight + 60,
                             "展开态高度应包含完整标题、BV 号胶囊与多段简介")
    }

    func testCommentIconAndTextVerticalAlignment() throws {
        let rootFixture = """
        {"rpid":200,"ctime":1752019200,"like":181,"rcount":22,"member":{"uname":"德咕咕","avatar":""},"content":{"message":"黄色代表的应该是 bing/MSN 吧？"},"reply_control":{"location":"内蒙古"},"up_action":{"like":true,"reply":true}}
        """
        let replyFixture = """
        {"rpid":201,"ctime":1752019500,"like":0,"rcount":0,"member":{"uname":"RaiIIIIIIiiIII","avatar":""},"content":{"message":"对的，是最早的 bing"}}
        """
        let rootComment = try JSONDecoder().decode(Comment.self, from: Data(rootFixture.utf8))
        let replyComment = try JSONDecoder().decode(Comment.self, from: Data(replyFixture.utf8))
        let row = CommentRowModel(
            comment: rootComment,
            root: nil,
            showsReplies: true,
            isUploader: false,
            isPinned: true,
            isDeleting: false,
            isExpanded: false,
            isLiked: false,
            likeCount: 181,
            replyCount: 22,
            previewReplies: [.init(comment: replyComment, isUploader: true, isDeleting: false)],
            showsAllReplies: true
        )
        let env = CommentGeometryEnvironment(
            width: 430, size: .large, scale: 3, bold: false,
            scheme: .light, theme: .pink, includesTimes: false, allowsReply: true
        )
        let geometry = CommentRowGeometry.prepared(row, environment: env)
        let cell = NativeCommentCell(frame: CGRect(x: 0, y: 0, width: 430, height: geometry.totalHeight))
        cell.backgroundColor = .white
        cell.contentView.backgroundColor = .white
        let actions = NativeCommentActions(
            author: { _ in }, link: { _ in }, like: { _ in }, reply: { _ in },
            expand: { _ in }, thread: { _ in }, picture: { _ in }, menu: nil
        )
        cell.configure(row: row, layout: geometry, actions: actions, store: CommentEmoteStore(), pipeline: .live)
        cell.layoutIfNeeded()

        func renderedInkStats(_ view: UIView) -> (minY: CGFloat, maxY: CGFloat, midY: CGFloat, comY: CGFloat)? {
            let scale: CGFloat = 3
            let w = max(1, Int(ceil(view.bounds.width * scale)))
            let h = max(1, Int(ceil(view.bounds.height * scale)))
            let raw = UnsafeMutablePointer<UInt8>.allocate(capacity: w * h * 4)
            defer { raw.deallocate() }
            memset(raw, 255, w * h * 4)
            guard let ctx = CGContext(
                data: raw, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: scale, y: -scale)
            UIGraphicsPushContext(ctx)
            view.layer.render(in: ctx)
            UIGraphicsPopContext()

            var minY = h, maxY = 0
            var weightedY = 0.0, weightSum = 0.0
            for py in 0..<h {
                for px in 0..<w {
                    let idx = (py * w + px) * 4
                    let darkness = Double(255 - min(raw[idx], min(raw[idx + 1], raw[idx + 2])))
                    if darkness > 20 {
                        minY = min(minY, py)
                        maxY = max(maxY, py)
                        weightedY += Double(py) * darkness
                        weightSum += darkness
                    }
                }
            }
            guard weightSum > 0 else { return nil }
            return (
                CGFloat(minY) / scale,
                CGFloat(maxY) / scale,
                CGFloat(minY + maxY) / 2 / scale,
                CGFloat(weightedY / weightSum) / scale
            )
        }

        var verifiedControls = 0
        for control in cell.contentView.subviews where !control.isHidden {
            guard let label = control.subviews.compactMap({ $0 as? UILabel }).first,
                  let icon = control.subviews.compactMap({ $0 as? UIImageView }).first,
                  icon.image != nil,
                  let labelInk = renderedInkStats(label),
                  let iconInk = renderedInkStats(icon) else { continue }

            let labelCenterY = label.frame.minY + (labelInk.midY + labelInk.comY) / 2
            let iconCenterY = icon.frame.minY + (iconInk.midY + iconInk.comY) / 2
            let textName = label.text ?? ""
            XCTAssertEqual(iconCenterY, labelCenterY, accuracy: 0.65,
                           "评论控件「\(textName)」的图标与文字视觉中心应在同一水平高度上")
            verifiedControls += 1
        }
        XCTAssertEqual(verifiedControls, 6, "应覆盖置顶、UP主赞、UP主回、点赞数、回复按钮、查看全部回复共 6 处图标+文字组合")
    }
}
