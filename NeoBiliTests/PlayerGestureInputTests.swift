import SwiftUI
import UIKit
import XCTest
@testable import NeoBiliDomain
@testable import NeoBili

@MainActor
final class PlayerGestureInputTests: XCTestCase {
    func testSingleTapHasAnExplicitShortDeadline() {
        let tap = PlayerTapGestureRecognizer()
        var calls: [Bool] = []
        tap.onRecognized = { calls.append($0) }
        tap.began(at: .zero, time: 1)
        tap.ended(at: .zero, time: 1.05)
        tap.expire(at: 1.22)
        XCTAssertTrue(calls.isEmpty)
        tap.expire(at: 1.231)
        XCTAssertEqual(calls, [false], "Single tap fires within 180 ms of release")
        tap.expire(at: 2)
        XCTAssertEqual(calls.count, 1)
    }

    func testDoubleTapFiresOnSecondDownAndSuppressesPendingSingleTap() {
        let tap = PlayerTapGestureRecognizer()
        var calls: [Bool] = []
        tap.onRecognized = { calls.append($0) }
        tap.began(at: .zero, time: 1)
        tap.ended(at: .zero, time: 1.04)
        tap.began(at: CGPoint(x: 4, y: 3), time: 1.14)
        XCTAssertEqual(calls, [true], "Do not wait for the second finger-up")
        tap.ended(at: .zero, time: 1.19)
        tap.expire(at: 2)
        XCTAssertEqual(calls, [true], "Double tap must never also toggle controls")
    }

    func testDraggingHoldingAndCancellationDoNotProduceLateTaps() {
        for action in 0..<3 {
            let tap = PlayerTapGestureRecognizer()
            var calls: [Bool] = []
            tap.onRecognized = { calls.append($0) }
            tap.began(at: .zero, time: 1)
            switch action {
            case 0:
                tap.moved(to: CGPoint(x: 40, y: 0))
                tap.ended(at: CGPoint(x: 40, y: 0), time: 1.1)
            case 1:
                tap.ended(at: .zero, time: 1.4)
            default:
                tap.ended(at: .zero, time: 1.04)
                tap.cancelPendingTap()
            }
            tap.expire(at: 2)
            XCTAssertTrue(calls.isEmpty, "Cancelled, moved or held touches must not reveal controls")
        }
        XCTAssertEqual(PlayerGestureInputView().hold.minimumPressDuration, 0.3)
    }

    func testVerticalOnlyInputLeavesHorizontalPansUnclaimed() {
        let input = PlayerGestureInputView()
        let horizontal = CGPoint(x: 200, y: 20)
        let vertical = CGPoint(x: 20, y: -200)
        XCTAssertTrue(input.canBeginPan(velocity: horizontal, translation: .zero))

        input.allowsHorizontalPan = false
        XCTAssertFalse(input.canBeginPan(velocity: horizontal, translation: vertical))
        XCTAssertTrue(input.canBeginPan(velocity: vertical, translation: .zero))
        XCTAssertTrue(input.canBeginPan(velocity: .zero, translation: vertical))
        XCTAssertFalse(input.canBeginPan(velocity: .zero, translation: horizontal))
    }

    func testLiveGestureDisablesSeekAndHoldButStillRecognizesDoubleTap() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        var singleTaps = 0
        var doubleTaps = 0
        let host = UIHostingController(rootView: PlayerVerticalGestureLayer(
            isFullScreen: false, canSeek: false, canLongPress: false,
            onDoubleTap: { doubleTaps += 1 }, onTap: { singleTaps += 1 }, onToggleFullScreen: {}
        ))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        try await Task.sleep(for: .milliseconds(100))
        let input = try XCTUnwrap(findInput(in: host.view))
        XCTAssertFalse(input.hold.isEnabled)
        XCTAssertFalse(input.allowsHorizontalPan)

        input.tap.began(at: .zero, time: 1)
        input.tap.ended(at: .zero, time: 1.04)
        input.tap.began(at: .zero, time: 1.14)
        input.tap.expire(at: 2)
        XCTAssertEqual(doubleTaps, 1)
        XCTAssertEqual(singleTaps, 0)
    }

#if NEOBILI_REGRESSION
    func testPlaybackClockWarmsStoryboardWithoutReconfiguringGestures() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let initialNeighbor = expectation(description: "Warm the sheet next to the starting position")
        let nextNeighbor = expectation(description: "Warm another sheet after crossing a sheet boundary")
        let urls = ["https://example.invalid/first", "https://example.invalid/second", "https://example.invalid/third"]
        let store = VideoStoryboardStore(imageLoader: { url in
            if url.absoluteString == urls[1] { initialNeighbor.fulfill() }
            if url.absoluteString == urls[2] { nextNeighbor.fulfill() }
            return UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { _ in }
        })
        store.storyboard = VideoStoryboard(imgXLen: 1, imgYLen: 1, imgXSize: 2, imgYSize: 2,
                                          image: urls, index: [0, 1, 20, 40])
        let clock = GesturePlaybackClock()
        var changes: [Double] = []
        var ending: Double?
        let host = UIHostingController(rootView: PlayerProgressGestureLayer(
            progressSource: PlayerProgressSource(previewStore: store) {
                .init(position: clock.position, duration: 120, buffered: 0)
            }, isFullScreen: false, onTap: {}, onToggleFullScreen: {},
            onSeekChanged: { changes.append($0) }, onSeekEnded: { ending = $0 }, onSeekCancelled: {}
        ))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }

        await fulfillment(of: [initialNeighbor], timeout: 3)
        let input = try XCTUnwrap(findInput(in: host.view))
        let initialUpdates = input.configurationUpdateCount
        XCTAssertGreaterThan(initialUpdates, 0)
        clock.position = 30
        await fulfillment(of: [nextNeighbor], timeout: 3)
        XCTAssertEqual(input.configurationUpdateCount, initialUpdates)

        let center = CGPoint(x: input.bounds.midX, y: input.bounds.midY)
        input.onDrag(PlayerGestureDrag(translation: CGSize(width: 20, height: 0),
                                       location: center, startLocation: center), false)
        XCTAssertEqual(changes, [30], "The seek starts at the latest playback position")
        clock.position = 90
        input.onDrag(PlayerGestureDrag(translation: CGSize(width: 20 + input.bounds.width / 10, height: 0),
                                       location: center, startLocation: center), true)
        XCTAssertEqual(try XCTUnwrap(ending), 39, accuracy: 0.001, "The seek origin stays fixed during the gesture")
    }

    func testOnlyVisibleGestureFeedbackReadsPlayerGeometry() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        var reads = 0
        PlayerVerticalGestureLayer.onFeedbackGeometryRead = { reads += 1 }
        defer { PlayerVerticalGestureLayer.onFeedbackGeometryRead = nil }
        let host = UIHostingController(rootView: PlayerVerticalGestureLayer(
            isFullScreen: false, seekProgress: { (12, 60) }, canLongPress: true,
            onTap: {}, onToggleFullScreen: {}
        ))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        host.view.layoutIfNeeded()
        let input = try XCTUnwrap(findInput(in: host.view))
        XCTAssertEqual(reads, 0)
        let center = CGPoint(x: input.bounds.midX, y: input.bounds.midY)
        input.onDrag(PlayerGestureDrag(translation: CGSize(width: 0, height: -25),
                                       location: center, startLocation: center), false)
        host.view.layoutIfNeeded()
        XCTAssertEqual(reads, 0, "The central fullscreen gesture has no HUD")
        input.onCancel()
        let measured = expectation(description: "Long press lays out its double-speed HUD")
        PlayerVerticalGestureLayer.onFeedbackGeometryRead = {
            if reads == 0 { measured.fulfill() }
            reads += 1
        }
        input.onLongPressChanged(true)
        await fulfillment(of: [measured], timeout: 2)
        XCTAssertGreaterThan(reads, 0)
        input.onLongPressChanged(false)
    }
#endif

    func testTransparentInputFillsThePlayerAndDismantlingCancelsInteraction() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        var cancellations = 0
        let host = UIHostingController(rootView: PlayerGestureInput(
            canLongPress: true, onTap: {}, onDoubleTap: {}, onLongPressChanged: { _ in },
            onDrag: { _, _ in }, onCancel: { cancellations += 1 }
        ).frame(width: 320, height: 180))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        try await Task.sleep(for: .milliseconds(100))
        window.layoutIfNeeded()
        let input = try XCTUnwrap(findInput(in: host.view))
        XCTAssertEqual(input.bounds.width, 320, accuracy: 1)
        XCTAssertEqual(input.bounds.height, 180, accuracy: 1)
        for point in [CGPoint(x: 10, y: 10), CGPoint(x: 160, y: 90), CGPoint(x: 310, y: 170)] {
            XCTAssertTrue(window.hitTest(input.convert(point, to: window), with: nil) === input)
        }
        XCTAssertTrue(input.hold.isEnabled)
        PlayerGestureInput.dismantleUIView(input, coordinator: ())
        XCTAssertEqual(cancellations, 0, "Dismantling must not write SwiftUI state during graph teardown")
        for _ in 0..<100 where cancellations == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(cancellations, 1)
    }

    private func findInput(in view: UIView) -> PlayerGestureInputView? {
        if let input = view as? PlayerGestureInputView { return input }
        return view.subviews.lazy.compactMap { self.findInput(in: $0) }.first
    }
}

#if NEOBILI_REGRESSION
@MainActor @Observable
private final class GesturePlaybackClock {
    var position = 10.0
}
#endif
