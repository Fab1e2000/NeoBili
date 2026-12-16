@testable import NeoBili
@testable import NeoBiliData
@testable import NeoBiliDomain
import Foundation
import Synchronization
import XCTest

final class AccountCacheCastBugFixTests: XCTestCase {

    // MARK: - 1. 离线缓存：可选/空字幕与重复语言字幕去重

    func testOfflineCacheSubtitleResourcesSkipEmptyURLsAndDeduplicateLanguageIDs() throws {
        let json = """
        {
          "subtitle": {
            "subtitles": [
              {"lan": "ai-zh", "lan_doc": "中文（自动生成）", "subtitle_url": ""},
              {"lan": "zh-CN", "lan_doc": "中文1", "subtitle_url": "//aisubtitle.hdslb.com/sub1.json"},
              {"lan": "zh-CN", "lan_doc": "中文2", "subtitle_url": "https://aisubtitle.hdslb.com/sub2.json"}
            ]
          }
        }
        """
        let info = try JSONDecoder().decode(PlayerVideoInfo.self, from: Data(json.utf8))
        let resources = OfflineCachePreparation.subtitleResources(from: info.subtitle)
        XCTAssertEqual(resources.count, 2, "空 subtitle_url 条目应跳过而不失败")
        XCTAssertEqual(Set(resources.map(\.id)).count, 2, "同语言多条字幕必须拥有唯一资源 ID")
        XCTAssertTrue(resources.allSatisfy { $0.url.scheme == "https" })
    }

    func testPlayerVideoInfoDecodesNullSubtitlesGracefully() throws {
        let nullSubtitles = Data(#"{"subtitle":{"subtitles":null}}"#.utf8)
        let decoded = try JSONDecoder().decode(PlayerVideoInfo.self, from: nullSubtitles)
        XCTAssertTrue(OfflineCachePreparation.subtitleResources(from: decoded.subtitle).isEmpty)

        let missingSubtitle = Data(#"{}"#.utf8)
        let decodedMissing = try JSONDecoder().decode(PlayerVideoInfo.self, from: missingSubtitle)
        XCTAssertTrue(OfflineCachePreparation.subtitleResources(from: decodedMissing.subtitle).isEmpty)
    }

    // MARK: - 2. 离线缓存：Content-Encoding 压缩响应期望长度

    func testCompressedDownloadResponseDisablesStrictByteLengthCheck() {
        let url = URL(string: "https://api.bilibili.com/x/v1/dm/list.so?oid=1")!
        let deflate = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Encoding": "deflate", "Content-Length": "1024"]
        )!
        XCTAssertEqual(BackgroundCacheTransport.expectedByteCount(for: deflate), -1)

        let gzip = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Encoding": "gzip", "Content-Length": "512"]
        )!
        XCTAssertEqual(BackgroundCacheTransport.expectedByteCount(for: gzip), -1)

        let identity = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Encoding": "identity", "Content-Length": "2048"]
        )!
        XCTAssertEqual(BackgroundCacheTransport.expectedByteCount(for: identity), 2048)

        let ranged = HTTPURLResponse(
            url: url,
            statusCode: 206,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Range": "bytes 0-99/4096", "Content-Length": "100"]
        )!
        XCTAssertEqual(BackgroundCacheTransport.expectedByteCount(for: ranged), 4096)
    }

    // MARK: - 3. 投屏本地代理：监听器失效后自动重建

    func testLocalMediaProxyRestartsListenerAfterInvalidation() async throws {
        let server = LocalMediaProxyServer()
        defer { Task { await server.stop() } }

        let firstPort = try await server.ensureStarted()
        XCTAssertGreaterThan(firstPort, 0)

        await server.simulateListenerDropForTesting()
        try await Task.sleep(for: .milliseconds(50))

        let restartedPort = try await server.ensureStarted()
        XCTAssertGreaterThan(restartedPort, 0)
    }

    // MARK: - 4. 投屏状态机：中途停止不误判播完、断连可感知与重试、DASH 热切换不跳进度

    private func sampleCastDevice() -> CastDevice {
        CastDevice(
            id: "uuid:tv-1",
            name: "客厅电视",
            location: URL(string: "http://192.168.1.10:8080/desc.xml")!,
            avTransportControlURL: URL(string: "http://192.168.1.10:8080/control/av")!
        )
    }

    @MainActor
    func testCastMidVideoRemoteStopDoesNotTriggerPlaybackEnded() async throws {
        let states = Mutex<[CastTransportState]>([.playing, .stopped])
        let position = Mutex<TimeInterval>(30)
        var endedCount = 0

        let service = CastService(
            startCastingOperation: { _, _ in },
            positionInfoOperation: { _ in
                CastPlaybackPosition(position: position.withLock { $0 }, duration: 600)
            },
            transportStateOperation: { _ in
                states.withLock { list in
                    list.count > 1 ? list.removeFirst() : (list.first ?? .stopped)
                }
            }
        )

        let model = CastSessionModel(service: service, pollInterval: .milliseconds(15), recentDefaults: nil)
        model.onPlaybackEnded = { _ in endedCount += 1 }
        let media = CastMediaRequest(
            id: "video:BV1:1",
            title: "测试视频",
            kind: .video,
            startPosition: 0,
            duration: 600,
            source: .remoteHTTP(url: URL(string: "https://example.invalid/v.mp4")!, headers: [:], mimeType: "video/mp4")
        )

        let started = await model.startCasting(device: sampleCastDevice(), media: media)
        XCTAssertTrue(started)
        try await Task.sleep(for: .milliseconds(100))

        XCTAssertEqual(endedCount, 0, "进度在 30s/600s 时遥控器按停止不应误判为自然播完")
        XCTAssertEqual(model.transportState, .stopped)

        // 当进度接近末尾且变为 stopped 时，应正常触发自然播完回调。
        position.withLock { $0 = 598 }
        states.withLock { $0 = [.playing, .stopped] }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(endedCount, 1)
        _ = await model.stopCasting()
    }

    @MainActor
    func testCastPollingDisconnectTransitionsToRetryableErrorAndResetsScrubbing() async throws {
        let shouldFail = Mutex(true)
        let startPositions = Mutex<[TimeInterval]>([])
        let service = CastService(
            startCastingOperation: { _, media in
                startPositions.withLock { $0.append(media.startPosition) }
            },
            positionInfoOperation: { _ in
                if shouldFail.withLock({ $0 }) { throw URLError(.cannotConnectToHost) }
                return CastPlaybackPosition(position: 120, duration: 600)
            },
            transportStateOperation: { _ in
                if shouldFail.withLock({ $0 }) { throw URLError(.cannotConnectToHost) }
                return .playing
            }
        )

        let model = CastSessionModel(service: service, pollInterval: .milliseconds(15), recentDefaults: nil)
        let media = CastMediaRequest(
            id: "video:BV2:2",
            title: "断连测试",
            kind: .video,
            startPosition: 120,
            duration: 600,
            source: .remoteHTTP(url: URL(string: "https://example.invalid/v.mp4")!, headers: [:], mimeType: "video/mp4")
        )

        _ = await model.startCasting(device: sampleCastDevice(), media: media)
        model.isScrubbing = true
        try await Task.sleep(for: .milliseconds(120))

        guard case .error = model.phase else {
            return XCTFail("连续 3 次轮询失败后应进入错误态")
        }
        XCTAssertFalse(model.isScrubbing, "断连进入错误态必须复位 isScrubbing")

        shouldFail.withLock { $0 = false }
        let retried = await model.retryCurrentMedia()
        XCTAssertTrue(retried)
        XCTAssertEqual(model.phase, .casting)
        XCTAssertEqual(startPositions.withLock { $0.last }, 120, "重试投屏应从断开前进度续播")
        _ = await model.stopCasting()
    }

    @MainActor
    func testDASHHotUpdateIgnoresStalePreSeekPositionBeforeTVSwitchesStream() async throws {
        let reportedPositions = Mutex<[TimeInterval]>([280, 281, 1.5])
        let service = CastService(
            startCastingOperation: { _, _ in },
            positionInfoOperation: { _ in
                let next = reportedPositions.withLock { list in
                    list.count > 1 ? list.removeFirst() : (list.first ?? 1.5)
                }
                return CastPlaybackPosition(position: next, duration: 600)
            },
            transportStateOperation: { _ in .playing }
        )

        let model = CastSessionModel(service: service, pollInterval: .milliseconds(15), recentDefaults: nil)
        let dashSource = CastMediaSource.remoteDualTrack(
            videoURL: URL(string: "https://example.invalid/v.m4s")!,
            audioURL: URL(string: "https://example.invalid/a.m4s")!,
            headers: [:]
        )
        let media = CastMediaRequest(
            id: "video:BV3:3",
            title: "DASH 投屏",
            kind: .video,
            startPosition: 300,
            duration: 600,
            source: dashSource
        )

        let started = await model.startCasting(device: sampleCastDevice(), media: media)
        XCTAssertTrue(started)
        try await Task.sleep(for: .milliseconds(90))

        // 旧流的 280s/281s 必须被忽略（不能跳到 580s），等到新流归零报 1.5s 后才更新为 301.5s。
        XCTAssertEqual(model.currentTime, 301.5, accuracy: 0.1)
        _ = await model.stopCasting()
    }

    // MARK: - 5. 账号重登：弹窗关闭取消调用 Task 不中断个人资料拉取

    @MainActor
    func testCompleteSMSLoginProfileRefreshSurvivesCallerCancellation() async throws {
        let pending = PendingModelResult<AccountProfilePayload>()
        let suite = "neobili.bugfix.account.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let client = AccountSessionClient(
            credentials: { .init(hasCredentials: false) },
            save: { _, _ in },
            clear: {},
            profile: { await pending.value() },
            saveSMS: { _, _, _ in }
        )
        let account = AccountStore(client: client, defaults: defaults, likeStore: VideoLikeStore(), monitorNetwork: false)
        let expectedSession = account.sessionID
        let credentials = SMSLoginModels.Credentials(
            cookies: .init(sessdata: "s", biliJct: "j", dedeUserID: "42"),
            accessKey: "token"
        )

        let sheetTask = Task {
            try await account.completeSMSLogin(
                credentials,
                expectedSessionID: expectedSession,
                expectedIdentitySession: UUID(),
                authorizationOnly: false
            )
        }
        await waitForPendingRequest { pending.isWaiting }

        // 模拟 AppAuthorizationRecovery 在 sessionID 变化时立即关闭 SMSLoginSheet 取消 sheetTask。
        sheetTask.cancel()
        let payload = try JSONDecoder().decode(
            AccountProfilePayload.self,
            from: Data(#"{"isLogin":true,"mid":42,"uname":"Restored User"}"#.utf8)
        )
        pending.resolve(payload)

        for _ in 0..<50 where account.profile == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(account.profile?.mid, 42)
        XCTAssertEqual(account.profile?.name, "Restored User")
    }

    // MARK: - 6. 短信登录：触发极验验证码时取消不锁定 60 秒重发

    @MainActor
    func testSMSCaptchaChallengeDoesNotLockResendCooldown() async {
        let ctx = SMSLoginModels.Context(
            accountSession: UUID(), headers: [:], buvid: "b", deviceID: "d", loginSession: "s"
        )
        let model = SMSLoginModel(client: .init(
            prepare: { ctx },
            send: { _, _, _, _, _ in
                .captcha(.init(token: "t", gt: "gt", challenge: "ch"))
            }
        ))
        model.phone = "13000000000"
        await model.sendCode()

        XCTAssertNotNil(model.captcha)
        XCTAssertFalse(model.sent)
        XCTAssertLessThanOrEqual(model.resendAt, Date(), "未发送短信仅要求人机验证时不应进入 60 秒冷却")
    }

    // MARK: - 7. WBI 签名：北京时间跨日与失败冷却/失效重试

    func testWBICacheFreshnessFollowsBeijingMidnightBoundary() {
        // 2026-01-01 23:59:00 +0800 (UTC 15:59) vs 2026-01-02 00:01:00 +0800 (UTC 16:01)
        let beforeMidnight = Date(timeIntervalSince1970: 1_767_283_140)
        let afterMidnight = Date(timeIntervalSince1970: 1_767_283_260)
        XCTAssertFalse(
            WBISigner.isCacheFresh(savedAt: beforeMidnight, now: afterMidnight),
            "跨北京时间零点应立即过期"
        )

        // 同一北京时间自然日内（00:05 vs 23:55）应保持有效
        let sameDayEarly = Date(timeIntervalSince1970: 1_767_283_500)
        let sameDayLate = Date(timeIntervalSince1970: 1_767_369_300)
        XCTAssertTrue(WBISigner.isCacheFresh(savedAt: sameDayEarly, now: sameDayLate))
    }

    func testAPIClientInvalidatesAndRetriesOnceOnWBIRiskRejection() async throws {
        let signCalls = Mutex(0)
        let invalidations = Mutex(0)
        let requestCalls = Mutex(0)

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WBIRetryStubProtocol.self]
        WBIRetryStubProtocol.handler = { request in
            let attempt = requestCalls.withLock { count -> Int in
                count += 1
                return count
            }
            let body: String = attempt == 1
                ? #"{"code":-352,"message":"风控校验失败"}"#
                : #"{"code":0,"message":"0","data":{"ok":true}}"#
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            return (Data(body.utf8), response)
        }
        defer { WBIRetryStubProtocol.handler = nil }

        let identity = TestNetworking.identity()
        let client = APIClient(
            transport: HTTPTransport(
                session: URLSession(configuration: config),
                diagnostics: RecommendationDiagnostics(enabled: { false }),
                observeResponse: { _, _ in }
            ),
            authentication: { await identity.authenticatedRequestSnapshot() },
            appAuthentication: { await identity.appAccount() },
            appHeaders: { try await identity.appRequestHeaders(expectedSessionID: $0) },
            signWebParameters: { params in
                let call = signCalls.withLock { count -> Int in
                    count += 1
                    return count
                }
                var signed = params
                signed["w_rid"] = "sig-\(call)"
                return signed
            },
            invalidateWebSigner: {
                invalidations.withLock { $0 += 1 }
            }
        )

        struct Reply: Decodable { let ok: Bool }
        let reply: Reply = try await client.get(path: "x/web-interface/wbi/test", requiresWBI: true)
        XCTAssertTrue(reply.ok)
        XCTAssertEqual(invalidations.withLock { $0 }, 1)
        XCTAssertEqual(signCalls.withLock { $0 }, 2)
        XCTAssertEqual(requestCalls.withLock { $0 }, 2)
    }

    // MARK: - 8. 稍后再看：非空下拉刷新失败走回调提示且不阻断分页

    @MainActor
    func testWatchLaterStageRefreshFailureReportsViaCallbackWithoutBlockingPagination() async throws {
        let sessionID = UUID()
        let item = try JSONDecoder().decode(
            WatchLaterItem.self,
            from: Data(#"{"aid":1,"bvid":"BV1test","cid":11,"title":"视频1"}"#.utf8)
        )
        let shouldFail = Mutex(false)
        let model = WatchLaterModel(client: .init(
            load: { _, _, _ in
                if shouldFail.withLock({ $0 }) { throw URLError(.timedOut) }
                return WatchLaterListPage(items: [item], nextKey: "next-1", splitKey: "", hasMore: true)
            },
            remove: { _, _ in },
            session: { sessionID }
        ))

        await model.loadInitial()
        XCTAssertEqual(model.items.count, 1)
        XCTAssertNil(model.errorMessage)

        shouldFail.withLock { $0 = true }
        var toastMessage: String?
        let ok = await model.stageRefresh(onFailure: { toastMessage = $0 })
        XCTAssertFalse(ok)
        XCTAssertNotNil(toastMessage, "非空下拉刷新失败应通过 Toast 回调提示用户")
        XCTAssertNil(model.errorMessage, "不得污染分页 errorMessage 阻断后续加载")
    }
}

private final class WBIRetryStubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) throws -> (Data, URLResponse))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        do {
            let (data, response) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
