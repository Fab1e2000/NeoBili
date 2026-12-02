@testable import NeoBiliData
@testable import NeoBiliDomain
import SwiftUI
import UIKit
import XCTest
@testable import NeoBili

@MainActor
final class DanmakuRegressionTests: XCTestCase {
    func testAppearanceFiltersOnlyFixedDanmakuAndUpdatesOpacityAndSize() throws {
        for top in [false, true] {
            for bottom in [false, true] {
                let engine = DanmakuEngine(frame: CGRect(x: 0, y: 0, width: 400, height: 240))
                engine.area = 1
                engine.applyAppearance(fontSize: 21, opacity: 0.4, blockTop: top, blockBottom: bottom)
                engine.prepare(items: [DanmakuItem(time: 0, text: "顶部", mode: 5, color: 0xFFFFFF),
                                       DanmakuItem(time: 0, text: "底部", mode: 4, color: 0xFFFFFF),
                                       DanmakuItem(time: 0, text: "滚动", mode: 1, color: 0xFFFFFF)])
                engine.update(currentTime: 0)
                XCTAssertEqual(engine.layer.sublayers?.count, 3 - (top ? 1 : 0) - (bottom ? 1 : 0))
                XCTAssertEqual(engine.fontSize, 21)
                XCTAssertEqual(engine.alpha, 0.4, accuracy: 0.001)
                engine.clear(keepTimelineAt: 0)
            }
        }
    }

    func testSuppressedPlaybackSkipsHiddenTimelineAndClearsStaleLayers() {
        let engine = DanmakuEngine(frame: CGRect(x: 0, y: 0, width: 400, height: 240))
        engine.prepare(items: [
            DanmakuItem(time: 0, text: "原画面", mode: 5, color: 0xFFFFFF),
            DanmakuItem(time: 10, text: "隐藏期间", mode: 5, color: 0xFFFFFF),
            DanmakuItem(time: 21, text: "恢复以后", mode: 5, color: 0xFFFFFF)
        ])
        engine.update(currentTime: 0)
        XCTAssertEqual(engine.layer.sublayers?.count, 1)
        engine.isSuppressed = true
        engine.update(currentTime: 20)
        engine.isSuppressed = false
        engine.update(currentTime: 20)
        XCTAssertTrue(engine.layer.sublayers?.isEmpty ?? true)
        engine.update(currentTime: 21)
        XCTAssertEqual(engine.layer.sublayers?.count, 1)
    }

    func testSeekWhileSuppressedDoesNotRestoreOldHiddenPosition() {
        let engine = DanmakuEngine(frame: CGRect(x: 0, y: 0, width: 400, height: 240))
        engine.prepare(items: [DanmakuItem(time: 5, text: "回退后", mode: 5, color: 0xFFFFFF)])
        engine.isSuppressed = true
        engine.update(currentTime: 100)
        engine.seek(to: 5)
        engine.isSuppressed = false
        engine.update(currentTime: 5)
        XCTAssertEqual(engine.layer.sublayers?.count, 1)
    }

    func testAppearanceChangeWhileSuppressedKeepsLatestHiddenPosition() {
        let engine = DanmakuEngine(frame: CGRect(x: 0, y: 0, width: 400, height: 240))
        engine.prepare(items: [
            DanmakuItem(time: 10, text: "已错过", mode: 1, color: 0xFFFFFF),
            DanmakuItem(time: 21, text: "新弹幕", mode: 1, color: 0xFFFFFF)
        ])
        engine.isSuppressed = true
        engine.update(currentTime: 20)
        engine.applyAppearance(fontSize: 21, opacity: 0.8, blockTop: true, blockBottom: false)
        engine.isSuppressed = false
        engine.update(currentTime: 20)
        XCTAssertTrue(engine.layer.sublayers?.isEmpty ?? true)
        engine.update(currentTime: 21)
        XCTAssertEqual(engine.layer.sublayers?.count, 1)
        // An explicit seek still overrides the hidden position after an appearance rebuild.
        engine.isSuppressed = true
        engine.update(currentTime: 100)
        engine.applyAppearance(fontSize: 18, opacity: 1, blockTop: false, blockBottom: false)
        engine.seek(to: 10)
        engine.isSuppressed = false
        engine.update(currentTime: 10)
        XCTAssertEqual(engine.layer.sublayers?.count, 1)
    }

    func testSeekingKeepsEveryCommentAtTheExactBoundary() {
        let engine = DanmakuEngine(frame: CGRect(x: 0, y: 0, width: 400, height: 240))
        engine.prepare(items: [
            DanmakuItem(time: 0, text: "以前", mode: 5, color: 0xFFFFFF),
            DanmakuItem(time: 10, text: "边界一", mode: 5, color: 0xFFFFFF),
            DanmakuItem(time: 10, text: "边界二", mode: 5, color: 0xFFFFFF),
            DanmakuItem(time: 20, text: "以后", mode: 5, color: 0xFFFFFF)
        ])
        engine.seek(to: 10)
        engine.update(currentTime: 10)
        XCTAssertEqual(engine.layer.sublayers?.count, 2)
        engine.seek(to: 100)
        engine.update(currentTime: 100)
        XCTAssertTrue(engine.layer.sublayers?.isEmpty ?? true)
    }

    func testVideoColorFieldKeepsItsPositionWhenFontSizeIsMissing() {
        let items = DanmakuLoader.parse(Data("<i><d p=\"1,1,,16711680,0,0,u,1\">红色</d></i>".utf8))
        XCTAssertEqual(items.first?.color, 0xFF0000)
    }

    func testParserSortsTimelineAndPreservesOrderOfEqualTimestamps() throws {
        let xml = Data("""
        <i>
          <d p="10,5">第一条</d><d p="nan,5">无效时间</d><d p="2,5">更早</d>
          <d p="inf,5">正无穷</d><d p="-inf,5">负无穷</d><d p="10,5">第二条</d>
        </i>
        """.utf8)
        for items in [DanmakuLoader.parse(xml), try DanmakuLoader.parseValidated(xml)] {
            XCTAssertEqual(items.map(\.time), [2, 10, 10])
            XCTAssertEqual(items.map(\.text), ["更早", "第一条", "第二条"])

            let engine = DanmakuEngine(frame: CGRect(x: 0, y: 0, width: 400, height: 240))
            engine.isResourceConstrained = { false }
            engine.prepare(orderedItems: items, at: 0)
            engine.update(currentTime: 2)
            XCTAssertEqual(engine.layer.sublayers?.count, 1)
            engine.update(currentTime: 10)
            XCTAssertEqual(engine.layer.sublayers?.count, 3)
        }
    }

    func testPrepareStillAcceptsUnsortedItems() {
        let engine = DanmakuEngine(frame: CGRect(x: 0, y: 0, width: 400, height: 240))
        engine.prepare(items: [
            DanmakuItem(time: 10, text: "稍后", mode: 5, color: 0xFFFFFF),
            DanmakuItem(time: 1, text: "先展示", mode: 5, color: 0xFFFFFF)
        ])
        engine.update(currentTime: 1)
        XCTAssertEqual(engine.layer.sublayers?.count, 1)
        engine.update(currentTime: 10)
        XCTAssertEqual(engine.layer.sublayers?.count, 2)
    }

    func testControllerReattachesOrderedTimelineAtCurrentPosition() async {
        let items = [
            DanmakuItem(time: 90, text: "future", mode: 5, color: 0xFFFFFF),
            DanmakuItem(time: 5, text: "first", mode: 5, color: 0xFFFFFF),
            DanmakuItem(time: 12, text: "second", mode: 5, color: 0xFFFFFF)
        ]
        let controller = DanmakuController(bvid: "local", cid: 1, loader: { _ in items })
        let first = DanmakuEngine(frame: CGRect(x: 0, y: 0, width: 400, height: 240))
        controller.attach(first)
        controller.update(currentTime: 5)
        controller.load()
        await waitForPendingRequest { controller.state == .ready }
        controller.update(currentTime: 5)
        XCTAssertEqual(first.layer.sublayers?.count, 1)
        controller.detach(first)

        controller.update(currentTime: 12)
        let second = DanmakuEngine(frame: first.frame)
        controller.attach(second)
        controller.update(currentTime: 12)
        XCTAssertEqual(second.layer.sublayers?.count, 1, "Reattach seeks past previously played items")
        controller.shutdown()
    }

    func testLiveStandardHeaderColorDoesNotRequireExtraJSON() throws {
        let model = LiveDanmakuModel()
        let data = try JSONSerialization.data(withJSONObject: [
            "cmd": "DANMU_MSG", "info": [[0, 1, 25, 0xFF0000], "红色", [123, "观众"]]
        ])
        model.handleFrame(LivePacketCodec.packet(op: 5, protover: 0, seq: 1, body: data))
        model.flushMessages()
        XCTAssertEqual(model.messages.last?.color, 0xFF0000)
    }

    func testColorSwitchChangesRenderedPixelsWithoutChangingSourceColor() throws {
        for enabled in [true, false] {
            let engine = DanmakuEngine(frame: CGRect(x: 0, y: 0, width: 400, height: 100))
            engine.mode = .live
            engine.coloredEnabled = enabled
            engine.enqueue(text: "彩色测试", color: 0xFF0000)
            let layer = try XCTUnwrap(engine.layer.sublayers?.first)
            let image = try XCTUnwrap(layer.contents) as! CGImage
            var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
            bytes.withUnsafeMutableBytes { buffer in
                let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                    bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
            let redPixels = stride(from: 0, to: bytes.count, by: 4).filter {
                bytes[$0] > 180 && bytes[$0 + 1] < 40 && bytes[$0 + 2] < 40
            }.count
            if enabled { XCTAssertGreaterThan(redPixels, 20) }
            else { XCTAssertEqual(redPixels, 0) }
        }
    }

    func testLivePanelFollowsBurstsAfterMessagesAreTrimmed() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let model = LiveDanmakuModel()
        window.rootViewController = UIHostingController(rootView: LiveDanmakuPanel(model: model).frame(height: 280))
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        func scroll(in view: UIView) -> UIScrollView? {
            if let view = view as? UIScrollView { return view }
            return view.subviews.compactMap { scroll(in: $0) }.first
        }
        for batch in 0..<4 {
            for index in 0..<90 {
                let body = try JSONSerialization.data(withJSONObject: ["cmd": "DANMU_MSG", "info": [[], "弹幕 \(batch)-\(index)", [123, "观众"]]])
                model.handleFrame(LivePacketCodec.packet(op: 5, protover: 0, seq: 1, body: body))
            }
            try await Task.sleep(for: .milliseconds(500))
            window.layoutIfNeeded()
            let list = try XCTUnwrap(scroll(in: window))
            let gap = list.contentSize.height - list.contentOffset.y - list.bounds.height + list.adjustedContentInset.bottom
            XCTAssertLessThanOrEqual(gap, 5, "新消息和列表裁剪之后必须仍在底部")
        }
    }

    func testOutlineDoesNotDarkenOpaqueGlyphInteriors() throws {
        let engine = DanmakuEngine(frame: CGRect(x: 0, y: 0, width: 400, height: 100))
        engine.mode = .live
        let text = "字体笔画内部完整 ABC"
        engine.enqueue(text: text, color: 0xFFFFFF)
        let layer = try XCTUnwrap(engine.layer.sublayers?.first)
        let actual = try XCTUnwrap(layer.contents) as! CGImage
        let format = UIGraphicsImageRendererFormat()
        format.scale = layer.contentsScale
        let reference = UIGraphicsImageRenderer(size: layer.bounds.size, format: format).image { _ in
            (text as NSString).draw(at: CGPoint(x: 2, y: 2), withAttributes: [
                .font: UIFont.systemFont(ofSize: 15, weight: .medium), .foregroundColor: UIColor.white
            ])
        }
        func pixels(_ image: CGImage) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
            bytes.withUnsafeMutableBytes { buffer in
                let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                    bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
            return bytes
        }
        let expected = pixels(try XCTUnwrap(reference.cgImage)), rendered = pixels(actual)
        var interiors = 0
        for index in stride(from: 0, to: expected.count, by: 4) where expected[index + 3] >= 250 {
            interiors += 1
            XCTAssertGreaterThanOrEqual(rendered[index], 245, "描边不能侵蚀不透明的字形内部")
        }
        XCTAssertGreaterThan(interiors, 100)
        let attachment = XCTAttachment(image: UIImage(cgImage: actual, scale: layer.contentsScale, orientation: .up))
        attachment.name = "danmaku-solid-fill"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testEarlierCommentKeepsMovingWhenTrackIsReused() throws {
        let engine = DanmakuEngine(frame: CGRect(x: 0, y: 0, width: 400, height: 24))
        engine.mode = .live
        engine.enqueue(text: "第一条弹幕", color: 0xFFFFFF)
        let first = try XCTUnwrap(engine.layer.sublayers?.first)
        engine.advance(by: 2)
        engine.enqueue(text: "第二条弹幕", color: 0xFFFFFF)
        XCTAssertEqual(engine.layer.sublayers?.count, 2)
        let previousX = first.position.x
        engine.advance(by: 1)
        XCTAssertLessThan(first.position.x, previousX)
        XCTAssertNil(first.animationKeys())
        XCTAssertEqual(first.contentsScale, min(2, engine.traitCollection.displayScale))
        engine.advance(by: 10)
        XCTAssertTrue(engine.layer.sublayers?.isEmpty ?? true)
    }

    func testCompactionPreservesSurvivorIdentityAndAllowsLaneReuse() throws {
        let engine = DanmakuEngine(frame: CGRect(x: 0, y: 0, width: 400, height: 24))
        engine.mode = .live
        var now = 0.0
        engine.renderingTime = { now }
        engine.isResourceConstrained = { false }
        func advance(by interval: TimeInterval) {
            now += interval
            engine.advance(by: interval)
        }
        engine.enqueue(text: "同宽一", color: 0xFFFFFF)
        let first = try XCTUnwrap(engine.layer.sublayers?.first)
        advance(by: 2)
        engine.enqueue(text: "同宽二", color: 0xFFFFFF)
        let second = try XCTUnwrap(engine.layer.sublayers?.last)
        advance(by: 2)
        engine.enqueue(text: "同宽三", color: 0xFFFFFF)
        let third = try XCTUnwrap(engine.layer.sublayers?.last)
        XCTAssertEqual(engine.layer.sublayers?.count, 3)
        // Two expire in one tick; the third must keep its layer and keep moving.
        advance(by: 5.1)
        XCTAssertNil(first.superlayer)
        XCTAssertNil(second.superlayer)
        XCTAssertTrue(third.superlayer === engine.layer)
        let x = third.position.x
        engine.enqueue(text: "同宽四", color: 0xFFFFFF)
        XCTAssertEqual(engine.layer.sublayers?.count, 2)
        advance(by: 0.1)
        XCTAssertLessThan(third.position.x, x)
        advance(by: 10)
        XCTAssertTrue(engine.layer.sublayers?.isEmpty ?? true)
        engine.enqueue(text: "清空后复用", color: 0xFFFFFF)
        XCTAssertEqual(engine.layer.sublayers?.count, 1)
    }

#if NEOBILI_REGRESSION
    func testBackgroundStopsTicksAndDropsRasterizationUntilForeground() {
        let frame = CGRect(x: 0, y: 0, width: 400, height: 240)
        let window = UIWindow(frame: frame)
        let engine = DanmakuEngine(frame: frame)
        window.addSubview(engine)
        defer { engine.removeFromSuperview() }
        let notifications = NotificationCenter.default
        func present(_ text: String) {
            engine.presentImmediately(.init(time: 0, text: text, mode: 5, color: 0xFFFFFF))
        }
        present("正在展示")
        XCTAssertTrue(engine.isTicking)
        notifications.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        defer { notifications.post(name: UIApplication.willEnterForegroundNotification, object: nil) }
        XCTAssertFalse(engine.isTicking)
        let bitmapRequests = engine.bitmapRequestCount
        present("后台消息")
        engine.advance(by: 10)
        XCTAssertEqual(engine.bitmapRequestCount, bitmapRequests)
        XCTAssertEqual(engine.layer.sublayers?.count, 1)

        engine.setTimelinePaused(true)
        notifications.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        XCTAssertFalse(engine.isTicking)
        engine.setTimelinePaused(false)
        XCTAssertTrue(engine.isTicking)
    }

    func testBurstBoundsRasterizationAndRecoversWithoutDelayingTimeline() {
        let engine = DanmakuEngine(frame: CGRect(x: 0, y: 0, width: 400, height: 2_400))
        var now = 0.0
        engine.renderingTime = { now }
        engine.isResourceConstrained = { false }
        engine.prepare(items: (0..<100).map {
            DanmakuItem(time: 0, text: "密集弹幕 \($0)", mode: 5, color: 0xFFFFFF)
        } + [DanmakuItem(time: 1, text: "下一秒", mode: 5, color: 0xFFFFFF)])
        engine.update(currentTime: 0)
        XCTAssertEqual(engine.rasterizationCount, 4)
        XCTAssertEqual(engine.layer.sublayers?.count, 4)
        now = 1
        engine.update(currentTime: 1)
        XCTAssertEqual(engine.rasterizationCount, 5)
        XCTAssertEqual(engine.layer.sublayers?.count, 5, "过载消息丢弃，不排队延迟补发")
    }

    func testConstrainedBudgetAllowsCachedBitmapsAndRecovers() {
        let engine = DanmakuEngine(frame: CGRect(x: 0, y: 0, width: 400, height: 2_400))
        var now = 0.0
        var constrained = true
        engine.renderingTime = { now }
        engine.isResourceConstrained = { constrained }
        func show(_ text: String) {
            engine.presentImmediately(DanmakuItem(time: 0, text: text, mode: 5, color: 0xFFFFFF))
        }
        show("一"); show("二"); show("三")
        XCTAssertEqual(engine.rasterizationCount, 2)
        show("一")
        XCTAssertEqual(engine.layer.sublayers?.count, 3, "缓存命中不消耗新的光栅化预算")
        for _ in 0..<100 { show("一") }
        XCTAssertEqual(engine.layer.sublayers?.count, 30, "高热或低电量限制活动图层")
        engine.clear(keepTimelineAt: 0)
        now = 1
        constrained = false
        for i in 0..<4 { show("恢复 \(i)") }
        XCTAssertEqual(engine.rasterizationCount, 6)
        XCTAssertEqual(engine.layer.sublayers?.count, 4)
    }

    func testCatchUpCollisionIsRejectedBeforeRasterization() {
        let engine = DanmakuEngine(frame: CGRect(x: 0, y: 0, width: 400, height: 24))
        engine.mode = .live
        engine.isResourceConstrained = { false }
        engine.enqueue(text: "短", color: 0xFFFFFF)
        engine.advance(by: 2)
        engine.enqueue(text: String(repeating: "很长的弹幕", count: 20), color: 0xFFFFFF)
        XCTAssertEqual(engine.layer.sublayers?.count, 1)
        XCTAssertEqual(engine.rasterizationCount, 1)
    }

    func testScrollingPlacementContinuesPastCatchUpAndBlockedLanes() throws {
        let engine = DanmakuEngine(frame: CGRect(x: 0, y: 0, width: 400, height: 144))
        engine.mode = .live
        engine.renderingTime = { 0 }
        engine.isResourceConstrained = { false }
        engine.enqueue(text: "短", color: 0xFFFFFF)
        engine.enqueue(text: String(repeating: "入口尚未让出", count: 4), color: 0xFFFFFF)
        engine.advance(by: 2)
        let occupied = try XCTUnwrap(engine.layer.sublayers)
        XCTAssertEqual(occupied.map(\.position.y), [12, 36])
        XCTAssertLessThanOrEqual(try XCTUnwrap(occupied.first).frame.maxX, 400)
        XCTAssertGreaterThan(try XCTUnwrap(occupied.dropFirst().first).frame.maxX, 400)

        engine.enqueue(text: String(repeating: "很长的弹幕", count: 20), color: 0xFFFFFF)
        XCTAssertEqual(engine.layer.sublayers?.map(\.position.y), [12, 36, 60])
        XCTAssertEqual(engine.rasterizationCount, 3)
    }

    func testSaturatedBurstSkipsBitmapWorkAndReopensAfterExpiry() {
        for mode in [1, 4, 5] {
            let engine = DanmakuEngine(frame: CGRect(x: 0, y: 0, width: 400, height: 24))
            // Each unique string is a cache miss. Previously all 200 requests
            // reached text measurement / rasterization before lane rejection.
            for index in 0..<200 {
                engine.presentImmediately(DanmakuItem(time: 0, text: "唯一弹幕 \(index)", mode: mode, color: 0xFFFFFF))
            }
            XCTAssertEqual(engine.layer.sublayers?.count, 1)
            XCTAssertEqual(engine.bitmapRequestCount, 1)
            engine.advance(by: 8)
            engine.presentImmediately(DanmakuItem(time: 0, text: "恢复", mode: mode, color: 0xFFFFFF))
            XCTAssertEqual(engine.layer.sublayers?.count, 1)
            XCTAssertEqual(engine.bitmapRequestCount, 2)
        }
    }

    func testSaturatedTimelineSkipsDueItemsWithoutBlockingOtherTracksOrReplay() {
        let engine = DanmakuEngine(frame: CGRect(x: 0, y: 0, width: 400, height: 24))
        engine.renderingTime = { 0 }
        engine.isResourceConstrained = { false }
        let scrolling = (0..<1_000).map { DanmakuItem(time: 10, text: "滚动 \($0)", mode: 1, color: 0xFFFFFF) }
        let fixed = [DanmakuItem(time: 10, text: "顶部", mode: 5, color: 0xFFFFFF),
                     DanmakuItem(time: 10, text: "底部", mode: 4, color: 0xFFFFFF)]
        let saturated = (0..<4_000).map { DanmakuItem(time: 10, text: "过载", mode: $0.isMultiple(of: 2) ? 1 : 5, color: 0xFFFFFF) }
        let later = DanmakuItem(time: 11, text: "下一秒", mode: 1, color: 0xFFFFFF)
        engine.prepare(items: scrolling + fixed + saturated + [later])

        engine.update(currentTime: 10)
        XCTAssertEqual(engine.timelineAdmissionCount, 4, "两类轨道各尝试一次成功和一次满载")
        XCTAssertEqual(engine.bitmapRequestCount, 2)
        XCTAssertEqual(engine.layer.sublayers?.count, 2)
        engine.advance(by: 8)
        engine.update(currentTime: 10)
        XCTAssertEqual(engine.timelineAdmissionCount, 4, "相同时间内已丢弃的弹幕不补发")
        XCTAssertTrue(engine.layer.sublayers?.isEmpty ?? true)
        engine.update(currentTime: 11)
        XCTAssertEqual(engine.timelineAdmissionCount, 5)
        XCTAssertEqual(engine.layer.sublayers?.count, 1)

        engine.presentImmediately(DanmakuItem(time: 11, text: "第四张位图", mode: 5, color: 0xFFFFFF))
        XCTAssertEqual(engine.rasterizationCount, 4)
        engine.seek(to: 10)
        engine.update(currentTime: 10)
        XCTAssertEqual(engine.timelineAdmissionCount, 9)
        XCTAssertEqual(engine.layer.sublayers?.count, 2, "seek 保留等时戳，缓存命中无需剩余位图预算")
        XCTAssertEqual(engine.rasterizationCount, 4)
    }

    func testTimelineSkipsRemainingAdmissionAtHardLayerLimit() {
        let engine = DanmakuEngine(frame: CGRect(x: 0, y: 0, width: 400, height: 2_400))
        engine.renderingTime = { 0 }
        engine.isResourceConstrained = { false }
        let fixed = DanmakuItem(time: 1, text: "复用位图", mode: 5, color: 0xFFFFFF)
        engine.prepare(items: Array(repeating: fixed, count: 1_000))

        engine.update(currentTime: 1)
        XCTAssertEqual(engine.timelineAdmissionCount, 91)
        XCTAssertEqual(engine.layer.sublayers?.count, 90)
        XCTAssertEqual(engine.rasterizationCount, 1)
    }

    func testTimelineSkipsRemainingAdmissionAtConstrainedLayerLimit() {
        let engine = DanmakuEngine(frame: CGRect(x: 0, y: 0, width: 400, height: 2_400))
        var constrained = true
        engine.renderingTime = { 0 }
        engine.isResourceConstrained = { constrained }
        let fixed = DanmakuItem(time: 1, text: "复用位图", mode: 5, color: 0xFFFFFF)
        let later = DanmakuItem(time: 2, text: fixed.text, mode: 1, color: fixed.color)
        engine.prepare(items: Array(repeating: fixed, count: 1_000) + [later])

        engine.update(currentTime: 1)
        XCTAssertEqual(engine.timelineAdmissionCount, 31)
        XCTAssertEqual(engine.layer.sublayers?.count, 30)
        XCTAssertEqual(engine.rasterizationCount, 1)

        constrained = false
        engine.update(currentTime: 1)
        XCTAssertEqual(engine.timelineAdmissionCount, 31)
        engine.update(currentTime: 2)
        XCTAssertEqual(engine.timelineAdmissionCount, 32)
        XCTAssertEqual(engine.layer.sublayers?.count, 31)
        XCTAssertEqual(engine.rasterizationCount, 1)
    }
#endif

    func testPauseFreezesFixedCommentLifetime() throws {
        let engine = DanmakuEngine(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        engine.prepare(items: [DanmakuItem(time: 0, text: "固定弹幕", mode: 5, color: 0xFFFFFF)])
        engine.update(currentTime: 0)
        engine.advance(by: 1)
        engine.setTimelinePaused(true)
        engine.advance(by: 20)
        XCTAssertEqual(engine.layer.sublayers?.count, 1)
        engine.setTimelinePaused(false)
        engine.advance(by: 2)
        XCTAssertEqual(engine.layer.sublayers?.count, 1)
        engine.advance(by: 2)
        XCTAssertTrue(engine.layer.sublayers?.isEmpty ?? true)
    }

    func testServerHostAndLegacyMessageDecode() throws {
        let info = try JSONDecoder().decode(LiveDanmuInfoPayload.self, from: Data(#"{"token":"test","host_list":[{"host":"example.com","wss_port":443}]}"#.utf8))
        XCTAssertEqual(info.hosts.first?.wssPort, 443)
        let model = LiveDanmakuModel()
        let body = Data(#"{"cmd":"DANMU_MSG","info":[[0,1,25,16777215],"正常弹幕",[123,"观众",0]]}"#.utf8)
        model.handleFrame(LivePacketCodec.packet(op: 5, protover: 0, seq: 1, body: body))
        model.flushMessages()
        XCTAssertEqual(model.messages.first?.text, "正常弹幕")
        XCTAssertEqual(model.messages.first?.name, "观众")
    }

    func testConcatenatedMessagesAndMalformedHeaderTerminate() {
        let model = LiveDanmakuModel()
        let body = Data(#"{"cmd":"DANMU_MSG","info":[[],"消息",[123,"观众"]]}"#.utf8)
        let packet = LivePacketCodec.packet(op: 5, protover: 0, seq: 1, body: body)
        model.handleFrame(packet + packet)
        model.flushMessages()
        XCTAssertEqual(model.messages.count, 2)
        model.handleFrame(Data(repeating: 0, count: 16))
        XCTAssertTrue(LivePacketCodec.splitConcatenated(Data(repeating: 0, count: 16)).isEmpty)
    }

    func testAuthenticationFailureIsNotConnected() {
        let model = LiveDanmakuModel()
        model.handleFrame(LivePacketCodec.packet(op: 8, protover: 1, seq: 1, body: Data(#"{"code":-101}"#.utf8)))
        XCTAssertNotEqual(model.connection, .connected)
    }

    func testDynamicPortalLiveUsersCarryAvatarIdentity() throws {
        let payload = try JSONDecoder().decode(FollowedLiveUsersPayload.self, from: Data(#"{"live_users":{"items":[{"mid":"123","room_id":456,"uname":"主播","face":"https://example.com/avatar","title":"直播中"}]}}"#.utf8))
        let room = try XCTUnwrap(payload.live_users.items.first)
        XCTAssertEqual(room.uid, 123)
        XCTAssertEqual(room.roomID, 456)
        XCTAssertTrue(room.isLive)
    }
}

@MainActor
final class DanmakuNetworkSmokeTests: XCTestCase {
    func testLiveMessagesAndFollowingPortalOverNetwork() async throws {
        try XCTSkipUnless(!AppNetwork.isRegression && ProcessInfo.processInfo.environment["NEOBILI_NETWORK_SMOKE"] == "1", "显式联网验收")
        let account = AccountStore(monitorNetwork: false)
        await account.restoreSessionIfNeeded()
        if account.isLoggedIn {
            let portal = try await LiveAPI.followedUsers(client: .shared)
            XCTAssertTrue(portal.rooms.allSatisfy { $0.uid > 0 && $0.roomID > 0 })
            let evidence = XCTAttachment(string: "liveUsersWithIdentity=\(portal.rooms.count)")
            evidence.lifetime = .keepAlways
            add(evidence)
        }
        let recommended = try await LiveAPI.recommended(client: .shared, identity: .shared)
        let room = try XCTUnwrap(recommended.rooms.filter(\.isLive).max(by: { $0.online < $1.online }))
        let model = LiveDanmakuModel()
        model.start(roomID: room.roomID)
        defer { model.stop() }
        let deadline = Date().addingTimeInterval(45)
        while model.messages.isEmpty, Date() < deadline {
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTAssertEqual(model.connection, .connected)
        XCTAssertFalse(model.messages.isEmpty, "实际直播间应收到可显示的弹幕")
        let evidence = XCTAttachment(string: "roomID=\(room.roomID)\nconnected=\(model.connection == .connected)\nreceivedMessages=\(model.messages.count)")
        evidence.lifetime = .keepAlways
        add(evidence)
    }
}

@MainActor
private extension LiveDanmakuModel {
    func handleFrame(_ data: Data) {
        let stream = TestNetworking.stream()
        stream.start(roomID: 0) { [weak self] in self?.receive($0) }
        stream.handleFrame(data)
        stream.stop()
    }
}
