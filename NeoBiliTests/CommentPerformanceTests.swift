@testable import NeoBiliDomain
import SwiftUI
import XCTest
@testable import NeoBili

@MainActor
final class CommentPerformanceTests: XCTestCase {
    private let emoteStore = CommentEmoteStore(loader: { _ in throw URLError(.notConnectedToInternet) })

    func testCancellingCollectionPrefetchStopsAnEmoteWithoutAnAvatar() async throws {
        let started = expectation(description: "emote prefetch started")
        let cancelled = expectation(description: "emote prefetch cancelled")
        let store = CommentEmoteStore { _ in
            started.fulfill()
            try await withTaskCancellationHandler {
                try await Task.sleep(for: .seconds(10))
            } onCancel: {
                cancelled.fulfill()
            }
            throw URLError(.cancelled)
        }
        let comment = try JSONDecoder().decode(Comment.self, from: Data("""
        {"rpid":1,"ctime":1,"like":0,"rcount":0,"member":{"uname":"测试","avatar":""},
         "content":{"message":"[doge]","emote":{"[doge]":{"url":"https://example.invalid/doge.png","meta":{"size":1}}}}}
        """.utf8))
        let model = CommentsViewModel(aid: 1)
        model.acceptSubmission(comment, root: nil)
        let worker = CommentCollectionView(viewModel: model, rows: model.rootRowModels,
                                           rowsRevision: model.rowsRevision, scrollRevision: 0)
        let coordinator = worker.makeCoordinator()
        let view = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout())
        var environment = EnvironmentValues()
        environment.commentEmoteStore = store
        coordinator.attach(view)
        defer { coordinator.detach() }
        coordinator.update(worker: worker, environment: environment)

        let indexPath = IndexPath(item: 1, section: 0)
        coordinator.collectionView(view, prefetchItemsAt: [indexPath])
        await fulfillment(of: [started], timeout: 2)
        coordinator.collectionView(view, cancelPrefetchingForItemsAt: [indexPath])
        await fulfillment(of: [cancelled], timeout: 2)
    }

    func testVisibleCellTakesOwnershipBeforeUIKitCancelsPrefetch() async throws {
        let started = expectation(description: "shared emote request started")
        let cancelled = expectation(description: "shared emote request cancelled after display")
        let store = CommentEmoteStore { _ in
            started.fulfill()
            try await withTaskCancellationHandler {
                try await Task.sleep(for: .seconds(10))
            } onCancel: {
                cancelled.fulfill()
            }
            throw URLError(.cancelled)
        }
        let comment = try JSONDecoder().decode(Comment.self, from: Data("""
        {"rpid":83,"ctime":1,"like":0,"rcount":0,"member":{"uname":"测试","avatar":""},
         "content":{"message":"[doge]","emote":{"[doge]":{"url":"https://example.invalid/transfer.png"}}}}
        """.utf8))
        let row = CommentsViewModel(aid: 1).rowModel(for: comment)
        let environment = CommentGeometryEnvironment(width: 390, size: .large, scale: 3, bold: false,
            scheme: .light, theme: .pink, includesTimes: false, allowsReply: true)
        let prefetch = CommentPrefetchController()
        defer { prefetch.cancelAll() }
        let path = IndexPath(item: 1, section: 0)
        let cell = NativeCommentCell()
        prefetch.prefetch(at: path, row: row, environment: environment, store: store, pipeline: .live)
        await fulfillment(of: [started], timeout: 2)
        let owner = ObjectIdentifier(cell)
        prefetch.willDisplay(cellID: owner, at: path, id: comment.id)
        prefetch.willDisplay(cellID: owner, at: path, id: comment.id)
        prefetch.cancel(at: [path])
        let count = await store.loadingConsumerCount
        XCTAssertEqual(count, 1)
        prefetch.didEndDisplaying(cellID: owner)
        await fulfillment(of: [cancelled], timeout: 2)
    }

    func testPreparedRowPrefetchLoadsMissingPictureAndSkipsWarmRow() async throws {
        let comment = try JSONDecoder().decode(Comment.self, from: Data("""
        {"rpid":85,"ctime":1,"like":0,"rcount":0,
         "member":{"uname":"测试","avatar":"https://example.invalid/avatar.jpg"},
         "content":{"message":"[doge]","emote":{"[doge]":{"url":"https://example.invalid/warm.png"}},
                    "pictures":[{"img_src":"https://example.invalid/picture.jpg","img_width":320,"img_height":180}]}}
        """.utf8))
        let row = CommentsViewModel(aid: 1).rowModel(for: comment)
        let environment = CommentGeometryEnvironment(width: 390, size: .large, scale: 3, bold: false,
            scheme: .light, theme: .pink, includesTimes: false, allowsReply: true)
        let geometry = CommentRowGeometry.prepared(row, environment: environment)
        let avatar = try XCTUnwrap(geometry.resources.images.first { $0.slot == .avatar })
        let picture = try XCTUnwrap(geometry.resources.images.first { $0.slot == .picture(0) })
        let emote = try XCTUnwrap(geometry.resources.emotes.first)
        let bitmap = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).image { context in
            UIColor.systemPink.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        let data = try XCTUnwrap(bitmap.jpegData(compressionQuality: 0.8))
        let store = CommentEmoteStore(notifications: NotificationCenter()) { _ in
            XCTFail("Cached emotes should reuse their rendered variant")
            throw URLError(.notConnectedToInternet)
        }
        store.insertOriginalForTesting(bitmap, for: emote.key)
        for size in emote.value {
            XCTAssertNotNil(store.image(for: emote.key, height: size.height, scale: size.scale))
        }
        let pipeline = BiliImagePipeline(cache: BiliImageCache(notifications: NotificationCenter())) { url in
            XCTAssertEqual(url, picture.url)
            return data
        }
        pipeline.cache.insert(bitmap, for: avatar.url)

        let prefetch = CommentPrefetchController()
        defer { prefetch.cancelAll() }
        let path = IndexPath(item: 1, section: 0)
        let task = try XCTUnwrap(prefetch.prefetch(at: path, row: row, environment: environment,
            store: store, pipeline: pipeline, geometry: geometry))
        await task.value
        XCTAssertNotNil(pipeline.cache.cachedImage(for: picture.url, pixelSize: picture.pixels))
        prefetch.cancel(at: [path])
        XCTAssertNil(prefetch.prefetch(at: path, row: row, environment: environment,
            store: store, pipeline: pipeline, geometry: geometry))
    }

    func testNativeCellShowsImagesCachedAfterConfigurationOnFirstDisplay() throws {
        let comment = try JSONDecoder().decode(Comment.self, from: Data("""
        {"rpid":88,"ctime":1,"like":0,"rcount":0,
         "member":{"mid":2,"uname":"测试","avatar":"https://example.invalid/avatar.jpg"},
         "content":{"message":"测试配图",
                    "pictures":[{"img_src":"https://example.invalid/picture.jpg","img_width":320,"img_height":180}]}}
        """.utf8))
        let row = CommentsViewModel(aid: 1).rowModel(for: comment)
        let environment = CommentGeometryEnvironment(width: 390, size: .large, scale: 3, bold: false,
            scheme: .light, theme: .pink, includesTimes: false, allowsReply: true)
        let layout = CommentRowGeometry.prepared(row, environment: environment)
        let avatar = try XCTUnwrap(layout.resources.images.first { $0.slot == .avatar })
        let picture = try XCTUnwrap(layout.resources.images.first { $0.slot == .picture(0) })
        let pipeline = BiliImagePipeline(cache: BiliImageCache(notifications: NotificationCenter())) { _ in
            XCTFail("The visible cell should use the prefetched images")
            throw URLError(.notConnectedToInternet)
        }
        let bitmap = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).image { context in
            UIColor.systemPink.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        let cell = NativeCommentCell()
        let actions = NativeCommentActions(author: { _ in }, link: { _ in }, like: { _ in }, reply: { _ in },
            expand: { _ in }, thread: { _ in }, picture: { _ in }, menu: nil)
        func imageViews() -> [UIImageView] {
            cell.contentView.subviews.flatMap(\.subviews).compactMap { $0 as? UIImageView }
        }
        XCTAssertEqual(imageViews().count, 1, "A new cell only allocates the avatar image view")
        cell.configure(row: row, layout: layout, actions: actions, store: emoteStore, pipeline: pipeline)
        defer { cell.endDisplaying() }
        let views = imageViews()
        XCTAssertEqual(views.count, 4, "Only the avatar, picture, like and reply need image views")
        XCTAssertFalse(views.contains { $0.image === bitmap })

        pipeline.cache.insert(bitmap, for: avatar.url)
        pipeline.cache.insert(bitmap, for: picture.url, pixelSize: picture.pixels)
        cell.willDisplay(pipeline: pipeline)

        XCTAssertEqual(views.filter { $0.image === bitmap }.count, 2)
        cell.prepareForReuse()
        cell.configure(row: row, layout: layout, actions: actions, store: emoteStore, pipeline: pipeline)
        XCTAssertEqual(imageViews().map(ObjectIdentifier.init), views.map(ObjectIdentifier.init))
    }

    func testRepeatedDisplayDoesNotOrphanNativeEmoteLoad() async throws {
        let started = expectation(description: "visible cell starts the emote request")
        let cancelled = expectation(description: "leaving the screen cancels the original request")
        let store = CommentEmoteStore { _ in
            started.fulfill()
            try await withTaskCancellationHandler {
                try await Task.sleep(for: .seconds(10))
            } onCancel: {
                cancelled.fulfill()
            }
            throw URLError(.cancelled)
        }
        let comment = try JSONDecoder().decode(Comment.self, from: Data("""
        {"rpid":84,"ctime":1,"like":0,"rcount":0,"member":{"uname":"测试","avatar":""},
         "content":{"message":"[doge]","emote":{"[doge]":{"url":"https://example.invalid/display.png"}}}}
        """.utf8))
        let row = CommentsViewModel(aid: 1).rowModel(for: comment)
        let environment = CommentGeometryEnvironment(width: 390, size: .large, scale: 3, bold: false,
            scheme: .light, theme: .pink, includesTimes: false, allowsReply: true)
        let layout = CommentRowGeometry.prepared(row, environment: environment)
        let cell = NativeCommentCell()
        let actions = NativeCommentActions(author: { _ in }, link: { _ in }, like: { _ in }, reply: { _ in },
            expand: { _ in }, thread: { _ in }, picture: { _ in }, menu: nil)
        cell.configure(row: row, layout: layout, actions: actions, store: store, pipeline: .live)
        cell.willDisplay(pipeline: .live)
        await fulfillment(of: [started], timeout: 2)

        // Selection reconciliation and UIKit's delegate may both report display.
        cell.willDisplay(pipeline: .live)
        cell.endDisplaying()
        await fulfillment(of: [cancelled], timeout: 2)
    }

#if NEOBILI_REGRESSION
    func testNativeCellStartsEmoteLoadOnlyForMissingRenderSizes() async throws {
        let comment = try JSONDecoder().decode(Comment.self, from: Data("""
        {"rpid":86,"ctime":1,"like":0,"rcount":1,"member":{"uname":"测试","avatar":""},
         "content":{"message":"[doge]","emote":{"[doge]":{"url":"https://example.invalid/visibility.png","meta":{"size":2}}}},
         "replies":[{"rpid":87,"ctime":1,"like":0,"rcount":0,"member":{"uname":"回复","avatar":""},
          "content":{"message":"[doge]","emote":{"[doge]":{"url":"https://example.invalid/visibility.png","meta":{"size":1}}}}}]}
        """.utf8))
        let session = UUID()
        var services = ApplicationServices(session: .init(
            currentID: { session }, homeAccount: { .init(accountID: 42, hasAppCredential: false) }))
        services.comment.likeCommentOperation = { _, _, _, _ in }
        let model = CommentsViewModel(oid: 1, type: 1, services: services)
        let row = model.rowModel(for: comment)
        let environment = CommentGeometryEnvironment(width: 390, size: .large, scale: 3, bold: false,
            scheme: .light, theme: .pink, includesTimes: false, allowsReply: true)
        let layout = CommentRowGeometry.prepared(row, environment: environment)
        let bodyEmote = try XCTUnwrap(layout.message.text.emotes.first?.emote)
        let previewEmote = try XCTUnwrap(layout.previews.first?.text.emotes.first?.emote)
        XCTAssertEqual(bodyEmote.url, previewEmote.url)
        XCTAssertNotEqual(bodyEmote.size, previewEmote.size)
        let notifications = NotificationCenter()
        let bitmap = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).image { context in
            UIColor.systemPink.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        let store = CommentEmoteStore(notifications: notifications) { _ in bitmap }
        let cell = NativeCommentCell()
        let actions = NativeCommentActions(author: { _ in }, link: { _ in }, like: { _ in }, reply: { _ in },
            expand: { _ in }, thread: { _ in }, picture: { _ in }, menu: nil)
        cell.configure(row: row, layout: layout, actions: actions, store: store, pipeline: .live)
        defer { cell.endDisplaying() }
        let textViews = cell.contentView.subviews.compactMap { $0 as? NativeCommentTextView }
        XCTAssertEqual(textViews.map(\.renderedEmotes), [[], []])

        // The body is prefetched after UIKit configured the cell. Only the reply remains cold.
        await store.preload(renderSizes: [bodyEmote.url: [bodyEmote.size]])
        cell.willDisplay(pipeline: .live)
        XCTAssertEqual(textViews.map(\.renderedEmotes), [[bodyEmote], []])
        await (try XCTUnwrap(cell.scheduledEmoteLoad)).value
        XCTAssertEqual(textViews.map(\.renderedEmotes), [[bodyEmote], [previewEmote]])

        cell.endDisplaying()
        cell.willDisplay(pipeline: .live)
        XCTAssertNil(cell.scheduledEmoteLoad, "A warm cell does not need to schedule a preload")
        XCTAssertEqual(textViews.map(\.renderedEmotes), [[bodyEmote], [previewEmote]])

        notifications.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        XCTAssertTrue(store.needsRender(for: bodyEmote.url, sizes: [bodyEmote.size, previewEmote.size]))
        await model.toggleLike(comment, isLoggedIn: true)
        let likedRow = model.rowModel(for: comment)
        XCTAssertTrue(likedRow.isLiked)
        let likedLayout = CommentRowGeometry.prepared(likedRow, environment: environment, reusing: layout)
        cell.configure(row: likedRow, layout: likedLayout, actions: actions, store: store, pipeline: .live)
        XCTAssertEqual(textViews.map(\.renderedEmotes), [[bodyEmote], [previewEmote]])
        XCTAssertNil(cell.scheduledEmoteLoad, "A like update should keep the displayed emotes without reloading them")

        cell.endDisplaying()
        cell.willDisplay(pipeline: .live)
        XCTAssertEqual(textViews.map(\.renderedEmotes), [[bodyEmote], [previewEmote]])
        await (try XCTUnwrap(cell.scheduledEmoteLoad)).value
        XCTAssertFalse(store.needsRender(for: bodyEmote.url, sizes: [bodyEmote.size, previewEmote.size]))
    }
#endif

    func testPreparedNativeGeometryKeepsEmotesLinksAndPreviewSpacing() async throws {
        let comment = try JSONDecoder().decode(Comment.self, from: Data("""
        {"rpid":42,"ctime":1,"like":0,"rcount":1,
         "member":{"mid":42,"uname":"测试","avatar":"https://i0.hdslb.com/bfs/face/test.jpg@96w.webp"},
         "reply_control":{"location":"IP 属地： 上海"},
         "content":{"message":"时间 1:23 [small] [large] [unknown]",
          "emote":{"[small]":{"url":"https://example.invalid/small.png","meta":{"size":1}},
                   "[large]":{"url":"https://example.invalid/large.png","meta":{"size":2}}},
          "pictures":[{"img_src":"https://example.invalid/image.png","img_width":100,"img_height":500}]},
         "replies":[{"rpid":52,"ctime":1,"like":0,"rcount":0,"member":{"mid":42,"uname":"回复","avatar":""},
                     "content":{"message":"短回复"}}]}
        """.utf8))
        let session = UUID()
        var services = ApplicationServices(session: .init(
            currentID: { session }, homeAccount: { .init(accountID: 42, hasAppCredential: false) }))
        services.comment.likeCommentOperation = { _, _, _, _ in }
        let model = CommentsViewModel(oid: 1, type: 1, uploaderID: 42, services: services)
        let row = model.rowModel(for: comment)
        await model.toggleLike(comment, isLoggedIn: true)
        let likedRow = model.rowModel(for: comment)
        XCTAssertEqual(likedRow.likeCount, row.likeCount + 1)
        for size in [DynamicTypeSize.large, .accessibility3] {
            let environment = CommentGeometryEnvironment(width: 390, size: size, scale: 3, bold: false,
                scheme: .light, theme: .pink, includesTimes: true, allowsReply: true)
            let layouts = try await CommentRowGeometry.prepare([row], environment: environment)
            let layout = try XCTUnwrap(layouts.first)
            let block = try XCTUnwrap(layout.replyBlock)
            let preview = try XCTUnwrap(layout.previews.first)
            XCTAssertEqual(layout.totalHeight - block.maxY, CommentLayout.rowVerticalPadding, accuracy: 0.01)
            XCTAssertEqual(preview.frame.width, block.width - 2 * CommentLayout.replyHorizontalPadding, accuracy: 0.01)
            XCTAssertEqual(preview.frame.height, preview.text.height)
            XCTAssertEqual(preview.text.links.first?.url.host, "comment-author")
            let allReplies = try XCTUnwrap(layout.allReplies)
            XCTAssertEqual(allReplies.symbol, "chevron.right")
            XCTAssertTrue(allReplies.trailingSymbol)
            XCTAssertGreaterThanOrEqual(allReplies.frame.width, 44)
            XCTAssertLessThan(allReplies.frame.maxX, preview.frame.maxX, "Trailing empty space must not open the thread")
            XCTAssertTrue(layout.metadata.title.hasSuffix(" · 上海"))
            XCTAssertTrue(layout.message.text.spokenText.contains("[unknown]"))
            XCTAssertEqual(layout.message.text.emotes.count, 2)
            let emotes = layout.message.text.emotes
            if emotes.count == 2 {
                XCTAssertEqual(emotes[0].frame.size.width, environment.font(.subheadline).ascender.rounded())
                XCTAssertEqual(emotes[1].frame.size.width, (environment.font(.subheadline).pointSize * 2.4).rounded())
            }
            let link = try XCTUnwrap(layout.message.text.links.first)
            XCTAssertEqual(CommentTimeLinks.seconds(from: link.url), 83)
            XCTAssertFalse(link.frames.contains { $0.contains(CGPoint(x: 0, y: 0)) })
            XCTAssertEqual(layout.pictures.first?.frame.maxX ?? 0, 390 - 2 * CommentLayout.pageHorizontalInset, accuracy: 0.5)
            let resources = layout.resources
            XCTAssertEqual(resources.images.first?.url.path, "/bfs/face/test.jpg@160w_160h_1e_1c.webp")
            XCTAssertEqual(resources.images.last?.url, comment.pictures.first?.secureURL)
            let expectedEmotes = Dictionary(grouping: emotes.map(\.emote), by: \.url)
                .mapValues { Set($0.map(\.size)) }
            XCTAssertEqual(resources.emotes, expectedEmotes)
            XCTAssertTrue(CommentRowGeometry.cached(row, environment: environment)?.message.text === layout.message.text)
            let liked = CommentRowGeometry.prepared(likedRow, environment: environment)
            XCTAssertTrue(liked.message.text === layout.message.text)
            XCTAssertTrue(liked.previews.first?.text === preview.text)
            XCTAssertEqual(liked.totalHeight, layout.totalHeight)
            XCTAssertEqual(liked.resources.images, resources.images)
            XCTAssertEqual(liked.resources.emotes, resources.emotes)
        }
    }

    func testCommentThumbnailsUseViewerPreviewForSinglesAndCenterCropForGrid() throws {
        let publicImage = "https://i0.hdslb.com/bfs/new_dyn/tall.png@96w.webp"
        let signedImage = "https://i0.hdslb.com/bfs/new_dyn/signed.png?token=fixture"
        let environment = CommentGeometryEnvironment(width: 390, size: .large, scale: 3, bold: false,
            scheme: .light, theme: .pink, includesTimes: false, allowsReply: true)
        let model = CommentsViewModel(aid: 1)
        func resources(_ urls: [String]) throws -> [CommentResources.Image] {
            let pictures = urls.map { ["img_src": $0, "img_width": 1080, "img_height": 2400] as [String: Any] }
            let data = try JSONSerialization.data(withJSONObject: [
                "rpid": 20, "ctime": 1, "like": 0, "rcount": 0,
                "member": ["uname": "测试", "avatar": ""],
                "content": ["message": "长截图", "pictures": pictures]
            ])
            let comment = try JSONDecoder().decode(Comment.self, from: data)
            let row = model.rowModel(for: comment)
            let layout = CommentRowGeometry.prepared(row, environment: environment)
            return layout.resources.images
        }
        let single = try XCTUnwrap(resources([publicImage]).first)
        XCTAssertEqual(single.url, ViewerImage(url: URL(string: publicImage)).previewURL)
        XCTAssertTrue(single.url.absoluteString.hasSuffix("@960w_960h_1e_75q.webp"))
        let grid = try resources([publicImage, signedImage])
        XCTAssertEqual(grid.count, 2)
        let tile = try XCTUnwrap(grid.first)
        let side = tile.pixels.width
        XCTAssertEqual(tile.pixels.height, side)
        XCTAssertEqual(side % 64, 0)
        XCTAssertTrue(tile.url.absoluteString.hasSuffix("@\(side)w_\(side)h_1e_1c_75q.webp"))
        XCTAssertEqual(grid.last?.url.absoluteString, signedImage)
    }

    func testRepeatedEmoteRepaintsEveryPlacementWhenRendered() throws {
        let comment = try JSONDecoder().decode(Comment.self, from: Data("""
        {"rpid":84,"ctime":1,"like":0,"rcount":0,"member":{"uname":"测试","avatar":""},
         "content":{"message":"[small] [other] [small] [large] [small] [large]",
          "emote":{"[small]":{"url":"https://example.invalid/repeat.png","meta":{"size":1}},
                   "[large]":{"url":"https://example.invalid/repeat.png","meta":{"size":2}},
                   "[other]":{"url":"https://example.invalid/other.png","meta":{"size":1}}}}}
        """.utf8))
        let row = CommentsViewModel(aid: 1).rowModel(for: comment)
        let environment = CommentGeometryEnvironment(width: 390, size: .large, scale: 3, bold: false,
            scheme: .light, theme: .pink, includesTimes: false, allowsReply: true)
        let layout = CommentRowGeometry.prepared(row, environment: environment)
        let textView = RecordingCommentTextView()
        func bind(theme: UIColor = .systemPink, commands: @escaping () -> [CommentMenuCommand] = { [] }) {
            textView.configure(layout.message, theme: theme, surface: .systemBackground, store: emoteStore,
                               scale: environment.scale, commands: commands, open: { _ in })
        }
        bind()
        textView.invalidatedFrames.removeAll()

        let url = try XCTUnwrap(URL(string: "https://example.invalid/repeat.png"))
        let placements = layout.message.text.emotes.filter { $0.emote.url == url }
        XCTAssertEqual(placements.count, 5)
        XCTAssertEqual(Set(placements.map(\.emote.size)).count, 2)
        XCTAssertEqual(layout.message.text.emoteFramesByURL[url]?.count, 2)
        let bitmap = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).image { context in
            UIColor.systemPink.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        emoteStore.insertOriginalForTesting(bitmap, for: url)
        let bitmaps = try Set(placements.map(\.emote)).map { emote in
            (emote, try XCTUnwrap(emoteStore.image(for: url, height: emote.size.height, scale: emote.size.scale)))
        }
        for (emote, bitmap) in bitmaps { textView.updateImage(bitmap, for: emote) }

        XCTAssertEqual(textView.invalidatedFrames.count, placements.count)
        for placement in placements {
            XCTAssertTrue(textView.invalidatedFrames.contains(placement.frame))
        }
        textView.invalidatedFrames.removeAll()
        for (emote, bitmap) in bitmaps { textView.updateImage(bitmap, for: emote) }
        XCTAssertTrue(textView.invalidatedFrames.isEmpty)

        textView.fullInvalidations = 0
        bind(commands: { [.init(id: "copy", title: "复制全文", symbol: "doc.on.doc", perform: {})] })
        XCTAssertEqual(textView.fullInvalidations, 0, "Rebinding actions does not change the paragraph bitmap")
        let paragraph = try XCTUnwrap(textView.accessibilityElements?.first as? UIAccessibilityElement)
        XCTAssertEqual(paragraph.accessibilityCustomActions?.first?.name, "复制全文")

        bind(theme: .systemTeal)
        XCTAssertEqual(textView.fullInvalidations, 1)
        let replacement = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        emoteStore.insertOriginalForTesting(replacement, for: url)
        bind(theme: .systemTeal)
        XCTAssertEqual(textView.fullInvalidations, 2, "A replacement emote still invalidates the paragraph")
    }

    private final class RecordingCommentTextView: NativeCommentTextView {
        var fullInvalidations = 0
        var invalidatedFrames: [CGRect] = []

        override func setNeedsDisplay() {
            super.setNeedsDisplay()
            fullInvalidations += 1
        }

        override func setNeedsDisplay(_ rect: CGRect) {
            super.setNeedsDisplay(rect)
            invalidatedFrames.append(rect)
        }
    }

    func testCollectionAttributesStayInBoundsWhenSnapshotShrinksBeforeMetrics() {
        let layout = CommentCollectionLayout()
        let list = UICollectionView(frame: CGRect(x: 0, y: 0, width: 390, height: 600), collectionViewLayout: layout)
        let registration = UICollectionView.CellRegistration<UICollectionViewCell, Int> { _, _, _ in }
        let source = UICollectionViewDiffableDataSource<Int, Int>(collectionView: list) { view, path, id in
            view.dequeueConfiguredReusableCell(using: registration, for: path, item: id)
        }
        func apply(count: Int) {
            var snapshot = NSDiffableDataSourceSnapshot<Int, Int>()
            snapshot.appendSections([0])
            snapshot.appendItems(Array(0..<count))
            source.applySnapshotUsingReloadData(snapshot)
        }
        let region = CGRect(x: 0, y: 0, width: 390, height: 2000)
        layout.stageHeights(Array(repeating: 50, count: 40), width: 390, reservation: 0)
        apply(count: 40)
        layout.prepare()
        XCTAssertEqual(layout.layoutAttributesForElements(in: region)?.count, 40)

        // UIKit has applied the smaller snapshot, but neither the old active
        // metrics nor the staged medium snapshot matches it yet.
        layout.stageHeights(Array(repeating: 50, count: 10), width: 390, reservation: 0)
        apply(count: 2)
        layout.prepare()
        XCTAssertEqual(layout.layoutAttributesForElements(in: region)?.map(\.indexPath.item), [0, 1])
        XCTAssertNil(layout.layoutAttributesForItem(at: IndexPath(item: 2, section: 0)))
        XCTAssertNil(layout.layoutAttributesForItem(at: IndexPath(item: 0, section: 1)))

        layout.stageHeights([30, 45], width: 390, reservation: 0)
        layout.prepare()
        XCTAssertEqual(layout.layoutAttributesForItem(at: IndexPath(item: 1, section: 0))?.frame,
                       CGRect(x: 0, y: 30, width: 390, height: 45))
    }

    func testSwitchingCommentModelsClearsOldSnapshotBeforePreparingNewGeometry() async throws {
        let oldModel = CommentsViewModel(aid: 1)
        for id in 1...16 { oldModel.acceptSubmission(try comment(id), root: nil) }
        let newModel = CommentsViewModel(aid: 2)
        newModel.acceptSubmission(try comment(1, message: "新视频的评论"), root: nil)
        func worker(_ model: CommentsViewModel) -> CommentCollectionView {
            CommentCollectionView(viewModel: model, rows: model.rootRowModels,
                                  rowsRevision: model.rowsRevision, scrollRevision: model.scrollRevision)
        }

        let layout = CommentCollectionLayout()
        let list = UICollectionView(frame: CGRect(x: 0, y: 0, width: 390, height: 600), collectionViewLayout: layout)
        let coordinator = worker(oldModel).makeCoordinator()
        coordinator.attach(list)
        defer { coordinator.detach() }
        let environment = EnvironmentValues()
        coordinator.update(worker: worker(oldModel), environment: environment)
        let oldCount = oldModel.rootRowModels.count + 2
        for _ in 0..<100 where list.numberOfItems(inSection: 0) != oldCount {
            try await Task.sleep(for: .milliseconds(10))
        }
        let region = CGRect(x: 0, y: 0, width: 390, height: 10_000)
        layout.prepare()
        XCTAssertGreaterThan(layout.layoutAttributesForElements(in: region)?.count ?? 0, 10)

        coordinator.update(worker: worker(newModel), environment: environment)
        XCTAssertLessThanOrEqual(list.numberOfItems(inSection: 0), 3,
                                 "Old comments must be removed before the new row finishes measuring")
        for _ in 0..<100 where list.numberOfItems(inSection: 0) != 3 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(list.numberOfItems(inSection: 0), 3)
        layout.prepare()
        XCTAssertEqual(layout.layoutAttributesForElements(in: region)?.map(\.indexPath.item), [0, 1])
        XCTAssertNil(layout.layoutAttributesForItem(at: IndexPath(item: 3, section: 0)))
    }

    func testListRestoresOffsetAfterSortAndResetsWhenUnchangedRowsAreSortedAgain() async throws {
        let comments = try (1...8).map { try comment($0) }
        let model = CommentsViewModel(oid: 1, type: 1, fetchComments: { _, _, _, _ in
            .init(page: .init(num: 1, size: 20, count: comments.count), replies: comments)
        })
        await model.loadInitial()
        await model.changeSort(to: .latest)
        let rowRevision = model.rowsRevision
        let initialSortRevision = model.scrollRevision
        XCTAssertGreaterThan(initialSortRevision, 0)

        func worker() -> CommentCollectionView {
            CommentCollectionView(viewModel: model, rows: model.rootRowModels,
                                  rowsRevision: model.rowsRevision, scrollRevision: model.scrollRevision, initialOffset: 120)
        }
        let layout = CommentCollectionLayout()
        let list = UICollectionView(frame: CGRect(x: 0, y: 0, width: 390, height: 250), collectionViewLayout: layout)
        let coordinator = worker().makeCoordinator()
        coordinator.attach(list)
        defer { coordinator.detach() }
        let environment = EnvironmentValues()
        coordinator.update(worker: worker(), environment: environment)
        for _ in 0..<100 where list.contentOffset.y != 120 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(list.contentOffset.y, 120, accuracy: 0.5)

        await model.changeSort(to: .hot)
        XCTAssertEqual(model.rowsRevision, rowRevision)
        XCTAssertEqual(model.scrollRevision, initialSortRevision + 1)
        coordinator.update(worker: worker(), environment: environment)
        XCTAssertEqual(list.contentOffset.y, -list.adjustedContentInset.top, accuracy: 0.5)
    }

    func testLateVideoContextKeepsInitialRequestAndUpdatesLoadedBadges() async throws {
        let root = try JSONDecoder().decode(Comment.self, from: Data("""
        {"rpid":1,"ctime":1,"like":0,"rcount":0,"member":{"mid":42,"uname":"测试","avatar":""},
         "content":{"message":"正文"}}
        """.utf8))
        let started = expectation(description: "initial request started")
        var pending: CheckedContinuation<CommentPage, Never>?
        var requests = 0
        let model = CommentsViewModel(oid: 1, type: 1, fetchComments: { _, _, _, _ in
            requests += 1
            started.fulfill()
            return await withCheckedContinuation { pending = $0 }
        })
        let environment = CommentGeometryEnvironment(width: 390, size: .large, scale: 3, bold: false,
            scheme: .light, theme: .pink, includesTimes: true, allowsReply: true)
        model.registerPageWarmup(for: UUID(), rootID: nil) { rows in
            _ = try await CommentRowGeometry.prepare(rows, environment: environment)
        }
        let load = Task { await model.loadInitial() }
        await fulfillment(of: [started], timeout: 2)
        model.updateVideoContext(uploaderID: 123, initialCount: 20, since: model.mutationRevision)
        XCTAssertTrue(model.isLoading)
        try XCTUnwrap(pending).resume(returning: .init(page: .init(num: 1, size: 20, count: 1), replies: [root]))
        await load.value
        XCTAssertEqual(model.displayCount, 20)
        let loadedRow = try XCTUnwrap(model.rootRowModels.first)
        XCTAssertFalse(loadedRow.isUploader)
        XCTAssertNotNil(CommentRowGeometry.cached(loadedRow, environment: environment))
        let revision = model.rowsRevision
        model.updateVideoContext(uploaderID: 42, initialCount: 20, since: model.mutationRevision)
        XCTAssertEqual(model.rootRowModels.first?.isUploader, true)
        XCTAssertEqual(model.rootRowChange?.changedIDs, [1])
        XCTAssertEqual(model.rowsRevision, revision + 1)
        await model.loadInitial()
        XCTAssertEqual(requests, 1)
    }

    func testEmoteCacheTracksMetadataAndPreservesUnknownText() {
        let small = CommentEmote(url: "https://example.invalid/a.png", meta: .init(size: 1))
        let large = CommentEmote(url: "https://example.invalid/b.png", meta: .init(size: 2))
        let message = "👨‍👩‍👧‍👦 [unknown] [[doge] 02:35 ["
        let first: [CommentEmoteSegments.Segment] = [.text("👨‍👩‍👧‍👦 [unknown] ["), .emote("[doge]", small), .text(" 02:35 [")]
        XCTAssertEqual(CommentEmoteSegments.prepared(message: message, emotes: ["[doge]": small]), first)
        XCTAssertEqual(CommentEmoteSegments.prepared(message: message, emotes: ["[doge]": small]), first)
        XCTAssertEqual(CommentEmoteSegments.prepared(message: message, emotes: ["[doge]": large]),
                       [.text("👨‍👩‍👧‍👦 [unknown] ["), .emote("[doge]", large), .text(" 02:35 [")])
        XCTAssertEqual(CommentEmoteSegments.prepared(message: message, emotes: [:]), [.text(message)])
        let unmatched = String(repeating: "[", count: 10_000)
        XCTAssertEqual(CommentEmoteSegments.prepared(message: unmatched, emotes: ["[doge]": small]), [.text(unmatched)])
    }

    func testCachedOverflowMatchesFullMeasurement() throws {
        let url = URL(string: "https://example.invalid/comment-measure.png")!
        let image = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        emoteStore.insertOriginalForTesting(image, for: url)
        let emotes = ["[表情]": CommentEmote(url: url.absoluteString, meta: .init(size: 2))]
        let samples = [
            "简短评论 👨‍💻", String(repeating: "中文 English emoji😂 混合文字。", count: 50),
            (1...6).map { "第\($0)行" }.joined(separator: "\n"),
            (1...7).map { "第\($0)行" }.joined(separator: "\n"),
            String(repeating: "正文[表情]\n", count: 12)
        ]
        for width in [CGFloat(190), 316] {
            for size in [DynamicTypeSize.large, .accessibility3] {
                for message in samples {
                    func height(_ limit: Int?) throws -> Int {
                        let view = CommentEmoteText(message: message, emotes: emotes, font: .subheadline,
                                                    textStyle: .subheadline, loadsEmotes: false)
                            .lineLimit(limit).fixedSize(horizontal: false, vertical: true)
                            .frame(width: width).environment(\.dynamicTypeSize, size).environment(\.commentEmoteStore, emoteStore)
                        let renderer = ImageRenderer(content: view)
                        renderer.scale = 2
                        return try XCTUnwrap(renderer.cgImage).height
                    }
                    let collapsed = try height(6)
                    let metrics = CommentMessageMetrics(message: message, emotes: emotes, links: [:], size: size,
                                                        scale: 2, includesTimes: false, bold: false)
                    let full = try height(nil)
                    XCTAssertEqual(metrics.canExpand(at: width), full > collapsed + 1,
                                   "宽度 \(width)、字号 \(size)：\(message.prefix(30))")
                }
            }
        }
    }

    func testBodyHeightCacheSeparatesWidthExpansionAndTextSize() {
        let text = "测试高度缓存[图] \(UUID())"
        var calls = 0
        func measure(_ size: DynamicTypeSize, _ width: CGFloat, _ expanded: Bool) -> CGFloat {
            let metrics = CommentMessageMetrics(message: text, emotes: [
                "[图]": CommentEmote(url: "https://example.invalid/a.png", meta: .init(size: 2))
            ], links: [:], size: size, scale: 3, includesTimes: true, bold: false)
            return metrics.bodyHeight(width: width, expanded: expanded) {
                calls += 1
                return CGFloat(calls)
            }
        }
        XCTAssertEqual(measure(.large, 235, false), measure(.large, 235, false))
        XCTAssertNotEqual(measure(.large, 235, false), measure(.large, 235, true))
        XCTAssertNotEqual(measure(.large, 235, false), measure(.large, 236, false))
        XCTAssertNotEqual(measure(.large, 235, false), measure(.accessibility3, 235, false))
        XCTAssertEqual(calls, 4)
    }

    func testRootPaginationDeduplicatesSubmissionsAndIncomingPages() async throws {
        let a = try comment(1), b = try comment(2), c = try comment(3)
        let model = CommentsViewModel(oid: 1, type: 1, fetchComments: { _, _, page, _ in
            CommentPage(page: .init(num: page, size: 2, count: 3), replies: page == 1 ? [a, a, b] : [b, c, c])
        })
        model.acceptSubmission(a, root: nil)
        await model.retry()
        XCTAssertEqual(model.comments.map(\.id), [1, 2])
        let initial = model.rootRowModels
        await model.loadMoreIfNeeded(current: b)
        XCTAssertEqual(model.comments.map(\.id), [1, 2, 3])
        XCTAssertEqual(Array(model.rootRowModels.prefix(2)), initial)
        XCTAssertEqual(model.rootRowModels.last, model.rowModel(for: c))
        XCTAssertFalse(model.hasMore)
    }

    #if NEOBILI_REGRESSION
    func testThreadRowProjectionReusesUnchangedReplies() async throws {
        let root = try comment(1)
        let replies = try (2...65).map { try comment($0, message: "第\($0)条，00:40 回复 @用户") }
        let model = CommentsViewModel(oid: 1, type: 1, fetchReplies: { _, _, _, _ in
            .init(page: .init(num: 1, size: 70, count: replies.count), replies: replies)
        })
        await model.loadRepliesIfNeeded(for: root)
        let cache = CommentThreadRows()
        let original = cache.rows(root: root, model: model)
        XCTAssertEqual(original.count, 65)
        XCTAssertEqual(cache.projectionCount, 65)

        let changed = replies[20]
        model.toggleExpanded(changed)
        let revision = cache.revision
        let updated = cache.rows(root: root, model: model)
        let delta = cache.projectionCount - original.count
        XCTAssertEqual(delta, 1)
        XCTAssertEqual(cache.change?.baseRevision, revision)
        XCTAssertEqual(cache.change?.changedIDs, [changed.id])
        XCTAssertTrue(updated[21].isExpanded)
        let previousPath = [model.rowModel(for: model.currentRoot(root), showsReplies: false)]
            + model.allReplies(for: root).map { model.rowModel(for: $0, root: root, showsReplies: false) }
        XCTAssertEqual(updated, previousPath)
        print("Thread row projections: full=\(previousPath.count) incremental=\(delta), unrelated=\(delta - 1)")

        _ = cache.rows(root: root, model: model)
        XCTAssertEqual(cache.projectionCount, 66)
        model.acceptSubmission(try comment(66), root: root.id)
        let inserted = cache.rows(root: root, model: model)
        XCTAssertEqual(inserted[1].comment.id, 66)
        XCTAssertEqual(cache.projectionCount, 67)
        XCTAssertNil(cache.change, "Prepending a reply must reconcile item order")
    }
    #endif

    func testRootRowsKeepRevisionForDuplicatePageAndUpdateOnlyAffectedRows() async throws {
        let roots = try (1...9).map { try comment($0) }
        let pin = try comment(100), reply = try comment(101)
        var requests: [Int] = []
        let model = CommentsViewModel(oid: 1, type: 1, fetchComments: { _, _, page, _ in
            requests.append(page)
            let replies = page == 1 ? roots : [roots[1]]
            return .init(page: .init(num: page, size: 9, count: 27), replies: replies,
                         pinnedReplies: page == 3 ? [pin, roots[1]] : [])
        })
        await model.loadInitial()
        let initial = model.rootRowModels
        let revision = model.rowsRevision

        await model.loadMoreIfNeeded(current: roots[0])
        XCTAssertEqual(requests, [1])
        await model.loadMoreIfNeeded(current: roots[1])
        XCTAssertEqual(requests, [1, 2])
        XCTAssertEqual(model.rowsRevision, revision)
        XCTAssertEqual(model.rootRowModels, initial)

        await model.loadMoreIfNeeded(current: roots[1])
        XCTAssertEqual(model.rootRowModels.map(\.comment.id), [pin.id] + roots.map(\.id))
        XCTAssertTrue(model.rootRowModels[0].isPinned)
        XCTAssertTrue(model.rootRowModels[2].isPinned)
        XCTAssertEqual(model.rowsRevision, revision + 1)
        XCTAssertFalse(model.isInPaginationWindow(roots[0].id))
        XCTAssertTrue(model.isInPaginationWindow(roots[1].id))

        #if NEOBILI_REGRESSION
        let projections = model.rootProjectionCount
        #endif
        model.toggleExpanded(roots[1])
        model.acceptSubmission(reply, root: roots[1].id)
        #if NEOBILI_REGRESSION
        XCTAssertEqual(model.rootProjectionCount - projections, 2, "Each mutation must project only its one root")
        #endif
        XCTAssertTrue(model.rootRowModels[2].isExpanded)
        XCTAssertTrue(model.rootRowModels[2].showsAllReplies)
        XCTAssertEqual(model.rootRowModels[2].replyCount, 3)
        XCTAssertEqual(model.rootRowModels[2].previewReplies.map(\.comment.id), [reply.id])
        XCTAssertEqual(Array(model.rootRowModels.suffix(7)), Array(initial.suffix(7)))
        XCTAssertEqual(model.rowsRevision, revision + 3)
    }

    func testProbeFreeShortTextMatchesUnrestrictedLayout() throws {
        for message in ["简短评论", "Short words", "宽字\r\n再来一行", "回看 02：35"] {
            let comment = try comment(1, message: message)
            for size in [DynamicTypeSize.large, .accessibility5] {
                let row = ExpandableCommentMessage(comment: comment, isExpanded: false) {}
                    .frame(width: 390).environment(\.dynamicTypeSize, size)
                let text = CommentEmoteText(message: message, emotes: [:], font: .app(.subheadline), textStyle: .subheadline)
                    .frame(width: 390).environment(\.dynamicTypeSize, size)
                XCTAssertEqual(try XCTUnwrap(ImageRenderer(content: row).cgImage).height,
                               try XCTUnwrap(ImageRenderer(content: text).cgImage).height)
            }
        }
        let sevenLines = try comment(1, message: Array(repeating: "宽", count: 7).joined(separator: "\u{2028}"))
        XCTAssertTrue(CommentMessageMetrics(message: sevenLines.message, emotes: [:], links: [:], size: .large,
                                            scale: 2, includesTimes: false, bold: false).canExpand(at: 390))

        // The candidate may fit on a large screen, but must still wrap and
        // truncate at accessibility sizes on a narrow proposal.
        for message in [String(repeating: "W", count: 48), String(repeating: "宽", count: 48)] {
            let longWord = try comment(1, message: message)
            let row = ExpandableCommentMessage(comment: longWord, isExpanded: false) {}
                .frame(width: 100).environment(\.dynamicTypeSize, .accessibility5)
            let full = CommentEmoteText(message: message, emotes: [:], font: .app(.subheadline), textStyle: .subheadline)
                .frame(width: 100).environment(\.dynamicTypeSize, .accessibility5)
            let rowImage = try XCTUnwrap(ImageRenderer(content: row).cgImage)
            XCTAssertLessThan(rowImage.height, try XCTUnwrap(ImageRenderer(content: full).cgImage).height)
        }
    }

    func testRepliesDeduplicateWithinAndAcrossPagesAndStopAtEnd() async throws {
        let root = try comment(10), a = try comment(1), b = try comment(2), c = try comment(3)
        var pages: [Int] = []
        let model = CommentsViewModel(oid: 1, type: 1, fetchReplies: { _, _, _, page in
            pages.append(page)
            return CommentReplyPage(page: .init(num: page, size: 2, count: 3), replies: page == 1 ? [a, a, b] : [b, c, c])
        })
        model.acceptSubmission(root, root: nil)
        let revision = model.rowsRevision
        await model.loadRepliesIfNeeded(for: root)
        XCTAssertEqual(model.allReplies(for: root).map(\.id), [1, 2])
        XCTAssertEqual(model.rootRowModels.first?.replyCount, 3)
        XCTAssertEqual(model.rowsRevision, revision + 1)
        await model.loadMoreRepliesIfNeeded(current: b, root: root)
        await model.loadMoreReplies(for: root)
        XCTAssertEqual(model.allReplies(for: root).map(\.id), [1, 2, 3])
        XCTAssertEqual(pages, [1, 2])
        XCTAssertEqual(model.rowsRevision, revision + 1)
        XCTAssertFalse(model.hasMoreReplies(root))
    }

    func testReplyFailureRetriesSamePageAndCancellationIsNotAnError() async throws {
        let root = try comment(10), a = try comment(1), b = try comment(2)
        var pages: [Int] = []
        let model = CommentsViewModel(oid: 1, type: 1, fetchReplies: { _, _, _, page in
            pages.append(page)
            if pages.count == 1 { throw CancellationError() }
            if pages.count == 3 { throw URLError(.timedOut) }
            return CommentReplyPage(page: .init(num: page, size: 1, count: 2), replies: page == 1 ? [a] : [b])
        })
        await model.loadRepliesIfNeeded(for: root)
        XCTAssertNil(model.replyErrors[root.id])
        await model.loadRepliesIfNeeded(for: root)
        await model.loadMoreRepliesIfNeeded(current: a, root: root)
        XCTAssertNotNil(model.replyErrors[root.id])
        await model.loadMoreReplies(for: root)
        XCTAssertEqual(pages, [1, 1, 2, 2])
        XCTAssertEqual(model.allReplies(for: root).map(\.id), [1, 2])
    }

    func testRootPageSurvivesTriggeringRowLeavingViewport() async throws {
        let a = try comment(1), b = try comment(2)
        var pending: CheckedContinuation<CommentPage, Never>?
        let model = CommentsViewModel(oid: 1, type: 1, fetchComments: { _, _, page, _ in
            if page == 1 { return CommentPage(page: .init(num: 1, size: 1, count: 2), replies: [a]) }
            return await withCheckedContinuation { pending = $0 }
        })
        await model.loadInitial()
        let row = Task { await model.loadMoreIfNeeded(current: a) }
        for _ in 0..<10_000 {
            if pending != nil { break }
            await Task.yield()
        }
        let continuation = try XCTUnwrap(pending)
        row.cancel()
        continuation.resume(returning: CommentPage(page: .init(num: 2, size: 1, count: 2), replies: [b]))
        await row.value
        XCTAssertEqual(model.comments.map(\.id), [1, 2])
        XCTAssertFalse(model.isLoadingMore)
    }

    func testReplyPageSurvivesTriggeringRowLeavingViewport() async throws {
        let root = try comment(10), a = try comment(1), b = try comment(2)
        var pending: CheckedContinuation<CommentReplyPage, Never>?
        let model = CommentsViewModel(oid: 1, type: 1, fetchReplies: { _, _, _, page in
            if page == 1 { return CommentReplyPage(page: .init(num: 1, size: 1, count: 2), replies: [a]) }
            return await withCheckedContinuation { pending = $0 }
        })
        await model.loadRepliesIfNeeded(for: root)
        let row = Task { await model.loadMoreRepliesIfNeeded(current: a, root: root) }
        for _ in 0..<10_000 {
            if pending != nil { break }
            await Task.yield()
        }
        let continuation = try XCTUnwrap(pending)
        row.cancel()
        continuation.resume(returning: CommentReplyPage(page: .init(num: 2, size: 1, count: 2), replies: [b]))
        await row.value
        XCTAssertEqual(model.allReplies(for: root).map(\.id), [1, 2])
        XCTAssertFalse(model.isLoadingReplies(root))
    }

    func testEmptyInitialPageIsReusedWhenReturningToComments() async {
        var requests = 0
        let model = CommentsViewModel(oid: 1, type: 1, fetchComments: { _, _, page, _ in
            requests += 1
            return CommentPage(page: .init(num: page, size: 20, count: 0), replies: [])
        })
        for _ in 0..<10 { await model.loadInitial() }
        XCTAssertEqual(requests, 1)
        XCTAssertFalse(model.hasMore)
        XCTAssertFalse(model.isLoading)
    }

    func testSubmissionBeforeOpeningCommentsDoesNotHideServerComments() async throws {
        let submitted = try comment(1), existing = try comment(2)
        var requests = 0
        let model = CommentsViewModel(oid: 1, type: 1, fetchComments: { _, _, page, _ in
            requests += 1
            return CommentPage(page: .init(num: page, size: 20, count: 2), replies: [submitted, existing])
        })
        model.acceptSubmission(submitted, root: nil)
        await model.loadInitial()
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(model.comments.map(\.id), [1, 2])
    }

    func testCancelledInitialCommentsCanLoadOnNextAppearance() async {
        var requests = 0
        let model = CommentsViewModel(oid: 1, type: 1, fetchComments: { _, _, page, _ in
            requests += 1
            if requests == 1 { throw CancellationError() }
            return CommentPage(page: .init(num: page, size: 20, count: 0), replies: [])
        })
        await model.loadInitial()
        await model.loadInitial()
        await model.loadInitial()
        XCTAssertEqual(requests, 2)
        XCTAssertNil(model.errorMessage)
    }

    func testCommentMessageLayoutCost() throws {
        let message = String(repeating: "中文 English 👨‍👩‍👧‍👦 混合正文 02:35 [表情] ", count: 40)
        let data = try JSONSerialization.data(withJSONObject: [
            "rpid": 88, "ctime": 1, "like": 0, "rcount": 0,
            "member": ["uname": "测试", "avatar": ""],
            "content": ["message": message, "emote": ["[表情]": ["url": "https://example.invalid/layout.png", "meta": ["size": 1]]]]
        ])
        let comment = try JSONDecoder().decode(Comment.self, from: data)
        let bitmap = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).image { context in
            UIColor.systemPink.setFill(); context.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
        }
        emoteStore.insertOriginalForTesting(bitmap, for: try XCTUnwrap(URL(string: "https://example.invalid/layout.png")))
        for size in [DynamicTypeSize.large, .accessibility3] {
            var durations: [Double] = []
            for iteration in 0..<45 {
                let start = CACurrentMediaTime()
                let renderer = ImageRenderer(content: ExpandableCommentMessage(comment: comment, isExpanded: false) {}
                    .frame(width: 316).environment(\.dynamicTypeSize, size).environment(\.commentEmoteStore, emoteStore))
                renderer.scale = 3
                XCTAssertGreaterThan(try XCTUnwrap(renderer.cgImage).height, 0)
                if iteration >= 5 { durations.append((CACurrentMediaTime() - start) * 1000) }
            }
            durations.sort()
            print("COMMENT_LAYOUT size=\(size) samples=\(durations.count) median_ms=\(durations[durations.count / 2]) p95_ms=\(durations[Int(Double(durations.count - 1) * 0.95)])")
        }
    }

    func testCommentOverflowForegroundLayouts() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: AnyView(Color.clear))
        host.safeAreaRegions = []
        window.rootViewController = host
        window.frame = scene.coordinateSpace.bounds
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        for (name, message, width, size, style) in [
            ("short", "简短评论", CGFloat(316), DynamicTypeSize.large, UIUserInterfaceStyle.light),
            ("six-lines", (1...6).map { "第\($0)行" }.joined(separator: "\n"), 316, .large, .light),
            ("long", String(repeating: "中文 English 👨‍👩‍👧‍👦 02:35，完整评论内容。", count: 20), 316, .large, .light),
            ("large-dark", String(repeating: "中文 English 👨‍👩‍👧‍👦 02:35，完整评论内容。", count: 20), 260, .accessibility3, .dark)
        ] {
            let data = try JSONSerialization.data(withJSONObject: [
                "rpid": 99, "ctime": 1, "like": 0, "rcount": 0,
                "member": ["uname": "测试", "avatar": ""], "content": ["message": message]
            ])
            let comment = try JSONDecoder().decode(Comment.self, from: data)
            window.overrideUserInterfaceStyle = style
            host.rootView = AnyView(ExpandableCommentMessage(comment: comment, isExpanded: false) {}.id(name)
                .environment(\.dynamicTypeSize, size).environment(\.commentEmoteStore, emoteStore)
                .environment(\.commentTimeJump, EnvironmentAction { _ in })
                .frame(width: width, alignment: .leading).padding(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color(uiColor: .systemBackground)))
            try await Task.sleep(for: .milliseconds(250))
            window.layoutIfNeeded()
            XCTAssertTrue(host.view.window === window)
            let attachment = XCTAttachment(image: UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            })
            attachment.name = "comment-overflow-\(name)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    private func comment(_ id: Int, message: String = "正文") throws -> Comment {
        let data = try JSONSerialization.data(withJSONObject: [
            "rpid": id, "ctime": 1, "like": 0, "rcount": 2, "member": ["uname": "测试", "avatar": ""],
            "content": ["message": message]
        ])
        return try JSONDecoder().decode(Comment.self, from: data)
    }
}
