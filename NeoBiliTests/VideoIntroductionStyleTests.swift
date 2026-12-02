@testable import NeoBiliDomain
import SwiftUI
import UIKit
import XCTest
@testable import NeoBili

/// Window snapshots of the two introduction components, runnable on Simulator.
/// Avatars and actions use local fixtures; no playback or networking is involved.
@MainActor
final class VideoIntroductionStyleTests: XCTestCase {
    func testReusedIntroductionReflectsWidthAndChangedDescription() throws {
        let view = NativeVideoIntroductionCard.IntroductionView()
        let description = String(repeating: "这里是播放时可以展开阅读的简介。", count: 8)
        func configure(_ body: String, expanded: Bool, typeSize: DynamicTypeSize = .large) {
            view.configure(title: "简介标题", metadata: "播放 · 发布时间", description: body,
                           expanded: expanded, typeSize: typeSize)
        }

        configure(description, expanded: false)
        let collapsed = view.height(for: 360)
        XCTAssertFalse(view.subviews.contains { $0 is UITextView }, "A collapsed introduction does not create a text view")
        configure(description, expanded: true)
        let body = try XCTUnwrap(view.subviews.compactMap { $0 as? UITextView }.first)
        XCTAssertEqual(body.text, description)
        XCTAssertFalse(body.isHidden)
        XCTAssertTrue(body.isSelectable)
        let expanded = view.height(for: 360)
        XCTAssertGreaterThan(expanded, collapsed)
        XCTAssertGreaterThan(view.height(for: 180), expanded)
        XCTAssertEqual(view.height(for: 360), expanded)

        let selection = NSRange(location: 1, length: 3)
        body.selectedRange = selection
        configure(description, expanded: false)
        XCTAssertTrue(body.isHidden)
        configure(description, expanded: true)
        XCTAssertEqual(body.selectedRange, selection)

        let shortBody = "简短说明"
        configure(shortBody, expanded: false)
        XCTAssertEqual(view.height(for: 360), collapsed)
        configure(shortBody, expanded: true)
        XCTAssertTrue(view.subviews.compactMap { $0 as? UITextView }.first === body)
        XCTAssertEqual(body.text, shortBody)
        let shortExpanded = view.height(for: 360)
        XCTAssertGreaterThan(shortExpanded, collapsed)
        XCTAssertLessThan(shortExpanded, expanded)
        configure(shortBody, expanded: true, typeSize: .accessibility3)
        XCTAssertGreaterThan(view.height(for: 360), shortExpanded)
    }

    func testRebindingEquivalentIntroductionKeepsAccessibilityActionAndUsesCurrentBinding() throws {
        let cell = IntroductionCollectionCell(frame: CGRect(x: 0, y: 0, width: 390, height: 100))
        var initialExpansion = false
        var replacementExpansion = false
        func card(_ isExpanded: Binding<Bool>) -> VideoIntroductionCard {
            VideoIntroductionCard(title: "简介标题", metadata: "播放 · 发布时间", desc: "简介正文", isExpanded: isExpanded)
        }

        cell.configure(card(Binding(get: { initialExpansion }, set: { initialExpansion = $0 })),
                       typeSize: .large, bottomSpacing: 12)
        let label = cell.introductionView.titleLabel
        let action = try XCTUnwrap(label.accessibilityCustomActions?.first)
        let collapsedHeight = cell.measuredHeight
        let replacement = card(Binding(get: { replacementExpansion }, set: { replacementExpansion = $0 }))
        cell.configure(replacement, typeSize: .large, bottomSpacing: 12)
        XCTAssertTrue(label.accessibilityCustomActions?.first === action)
        XCTAssertEqual(cell.measuredHeight, collapsedHeight)

        let target = try XCTUnwrap(action.target as? NSObject)
        _ = target.perform(action.selector)
        XCTAssertFalse(initialExpansion)
        XCTAssertTrue(replacementExpansion)
        XCTAssertGreaterThan(cell.measuredHeight, collapsedHeight)

        let expandedHeight = cell.measuredHeight
        cell.configure(replacement, typeSize: .large, bottomSpacing: 20)
        XCTAssertEqual(cell.measuredHeight, expandedHeight + 8)
    }

    func testOwnerAndIntroductionInBothAppearancesAndExpandedStates() async throws {
        let host = try IntroductionSnapshotHost()
        defer { host.close() }
        try await host.preparePortrait()
        var collapsedHeight: CGFloat = 0
        for (name, appearance, expanded, following, typeSize) in [
            ("light-collapsed", ColorScheme.light, false, false, DynamicTypeSize.large),
            ("light-expanded", .light, true, true, .large),
            ("dark-collapsed", .dark, false, true, .large),
            ("dark-expanded", .dark, true, false, .large),
            ("large-text-expanded", .light, true, false, .xxxLarge)
        ] {
            let size = host.window.bounds.size
            let insets = host.window.safeAreaInsets
            do {
                try await host.show(IntroductionFixture(size: size, insets: insets, expanded: expanded,
                                                        following: following, recorder: host.recorder)
                    .preferredColorScheme(appearance)
                    .environment(\.dynamicTypeSize, typeSize))
            } catch {
                let geometry = XCTAttachment(string: "window=\(host.window.bounds)\nsafe=\(insets)\nframes=\(host.recorder.frames)")
                geometry.name = "video-introduction-\(name)-incomplete-geometry"
                geometry.lifetime = .keepAlways
                add(geometry)
                let screenshot = UIGraphicsImageRenderer(bounds: host.window.bounds).image { _ in
                    host.window.drawHierarchy(in: host.window.bounds, afterScreenUpdates: true)
                }
                let attachment = XCTAttachment(image: screenshot)
                attachment.name = "video-introduction-\(name)-incomplete-layout"
                attachment.lifetime = .keepAlways
                add(attachment)
                throw error
            }
            let canvas = try XCTUnwrap(host.recorder.frames["canvas"])
            let owner = try XCTUnwrap(host.recorder.frames["owner"])
            let card = try XCTUnwrap(host.recorder.frames["introduction"])
            let followingContent = try XCTUnwrap(host.recorder.frames["following-content"])
            XCTAssertEqual(canvas.minX, 0, accuracy: 0.5, name)
            XCTAssertEqual(canvas.minY, 0, accuracy: 0.5, name)
            XCTAssertEqual(canvas.size.width, size.width, accuracy: 0.5, name)
            XCTAssertEqual(canvas.size.height, size.height, accuracy: 0.5, name)
            for frame in [owner, card, followingContent] {
                XCTAssertEqual(frame.minX, 16, accuracy: 0.5, name)
                XCTAssertEqual(frame.width, size.width - 32, accuracy: 0.5, name)
            }
            // The native-style owner row sits directly on the page. Its old
            // rounded container added 16pt vertical padding; the current design
            // keeps a 44pt profile hit area and grows only when text needs it.
            XCTAssertGreaterThanOrEqual(owner.height, 44, name)
            if typeSize == .large { XCTAssertEqual(owner.height, 44, accuracy: 0.5, name) }
            XCTAssertGreaterThanOrEqual(card.minY - owner.maxY, 13.5, name)
            XCTAssertGreaterThanOrEqual(followingContent.minY - card.maxY, 13.5, name)
            if !expanded { collapsedHeight = card.height }
            else { XCTAssertGreaterThan(card.height, collapsedHeight + 80, "Expanded text must grow its card: \(name)") }

            let geometry = XCTAttachment(string: "window=\(host.window.bounds)\nsafe=\(insets)\nframes=\(host.recorder.frames)")
            geometry.name = "video-introduction-\(name)-geometry"
            geometry.lifetime = .keepAlways
            add(geometry)
            let screenshot = UIGraphicsImageRenderer(bounds: host.window.bounds).image { _ in
                host.window.drawHierarchy(in: host.window.bounds, afterScreenUpdates: true)
            }
            let attachment = XCTAttachment(image: screenshot)
            attachment.name = "video-introduction-\(name)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
}

private struct IntroductionFixture: View {
    let size: CGSize
    let insets: UIEdgeInsets
    let expanded: Bool
    let following: Bool
    let recorder: IntroductionFrameRecorder

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GlassEffectContainer(spacing: 8) {
                    VStack(alignment: .leading, spacing: 14) {
                        VideoOwnerRow(owner: VideoOwner(mid: 17, name: "每天记录风景的旅行摄影师", face: ""),
                                      avatarURL: nil, card: MemberCard(follower: 128_000, archiveCount: 235),
                                      isFollowing: following, onToggleFollow: {}, onOpenSpace: {})
                            .background(IntroductionFrameProbe(name: "owner", recorder: recorder))
                        VideoIntroductionCard(
                            title: "把镜头留给生活：一起走过山川、海岸与城市，记录那些值得被记住的普通时刻",
                            stat: VideoStat(view: 1_280_000, danmaku: 3821, like: 12_300, favorite: 2300,
                                            coin: 8700, share: 128, reply: 420),
                            pubdate: 1_788_883_200,
                            desc: "这期从清晨的海边出发，穿过小镇与山间步道，把一路遇到的光线和声音收进镜头。\n\n拍摄与剪辑：旅行摄影师\n感谢每一位停下来分享故事的人。希望你也能在忙碌的日常里，找到一段属于自己的风景。",
                            isExpanded: .constant(expanded)
                        )
                        .background(IntroductionFrameProbe(name: "introduction", recorder: recorder))
                    }
                }
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 12) {
                        ForEach(["生活", "摄影", "旅行"], id: \.self) { Text($0).font(.subheadline) }
                    }
                    HStack {
                        ForEach(["hand.thumbsup", "b.circle", "star", "square.and.arrow.up"], id: \.self) { symbol in
                            Image(systemName: symbol).frame(maxWidth: .infinity).frame(height: 44)
                        }
                    }
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(IntroductionFrameProbe(name: "following-content", recorder: recorder))
            }
            .padding(.horizontal, 16)
            .padding(.top, insets.top + 20)
            .padding(.bottom, insets.bottom + 20)
        }
        .frame(width: size.width, height: size.height)
        .background(IntroductionFrameProbe(name: "canvas", recorder: recorder))
        .background(Color(uiColor: .systemBackground))
        .ignoresSafeArea()
    }
}

@MainActor
private final class IntroductionSnapshotHost {
    let window: UIWindow
    let controller = UIHostingController(rootView: AnyView(Color.clear))
    let recorder = IntroductionFrameRecorder()
    private let previousWindow: UIWindow?
    private let previousOrientation: UIInterfaceOrientationMask

    init() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        previousWindow = scene.keyWindow
        previousOrientation = OrientationLock.shared.supportedOrientations
        window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        controller.safeAreaRegions = []
        window.rootViewController = controller
        controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        window.makeKeyAndVisible()
    }

    func preparePortrait() async throws {
        OrientationController.enterPortrait()
        guard let scene = window.windowScene else { throw URLError(.cannotFindHost) }
        for _ in 0..<100 {
            if scene.interfaceOrientation.isPortrait, window.bounds.width < window.bounds.height { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard scene.interfaceOrientation.isPortrait else { throw URLError(.timedOut) }
        try await TestWindowTransition.wait(for: controller)
        window.frame = scene.coordinateSpace.bounds
        controller.view.frame = window.bounds
        window.layoutIfNeeded()
        controller.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
    }

    func show<Content: View>(_ content: Content) async throws {
        recorder.frames.removeAll()
        controller.rootView = AnyView(content)
        controller.view.setNeedsLayout()
        window.layoutIfNeeded()
        controller.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        let names = ["canvas", "owner", "introduction", "following-content"]
        var previousFrames: [CGRect] = []
        var stableSamples = 0
        for _ in 0..<100 {
            window.layoutIfNeeded()
            controller.view.layoutIfNeeded()
            // An unchanged background probe can survive rootView replacement
            // without updateUIView/layoutSubviews. Measure those existing UIKit
            // views again instead of relying on a new layout callback.
            recorder.refreshMeasurements.values.forEach { $0() }
            let frames = names.compactMap { recorder.frames[$0] }
            let complete = frames.count == names.count && frames.allSatisfy {
                $0.minX.isFinite && $0.minY.isFinite && $0.width.isFinite && $0.height.isFinite
                    && $0.width > 0 && $0.height > 0
            }
            if complete, frames == previousFrames {
                stableSamples += 1
                if stableSamples >= 3 { return }
            } else {
                stableSamples = 0
            }
            previousFrames = frames
            try await Task.sleep(for: .milliseconds(20))
        }
        throw URLError(.timedOut)
    }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
        previousWindow?.makeKey()
        OrientationLock.shared.request(previousOrientation)
        previousWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        window.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: previousOrientation)) { @Sendable _ in }
    }
}

@MainActor
private final class IntroductionFrameRecorder {
    var frames: [String: CGRect] = [:]
    var refreshMeasurements: [String: () -> Void] = [:]
}

private struct IntroductionFrameProbe: UIViewRepresentable {
    let name: String
    let recorder: IntroductionFrameRecorder

    func makeUIView(context: Context) -> IntroductionProbeView {
        let view = IntroductionProbeView()
        view.isUserInteractionEnabled = false
        view.capture = { [weak recorder, name] in recorder?.frames[name] = $0 }
        recorder.refreshMeasurements[name] = { [weak view] in view?.record() }
        return view
    }

    func updateUIView(_ view: IntroductionProbeView, context: Context) {
        view.capture = { [weak recorder, name] in recorder?.frames[name] = $0 }
        recorder.refreshMeasurements[name] = { [weak view] in view?.record() }
        view.setNeedsLayout()
        DispatchQueue.main.async { [weak view] in view?.record() }
    }
}

private final class IntroductionProbeView: UIView {
    var capture: ((CGRect) -> Void)?
    override func didMoveToWindow() { super.didMoveToWindow(); record() }
    override func layoutSubviews() { super.layoutSubviews(); record() }
    func record() {
        guard let window, bounds.width > 0, bounds.height > 0 else { return }
        capture?(convert(bounds, to: window))
    }
}
