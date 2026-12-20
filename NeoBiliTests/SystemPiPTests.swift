import CoreGraphics
import Foundation
import NeoBiliDomain
import SwiftUI
import UIKit
import XCTest
@testable import NeoBili

@MainActor
final class SystemPiPTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        let suite = "neobili.pip-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    func testSplitPlaybackWindowSettingsDefaultToEnabled() {
        let defaults = makeDefaults()
        XCTAssertTrue(PlaybackWindowSettings.defaultValue)
        XCTAssertTrue(PlaybackWindowSettings.defaultAutoBackgroundPiP)
        XCTAssertTrue(PlaybackWindowSettings.isEnabled(in: defaults))
        XCTAssertTrue(PlaybackWindowSettings.isAutoBackgroundPiPEnabled(in: defaults))

        defaults.set(false, forKey: PlaybackWindowSettings.storageKey)
        XCTAssertFalse(PlaybackWindowSettings.isEnabled(in: defaults))
        XCTAssertTrue(PlaybackWindowSettings.isAutoBackgroundPiPEnabled(in: defaults))

        defaults.set(false, forKey: PlaybackWindowSettings.autoBackgroundPiPKey)
        XCTAssertFalse(PlaybackWindowSettings.isAutoBackgroundPiPEnabled(in: defaults))
    }

    func testInAppMiniPlayerPolicyMatchesRules() {
        XCTAssertEqual(
            PiPPolicy.inAppMiniPlayerMode(inAppEnabled: true, hasMedia: true, isPlaying: true, isLive: false, isCasting: false),
            .video
        )
        XCTAssertEqual(
            PiPPolicy.inAppMiniPlayerMode(inAppEnabled: true, hasMedia: true, isPlaying: true, isLive: true, isCasting: false),
            .live
        )
        // 暂停或尚未开播 -> 绝不弹应用内小窗
        XCTAssertNil(
            PiPPolicy.inAppMiniPlayerMode(inAppEnabled: true, hasMedia: true, isPlaying: false, isLive: false, isCasting: false)
        )
        // 关闭应用内小窗开关 -> 不弹小窗
        XCTAssertNil(
            PiPPolicy.inAppMiniPlayerMode(inAppEnabled: false, hasMedia: true, isPlaying: true, isLive: false, isCasting: false)
        )
        // 投屏中 -> 不受应用内小窗开关限制，也不受本地暂停限制
        XCTAssertEqual(
            PiPPolicy.inAppMiniPlayerMode(inAppEnabled: false, hasMedia: true, isPlaying: false, isLive: false, isCasting: true),
            .casting
        )
    }

    func testBackgroundAutoPiPPolicyAllowsVideoPageAndFloatingMiniPlayer() {
        // 停留在视频页或应用内浮窗且播放中 -> 允许系统自动画中画
        XCTAssertTrue(
            PiPPolicy.allowsAutomaticBackgroundPiP(
                autoBackgroundPiPEnabled: true, hasMedia: true, isPlaying: true, isCasting: false, isVisibleInApp: true
            )
        )
        // 投屏中切出应用绝不弹系统画中画
        XCTAssertFalse(
            PiPPolicy.allowsAutomaticBackgroundPiP(
                autoBackgroundPiPEnabled: true, hasMedia: true, isPlaying: true, isCasting: true, isVisibleInApp: true
            )
        )
        // 关闭自动画中画开关 -> 不弹画中画（仅保留后台纯音频）
        XCTAssertFalse(
            PiPPolicy.allowsAutomaticBackgroundPiP(
                autoBackgroundPiPEnabled: false, hasMedia: true, isPlaying: true, isCasting: false, isVisibleInApp: true
            )
        )
        // 暂停时不弹画中画
        XCTAssertFalse(
            PiPPolicy.allowsAutomaticBackgroundPiP(
                autoBackgroundPiPEnabled: true, hasMedia: true, isPlaying: false, isCasting: false, isVisibleInApp: true
            )
        )
    }

    func testSystemPiPCloseActionDistinguishesUserCloseRestoreProgrammaticAndLock() {
        XCTAssertEqual(
            PiPPolicy.systemPiPCloseAction(wasRestoreRequested: false, wasProgrammaticStop: false, isScreenLocked: false),
            .closeMediaSession
        )
        XCTAssertEqual(
            PiPPolicy.systemPiPCloseAction(wasRestoreRequested: true, wasProgrammaticStop: false, isScreenLocked: false),
            .none
        )
        XCTAssertEqual(
            PiPPolicy.systemPiPCloseAction(wasRestoreRequested: false, wasProgrammaticStop: true, isScreenLocked: false),
            .none
        )
        XCTAssertEqual(
            PiPPolicy.systemPiPCloseAction(wasRestoreRequested: false, wasProgrammaticStop: false, isScreenLocked: true),
            .none
        )
    }

    func testFloatingMiniPlayerLayoutSizingAndFourCornerSnapping() {
        let landscape = FloatingMiniPlayerLayout.size(forAspectRatio: 16.0 / 9.0, isCasting: false)
        XCTAssertEqual(landscape, CGSize(width: 196, height: 110))

        let portrait = FloatingMiniPlayerLayout.size(forAspectRatio: 9.0 / 16.0, isCasting: false)
        XCTAssertEqual(portrait.width, 114)
        XCTAssertGreaterThanOrEqual(portrait.height, 190)

        let castSize = FloatingMiniPlayerLayout.size(forAspectRatio: 9.0 / 16.0, isCasting: true)
        XCTAssertEqual(castSize, CGSize(width: 196, height: 110))

        let container = CGSize(width: 393, height: 852)
        let bounds = FloatingMiniPlayerLayout.safeBounds(in: container, safeAreaTop: 59, safeAreaBottom: 34)
        XCTAssertEqual(FloatingMiniPlayerLayout.nearestCorner(to: CGPoint(x: 40, y: 100), in: bounds), .topLeading)
        XCTAssertEqual(FloatingMiniPlayerLayout.nearestCorner(to: CGPoint(x: 350, y: 100), in: bounds), .topTrailing)
        XCTAssertEqual(FloatingMiniPlayerLayout.nearestCorner(to: CGPoint(x: 40, y: 700), in: bounds), .bottomLeading)
        XCTAssertEqual(FloatingMiniPlayerLayout.nearestCorner(to: CGPoint(x: 350, y: 700), in: bounds), .bottomTrailing)

        let br = FloatingMiniPlayerLayout.frame(
            for: .bottomTrailing,
            in: container,
            safeAreaTop: 59,
            safeAreaBottom: 34,
            aspectRatio: 16.0 / 9.0,
            isCasting: false
        )
        XCTAssertEqual(br.maxX, container.width - FloatingMiniPlayerLayout.horizontalMargin, accuracy: 0.5)
        XCTAssertLessThan(br.maxY, container.height - 34 - FloatingMiniPlayerLayout.defaultBottomTabBarClearance)
    }

    func testFloatingMiniPlayerSizePresetTogglePersistenceAndFitting() {
        let defaults = makeDefaults()
        let positionStore = FloatingMiniPlayerPositionStore(defaults: defaults)
        XCTAssertEqual(positionStore.sizePreset, .standard)

        positionStore.toggleSize()
        XCTAssertEqual(positionStore.sizePreset, .large)
        XCTAssertEqual(MiniPlayerSizePreset.load(from: defaults), .large)

        let reloaded = FloatingMiniPlayerPositionStore(defaults: defaults)
        XCTAssertEqual(reloaded.sizePreset, .large)

        let stdLandscape = FloatingMiniPlayerLayout.size(forAspectRatio: 16.0 / 9.0, isCasting: false, sizePreset: .standard)
        let largeLandscape = FloatingMiniPlayerLayout.size(forAspectRatio: 16.0 / 9.0, isCasting: false, sizePreset: .large)
        XCTAssertGreaterThan(largeLandscape.width, stdLandscape.width)
        XCTAssertGreaterThan(largeLandscape.height, stdLandscape.height)

        let stdPortrait = FloatingMiniPlayerLayout.size(forAspectRatio: 9.0 / 16.0, isCasting: false, sizePreset: .standard)
        let largePortrait = FloatingMiniPlayerLayout.size(forAspectRatio: 9.0 / 16.0, isCasting: false, sizePreset: .large)
        XCTAssertGreaterThan(largePortrait.width, stdPortrait.width)
        XCTAssertGreaterThan(largePortrait.height, stdPortrait.height)

        // 极窄容器内放大档位也必须按比例收进安全区域，不越界。
        let tinyContainer = CGSize(width: 240, height: 480)
        let tinyFrame = FloatingMiniPlayerLayout.frame(
            for: .bottomTrailing,
            in: tinyContainer,
            safeAreaTop: 20,
            safeAreaBottom: 20,
            aspectRatio: 16.0 / 9.0,
            isCasting: false,
            sizePreset: .large
        )
        XCTAssertLessThanOrEqual(tinyFrame.width, tinyContainer.width - FloatingMiniPlayerLayout.horizontalMargin * 2)
        XCTAssertGreaterThanOrEqual(tinyFrame.minX, FloatingMiniPlayerLayout.horizontalMargin)

        reloaded.toggleSize()
        XCTAssertEqual(reloaded.sizePreset, .standard)
        XCTAssertEqual(MiniPlayerSizePreset.load(from: defaults), .standard)
    }

    func testFloatingMiniPlayerFreeVerticalDockingAndKeyboardAvoidance() {
        let defaults = makeDefaults()
        let store = FloatingMiniPlayerPositionStore(defaults: defaults)
        XCTAssertEqual(store.edge, .trailing)
        XCTAssertEqual(store.verticalRatio, 1, accuracy: 0.001)

        let container = CGSize(width: 393, height: 852)
        let baseBounds = FloatingMiniPlayerLayout.safeBounds(in: container, safeAreaTop: 59, safeAreaBottom: 34)
        let cardSize = FloatingMiniPlayerLayout.size(forAspectRatio: 16.0 / 9.0, isCasting: false)

        // 1. 拖到左侧中部松手：吸附到左侧边缘并保留中部纵向比例（而非硬拉回角落）。
        let midLeft = CGPoint(x: 90, y: baseBounds.midY)
        let docked = FloatingMiniPlayerLayout.dockedPosition(
            for: midLeft,
            cardSize: cardSize,
            in: baseBounds,
            activeBounds: baseBounds
        )
        XCTAssertEqual(docked.edge, .leading)
        XCTAssertEqual(docked.verticalRatio, 0.5, accuracy: 0.02)

        store.updateDock(edge: docked.edge, verticalRatio: docked.verticalRatio)
        let reloaded = FloatingMiniPlayerPositionStore(defaults: defaults)
        XCTAssertEqual(reloaded.edge, .leading)
        XCTAssertEqual(reloaded.verticalRatio, docked.verticalRatio, accuracy: 0.001)

        // 2. 停靠在底部时键盘弹出（336pt）：小窗自动抬升到键盘上方；用户偏好的 verticalRatio 保持不变。
        let normalBottom = FloatingMiniPlayerLayout.frame(
            edge: .trailing,
            verticalRatio: 1,
            in: container,
            safeAreaTop: 59,
            safeAreaBottom: 34,
            aspectRatio: 16.0 / 9.0,
            isCasting: false,
            keyboardOverlap: 0
        )
        let keyboardBottom = FloatingMiniPlayerLayout.frame(
            edge: .trailing,
            verticalRatio: 1,
            in: container,
            safeAreaTop: 59,
            safeAreaBottom: 34,
            aspectRatio: 16.0 / 9.0,
            isCasting: false,
            keyboardOverlap: 336
        )
        XCTAssertLessThan(keyboardBottom.maxY, normalBottom.maxY)
        XCTAssertLessThanOrEqual(
            keyboardBottom.maxY,
            container.height - 336 - FloatingMiniPlayerLayout.verticalMargin + 0.5
        )

        // 3. 停靠在顶部时键盘弹出：不与键盘重叠，纵坐标保持纹丝不动。
        let normalTop = FloatingMiniPlayerLayout.frame(
            edge: .leading,
            verticalRatio: 0,
            in: container,
            safeAreaTop: 59,
            safeAreaBottom: 34,
            aspectRatio: 16.0 / 9.0,
            isCasting: false,
            keyboardOverlap: 0
        )
        let keyboardTop = FloatingMiniPlayerLayout.frame(
            edge: .leading,
            verticalRatio: 0,
            in: container,
            safeAreaTop: 59,
            safeAreaBottom: 34,
            aspectRatio: 16.0 / 9.0,
            isCasting: false,
            keyboardOverlap: 336
        )
        XCTAssertEqual(keyboardTop.minY, normalTop.minY, accuracy: 0.5)
    }

    func testFloatingMiniPlayerWindowControllerTracksKeyboardNotifications() throws {
        let defaults = makeDefaults()
        let store = NowPlayingStore(defaults: defaults, dependencies: .isolated(defaults: defaults))
        defer { store.close() }
        let castSession = CastSessionModel(service: CastService(
            startCastingOperation: { _, _ in },
            stopOperation: { _ in },
            stopServerOperation: {}
        ), pollInterval: .seconds(60), recentDefaults: nil)
        let pipCoordinator = SystemPiPCoordinator()
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        let controller = FloatingMiniPlayerWindowController()
        defer { controller.detach() }
        controller.attach(
            to: window,
            store: store,
            castSession: castSession,
            positionStore: store.miniPlayerPosition,
            pipCoordinator: pipCoordinator
        )
        XCTAssertEqual(store.miniPlayerPosition.keyboardOverlap, 0)

        let keyboardEndFrame = window.convert(CGRect(x: 0, y: 516, width: 393, height: 336), to: nil)
        NotificationCenter.default.post(
            name: UIResponder.keyboardWillChangeFrameNotification,
            object: nil,
            userInfo: [
                UIResponder.keyboardFrameEndUserInfoKey: keyboardEndFrame,
                UIResponder.keyboardAnimationDurationUserInfoKey: 0.0
            ]
        )
        XCTAssertEqual(store.miniPlayerPosition.keyboardOverlap, 336, accuracy: 1.0)

        NotificationCenter.default.post(
            name: UIResponder.keyboardWillHideNotification,
            object: nil,
            userInfo: [
                UIResponder.keyboardAnimationDurationUserInfoKey: 0.0
            ]
        )
        XCTAssertEqual(store.miniPlayerPosition.keyboardOverlap, 0, accuracy: 0.5)
    }

    func testFloatingMiniPlayerCloseZoneLayoutHysteresisMagnetAndKeyboardAvoidance() {
        let container = CGSize(width: 393, height: 852)
        let safeBounds = FloatingMiniPlayerLayout.safeBounds(in: container, safeAreaTop: 59, safeAreaBottom: 34)
        let zone = FloatingMiniPlayerLayout.closeZoneLayout(
            in: container,
            safeAreaTop: 59,
            safeAreaBottom: 34
        )

        // 底部居中胶囊位于底部标签栏上方（与 safeBounds 底边对齐，不与标签栏重叠）。
        let tabBarTopY = container.height - 34 - FloatingMiniPlayerLayout.defaultBottomTabBarClearance
        XCTAssertEqual(zone.capsuleCenter.x, container.width / 2, accuracy: 0.5)
        XCTAssertEqual(zone.capsuleFrame.maxY, safeBounds.maxY, accuracy: 0.5)
        XCTAssertLessThan(zone.capsuleFrame.maxY, tabBarTopY)

        // 拖至左下、右下停靠区不触发关闭。
        XCTAssertFalse(zone.nextArmedState(for: CGPoint(x: 40, y: safeBounds.maxY), currentlyArmed: false))
        XCTAssertFalse(zone.nextArmedState(for: CGPoint(x: container.width - 40, y: safeBounds.maxY), currentlyArmed: false))

        // 手指进入胶囊中心或略微超过底部边缘仍保持激活。
        XCTAssertTrue(zone.nextArmedState(for: zone.capsuleCenter, currentlyArmed: false))
        XCTAssertTrue(zone.nextArmedState(for: CGPoint(x: zone.capsuleCenter.x, y: container.height - 2), currentlyArmed: false))

        // 滞回区边界点：未激活时不误入，已激活时保持不抖动，明显拉出后退出。
        let hysteresisPoint = CGPoint(x: zone.capsuleCenter.x, y: zone.enterHitRect.minY - 6)
        XCTAssertFalse(zone.nextArmedState(for: hysteresisPoint, currentlyArmed: false))
        XCTAssertTrue(zone.nextArmedState(for: hysteresisPoint, currentlyArmed: true))
        XCTAssertFalse(zone.nextArmedState(for: CGPoint(x: zone.capsuleCenter.x, y: safeBounds.midY), currentlyArmed: true))

        // 键盘弹出时关闭胶囊自动上移到键盘正上方居中。
        let keyboardZone = FloatingMiniPlayerLayout.closeZoneLayout(
            in: container,
            safeAreaTop: 59,
            safeAreaBottom: 34,
            keyboardOverlap: 336
        )
        XCTAssertEqual(keyboardZone.capsuleCenter.x, container.width / 2, accuracy: 0.5)
        XCTAssertLessThanOrEqual(
            keyboardZone.capsuleFrame.maxY,
            container.height - 336 - FloatingMiniPlayerLayout.verticalMargin + 0.5
        )
        XCTAssertLessThan(keyboardZone.capsuleCenter.y, zone.capsuleCenter.y)

        // 磁吸中心向胶囊收敛，大号卡片按比例收敛缩放。
        let standardSize = FloatingMiniPlayerLayout.size(forAspectRatio: 16.0 / 9.0, isCasting: false, sizePreset: .standard)
        let largeSize = FloatingMiniPlayerLayout.size(forAspectRatio: 16.0 / 9.0, isCasting: false, sizePreset: .large)
        let stdScale = FloatingMiniPlayerLayout.armedCardScale(for: standardSize)
        let largeScale = FloatingMiniPlayerLayout.armedCardScale(for: largeSize)
        XCTAssertLessThan(stdScale, 1)
        XCTAssertLessThan(largeScale, stdScale)

        let rawCenter = CGPoint(x: zone.capsuleCenter.x + 50, y: zone.capsuleCenter.y - 40)
        let magnetic = FloatingMiniPlayerLayout.magneticCardCenter(
            for: rawCenter,
            toward: zone.capsuleCenter,
            containerSize: container,
            cardSize: standardSize,
            scale: stdScale
        )
        XCTAssertLessThan(hypot(magnetic.x - zone.capsuleCenter.x, magnetic.y - zone.capsuleCenter.y), 25)
    }

    func testFloatingMiniPlayerDragToClosePreservesDockPositionAndSupportsCancelAndCast() async throws {
        let defaults = makeDefaults()
        defaults.set(true, forKey: PlaybackWindowSettings.storageKey)
        defaults.set(true, forKey: DetailPlaybackSettings.storageKey)
        let store = NowPlayingStore(defaults: defaults, dependencies: .isolated(defaults: defaults))
        defer { store.close() }
        let endpoint = URL(string: "http://192.168.1.9/av")!
        let device = CastDevice(id: "tv-drag", name: "客厅电视", location: endpoint, avTransportControlURL: endpoint)
        let castSession = CastSessionModel(service: CastService(
            startCastingOperation: { _, _ in },
            stopOperation: { _ in },
            stopServerOperation: {}
        ), pollInterval: .seconds(60), recentDefaults: nil)
        store.castSession = castSession
        let pipCoordinator = SystemPiPCoordinator()

        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        // 预设初始停靠在左侧 25% 高度。
        store.miniPlayerPosition.updateDock(edge: .leading, verticalRatio: 0.25)

        let controller = FloatingMiniPlayerWindowController()
        defer { controller.detach() }
        controller.attach(
            to: window,
            store: store,
            castSession: castSession,
            positionStore: store.miniPlayerPosition,
            pipCoordinator: pipCoordinator
        )

        store.open(.init(bvid: "BV1DRAGCLOSE", cid: 201, title: "拖关测试"), from: "card-drag")
        let player = try XCTUnwrap(store.player)
        player.session.onEvent?(.firstFrame)
        player.session.onEvent?(.playing(true))
        store.dismissVideoPage()
        store.finishDismissal()
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(store.showsInAppMiniPlayer)

        // 1. 拖进关闭区后又拖出再松手：进入时激活变红文案，拖出后恢复常态且不关闭视频。
        controller.handleDragBegan(translation: .zero, fingerPoint: CGPoint(x: 80, y: 240))
        let closeCenter = controller.closeZoneTestingState.center
        XCTAssertTrue(controller.closeZoneTestingState.isVisible)
        XCTAssertFalse(controller.closeZoneTestingState.isArmed)
        XCTAssertEqual(controller.closeZoneTestingState.title, String(localized: "拖至此处关闭"))

        controller.handleDragChanged(translation: CGPoint(x: 100, y: 500), fingerPoint: closeCenter)
        XCTAssertTrue(controller.closeZoneTestingState.isArmed)
        XCTAssertEqual(controller.closeZoneTestingState.title, String(localized: "松手关闭"))

        controller.handleDragChanged(translation: CGPoint(x: 0, y: 0), fingerPoint: CGPoint(x: 80, y: 240))
        XCTAssertFalse(controller.closeZoneTestingState.isArmed)
        XCTAssertEqual(controller.closeZoneTestingState.title, String(localized: "拖至此处关闭"))

        controller.handleDragEnded(velocity: .zero, isCancelled: false)
        XCTAssertFalse(controller.closeZoneTestingState.isVisible)
        XCTAssertTrue(store.showsInAppMiniPlayer)

        // 2. 拖进关闭区但手势被系统取消：不关闭，不覆盖停靠位置。
        store.miniPlayerPosition.updateDock(edge: .leading, verticalRatio: 0.25)
        controller.handleDragBegan(translation: .zero, fingerPoint: CGPoint(x: 80, y: 240))
        controller.handleDragChanged(translation: CGPoint(x: 100, y: 500), fingerPoint: closeCenter)
        XCTAssertTrue(controller.closeZoneTestingState.isArmed)
        controller.handleDragEnded(velocity: .zero, isCancelled: true)
        XCTAssertTrue(store.showsInAppMiniPlayer)
        XCTAssertEqual(store.miniPlayerPosition.edge, .leading)
        XCTAssertEqual(store.miniPlayerPosition.verticalRatio, 0.25, accuracy: 0.001)

        // 3. 拖进关闭区后正常松手：关闭播放并完整保留原本记忆的左侧 25% 停靠位置。
        controller.handleDragBegan(translation: .zero, fingerPoint: CGPoint(x: 80, y: 240))
        controller.handleDragChanged(translation: CGPoint(x: 100, y: 500), fingerPoint: closeCenter)
        XCTAssertTrue(controller.closeZoneTestingState.isArmed)
        controller.handleDragEnded(velocity: .zero, isCancelled: false)

        for _ in 0..<25 {
            if !store.showsInAppMiniPlayer { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(store.showsInAppMiniPlayer)
        XCTAssertFalse(store.hasMedia)
        XCTAssertEqual(store.miniPlayerPosition.edge, .leading)
        XCTAssertEqual(store.miniPlayerPosition.verticalRatio, 0.25, accuracy: 0.001)

        // 4. 投屏小窗：显示「拖至此处收起」/「松手收起」，松手仅收起浮窗而不中断电视投屏。
        store.open(.init(bvid: "BV1CASTDRAG", cid: 202, title: "投屏拖关"), from: "card-cast-drag")
        let castPlayer = try XCTUnwrap(store.player)
        let started = await castSession.startCasting(
            device: device,
            media: CastMediaRequest(
                id: castPlayer.castMediaID,
                title: "投屏拖关",
                kind: .offlineVideo,
                startPosition: 0,
                duration: 100,
                source: .localFile(url: URL(fileURLWithPath: "/tmp/cast-drag.mp4"), mimeType: "video/mp4")
            )
        )
        XCTAssertTrue(started)
        store.dismissVideoPage()
        store.finishDismissal()
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(store.showsInAppMiniPlayer)

        controller.handleDragBegan(translation: .zero, fingerPoint: CGPoint(x: 80, y: 240))
        let castCloseCenter = controller.closeZoneTestingState.center
        XCTAssertEqual(controller.closeZoneTestingState.title, String(localized: "拖至此处收起"))
        controller.handleDragChanged(translation: CGPoint(x: 100, y: 500), fingerPoint: castCloseCenter)
        XCTAssertEqual(controller.closeZoneTestingState.title, String(localized: "松手收起"))
        controller.handleDragEnded(velocity: .zero, isCancelled: false)

        for _ in 0..<25 {
            if !store.showsInAppMiniPlayer { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(store.showsInAppMiniPlayer)
        XCTAssertTrue(castSession.isCastModeActive, "投屏小窗拖关应只收起浮窗、不中断电视投屏")
    }

    func testFloatingMiniPlayerEdgeExpandGeometryPathAndHysteresis() {
        XCTAssertEqual(FloatingMiniPlayerLayout.edgeExpandHoldDuration, 0.25, accuracy: 0.001)
        let container = CGSize(width: 393, height: 852)
        let cardSize = FloatingMiniPlayerLayout.size(forAspectRatio: 16.0 / 9.0, isCasting: false)
        let zone = FloatingMiniPlayerLayout.closeZoneLayout(in: container, safeAreaTop: 59, safeAreaBottom: 34)
        let normalMaxCenterX = zone.dragBounds.maxX - cardSize.width / 2
        let normalMinCenterX = zone.dragBounds.minX + cardSize.width / 2

        // 正常贴边停靠（无明显过盈）不触发侧边展开。
        XCTAssertNil(
            FloatingMiniPlayerLayout.edgeExpandSample(
                rawCenter: CGPoint(x: normalMaxCenterX + 8, y: 360),
                fingerPoint: CGPoint(x: 330, y: 360),
                cardSize: cardSize,
                in: container,
                dragBounds: zone.dragBounds,
                activeEdge: nil,
                isArmed: false
            )
        )

        // 右侧过盈超过阈值：触发 .trailing，部分收进右缘，且蓄满态略微向外回吐。
        let chargingRight = FloatingMiniPlayerLayout.edgeExpandSample(
            rawCenter: CGPoint(x: normalMaxCenterX + 36, y: 360),
            fingerPoint: CGPoint(x: 375, y: 360),
            cardSize: cardSize,
            in: container,
            dragBounds: zone.dragBounds,
            activeEdge: nil,
            isArmed: false
        )
        XCTAssertEqual(chargingRight?.edge, .trailing)
        XCTAssertGreaterThan(chargingRight?.tuckedCenterX ?? 0, normalMaxCenterX)
        XCTAssertLessThan(chargingRight?.visibleWidth ?? cardSize.width, cardSize.width)

        let armedRight = FloatingMiniPlayerLayout.edgeExpandSample(
            rawCenter: CGPoint(x: normalMaxCenterX + 36, y: 360),
            fingerPoint: CGPoint(x: 375, y: 360),
            cardSize: cardSize,
            in: container,
            dragBounds: zone.dragBounds,
            activeEdge: .trailing,
            isArmed: true
        )
        XCTAssertGreaterThan(armedRight?.visibleWidth ?? 0, chargingRight?.visibleWidth ?? 0)

        // 滞回保护：激活后略微回拉（过盈 12pt）仍维持，大幅回拉到屏幕中部则退出。
        XCTAssertNotNil(
            FloatingMiniPlayerLayout.edgeExpandSample(
                rawCenter: CGPoint(x: normalMaxCenterX + 12, y: 360),
                fingerPoint: CGPoint(x: 330, y: 360),
                cardSize: cardSize,
                in: container,
                dragBounds: zone.dragBounds,
                activeEdge: .trailing,
                isArmed: false
            )
        )
        XCTAssertNil(
            FloatingMiniPlayerLayout.edgeExpandSample(
                rawCenter: CGPoint(x: container.width / 2, y: 360),
                fingerPoint: CGPoint(x: container.width / 2, y: 360),
                cardSize: cardSize,
                in: container,
                dragBounds: zone.dragBounds,
                activeEdge: .trailing,
                isArmed: true
            )
        )

        // 左侧过盈同样对称触发。
        let chargingLeft = FloatingMiniPlayerLayout.edgeExpandSample(
            rawCenter: CGPoint(x: normalMinCenterX - 36, y: 360),
            fingerPoint: CGPoint(x: 18, y: 360),
            cardSize: cardSize,
            in: container,
            dragBounds: zone.dragBounds,
            activeEdge: nil,
            isArmed: false
        )
        XCTAssertEqual(chargingLeft?.edge, .leading)
        XCTAssertLessThan(chargingLeft?.tuckedCenterX ?? normalMinCenterX, normalMinCenterX)
    }

    func testFloatingMiniPlayerEdgeOverdragChargesAndExpandsOnReleaseWhilePreservingDock() async throws {
        let defaults = makeDefaults()
        defaults.set(true, forKey: PlaybackWindowSettings.storageKey)
        defaults.set(true, forKey: DetailPlaybackSettings.storageKey)
        let store = NowPlayingStore(defaults: defaults, dependencies: .isolated(defaults: defaults))
        defer { store.close() }
        let castSession = CastSessionModel(service: CastService(
            startCastingOperation: { _, _ in },
            stopOperation: { _ in },
            stopServerOperation: {}
        ), pollInterval: .seconds(60), recentDefaults: nil)
        let pipCoordinator = SystemPiPCoordinator()

        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        // 预设停靠在右侧 30% 高度，验证侧边快捷展开后不覆盖原停靠记忆。
        store.miniPlayerPosition.updateDock(edge: .trailing, verticalRatio: 0.30)

        let controller = FloatingMiniPlayerWindowController()
        controller.edgeExpandHoldDuration = 0.08
        defer { controller.detach() }
        controller.attach(
            to: window,
            store: store,
            castSession: castSession,
            positionStore: store.miniPlayerPosition,
            pipCoordinator: pipCoordinator
        )

        store.open(.init(bvid: "BV1EDGEEXPAND", cid: 301, title: "侧边展开测试"), from: "card-edge")
        let player = try XCTUnwrap(store.player)
        player.session.onEvent?(.firstFrame)
        player.session.onEvent?(.playing(true))
        store.dismissVideoPage()
        store.finishDismissal()
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(store.showsInAppMiniPlayer)

        // 1. 拖入右侧过盈区但未满时长就提前松手：进入蓄力态，松手不展开。
        controller.handleDragBegan(translation: .zero, fingerPoint: CGPoint(x: 280, y: 320))
        controller.handleDragChanged(translation: CGPoint(x: 56, y: 0), fingerPoint: CGPoint(x: 382, y: 320))
        XCTAssertEqual(controller.edgeExpandTestingState.phase, .charging(edge: .trailing))
        XCTAssertFalse(controller.edgeExpandTestingState.showsExpandBadge)
        controller.handleDragEnded(velocity: .zero, isCancelled: false)
        XCTAssertEqual(controller.edgeExpandTestingState.phase, .idle)
        XCTAssertFalse(store.isExpanded)
        XCTAssertTrue(store.showsInAppMiniPlayer)

        // 2. 蓄满触发确认态后再往回拉出：取消展开，松手停留在小窗。
        controller.handleDragBegan(translation: .zero, fingerPoint: CGPoint(x: 280, y: 320))
        controller.handleDragChanged(translation: CGPoint(x: 56, y: 0), fingerPoint: CGPoint(x: 382, y: 320))
        try? await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(controller.edgeExpandTestingState.phase, .armed(edge: .trailing))
        XCTAssertTrue(controller.edgeExpandTestingState.showsExpandBadge)
        controller.handleDragChanged(translation: CGPoint(x: -90, y: 0), fingerPoint: CGPoint(x: 190, y: 320))
        XCTAssertEqual(controller.edgeExpandTestingState.phase, .idle)
        XCTAssertFalse(controller.edgeExpandTestingState.showsExpandBadge)
        controller.handleDragEnded(velocity: .zero, isCancelled: false)
        XCTAssertFalse(store.isExpanded)
        XCTAssertTrue(store.showsInAppMiniPlayer)

        // 3. 拖入左侧过盈区并坚持至蓄满后松手：展开回到视频页，且保留原有右侧 30% 停靠记忆。
        store.miniPlayerPosition.updateDock(edge: .trailing, verticalRatio: 0.30)
        controller.handleDragBegan(translation: .zero, fingerPoint: CGPoint(x: 280, y: 320))
        controller.handleDragChanged(translation: CGPoint(x: -340, y: 40), fingerPoint: CGPoint(x: 12, y: 360))
        XCTAssertEqual(controller.edgeExpandTestingState.phase, .charging(edge: .leading))
        try? await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(controller.edgeExpandTestingState.phase, .armed(edge: .leading))
        controller.handleDragEnded(velocity: .zero, isCancelled: false)

        XCTAssertTrue(store.isExpanded)
        XCTAssertFalse(store.showsInAppMiniPlayer)
        XCTAssertNotNil(store.miniPlayerPosition.transientExpandSourceFrame)
        XCTAssertEqual(store.miniPlayerPosition.edge, .trailing)
        XCTAssertEqual(store.miniPlayerPosition.verticalRatio, 0.30, accuracy: 0.001)
    }

    func testPlayerVideoOutputStateArbitratesBackgroundAudioAndPiP() {
        var state = PlayerVideoOutputState()
        XCTAssertTrue(state.isMetalVideoEnabled)
        XCTAssertTrue(state.isEnabled)

        // 应用外系统画中画活跃时保持视频输出
        state.presentation = .mini
        state.isPiPActive = true
        state.isBackgrounded = true
        XCTAssertFalse(state.isMetalVideoEnabled)
        XCTAssertTrue(state.isEnabled)

        // 锁屏或关闭自动画中画退后台：关闭视频输出，保留纯音频
        state.isPiPActive = false
        state.presentation = .page
        state.isBackgrounded = true
        XCTAssertFalse(state.isMetalVideoEnabled)
        XCTAssertFalse(state.isEnabled)
    }

    func testStoreFloatingMiniPlayerLifecycleAndCastDismissal() async throws {
        let defaults = makeDefaults()
        defaults.set(true, forKey: PlaybackWindowSettings.storageKey)
        defaults.set(true, forKey: DetailPlaybackSettings.storageKey)
        let store = NowPlayingStore(defaults: defaults, dependencies: .isolated(defaults: defaults))
        defer { store.close() }

        // 1. 暂停态退出：即使开启应用内小窗也直接关闭会话
        store.open(.init(bvid: "BV1PAUSED", cid: 11, title: "暂停测试"), from: "card-1")
        let pausedPlayer = try XCTUnwrap(store.player)
        pausedPlayer.session.onEvent?(.playing(false))
        XCTAssertFalse(store.willEnterMiniPlayerOnDismiss)
        store.dismissVideoPage()
        store.finishDismissal()
        XCTAssertFalse(store.hasMedia)
        XCTAssertFalse(store.showsInAppMiniPlayer)

        // 2. 播放态退出：退场期间隐藏浮窗（视频页先 zoom 回原卡片），落定后浮窗淡入接管图层
        store.open(.init(bvid: "BV1PLAYING", cid: 12, title: "播放测试"), from: "card-2")
        let playingPlayer = try XCTUnwrap(store.player)
        playingPlayer.session.onEvent?(.playing(true))
        XCTAssertTrue(store.willEnterMiniPlayerOnDismiss)
        store.dismissVideoPage()
        XCTAssertFalse(store.showsInAppMiniPlayer)
        store.finishDismissal()
        XCTAssertTrue(store.hasMedia)
        XCTAssertTrue(store.showsInAppMiniPlayer)
        XCTAssertEqual(playingPlayer.session.surfacePresentation, .mini)

        // 点击浮窗展开：启用小窗 zoom 起点并归还 .page
        store.expandFromMiniPlayer()
        XCTAssertTrue(store.isExpanded)
        XCTAssertTrue(store.usesMiniPlayerZoomTransition)
        XCTAssertFalse(store.showsInAppMiniPlayer)
        XCTAssertEqual(playingPlayer.session.surfacePresentation, .page)

        // 3. 关闭应用内小窗开关但在投屏中退出：仍显示投屏浮窗，点 × 只隐藏浮窗不断开电视投屏
        defaults.set(false, forKey: PlaybackWindowSettings.storageKey)
        let endpoint = URL(string: "http://192.168.1.9/av")!
        let device = CastDevice(id: "tv-1", name: "客厅电视", location: endpoint, avTransportControlURL: endpoint)
        let castSession = CastSessionModel(service: CastService(
            startCastingOperation: { _, _ in },
            stopOperation: { _ in },
            stopServerOperation: {}
        ), pollInterval: .seconds(60), recentDefaults: nil)
        store.castSession = castSession
        let started = await castSession.startCasting(
            device: device,
            media: CastMediaRequest(
                id: playingPlayer.castMediaID, title: "投屏视频", kind: .offlineVideo,
                startPosition: 0, duration: 100,
                source: .localFile(url: URL(fileURLWithPath: "/tmp/cast-test.mp4"), mimeType: "video/mp4")
            )
        )
        XCTAssertTrue(started)
        playingPlayer.session.onEvent?(.playing(false))

        store.dismissVideoPage()
        store.finishDismissal()
        XCTAssertTrue(store.showsInAppMiniPlayer)

        store.dismissCastMiniPlayer()
        XCTAssertFalse(store.showsInAppMiniPlayer)
        XCTAssertTrue(castSession.isCastModeActive)
    }

    func testDismissZoomTargetsOriginalCardAndMiniPlayerAppearsAfterZoomCompletes() async throws {
        let defaults = makeDefaults()
        defaults.set(true, forKey: PlaybackWindowSettings.storageKey)
        defaults.set(true, forKey: DetailPlaybackSettings.storageKey)
        let store = NowPlayingStore(defaults: defaults, dependencies: .isolated(defaults: defaults))
        defer { store.close() }

        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        var namespace: Namespace.ID?
        let rootController = UIHostingController(rootView: AnyView(ZoomNamespaceFixture { namespace = $0 }))
        window.rootViewController = rootController
        window.makeKeyAndVisible()
        rootController.view.layoutIfNeeded()
        defer { window.isHidden = true }

        let cardView = VideoZoomSourceContainerView(frame: CGRect(x: 16, y: 120, width: 175, height: 150))
        cardView.homeSuperview = window
        window.addSubview(cardView)

        let registry = VideoZoomSourceRegistry()
        registry.register(cardView, for: "card-return-zoom")

        let coordinator = VideoZoomNavigationCoordinator(
            nowPlaying: store,
            zoomSources: registry,
            namespace: try XCTUnwrap(namespace)
        )
        coordinator.rootController = rootController

        store.open(.init(bvid: "BV1ZOOMCARD", cid: 99, title: "卡片缩放返回测试"), from: "card-return-zoom")
        let player = try XCTUnwrap(store.player)
        player.session.onEvent?(.playing(true))
        store.videoPageDidAppear()
        XCTAssertTrue(store.willEnterMiniPlayerOnDismiss)

        // 1. 退场期间：zoom 目标必须是原卡片（不能迁移到小窗角落），且小窗保持隐藏。
        store.dismissVideoPage()
        XCTAssertTrue(coordinator.resolvedZoomSourceView(isEntering: false) === cardView)
        XCTAssertFalse(store.showsInAppMiniPlayer)

        // 2. zoom 完成后：小窗才允许挂载淡入。
        store.finishDismissal()
        XCTAssertTrue(store.showsInAppMiniPlayer)

        // 3. 点击小窗重新展开：进场 zoom 起点为小窗角落锚点（不再是原卡片）。
        store.expandFromMiniPlayer()
        let miniAnchor = coordinator.resolvedZoomSourceView(isEntering: true)
        XCTAssertNotNil(miniAnchor)
        XCTAssertFalse(miniAnchor === cardView)
        XCTAssertFalse(store.showsInAppMiniPlayer)

        // 4. 从小窗展开后再次退出：退场 zoom 目标依然是原卡片。
        store.videoPageDidAppear()
        store.dismissVideoPage()
        XCTAssertTrue(coordinator.resolvedZoomSourceView(isEntering: false) === cardView)
    }

    func testFloatingMiniPlayerWindowControllerFadesInAfterMountAndHidesOnDismiss() async throws {
        let defaults = makeDefaults()
        defaults.set(true, forKey: PlaybackWindowSettings.storageKey)
        defaults.set(true, forKey: DetailPlaybackSettings.storageKey)
        let store = NowPlayingStore(defaults: defaults, dependencies: .isolated(defaults: defaults))
        defer { store.close() }
        let castSession = CastSessionModel(service: CastService(
            startCastingOperation: { _, _ in },
            stopOperation: { _ in },
            stopServerOperation: {}
        ), pollInterval: .seconds(60), recentDefaults: nil)
        let pipCoordinator = SystemPiPCoordinator()

        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        let controller = FloatingMiniPlayerWindowController()
        controller.attach(
            to: window,
            store: store,
            castSession: castSession,
            positionStore: store.miniPlayerPosition,
            pipCoordinator: pipCoordinator
        )
        defer { controller.detach() }

        let overlay = try XCTUnwrap(window.subviews.last)
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(overlay.alpha, 0, accuracy: 0.001, "未挂载小窗时浮窗宿主应保持透明")

        // 1. 退场 zoom 进行期间：小窗未挂载，宿主保持透明。
        store.open(.init(bvid: "BV1FADEIN", cid: 101, title: "淡入测试"), from: "card-fade")
        let player = try XCTUnwrap(store.player)
        player.session.onEvent?(.firstFrame)
        player.session.onEvent?(.playing(true))
        store.dismissVideoPage()
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertFalse(store.showsInAppMiniPlayer)
        XCTAssertEqual(overlay.alpha, 0, accuracy: 0.001)

        // 2. zoom 完成后：store 释放退场标志，小窗挂载并淡入到 alpha=1。
        store.finishDismissal()
        XCTAssertTrue(store.showsInAppMiniPlayer)
        for _ in 0..<20 {
            if overlay.alpha >= 0.99 { break }
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(overlay.alpha, 1, accuracy: 0.001, "zoom 完成后浮窗应淡入至可见")

        // 3. 模拟系统画中画隐藏与恢复：保持挂载、先隐藏再立即恢复可见。
        controller.updateVisibility(mounted: true, visuallyActive: false)
        XCTAssertEqual(overlay.alpha, 0, accuracy: 0.001)
        controller.updateVisibility(mounted: true, visuallyActive: true)
        XCTAssertEqual(overlay.alpha, 1, accuracy: 0.001)

        // 4. 点击展开回视频页后立即隐藏，避免残留黑框。
        store.expandFromMiniPlayer()
        for _ in 0..<20 {
            if overlay.alpha <= 0.01 { break }
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(overlay.alpha, 0, accuracy: 0.001)
    }

    func testMP4SegmentIndexParserAndHLSPlaylistGeneration() {
        var data = Data()
        func appendBE32(_ value: UInt32) {
            var big = value.bigEndian
            withUnsafeBytes(of: &big) { data.append(contentsOf: $0) }
        }
        func appendBE16(_ value: UInt16) {
            var big = value.bigEndian
            withUnsafeBytes(of: &big) { data.append(contentsOf: $0) }
        }

        appendBE32(16)
        data.append(contentsOf: "ftyp".utf8)
        data.append(contentsOf: Data(repeating: 0, count: 8))
        appendBE32(24)
        data.append(contentsOf: "moov".utf8)
        data.append(contentsOf: Data(repeating: 0, count: 16))
        appendBE32(56)
        data.append(contentsOf: "sidx".utf8)
        appendBE32(0)
        appendBE32(1)
        appendBE32(1000)
        appendBE32(0)
        appendBE32(0)
        appendBE16(0)
        appendBE16(2)
        appendBE32(10_000)
        appendBE32(2_000)
        appendBE32(0x8000_0000)
        appendBE32(12_345)
        appendBE32(3_500)
        appendBE32(0x8000_0000)

        XCTAssertEqual(MP4SegmentIndexParser.parse(headerData: data.prefix(60)), .needsMoreBytes(requiredByteCount: 96))

        guard case .parsed(let index) = MP4SegmentIndexParser.parse(headerData: data) else {
            return XCTFail("未能解析合法 sidx")
        }
        XCTAssertEqual(index.initOffset, 0)
        XCTAssertEqual(index.initSize, 40)
        XCTAssertEqual(index.segments.count, 2)
        XCTAssertEqual(index.segments[0], .init(offset: 96, size: 10_000, duration: 2.0))
        XCTAssertEqual(index.segments[1], .init(offset: 10_096, size: 12_345, duration: 3.5))
        XCTAssertEqual(index.targetDuration, 4)

        let mediaM3U8 = MP4SegmentIndexParser.makeHLSMediaPlaylist(index: index, mediaURI: "video.m4s")
        XCTAssertTrue(mediaM3U8.contains("#EXT-X-MAP:URI=\"video.m4s\",BYTERANGE=\"40@0\""))
        XCTAssertTrue(mediaM3U8.contains("#EXT-X-BYTERANGE:10000@96"))
        XCTAssertTrue(mediaM3U8.contains("#EXT-X-BYTERANGE:12345@10096"))
        XCTAssertTrue(mediaM3U8.contains("#EXT-X-ENDLIST"))

        let masterWithAudio = MP4SegmentIndexParser.makeHLSMasterPlaylist(hasAudio: true)
        XCTAssertTrue(masterWithAudio.contains("#EXT-X-MEDIA:TYPE=AUDIO"))
        XCTAssertTrue(masterWithAudio.contains("AUDIO=\"aud\""))

        let masterSilent = MP4SegmentIndexParser.makeHLSMasterPlaylist(hasAudio: false)
        XCTAssertFalse(masterSilent.contains("TYPE=AUDIO"))
    }

    func testLiveHLSRewriterRewritesExtXMapAndSegments() {
        let playlist = """
        #EXTM3U
        #EXT-X-VERSION:7
        #EXT-X-MAP:URI="h12345.m4s"
        #EXTINF:1.0,
        seg001.m4s?token=abc
        """
        let baseURL = URL(string: "https://live.example.com/live-bvc/index.m3u8?auth=1")!
        let rewritten = LocalPlaybackProxyServer.rewriteHLSPlaylist(
            playlist,
            baseURL: baseURL,
            proxyPrefix: "http://127.0.0.1:9999/p/tok"
        )
        XCTAssertTrue(rewritten.contains("#EXT-X-MAP:URI=\"http://127.0.0.1:9999/p/tok/seg?u="))
        XCTAssertTrue(rewritten.contains("\nhttp://127.0.0.1:9999/p/tok/seg?u="))
        XCTAssertFalse(rewritten.contains("URI=\"h12345.m4s\""))
    }

    func testLiveStreamStartupPolicyPrefersHLSForNativeAVPlayer() {
        let flv = LiveStreamCandidate(
            url: URL(string: "https://live.example.com/room.flv")!,
            protocolName: "http_stream", formatName: "flv", codecName: "avc", quality: 10000
        )
        let hls = LiveStreamCandidate(
            url: URL(string: "https://live.example.com/room.m3u8")!,
            protocolName: "http_hls", formatName: "fmp4", codecName: "avc", quality: 10000
        )
        let ordered = LiveStreamStartupPolicy.candidates(from: [flv, hls])
        XCTAssertEqual(ordered.first?.url, hls.url)
    }

    func testLocalPlaybackProxyServerRecoversAfterListenerCancellationAndBackground() async throws {
        let server = LocalPlaybackProxyServer()
        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("proxy-recovery-\(UUID().uuidString).mp4")
        let payload = Data("0123456789abcdef".utf8)
        try payload.write(to: tempFile)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let source = PlaybackSource(
            video: PlaybackStream(primary: tempFile, backups: []),
            audio: nil,
            duration: 10,
            isDASH: false
        )

        // 1. 首次发布并请求回环地址成功。
        let first = try await server.publish(source: source, referer: "https://www.bilibili.com")
        let (firstData, firstResp) = try await URLSession.shared.data(from: first.url)
        XCTAssertEqual((firstResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(firstData, payload)
        await server.revoke(token: first.token)

        // 2. 模拟 iOS 后台挂起回收监听套接字（NWListener 被系统 cancel）。
        await server.simulateListenerCancellationForTesting()
        try? await Task.sleep(for: .milliseconds(50))

        // 再次发布必须自动重建可用监听器，不能继续返回已失效端口导致「无法连接服务器」。
        let second = try await server.publish(source: source, referer: "https://www.bilibili.com")
        let (secondData, secondResp) = try await URLSession.shared.data(from: second.url)
        XCTAssertEqual((secondResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(secondData, payload)
        await server.revoke(token: second.token)

        // 3. 模拟退后台且空闲后回前台：重新发布自动换新监听器并正常响应。
        await server.markDidEnterBackground()
        let third = try await server.publish(source: source, referer: "https://www.bilibili.com")
        let (thirdData, thirdResp) = try await URLSession.shared.data(from: third.url)
        XCTAssertEqual((thirdResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(thirdData, payload)
        await server.revoke(token: third.token)
        await server.resetListener()
    }

    func testLoopbackConnectionErrorDetectsNestedAVFoundationErrors() {
        let direct = URLError(.cannotConnectToHost)
        XCTAssertTrue(MPVMetalViewController.isLoopbackConnectionError(direct))

        let wrapped = NSError(
            domain: "AVFoundationErrorDomain",
            code: -11800,
            userInfo: [NSUnderlyingErrorKey: direct as NSError]
        )
        XCTAssertTrue(MPVMetalViewController.isLoopbackConnectionError(wrapped))

        let unrelated = NSError(domain: "AVFoundationErrorDomain", code: -11828, userInfo: nil)
        XCTAssertFalse(MPVMetalViewController.isLoopbackConnectionError(unrelated))
    }

    func testPlayerViewModelFallsBackToBackupCandidateWhenPrimaryOpenerCannotConnect() async throws {
        let defaults = makeDefaults()
        let json = """
        {
            "quality": 80,
            "accept_quality": [80],
            "accept_description": ["1080P"],
            "durl": [
                {
                    "url": "https://upos-sz-primary.bilivideo.com/v.mp4",
                    "backup_url": ["https://upos-sz-backup.bilivideo.com/v.mp4"],
                    "length": 120000
                }
            ]
        }
        """
        let payload = try JSONDecoder().decode(PlayURLData.self, from: Data(json.utf8))

        var attemptedVideoHosts: [String] = []
        let vm = PlayerViewModel(
            bvid: "BV1FALLBACK",
            cid: 777,
            configuration: .fastStart,
            playbackURLLoader: { _, _ in payload },
            watchProgressReporter: { _, _, _ in },
            progressStore: PlaybackProgressStore(defaults: defaults),
            danmakuLoader: { _ in [] },
            sourceOpener: { _, source, _ in
                let host = source.video.primary.host ?? ""
                attemptedVideoHosts.append(host)
                if host == "upos-sz-primary.bilivideo.com" {
                    throw URLError(.cannotConnectToHost)
                }
            },
            dependencies: .isolated(defaults: defaults)
        )
        defer { vm.stop() }

        await vm.load()
        XCTAssertEqual(attemptedVideoHosts, [
            "upos-sz-primary.bilivideo.com",
            "upos-sz-backup.bilivideo.com"
        ])
        XCTAssertNil(vm.errorMessage, "主 CDN 连接失败后应自动切到备用 CDN 节点成功起播")
    }
}
