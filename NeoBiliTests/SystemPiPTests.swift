import CoreMedia
import Foundation
import NeoBiliDomain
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

    func testDefaultPlaybackWindowSettingIsEnabled() {
        let defaults = makeDefaults()
        XCTAssertTrue(PlaybackWindowSettings.defaultValue)
        XCTAssertTrue(PlaybackWindowSettings.isEnabled(in: defaults))
    }

    func testInAppDismissPolicyMatchesUnifiedPiPRules() {
        // 开启小窗 + 播放中 -> 区分点播与直播
        XCTAssertEqual(
            PiPPolicy.inAppDismissMode(miniPlayerEnabled: true, hasMedia: true, isPlaying: true, isLive: false, isCasting: false),
            .video
        )
        XCTAssertEqual(
            PiPPolicy.inAppDismissMode(miniPlayerEnabled: true, hasMedia: true, isPlaying: true, isLive: true, isCasting: false),
            .live
        )
        // 暂停或尚未开播 -> 绝不弹小窗
        XCTAssertNil(
            PiPPolicy.inAppDismissMode(miniPlayerEnabled: true, hasMedia: true, isPlaying: false, isLive: false, isCasting: false)
        )
        // 关闭小窗开关 -> 不弹小窗
        XCTAssertNil(
            PiPPolicy.inAppDismissMode(miniPlayerEnabled: false, hasMedia: true, isPlaying: true, isLive: false, isCasting: false)
        )
        // 投屏中 -> 不受总开关限制，也无论暂停与否，App 内退出均展示占位小窗
        XCTAssertEqual(
            PiPPolicy.inAppDismissMode(miniPlayerEnabled: false, hasMedia: true, isPlaying: false, isLive: false, isCasting: true),
            .castingPlaceholder
        )
    }

    func testBackgroundAutoPiPPolicyAndBackgroundDismissal() {
        XCTAssertTrue(
            PiPPolicy.allowsAutomaticBackgroundPiP(
                miniPlayerEnabled: true, hasMedia: true, isExpanded: true, isPlaying: true, isCasting: false
            )
        )
        // 投屏中切出应用绝不自动弹占位小窗
        XCTAssertFalse(
            PiPPolicy.allowsAutomaticBackgroundPiP(
                miniPlayerEnabled: true, hasMedia: true, isExpanded: true, isPlaying: true, isCasting: true
            )
        )
        // 开关关闭时切出应用不弹画中画（仅保留后台纯音频）
        XCTAssertFalse(
            PiPPolicy.allowsAutomaticBackgroundPiP(
                miniPlayerEnabled: false, hasMedia: true, isExpanded: true, isPlaying: true, isCasting: false
            )
        )
        // 暂停时不弹画中画
        XCTAssertFalse(
            PiPPolicy.allowsAutomaticBackgroundPiP(
                miniPlayerEnabled: true, hasMedia: true, isExpanded: true, isPlaying: false, isCasting: false
            )
        )
        // 仅投屏占位小窗在切出 App 时自动收起；普通视频与直播画中画无缝延续到应用外
        XCTAssertTrue(PiPPolicy.shouldDismissOnAppBackground(activeMode: .castingPlaceholder))
        XCTAssertFalse(PiPPolicy.shouldDismissOnAppBackground(activeMode: .video))
        XCTAssertFalse(PiPPolicy.shouldDismissOnAppBackground(activeMode: .live))
    }

    func testCloseActionDistinguishesMediaCastRestoreProgrammaticAndLock() {
        XCTAssertEqual(
            PiPPolicy.closeAction(activeMode: .video, wasRestoreRequested: false, wasProgrammaticStop: false, isScreenLocked: false),
            .closeMediaSession
        )
        XCTAssertEqual(
            PiPPolicy.closeAction(activeMode: .live, wasRestoreRequested: false, wasProgrammaticStop: false, isScreenLocked: false),
            .closeMediaSession
        )
        // 投屏占位小窗点 × 只关小窗，不打断电视投屏
        XCTAssertEqual(
            PiPPolicy.closeAction(activeMode: .castingPlaceholder, wasRestoreRequested: false, wasProgrammaticStop: false, isScreenLocked: false),
            .dismissCastingPlaceholderOnly
        )
        // 恢复全屏、程序切源或锁屏均不触发关闭会话
        XCTAssertEqual(
            PiPPolicy.closeAction(activeMode: .video, wasRestoreRequested: true, wasProgrammaticStop: false, isScreenLocked: false),
            .none
        )
        XCTAssertEqual(
            PiPPolicy.closeAction(activeMode: .video, wasRestoreRequested: false, wasProgrammaticStop: true, isScreenLocked: false),
            .none
        )
        XCTAssertEqual(
            PiPPolicy.closeAction(activeMode: .video, wasRestoreRequested: false, wasProgrammaticStop: false, isScreenLocked: true),
            .none
        )
    }

    func testPlayerVideoOutputStateArbitratesMetalAndPiP() {
        var state = PlayerVideoOutputState()
        XCTAssertTrue(state.isMetalVideoEnabled)
        XCTAssertTrue(state.isEnabled)

        // 进入系统画中画且 App 退到后台：关闭前台 Metal，保持画中画输出活跃
        state.presentation = .mini
        state.isPiPActive = true
        state.isBackgrounded = true
        XCTAssertFalse(state.isMetalVideoEnabled)
        XCTAssertTrue(state.isEnabled)

        // 未开启画中画退后台（或锁屏）：关闭视频输出，只保留后台音频
        state.isPiPActive = false
        state.presentation = .page
        state.isBackgrounded = true
        XCTAssertFalse(state.isMetalVideoEnabled)
        XCTAssertFalse(state.isEnabled)
    }

    func testSampleBufferBuilderDimensionsAndPlaceholderBuffers() {
        let landscape = PiPSampleBufferBuilder.targetSize(forAspectRatio: 16.0 / 9.0)
        XCTAssertEqual(landscape.width, 640)
        XCTAssertEqual(landscape.height, 360)

        let portrait = PiPSampleBufferBuilder.targetSize(forAspectRatio: 9.0 / 16.0)
        XCTAssertEqual(portrait.width, 360)
        XCTAssertEqual(portrait.height, 640)

        let black = PiPSampleBufferBuilder.makeBlackSampleBuffer(aspectRatio: 16.0 / 9.0)
        XCTAssertNotNil(black)
        if let black, let imageBuffer = CMSampleBufferGetImageBuffer(black) {
            XCTAssertEqual(CVPixelBufferGetWidth(imageBuffer), 640)
            XCTAssertEqual(CVPixelBufferGetHeight(imageBuffer), 360)
        }

        let castBuffer = PiPSampleBufferBuilder.makeCastingPlaceholderSampleBuffer(
            title: "测试投屏视频标题",
            deviceName: "客厅电视",
            isPlaying: true,
            isConnecting: false
        )
        XCTAssertNotNil(castBuffer)
        if let castBuffer, let imageBuffer = CMSampleBufferGetImageBuffer(castBuffer) {
            XCTAssertEqual(CVPixelBufferGetWidth(imageBuffer), 640)
            XCTAssertEqual(CVPixelBufferGetHeight(imageBuffer), 360)
        }
    }

    func testStoreDismissalOnlyKeepsPlayingMediaOrActiveCast() async throws {
        let defaults = makeDefaults()
        defaults.set(true, forKey: PlaybackWindowSettings.storageKey)
        defaults.set(true, forKey: DetailPlaybackSettings.storageKey)
        let store = NowPlayingStore(defaults: defaults, dependencies: .isolated(defaults: defaults))
        defer { store.close() }

        // 1. 暂停态退出：即使开启小窗播放也直接关闭会话
        store.open(.init(bvid: "BV1PAUSED", cid: 11, title: "暂停测试"), from: "card-1")
        let pausedPlayer = try XCTUnwrap(store.player)
        pausedPlayer.session.onEvent?(.playing(false))
        store.dismissVideoPage()
        store.finishDismissal()
        XCTAssertFalse(store.hasMedia)
        XCTAssertFalse(store.isMiniPlayerPresented)

        // 2. 播放态退出：保留会话并切到小窗态，随后恢复展开回全屏页
        store.open(.init(bvid: "BV1PLAYING", cid: 12, title: "播放测试"), from: "card-2")
        let playingPlayer = try XCTUnwrap(store.player)
        playingPlayer.session.onEvent?(.playing(true))
        store.dismissVideoPage()
        store.finishDismissal()
        XCTAssertTrue(store.hasMedia)
        XCTAssertTrue(store.isMiniPlayerPresented)
        XCTAssertEqual(playingPlayer.session.surfacePresentation, .mini)

        store.expandFromPiP()
        XCTAssertTrue(store.isExpanded)
        XCTAssertFalse(store.isMiniPlayerPresented)
        XCTAssertEqual(playingPlayer.session.surfacePresentation, .page)

        // 3. 关闭总开关但在投屏中退出：仍保留会话供投屏占位小窗使用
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
        XCTAssertTrue(store.hasMedia)
        XCTAssertTrue(store.isMiniPlayerPresented)
    }

    func testMP4SegmentIndexParserAndHLSPlaylistGeneration() {
        // 构造标准 ftyp (16B) + moov (24B) + sidx v0 (含 2 个分片)
        var data = Data()
        func appendBE32(_ value: UInt32) {
            var big = value.bigEndian
            withUnsafeBytes(of: &big) { data.append(contentsOf: $0) }
        }
        func appendBE16(_ value: UInt16) {
            var big = value.bigEndian
            withUnsafeBytes(of: &big) { data.append(contentsOf: $0) }
        }

        // ftyp (16 bytes)
        appendBE32(16)
        data.append(contentsOf: "ftyp".utf8)
        data.append(contentsOf: Data(repeating: 0, count: 8))
        // moov (24 bytes) -> initEnd = 40
        appendBE32(24)
        data.append(contentsOf: "moov".utf8)
        data.append(contentsOf: Data(repeating: 0, count: 16))
        // sidx v0: header(8) + ver/flags(4) + refID(4) + timescale(4) + ept(4) + firstOffset(4) + reserved(2) + count(2) + 2*12 = 56 bytes
        appendBE32(56)
        data.append(contentsOf: "sidx".utf8)
        appendBE32(0)           // version 0 + flags 0
        appendBE32(1)           // reference_ID
        appendBE32(1000)        // timescale = 1000
        appendBE32(0)           // earliest_presentation_time
        appendBE32(0)           // first_offset = 0 (starts right after sidx end = 96)
        appendBE16(0)           // reserved
        appendBE16(2)           // reference_count = 2
        // segment 0: size 10000, duration 2000 (2.0s)
        appendBE32(10_000)
        appendBE32(2_000)
        appendBE32(0x8000_0000)
        // segment 1: size 12345, duration 3500 (3.5s)
        appendBE32(12_345)
        appendBE32(3_500)
        appendBE32(0x8000_0000)

        // 截断头部时应返回 needsMoreBytes(96)
        let truncated = MP4SegmentIndexParser.parse(headerData: data.prefix(60))
        XCTAssertEqual(truncated, .needsMoreBytes(requiredByteCount: 96))

        // 完整头部应准确解析出 init 和 2 个分片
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
}
