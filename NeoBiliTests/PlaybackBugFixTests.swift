import AVFoundation
import Foundation
import MediaPlayer
import NeoBiliDomain
import UIKit
import XCTest
@testable import NeoBili

private final class TruncatingUpstreamProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 206,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Type": "video/mp4",
                "Content-Length": "131072",
                "Content-Range": "bytes 0-131071/131072"
            ]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(repeating: 0xAB, count: 4096))
        client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
    }

    override func stopLoading() {}
}

@MainActor
final class PlaybackBugFixTests: XCTestCase {
    func testFirstFrameRestartsOnlyUnexpectedlyPausedPlayback() {
        XCTAssertTrue(MPVMetalViewController.shouldResumeAtFirstFrame(wantsPlaying: true, status: .paused))
        XCTAssertFalse(MPVMetalViewController.shouldResumeAtFirstFrame(wantsPlaying: false, status: .paused))
        XCTAssertFalse(MPVMetalViewController.shouldResumeAtFirstFrame(
            wantsPlaying: true, status: .waitingToPlayAtSpecifiedRate
        ))
        XCTAssertFalse(MPVMetalViewController.shouldResumeAtFirstFrame(wantsPlaying: true, status: .playing))
    }

    func testDASHInitReusesOnlyVerifiedPrefix() throws {
        let response = HTTPURLResponse(url: try XCTUnwrap(URL(string: "https://example.org/video")),
                                       statusCode: 206, httpVersion: nil,
                                       headerFields: ["Content-Range": "bytes 0-3/100"])
        let prefix = Data([1, 2, 3, 4])
        typealias Segment = LocalPlaybackProxyServer.InitSegment
        let segment = try XCTUnwrap(Segment(prefix: prefix, response: response, range: 0..<2))
        XCTAssertEqual(segment.data, Data([1, 2]))
        XCTAssertEqual(segment.rangeHeader, "bytes=0-1")
        XCTAssertEqual(segment.contentRange, "bytes 0-1/100")
        XCTAssertNil(Segment(prefix: prefix, response: response, range: 0..<5))
        XCTAssertNil(Segment(prefix: Data([1]), response: response, range: 0..<1))
        XCTAssertNil(Segment(prefix: prefix, response: nil, range: 0..<1))
    }

    private func makeDefaults() -> UserDefaults {
        let suite = "neobili.playback-bugfix-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func makePlayURLData(durationSeconds: Int = 600) throws -> PlayURLData {
        let json = """
        {
          "quality": 80,
          "durl": [
            { "url": "https://upos-sz-mirrorcos.bilivideo.com/sample.mp4", "length": \(durationSeconds * 1000), "size": 1024 }
          ]
        }
        """
        return try JSONDecoder().decode(PlayURLData.self, from: Data(json.utf8))
    }

    // MARK: - #9-2 & #9-7: 起播定位解锁与快速 seek 取消防回跳

    func testShouldAcceptSeekCompletionRejectsCancelledAndStaleCallbacks() {
        XCTAssertTrue(
            MPVMetalViewController.shouldAcceptSeekCompletion(
                finished: true,
                isStopped: false,
                currentOpenGeneration: 2,
                callbackOpenGeneration: 2,
                currentSeekGeneration: 5,
                callbackSeekGeneration: 5
            )
        )
        // 被后续 seek 中断的旧回调 finished == false 必须丢弃
        XCTAssertFalse(
            MPVMetalViewController.shouldAcceptSeekCompletion(
                finished: false,
                isStopped: false,
                currentOpenGeneration: 2,
                callbackOpenGeneration: 2,
                currentSeekGeneration: 5,
                callbackSeekGeneration: 5
            )
        )
        // 已发起更新一次 seek 时的迟到回调必须丢弃
        XCTAssertFalse(
            MPVMetalViewController.shouldAcceptSeekCompletion(
                finished: true,
                isStopped: false,
                currentOpenGeneration: 2,
                callbackOpenGeneration: 2,
                currentSeekGeneration: 6,
                callbackSeekGeneration: 5
            )
        )
        // 换源或已停止后的回调必须丢弃
        XCTAssertFalse(
            MPVMetalViewController.shouldAcceptSeekCompletion(
                finished: true,
                isStopped: false,
                currentOpenGeneration: 3,
                callbackOpenGeneration: 2,
                currentSeekGeneration: 5,
                callbackSeekGeneration: 5
            )
        )
        XCTAssertFalse(
            MPVMetalViewController.shouldAcceptSeekCompletion(
                finished: true,
                isStopped: true,
                currentOpenGeneration: 2,
                callbackOpenGeneration: 2,
                currentSeekGeneration: 5,
                callbackSeekGeneration: 5
            )
        )
    }

    func testInitialSeekCompletedUnlocksResumeStateEvenWhenKeyframeDriftsOverTwoSeconds() async throws {
        let defaults = makeDefaults()
        let payload = try makePlayURLData(durationSeconds: 600)
        let dependencies = PlaybackDependencies.isolated(defaults: defaults)
        let player = PlayerViewModel(
            bvid: "BV1RESUME",
            cid: 101,
            initialStartTime: 120,
            playbackURLLoader: { _, _ in payload },
            sourceOpener: { _, _, _ in },
            dependencies: dependencies
        )
        defer { player.stop() }

        await player.load()
        XCTAssertEqual(player.currentTime, 120, accuracy: 0.01)

        // 首帧之后发送起播定位确认（即使关键帧落点与目标 120s 偏差超过 2s）
        player.session.onEvent?(.firstFrame)
        player.session.onEvent?(.position(116.5))
        player.session.onEvent?(.seekCompleted(116.5))
        player.session.onEvent?(.playing(true))

        XCTAssertEqual(player.currentTime, 116.5, accuracy: 0.01)

        // 解锁后后续正常播放位置不再被 PlaybackResumeState 吞掉
        player.session.onEvent?(.position(117.2))
        XCTAssertEqual(player.currentTime, 117.2, accuracy: 0.01)
    }

    // MARK: - #9-4: 系统画中画锁屏保留听声，点「×」仍正常关闭

    func testSystemPiPCloseActionPreservesSessionWhenPlaybackRemainsActiveOnLock() {
        // 锁屏拆除 PiP 时 Data Protection 通知可能延迟 ~10s（isScreenLocked 仍为 false），
        // 但 AVPlayer 仍在播放（isPlaybackStillActive == true），必须保留会话不断音。
        XCTAssertEqual(
            PiPPolicy.systemPiPCloseAction(
                wasRestoreRequested: false,
                wasProgrammaticStop: false,
                isScreenLocked: false,
                isPlaybackStillActive: true
            ),
            .none
        )
        // 用户点画中画「×」时系统已先暂停 AVPlayer（isPlaybackStillActive == false），仍应关闭会话。
        XCTAssertEqual(
            PiPPolicy.systemPiPCloseAction(
                wasRestoreRequested: false,
                wasProgrammaticStop: false,
                isScreenLocked: false,
                isPlaybackStillActive: false
            ),
            .closeMediaSession
        )
    }

    // MARK: - #9-5: 锁屏 NowPlaying 断点续播同步与缓冲速率归零

    func testSystemNowPlayingCenterRepublishesWhenElapsedDriftsDuringPlayback() {
        var publishedInfos: [[String: Any]] = []
        var now: TimeInterval = 100
        let output = SystemMediaOutput(
            setInfo: { info in
                if let info { publishedInfos.append(info) }
            }
        )
        let center = SystemNowPlayingCenter(
            output: output,
            notifications: NotificationCenter(),
            interruptionObject: nil,
            idleTimer: PlaybackIdleTimer(isApplicationActive: true, setDisabled: { _ in }),
            clock: { now },
            artworkLoader: { _ in UIImage() }
        )

        let sessionID = UUID()
        center.activate(
            sessionID: sessionID,
            metadata: SystemMediaMetadata(identifier: "BV1SYNC", title: "续播测试", artist: "UP"),
            onPlay: {}, onPause: {}, onToggle: {}, onSeek: { _ in }
        )
        // 模拟 .playing(true) 先于真实起播位置到达，此时锁屏发布 elapsed = 0, rate = 1
        center.updatePlaybackState(isPlaying: true, sessionID: sessionID, rate: 1)
        XCTAssertEqual(publishedInfos.last?[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? TimeInterval, 0)

        // 0.1s 后收到实际续播位置 300.0s（非 force），偏差 >= 1.5s 必须立即补发校准
        now += 0.1
        center.updateElapsed(300.0, sessionID: sessionID, force: false)
        XCTAssertEqual(publishedInfos.last?[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? TimeInterval, 300.0)

        // 正常推进（偏差 < 1.5s）不应频繁触发多余 XPC 发布
        let countAfterSync = publishedInfos.count
        now += 1.0
        center.updateElapsed(301.0, sessionID: sessionID, force: false)
        XCTAssertEqual(publishedInfos.count, countAfterSync)
    }

    func testPlayerViewModelSyncsSystemMediaElapsedOnResumeAndFreezesRateWhileBuffering() async throws {
        final class RecordingSystemMedia: SystemMediaControlling {
            var elapsedUpdates: [(value: TimeInterval, force: Bool)] = []
            var stateUpdates: [(isPlaying: Bool, rate: Double)] = []

            func activate(
                sessionID: UUID,
                metadata: SystemMediaMetadata,
                onPlay: @escaping () -> Void,
                onPause: @escaping () -> Void,
                onToggle: @escaping () -> Void,
                onSeek: @escaping (TimeInterval) -> Void
            ) {}
            func deactivate(sessionID: UUID) {}
            func updateDuration(_ value: TimeInterval, sessionID: UUID) {}
            func updateElapsed(_ value: TimeInterval, sessionID: UUID, force: Bool) {
                elapsedUpdates.append((value, force))
            }
            func updatePlaybackState(isPlaying: Bool, sessionID: UUID, rate: Double) {
                stateUpdates.append((isPlaying, rate))
            }
        }

        let defaults = makeDefaults()
        let recorder = RecordingSystemMedia()
        let base = PlaybackDependencies.isolated(defaults: defaults)
        let deps = PlaybackDependencies(
            services: base.services,
            preparation: base.preparation,
            progress: base.progress,
            likes: base.likes,
            relations: base.relations,
            systemMedia: recorder
        )
        let payload = try makePlayURLData(durationSeconds: 600)
        let player = PlayerViewModel(
            bvid: "BV1LOCK",
            cid: 202,
            initialStartTime: 245,
            playbackURLLoader: { _, _ in payload },
            sourceOpener: { _, _, _ in },
            dependencies: deps
        )
        defer { player.stop() }

        player.updateSystemMediaMetadata(title: "测试视频", artist: "UP", artworkURL: nil)
        XCTAssertEqual(recorder.elapsedUpdates.last?.value ?? -1, 245, accuracy: 0.01)
        XCTAssertEqual(recorder.elapsedUpdates.last?.force, true)

        await player.load()
        player.session.onEvent?(.firstFrame)
        player.session.onEvent?(.playing(true))
        XCTAssertEqual(recorder.stateUpdates.last?.isPlaying, true)
        XCTAssertEqual(recorder.stateUpdates.last?.rate ?? -1, 1.0, accuracy: 0.01)

        // 缓冲卡顿时保持 isPlaying == true（锁屏不切回播放图标）但将 rate 置 0 防止时间漂移
        player.session.onEvent?(.buffering(true))
        XCTAssertEqual(recorder.stateUpdates.last?.isPlaying, true)
        XCTAssertEqual(recorder.stateUpdates.last?.rate ?? -1, 0.0, accuracy: 0.01)

        // 缓冲结束恢复原倍速
        player.session.onEvent?(.buffering(false))
        XCTAssertEqual(recorder.stateUpdates.last?.isPlaying, true)
        XCTAssertEqual(recorder.stateUpdates.last?.rate ?? -1, 1.0, accuracy: 0.01)
    }

    // MARK: - #9-6: 应用内悬浮小窗在弹出新 modal 视图时自动保持置顶

    func testFloatingMiniPlayerStaysOnTopWhenModalSubviewIsInsertedIntoWindow() async throws {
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
        controller.updateVisibility(mounted: true, visuallyActive: true)
        let overlayView = try XCTUnwrap(window.subviews.last)

        // 模拟 UIKit 弹出 .sheet / .fullScreenCover 向主 window 顶部插入 UITransitionView
        let simulatedModal = UIView(frame: window.bounds)
        window.addSubview(simulatedModal)

        for _ in 0..<20 where window.subviews.last !== overlayView {
            try? await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertTrue(window.subviews.last === overlayView, "弹出 modal 后悬浮小窗必须自动重回窗口最顶层")
    }

    // MARK: - #9-8: 本地代理在已发送响应头后断流不得拼入 502 错误头

    func testLocalPlaybackProxyDoesNotAppend502HeadersAfterMidStreamUpstreamFailure() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TruncatingUpstreamProtocol.self]
        let upstreamSession = URLSession(configuration: config)
        let proxy = LocalPlaybackProxyServer(upstreamSession: upstreamSession)

        let source = PlaybackSource(
            video: PlaybackStream(primary: URL(string: "https://example.com/stream.mp4")!, backups: []),
            audio: nil,
            duration: 10,
            isDASH: false
        )
        let published = try await proxy.publish(source: source, referer: "https://www.bilibili.com")

        let clientConfig = URLSessionConfiguration.ephemeral
        clientConfig.timeoutIntervalForRequest = 5
        let clientSession = URLSession(configuration: clientConfig)

        var received = Data()
        do {
            let (bytes, _) = try await clientSession.bytes(from: published.url)
            for try await byte in bytes {
                received.append(byte)
            }
        } catch {
            // 连接被代理中止属于预期行为
        }

        await proxy.revoke(token: published.token)
        await proxy.resetListener()
        let marker = Data("HTTP/1.1 502".utf8)
        XCTAssertNil(received.range(of: marker), "已发送响应头后中途断流绝不能把 502 HTTP 头拼进二进制媒体流")
    }

    // MARK: - #9-9: 缓冲暂停弹幕 + 后台推进后回前台清空过期弹幕

    func testDanmakuPausesDuringBufferingAndResumesAfterBuffering() async throws {
        let defaults = makeDefaults()
        let payload = try makePlayURLData(durationSeconds: 120)
        let player = PlayerViewModel(
            bvid: "BV1DMBUF",
            cid: 303,
            playbackURLLoader: { _, _ in payload },
            danmakuLoader: { _ in [DanmakuItem(time: 5, text: "测试弹幕", mode: 1, color: 0xFFFFFF)] },
            sourceOpener: { _, _, _ in },
            dependencies: .isolated(defaults: defaults)
        )
        defer { player.stop() }

        await player.load()
        player.session.onEvent?(.firstFrame)
        player.session.onEvent?(.playing(true))
        player.ensureDanmaku()

        let engine = DanmakuEngine(frame: CGRect(x: 0, y: 0, width: 393, height: 220))
        player.danmaku?.attach(engine)
        XCTAssertFalse(engine.isTimelinePaused)

        player.session.onEvent?(.buffering(true))
        XCTAssertTrue(engine.isTimelinePaused, "缓冲卡顿时弹幕必须暂停")

        player.session.onEvent?(.buffering(false))
        XCTAssertFalse(engine.isTimelinePaused, "缓冲结束后播放中应恢复弹幕")
    }

    func testDanmakuEngineClearsStaleLayersAfterBackgroundTimeAdvance() {
        let engine = DanmakuEngine(frame: CGRect(x: 0, y: 0, width: 393, height: 220))
        engine.prepare(orderedItems: [
            DanmakuItem(time: 10, text: "旧弹幕", mode: 1, color: 0xFFFFFF),
            DanmakuItem(time: 201, text: "新弹幕", mode: 1, color: 0xFFFFFF)
        ], at: 9)

        engine.update(currentTime: 10)
        let visibleBeforeBackground = engine.layer.sublayers?.filter { !$0.isHidden }.count ?? 0
        XCTAssertGreaterThan(visibleBeforeBackground, 0)

        // 模拟退后台听声/画中画期间播放进度从 10s 推进到 200s
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        engine.update(currentTime: 200)

        // 返回前台时应清空 10s 的旧弹幕，不与 201s 新弹幕混叠
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        let visibleAfterForeground = engine.layer.sublayers?.filter { !$0.isHidden }.count ?? 0
        XCTAssertEqual(visibleAfterForeground, 0, "后台继续播放数分钟返回前台后应清空旧弹幕")

        engine.update(currentTime: 201)
        let visibleAtNewTime = engine.layer.sublayers?.filter { !$0.isHidden }.count ?? 0
        XCTAssertEqual(visibleAtNewTime, 1)
    }

    // MARK: - #9-10: 离线缓存无音轨 DASH (.m4s) 必须标记为 isDASH 走本地代理

    func testOfflineSilentM4SIsMarkedAsDASHForLocalProxy() async throws {
        let defaults = makeDefaults()
        let item = OfflineVideo(
            bvid: "BV1SILENT", cid: 404, aid: 404, title: "无音轨离线", partTitle: "",
            author: "UP", cover: nil, duration: 30, groupID: "silent-group", groupTitle: "无音轨", order: 0
        )
        var entry = OfflineCacheEntry(video: item, quality: 80, accountID: nil)
        entry.state = .completed
        let descriptor = OfflinePlaybackDescriptor(
            leaseID: UUID(),
            entry: entry,
            videoURLs: [URL(fileURLWithPath: "/offline/video-0.m4s")],
            audioURL: nil,
            coverURL: nil,
            danmaku: [],
            subtitles: []
        )

        var opened: PlaybackSource?
        let player = PlayerViewModel(
            bvid: item.bvid,
            cid: item.cid,
            offline: descriptor,
            sourceOpener: { _, source, _ in opened = source },
            dependencies: .isolated(defaults: defaults)
        )
        defer { player.stop() }

        await player.load()
        XCTAssertEqual(opened?.isDASH, true, "无音轨离线 .m4s 必须走 DASH 本地代理封装，避免 AVPlayer 直连 .m4s 失败")
    }

    // MARK: - #9-11: 播放器菜单关闭回调正确绑定

    func testPlayerNativeMenuContainerWiresOnMenuCloseCallback() {
        var didClose = false
        let container = PlayerNativeMenuContainerView()
        container.update(
            content: .icon(symbol: "ellipsis", diameter: 32, symbolSize: 16),
            isEnabled: true,
            accessibilityLabel: "更多",
            accessibilityValue: nil,
            accessibilityIdentifier: "player.more",
            preferredElementOrder: .automatic,
            onMenuOpen: {},
            onMenuClose: { didClose = true },
            menuElements: { [] }
        )
        XCTAssertNotNil(container.button.onMenuClose)
        container.button.onMenuClose?()
        XCTAssertTrue(didClose)
    }
}

extension PlaybackBugFixTests {
    @MainActor func testDanmakuHandlesBackgroundThermalNotification() async {
        let engine = DanmakuEngine(frame: .zero)
        await Task.detached {
            NotificationCenter.default.post(name: ProcessInfo.thermalStateDidChangeNotification, object: ProcessInfo.processInfo)
        }.value
        withExtendedLifetime(engine) {}
    }

    @MainActor func testDanmakuHandlesBackgroundPowerNotification() async {
        let engine = DanmakuEngine(frame: .zero)
        await Task.detached {
            NotificationCenter.default.post(name: .NSProcessInfoPowerStateDidChange, object: ProcessInfo.processInfo)
        }.value
        withExtendedLifetime(engine) {}
    }
}
