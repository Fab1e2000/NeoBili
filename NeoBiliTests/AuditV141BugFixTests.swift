import Compression
import Foundation
import Synchronization
import XCTest
@testable import NeoBili
@testable import NeoBiliData
@testable import NeoBiliDomain

final class AuditV141BugFixTests: XCTestCase {

    // MARK: - B-02: WBISigner invalidate() generation guard

    func testWBISignerInvalidatePreventsInFlightStaleKeyFromOverwritingCache() async throws {
        let suite = "neobili.audit.wbi.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let oldKey = (
            img: "0123456789abcdef0123456789abcdef",
            sub: "fedcba9876543210fedcba9876543210"
        )
        let freshKey = (
            img: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            sub: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        )
        let expectedFreshMixin = try WBISigner.makeMixinKey(imgKey: freshKey.img, subKey: freshKey.sub)

        let gate = AuditAsyncGate()
        let callCount = Mutex(0)
        WBIStubURLProtocol.handler.withLock {
            $0 = { request in
                let index = callCount.withLock { value -> Int in
                    value += 1
                    return value
                }
                if index == 1 {
                    gate.signalStarted()
                    gate.waitUntilReleased()
                    return (Self.navJSON(img: oldKey.img, sub: oldKey.sub), 200)
                }
                return (Self.navJSON(img: freshKey.img, sub: freshKey.sub), 200)
            }
        }
        defer { WBIStubURLProtocol.handler.withLock { $0 = nil } }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WBIStubURLProtocol.self]
        let session = URLSession(configuration: config)
        let signer = WBISigner(
            session: session,
            defaults: defaults,
            cookieHeader: { "" },
            nowProvider: { Date(timeIntervalSince1970: 1_700_000_000) }
        )

        let firstSign = Task {
            try await signer.sign(params: ["foo": "bar"])
        }
        await gate.waitUntilStarted()

        await signer.invalidate()
        gate.release()

        _ = try? await firstSign.value
        let signed = try await signer.sign(params: ["foo": "bar"])
        XCTAssertNotNil(signed["w_rid"])
        XCTAssertEqual(defaults.string(forKey: "neobili.wbi.mixinKey"), expectedFreshMixin)
    }

    // MARK: - B-03: AppTicketService short TTL cooldown

    func testAppTicketShortTTLDoesNotTriggerRefreshStorm() async {
        let headers = ["buvid": "fake-device", "x-bili-device-bin": Data([8, 1]).base64EncodedString()]
        let now = Mutex<TimeInterval>(10_000)
        let calls = Mutex(0)

        func makeReply(_ ticket: String, ttl: Int) -> (Data, URLResponse) {
            (
                AppProto.frame(AppProto.string(1, ticket) + AppProto.integer(2, 1) + AppProto.integer(3, ttl)),
                HTTPURLResponse(
                    url: URL(string: "https://grpc.biliapi.net")!,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["grpc-status": "0"]
                )!
            )
        }

        let service = AppTicketService(
            credentials: .memory(),
            transport: { _ in
                let count = calls.withLock { $0 += 1; return $0 }
                return makeReply("short-\(count)", ttl: 600)
            },
            clock: { now.withLock { $0 } },
            jitter: { 0 }
        )

        _ = await service.cachedTicket(scope: "s", headers: headers, accessKey: nil)
        await service.awaitPendingForTesting()
        XCTAssertEqual(calls.withLock { $0 }, 1)

        // Within short-TTL cooldown (300s), repeated reads must not spawn new refreshes.
        for _ in 0..<5 {
            now.withLock { $0 += 10 }
            let ticket = await service.cachedTicket(scope: "s", headers: headers, accessKey: nil)
            await service.awaitPendingForTesting()
            XCTAssertEqual(ticket, "short-1")
        }
        XCTAssertEqual(calls.withLock { $0 }, 1)

        // Explicit server invalidation (status == "1") must bypass the short-TTL cooldown.
        await service.observe(status: "1", scope: "s")
        await service.awaitPendingForTesting()
        XCTAssertEqual(calls.withLock { $0 }, 2)
    }

    // MARK: - B-09: LocalPlaybackProxyServer HLS segment allowlist

    func testLocalPlaybackProxyServerBlocksUntrustedAndPrivateSegmentURLs() {
        let baseURL = URL(string: "https://d1--cn-gotcha04.bilivideo.com/live-bvc/index.m3u8")!
        let playlist = """
        #EXTM3U
        #EXT-X-MAP:URI="http://127.0.0.1:8080/secret.m4s"
        #EXT-X-KEY:METHOD=AES-128,URI="http://192.168.1.1/key.bin"
        #EXTINF:1.0,
        seg001.m4s
        #EXTINF:1.0,
        https://evil.example.org/steal.m4s
        """
        let rewritten = LocalPlaybackProxyServer.rewriteHLSPlaylist(
            playlist,
            baseURL: baseURL,
            proxyPrefix: "http://127.0.0.1:9999/p/tok"
        )
        XCTAssertTrue(rewritten.contains("#EXT-X-MAP:URI=\"http://127.0.0.1:9999/p/tok/blocked\""))
        XCTAssertTrue(rewritten.contains("URI=\"http://127.0.0.1:9999/p/tok/blocked\""))
        XCTAssertTrue(rewritten.contains("\nhttp://127.0.0.1:9999/p/tok/seg?u="))
        XCTAssertTrue(rewritten.contains("\nhttp://127.0.0.1:9999/p/tok/blocked\n"))
        XCTAssertFalse(
            LocalPlaybackProxyServer.isAllowedSegmentURL(
                URL(string: "http://10.0.0.1/internal.m4s")!,
                streamOrigin: baseURL
            )
        )
        XCTAssertTrue(
            LocalPlaybackProxyServer.isAllowedSegmentURL(
                URL(string: "https://d1--cn-gotcha04.bilivideo.com/live-bvc/seg001.m4s")!,
                streamOrigin: baseURL
            )
        )
    }

    // MARK: - B-10: LiveDanmakuFrameDecoding protover == 3 (Brotli)

    func testLiveDanmakuProtover3BrotliFrameDecodesConcatenatedPackets() throws {
        var popBody = Data()
        var bigEndianPop = UInt32(12345).bigEndian
        withUnsafeBytes(of: &bigEndianPop) { popBody.append(contentsOf: $0) }
        let innerPop = LivePacketCodec.packet(op: 3, protover: 0, seq: 0, body: popBody)
        let innerAuth = LivePacketCodec.packet(op: 8, protover: 0, seq: 0, body: Data("{\"code\":0}".utf8))
        let concatenated = innerPop + innerAuth

        let compressed = try XCTUnwrap(Self.compressBrotli(concatenated))
        let outerFrame = LivePacketCodec.packet(op: 5, protover: 3, seq: 0, body: compressed)

        let decoded = LiveDanmakuFrameDecoding.decode(outerFrame)
        XCTAssertEqual(decoded.count, 2)
        if case .event(.popularity(let value)) = decoded[0] {
            XCTAssertEqual(value, 12345)
        } else {
            XCTFail("Expected popularity event from Brotli frame")
        }
        if case .authenticated = decoded[1] {
            // OK
        } else {
            XCTFail("Expected authenticated event from Brotli frame")
        }
    }

    // MARK: - B-11: DeviceIdentity SPI status/code validation

    func testDeviceIdentityRejectsInvalidSPIStatusAndCode() async throws {
        let suite = "neobili.audit.spi.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let badCodeJSON = Data(#"{"code":-412,"data":{"b_3":"BAD_B3","b_4":"BAD_B4"}}"#.utf8)
        let identityBadCode = DeviceIdentity(
            defaults: defaults,
            credentials: .memory(),
            allowsNetwork: true,
            rawTransport: { request in
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (badCodeJSON, response)
            },
            networkSnapshot: { .init(connection: .unknown) },
            purgeCookies: {}
        )
        await identityBadCode.warmUp()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertNil(defaults.string(forKey: "neobili.device.buvid3"))
        XCTAssertNil(defaults.string(forKey: "neobili.device.buvid4"))

        let okJSON = Data(#"{"code":0,"data":{"b_3":"BAD_HTTP_B3","b_4":"BAD_HTTP_B4"}}"#.utf8)
        let identityBadHTTP = DeviceIdentity(
            defaults: defaults,
            credentials: .memory(),
            allowsNetwork: true,
            rawTransport: { request in
                let response = HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!
                return (okJSON, response)
            },
            networkSnapshot: { .init(connection: .unknown) },
            purgeCookies: {}
        )
        await identityBadHTTP.warmUp()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertNil(defaults.string(forKey: "neobili.device.buvid3"))
        XCTAssertNil(defaults.string(forKey: "neobili.device.buvid4"))
    }

    // MARK: - B-18: SearchViewModel preserves initialPageLimit in loadMore

    @MainActor
    func testSearchViewModelPreservesInitialPageLimitDuringLoadMore() async throws {
        func item(_ id: String) throws -> SearchResultItem {
            try JSONDecoder().decode(SearchResultItem.self, from: Data("""
            {"bvid":"\(id)","title":"t","author":"a","pic":"","duration":"1:00","play":1}
            """.utf8))
        }
        let first = try item("BV1")
        let second = try item("BV2")
        let model = SearchViewModel(searchVideos: { _, page in
            switch page {
            case 1: return SearchResultPage(result: [first], numPages: 2)
            default: return SearchResultPage(result: [second], numPages: 50)
            }
        }, recordHistory: { _ in })

        model.submit(keyword: "swift")
        for _ in 0..<100 where model.isLoading { await Task.yield() }
        XCTAssertTrue(model.hasMore)

        await model.loadMore()
        XCTAssertEqual(model.results.map(\.bvid), ["BV1", "BV2"])
        XCTAssertFalse(model.hasMore)
    }

    // MARK: - B-19: patchHEV1ToHVC1IfNeeded box boundary + hvcC verification

    func testPatchHEV1OnlyModifiesValidVisualSampleEntryWithHVCC() {
        // 1. Metadata containing "hev1" without valid sample entry box & hvcC must remain untouched.
        var metadata = Data(repeating: 0x20, count: 120)
        metadata.replaceSubrange(16..<20, with: Data("hev1".utf8))
        let originalMetadata = metadata
        LocalPlaybackProxyServer.patchHEV1ToHVC1IfNeeded(&metadata)
        XCTAssertEqual(metadata, originalMetadata)

        // 2. Valid 98-byte hev1 VisualSampleEntry box containing an hvcC child box at offset 86.
        var sampleEntry = Data(repeating: 0x00, count: 98)
        let boxSize: UInt32 = 98
        sampleEntry[0] = UInt8((boxSize >> 24) & 0xFF)
        sampleEntry[1] = UInt8((boxSize >> 16) & 0xFF)
        sampleEntry[2] = UInt8((boxSize >> 8) & 0xFF)
        sampleEntry[3] = UInt8(boxSize & 0xFF)
        sampleEntry.replaceSubrange(4..<8, with: Data("hev1".utf8))
        sampleEntry.replaceSubrange(90..<94, with: Data("hvcC".utf8))

        var wrapped = Data(repeating: 0x11, count: 16) + sampleEntry
        LocalPlaybackProxyServer.patchHEV1ToHVC1IfNeeded(&wrapped)
        XCTAssertEqual(Data(wrapped[20..<24]), Data("hvc1".utf8))
    }

    // MARK: - Helpers

    private static func navJSON(img: String, sub: String) -> Data {
        Data("""
        {"code":0,"data":{"wbi_img":{"img_url":"https://i0.hdslb.com/bfs/wbi/\(img).png","sub_url":"https://i0.hdslb.com/bfs/wbi/\(sub).png"}}}
        """.utf8)
    }

    private static func compressBrotli(_ input: Data) -> Data? {
        let capacity = max(64, input.count * 2)
        let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
        defer { dst.deallocate() }
        let encodedSize = input.withUnsafeBytes { rawBuffer -> Int in
            guard let src = rawBuffer.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return compression_encode_buffer(dst, capacity, src, input.count, nil, COMPRESSION_BROTLI)
        }
        guard encodedSize > 0 else { return nil }
        return Data(bytes: dst, count: encodedSize)
    }
}

private final class AuditAsyncGate: @unchecked Sendable {
    private let lock = NSLock()
    private var started = false
    private var startContinuations: [CheckedContinuation<Void, Never>] = []
    private let releaseSemaphore = DispatchSemaphore(value: 0)

    func signalStarted() {
        lock.lock()
        started = true
        let continuations = startContinuations
        startContinuations.removeAll()
        lock.unlock()
        for continuation in continuations {
            continuation.resume()
        }
    }

    func waitUntilStarted() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if started {
                lock.unlock()
                continuation.resume()
            } else {
                startContinuations.append(continuation)
                lock.unlock()
            }
        }
    }

    func waitUntilReleased() {
        releaseSemaphore.wait()
    }

    func release() {
        releaseSemaphore.signal()
    }
}

private final class WBIStubURLProtocol: URLProtocol, @unchecked Sendable {
    static let handler = Mutex<(@Sendable (URLRequest) -> (Data, Int))?>(nil)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let current = Self.handler.withLock { $0 }
        let request = self.request
        DispatchQueue.global(qos: .userInitiated).async {
            guard let current, let url = request.url else {
                self.client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            let (data, status) = current(request)
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: data)
            self.client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}
