import NeoBiliDomain
import SwiftUI
import UIKit
import XCTest
@testable import NeoBili

@MainActor
final class IconConsistencyTests: XCTestCase {
    func testAllCustomActionIconsLoadAndScale() {
        let smallFont = UIFont.systemFont(ofSize: 12)
        let largeFont = UIFont.systemFont(ofSize: 20)

        for icon in AppCustomIcon.allCases {
            guard let small = AppCustomIcon.uiImage(icon, for: smallFont),
                  let large = AppCustomIcon.uiImage(icon, for: largeFont) else {
                XCTFail("Missing custom vector asset for \(icon.rawValue)")
                continue
            }
            XCTAssertGreaterThan(small.size.width, 12)
            XCTAssertGreaterThan(large.size.width, small.size.width,
                                 "\(icon.rawValue) 应随字体变大而等比放大")
        }
    }

    func testReorderableMainTabsAllUseDistinctFilledSystemSymbols() {
        var seen = Set<String>()
        for tab in MainTab.reorderable {
            let symbol = tab.systemImage
            XCTAssertTrue(symbol.hasSuffix(".fill"), "\(tab.rawValue) 底部标签应统一使用实心符号，实际为 \(symbol)")
            XCTAssertNotNil(UIImage(systemName: symbol), "系统符号库缺少 \(symbol)")
            XCTAssertTrue(seen.insert(symbol).inserted, "底部标签图标不应重复: \(symbol)")
        }
        XCTAssertNotNil(UIImage(systemName: MainTab.search.systemImage))
    }

    func testUnifiedDictionarySymbolsExistAndAvoidDurationCollision() {
        XCTAssertNotEqual(AppSymbol.watchLater, AppSymbol.duration, "稍后再看与视频时长不应共用同一个时钟符号")
        let allSymbols = [
            AppSymbol.homeFill, AppSymbol.live, AppSymbol.liveFill,
            AppSymbol.following, AppSymbol.followingFill,
            AppSymbol.cache, AppSymbol.cacheFill,
            AppSymbol.watchLater, AppSymbol.watchLaterFill, AppSymbol.watchLaterRemove,
            AppSymbol.favorites, AppSymbol.favoritesFill, AppSymbol.favoritesRemove,
            AppSymbol.history, AppSymbol.historyFill, AppSymbol.search,
            AppSymbol.duration, AppSymbol.videoPlaceholder,
            AppSymbol.danmaku, AppSymbol.danmakuFill, AppSymbol.comment,
            AppSymbol.saveToPhotos, AppSymbol.avatarPlaceholder,
            AppSymbol.networkFailure, AppSymbol.loadFailure, AppSymbol.filteredEmpty,
        ]
        for name in allSymbols {
            XCTAssertNotNil(UIImage(systemName: name), "无效的 SF Symbol: \(name)")
        }
    }

    func testCommentRowUsesUnifiedCustomLikeAndBubbleReply() throws {
        let fixture = #"{"rpid":10,"ctime":0,"like":42,"rcount":0,"up_action":{"like":true,"reply":true},"member":{"uname":"测试用户","avatar":""},"content":{"message":"图标统一测试"}}"#
        let comment = try JSONDecoder().decode(Comment.self, from: Data(fixture.utf8))
        let env = CommentGeometryEnvironment(
            width: 375, size: .large, scale: 3, bold: false,
            scheme: .light, theme: .pink, includesTimes: false, allowsReply: true
        )

        func makeRow(liked: Bool) -> CommentRowModel {
            CommentRowModel(
                comment: comment, root: nil, showsReplies: false,
                isUploader: false, isPinned: false, isDeleting: false,
                isExpanded: false, isLiked: liked, likeCount: liked ? 43 : 42,
                replyCount: 0, previewReplies: [], showsAllReplies: false
            )
        }

        let unliked = CommentRowGeometry.prepared(makeRow(liked: false), environment: env)
        XCTAssertEqual(unliked.like.symbol, AppCustomIcon.likeOutline.rawValue)
        XCTAssertEqual(unliked.reply?.symbol, AppSymbol.comment)
        XCTAssertEqual(unliked.interactions.first?.symbol, AppCustomIcon.likeOutline.rawValue)

        let liked = CommentRowGeometry.prepared(makeRow(liked: true), environment: env)
        XCTAssertEqual(liked.like.symbol, AppCustomIcon.like.rawValue)
    }
}
