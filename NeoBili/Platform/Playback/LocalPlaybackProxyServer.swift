import Foundation
import NeoBiliData
import NeoBiliDomain
import Network
import Synchronization
#if canImport(UIKit)
import UIKit
#endif

/// 仅供本机 `AVPlayer` 使用的纯回环（`127.0.0.1`）轻量媒体代理：
/// 1. 将 B 站分离的 DASH `.m4s`（在线与离线缓存）通过 `sidx` 零转码封装为 HLS v7 fMP4 播放列表；
/// 2. 向上游 CDN 注入 `Referer` / `User-Agent`，完整透传 HTTP Range 实现秒级拖动；
/// 3. 重写 B 站直播 `.m3u8`（含 fMP4 直播的 `#EXT-X-MAP` 与 `#EXT-X-KEY`），让 `AVPlayer` 直播原生 HLS。
actor LocalPlaybackProxyServer {
    static let shared = LocalPlaybackProxyServer()
    private static let fileIOQueue = DispatchQueue(
        label: "com.elsterlee.NeoBili.playback-proxy.file-io",
        qos: .userInitiated,
        attributes: .concurrent
    )

    private final class StreamCancelFlag: Sendable {
        let value = Atomic(false)
    }

    struct PublishedPlayback: Sendable {
        let token: String
        let url: URL
    }

    // 只保留当前播放已下载的初始化片段，随路由一起释放。
    struct InitSegment: Sendable {
        let data: Data
        let rangeHeader: String
        let contentRange: String

        init?(prefix: Data, response: HTTPURLResponse?, range: Range<UInt64>) {
            guard let response, response.statusCode == 206,
                  let value = response.value(forHTTPHeaderField: "Content-Range"),
                  let total = UInt64(value.split(separator: "/").last ?? ""),
                  total >= prefix.count, value == "bytes 0-\(prefix.count - 1)/\(total)",
                  !range.isEmpty, range.upperBound <= prefix.count,
                  range.upperBound - range.lowerBound <= 262_144 else { return nil }
            data = prefix.subdata(in: Int(range.lowerBound)..<Int(range.upperBound))
            let bounds = "\(range.lowerBound)-\(range.upperBound - 1)"
            rangeHeader = "bytes=\(bounds)"
            contentRange = "bytes \(bounds)/\(total)"
        }
    }

    private typealias Track = (index: MP4SegmentIndex, segment: InitSegment?)

    private enum Route: Sendable {
        case dashHLS(
            masterPlaylist: Data,
            videoPlaylist: Data,
            audioPlaylist: Data?,
            videoURL: URL,
            audioURL: URL?,
            videoInitRange: Range<UInt64>,
            videoInit: InitSegment?,
            audioInit: InitSegment?,
            headers: [String: String]
        )
        case remoteMedia(url: URL, headers: [String: String], mimeType: String, isHLS: Bool)
        case remoteDualTrackFallback(videoURL: URL, audioURL: URL?, headers: [String: String], startPosition: TimeInterval)
    }

    private struct ByteRange: Equatable, Sendable {
        let start: Int64
        let end: Int64
        var length: Int64 { end - start + 1 }
    }

    private struct ParsedHTTPRequest: Sendable {
        let method: String
        let path: String
        let headers: [String: String]
    }

    private final class ConnectionBox: @unchecked Sendable {
        let connection: NWConnection
        init(_ connection: NWConnection) { self.connection = connection }
    }

    private final class BackgroundObserverBox: @unchecked Sendable {
        private var token: NSObjectProtocol?

        init(onBackground: @escaping @Sendable () -> Void) {
            #if canImport(UIKit)
            token = NotificationCenter.default.addObserver(
                forName: UIApplication.didEnterBackgroundNotification,
                object: nil,
                queue: nil
            ) { _ in
                onBackground()
            }
            #else
            _ = onBackground
            #endif
        }

        deinit {
            if let token {
                NotificationCenter.default.removeObserver(token)
            }
        }
    }

    private let queue = DispatchQueue(label: "com.elsterlee.NeoBili.playback-proxy", qos: .userInitiated)
    private let upstreamSession: URLSession
    private var listener: NWListener?
    private var port: UInt16?
    private var startupTask: Task<UInt16, Error>?
    private var needsFreshListenerAfterBackground = false
    private var routes: [String: Route] = [:]
    private var activeConnections: [UUID: Task<Void, Never>] = [:]
    private nonisolated(unsafe) var backgroundObserver: BackgroundObserverBox?

    init(upstreamSession: URLSession? = nil) {
        if let upstreamSession {
            self.upstreamSession = upstreamSession
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 15
            config.timeoutIntervalForResource = 0
            config.httpMaximumConnectionsPerHost = 8
            self.upstreamSession = URLSession(configuration: config)
        }
        self.backgroundObserver = BackgroundObserverBox { [weak self] in
            Task { await self?.markDidEnterBackground() }
        }
    }

    deinit {
        listener?.cancel()
    }

    // MARK: - 路由发布与回收

    func publish(
        source: PlaybackSource,
        referer: String,
        startPosition: TimeInterval = 0
    ) async throws -> PublishedPlayback {
        let headers = [
            "Referer": referer,
            "User-Agent": BiliHeaders.userAgent
        ]
        let boundPort = try await ensureStarted()
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()

        let videoURL = source.video.primary
        let audioURL = source.audio?.primary
        let isHLS = Self.isLikelyHLS(videoURL)

        if isHLS {
            routes[token] = .remoteMedia(
                url: videoURL,
                headers: headers,
                mimeType: "application/vnd.apple.mpegurl",
                isHLS: true
            )
            let url = URL(string: "http://127.0.0.1:\(boundPort)/p/\(token)/live.m3u8")!
            return PublishedPlayback(token: token, url: url)
        }

        if source.isDASH || audioURL != nil {
            if let dashRoute = try await buildDASHRoute(videoURL: videoURL, audioURL: audioURL, headers: headers) {
                routes[token] = dashRoute
                let url = URL(string: "http://127.0.0.1:\(boundPort)/p/\(token)/master.m3u8")!
                return PublishedPlayback(token: token, url: url)
            }
            // 极少数不含 sidx 的双轨流回退到无损实时混流。
            routes[token] = .remoteDualTrackFallback(
                videoURL: videoURL,
                audioURL: audioURL,
                headers: headers,
                startPosition: startPosition
            )
            let url = URL(string: "http://127.0.0.1:\(boundPort)/p/\(token)/dash.mp4")!
            return PublishedPlayback(token: token, url: url)
        }

        // 单轨合并 MP4（在线 durl）
        routes[token] = .remoteMedia(
            url: videoURL,
            headers: headers,
            mimeType: "video/mp4",
            isHLS: false
        )
        let url = URL(string: "http://127.0.0.1:\(boundPort)/p/\(token)/media.mp4")!
        return PublishedPlayback(token: token, url: url)
    }

    func revoke(token: String) {
        routes.removeValue(forKey: token)
    }

    private func buildDASHRoute(
        videoURL: URL,
        audioURL: URL?,
        headers: [String: String]
    ) async throws -> Route? {
        async let videoIndexTask = fetchSegmentIndex(for: videoURL, headers: headers)
        async let audioIndexTask: Track? = {
            guard let audioURL else { return nil }
            return try await fetchSegmentIndex(for: audioURL, headers: headers)
        }()

        guard let videoTrack = try await videoIndexTask else { return nil }
        let audioTrack = try await audioIndexTask
        let videoIndex = videoTrack.index
        let audioIndex = audioTrack?.index
        if audioURL != nil, audioIndex == nil {
            return nil
        }

        let videoPlaylist = Data(MP4SegmentIndexParser.makeHLSMediaPlaylist(index: videoIndex, mediaURI: "video.m4s").utf8)
        let audioPlaylist = audioIndex.map {
            Data(MP4SegmentIndexParser.makeHLSMediaPlaylist(index: $0, mediaURI: "audio.m4s").utf8)
        }
        let masterPlaylist = Data(MP4SegmentIndexParser.makeHLSMasterPlaylist(hasAudio: audioPlaylist != nil).utf8)

        return .dashHLS(
            masterPlaylist: masterPlaylist,
            videoPlaylist: videoPlaylist,
            audioPlaylist: audioPlaylist,
            videoURL: videoURL,
            audioURL: audioURL,
            videoInitRange: videoIndex.initOffset..<(videoIndex.initOffset + videoIndex.initSize),
            videoInit: videoTrack.segment,
            audioInit: audioTrack?.segment,
            headers: headers
        )
    }

    private func fetchSegmentIndex(for url: URL, headers: [String: String]) async throws -> Track? {
        var probeSize = 65_536
        for _ in 0..<3 {
            let (data, response) = try await readPrefixBytes(from: url, count: probeSize, headers: headers)
            guard !data.isEmpty else { return nil }
            switch MP4SegmentIndexParser.parse(headerData: data) {
            case .parsed(let index):
                let range = index.initOffset..<(index.initOffset + index.initSize)
                return (index, InitSegment(prefix: data, response: response, range: range))
            case .needsMoreBytes(let required):
                guard required > data.count else { return nil }
                probeSize = required
            case .unavailable:
                return nil
            }
        }
        return nil
    }

    private func readPrefixBytes(from url: URL, count: Int, headers: [String: String]) async throws -> (Data, HTTPURLResponse?) {
        if url.isFileURL {
            return (try await Self.readFileChunk(at: url, offset: 0, count: count), nil)
        }
        var request = URLRequest(url: url)
        request.setValue("bytes=0-\(max(count - 1, 0))", forHTTPHeaderField: "Range")
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        let (data, response) = try await upstreamSession.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw PlayerSessionError.playbackFailed("HTTP \(http.statusCode)")
        }
        return (data, response as? HTTPURLResponse)
    }

    // MARK: - 监听器生命周期

    func markDidEnterBackground() {
        needsFreshListenerAfterBackground = true
    }

    /// 检测到回环连接失败或需要重建监听时，主动销毁失效的 `NWListener`，确保下次打开绑定全新可用端口。
    func resetListener(ifPortMatches expectedPort: UInt16? = nil) {
        if let expectedPort, port != expectedPort { return }
        teardownListener()
    }

    /// 测试辅助：模拟 iOS 挂起回收监听套接字后外部直接 cancel 监听器。
    func simulateListenerCancellationForTesting() {
        listener?.cancel()
    }

    func currentPortForTesting() -> UInt16? {
        port
    }

    private func teardownListener() {
        startupTask?.cancel()
        startupTask = nil
        if let current = listener {
            current.stateUpdateHandler = nil
            current.newConnectionHandler = nil
            current.cancel()
        }
        listener = nil
        port = nil
        needsFreshListenerAfterBackground = false
    }

    private func handleListenerTerminated(_ terminated: NWListener) {
        guard listener === terminated else { return }
        terminated.stateUpdateHandler = nil
        terminated.newConnectionHandler = nil
        terminated.cancel()
        listener = nil
        port = nil
    }

    private func ensureStarted() async throws -> UInt16 {
        if let existingTask = startupTask {
            return try await existingTask.value
        }

        if let currentPort = port, let currentListener = listener {
            if currentListener.state == .ready {
                if !needsFreshListenerAfterBackground {
                    return currentPort
                }
                // 应用曾退到后台：空闲时直接换新监听端口；有活跃路由时做一次极短回环探活，失效则自动重建。
                if routes.isEmpty {
                    teardownListener()
                } else if await Self.probeLoopbackPort(currentPort) {
                    needsFreshListenerAfterBackground = false
                    return currentPort
                } else {
                    teardownListener()
                }
            } else {
                teardownListener()
            }
        }

        let task = Task<UInt16, Error> {
            try await self.startFreshListener()
        }
        startupTask = task
        do {
            let boundPort = try await task.value
            startupTask = nil
            return boundPort
        } catch {
            startupTask = nil
            throw error
        }
    }

    private func startFreshListener() async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let newListener = try NWListener(using: parameters)
        // 先登记为当前监听器再 start，避免极早到达的连接被 `listener === source` 误拒。
        listener = newListener
        port = nil

        do {
            let boundPort: UInt16 = try await withCheckedThrowingContinuation { continuation in
                let resumed = Atomic(false)
                let claim: @Sendable () -> Bool = { !resumed.exchange(true, ordering: .sequentiallyConsistent) }
                newListener.stateUpdateHandler = { [weak self, weak newListener] state in
                    switch state {
                    case .ready:
                        if claim() {
                            if let rawPort = newListener?.port?.rawValue, rawPort > 0 {
                                continuation.resume(returning: rawPort)
                            } else {
                                continuation.resume(throwing: PlayerSessionError.playbackFailed("本地播放代理分配端口失败"))
                            }
                        }
                    case .failed(let error):
                        if claim() {
                            continuation.resume(throwing: error)
                        }
                        if let newListener {
                            Task { [weak self] in
                                await self?.handleListenerTerminated(newListener)
                            }
                        }
                    case .cancelled:
                        if claim() {
                            continuation.resume(throwing: CancellationError())
                        }
                        if let newListener {
                            Task { [weak self] in
                                await self?.handleListenerTerminated(newListener)
                            }
                        }
                    default:
                        break
                    }
                }
                let session = upstreamSession
                newListener.newConnectionHandler = { [weak self, weak newListener] connection in
                    let box = ConnectionBox(connection)
                    Task { [weak self, weak newListener] in
                        guard let self, let newListener else {
                            box.connection.cancel()
                            return
                        }
                        await self.startConnection(box, from: newListener, upstreamSession: session)
                    }
                }
                newListener.start(queue: queue)
            }
            guard listener === newListener else {
                newListener.cancel()
                throw CancellationError()
            }
            port = boundPort
            needsFreshListenerAfterBackground = false
            return boundPort
        } catch {
            if listener === newListener {
                handleListenerTerminated(newListener)
            } else {
                newListener.cancel()
            }
            throw error
        }
    }

    private static func probeLoopbackPort(_ port: UInt16) async -> Bool {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return false }
        let connection = NWConnection(host: .ipv4(.loopback), port: nwPort, using: .tcp)
        let probeQueue = DispatchQueue(label: "com.elsterlee.NeoBili.playback-proxy.probe", qos: .userInitiated)
        return await withCheckedContinuation { continuation in
            let resumed = Atomic(false)
            let finish: @Sendable (Bool) -> Void = { ok in
                if !resumed.exchange(true, ordering: .sequentiallyConsistent) {
                    connection.stateUpdateHandler = nil
                    connection.cancel()
                    continuation.resume(returning: ok)
                }
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let ping = Data("HEAD /health HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nConnection: close\r\n\r\n".utf8)
                    connection.send(content: ping, completion: .contentProcessed { error in
                        guard error == nil else { finish(false); return }
                        connection.receive(minimumIncompleteLength: 1, maximumLength: 256) { data, _, _, recvError in
                            guard recvError == nil, let data, !data.isEmpty else {
                                finish(false)
                                return
                            }
                            let text = String(decoding: data, as: UTF8.self)
                            finish(text.contains("200"))
                        }
                    })
                case .failed, .cancelled:
                    finish(false)
                default:
                    break
                }
            }
            connection.start(queue: probeQueue)
            probeQueue.asyncAfter(deadline: .now() + .milliseconds(400)) {
                finish(false)
            }
        }
    }

    private func startConnection(_ box: ConnectionBox, from source: NWListener, upstreamSession: URLSession) {
        guard listener === source else { box.connection.cancel(); return }
        let id = UUID()
        activeConnections[id] = Task.detached(priority: .userInitiated) { [weak self] in
            let connection = box.connection
            await withTaskCancellationHandler {
                guard !Task.isCancelled else { return }
                connection.start(queue: DispatchQueue.global(qos: .userInitiated))
                await Self.handleConnection(connection, server: self, upstreamSession: upstreamSession)
                await Self.finishConnection(connection)
            } onCancel: {
                box.connection.cancel()
            }
            connection.cancel()
            await self?.removeConnection(id)
        }
    }

    private static func finishConnection(_ connection: NWConnection) async {
        guard !Task.isCancelled else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumed = Atomic(false)
            let finish: @Sendable () -> Void = {
                if !resumed.exchange(true, ordering: .sequentiallyConsistent) {
                    continuation.resume()
                }
            }
            connection.send(
                content: nil,
                contentContext: .finalMessage,
                isComplete: true,
                completion: .contentProcessed { _ in finish() }
            )
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(250)) {
                finish()
            }
        }
    }

    private func removeConnection(_ id: UUID) {
        activeConnections.removeValue(forKey: id)
    }

    private func route(for token: String) -> Route? {
        routes[token]
    }

    // MARK: - HTTP 请求分发

    private static func handleConnection(
        _ connection: NWConnection,
        server: LocalPlaybackProxyServer?,
        upstreamSession: URLSession
    ) async {
        guard let rawRequest = await readHTTPRequestHeader(from: connection),
              let request = parseHTTPRequest(rawRequest) else {
            return
        }
        let method = request.method.uppercased()
        guard method == "GET" || method == "HEAD" else {
            await sendSimpleResponse(connection, status: "405 Method Not Allowed")
            return
        }
        let isHead = (method == "HEAD")
        guard let components = URLComponents(string: request.path) else {
            await sendSimpleResponse(connection, status: "400 Bad Request")
            return
        }
        if components.path == "/health" {
            await sendSimpleResponse(connection, status: "200 OK")
            return
        }
        let parts = components.path.split(separator: "/").map(String.init)
        guard parts.count >= 3, parts[0] == "p" else {
            await sendSimpleResponse(connection, status: "404 Not Found")
            return
        }
        let token = parts[1]
        let leaf = parts[2]
        guard let route = await server?.route(for: token) else {
            await sendSimpleResponse(connection, status: "404 Not Found")
            return
        }

        let hostHeader = request.headers["host"]
        let proxyPrefix = hostHeader.map { "http://\($0)/p/\(token)" } ?? "/p/\(token)"

        switch route {
        case .dashHLS(let master, let videoM3U8, let audioM3U8, let videoURL, let audioURL, let videoInitRange, let videoInit, let audioInit, let headers):
            switch leaf {
            case "master.m3u8":
                await sendStaticData(connection, data: master, contentType: "application/vnd.apple.mpegurl", isHead: isHead)
            case "video.m3u8":
                await sendStaticData(connection, data: videoM3U8, contentType: "application/vnd.apple.mpegurl", isHead: isHead)
            case "audio.m3u8":
                if let audioM3U8 {
                    await sendStaticData(connection, data: audioM3U8, contentType: "application/vnd.apple.mpegurl", isHead: isHead)
                } else {
                    await sendSimpleResponse(connection, status: "404 Not Found")
                }
            case "video.m4s":
                await serveMediaResource(
                    connection: connection,
                    url: videoURL,
                    headers: headers,
                    mimeType: "video/mp4",
                    segment: videoInit,
                    rangeHeader: request.headers["range"],
                    isHead: isHead,
                    patchHEV1InitRange: videoInitRange,
                    upstreamSession: upstreamSession
                )
            case "audio.m4s":
                if let audioURL {
                    await serveMediaResource(
                        connection: connection,
                        url: audioURL,
                        headers: headers,
                        mimeType: "audio/mp4",
                        segment: audioInit,
                        rangeHeader: request.headers["range"],
                        isHead: isHead,
                        patchHEV1InitRange: nil,
                        upstreamSession: upstreamSession
                    )
                } else {
                    await sendSimpleResponse(connection, status: "404 Not Found")
                }
            default:
                await sendSimpleResponse(connection, status: "404 Not Found")
            }

        case .remoteMedia(let remoteURL, let headers, let mimeType, let isHLS):
            if leaf == "blocked" {
                await sendSimpleResponse(connection, status: "403 Forbidden")
            } else if leaf == "seg",
                      let encoded = components.queryItems?.first(where: { $0.name == "u" })?.value {
                guard let targetURL = decodeBase64URL(encoded),
                      isAllowedSegmentURL(targetURL, streamOrigin: remoteURL) else {
                    await sendSimpleResponse(connection, status: "403 Forbidden")
                    return
                }
                let targetIsHLS = isLikelyHLS(targetURL)
                await serveRemote(
                    connection: connection,
                    url: targetURL,
                    headers: headers,
                    defaultMimeType: guessMimeType(for: targetURL),
                    isHLS: targetIsHLS,
                    proxyPrefix: proxyPrefix,
                    rangeHeader: request.headers["range"],
                    isHead: isHead,
                    patchHEV1InitRange: nil,
                    upstreamSession: upstreamSession
                )
            } else if remoteURL.isFileURL {
                await serveLocalFile(
                    connection: connection,
                    fileURL: remoteURL,
                    mimeType: mimeType,
                    rangeHeader: request.headers["range"],
                    isHead: isHead,
                    patchHEV1InitRange: nil
                )
            } else {
                await serveRemote(
                    connection: connection,
                    url: remoteURL,
                    headers: headers,
                    defaultMimeType: mimeType,
                    isHLS: isHLS,
                    proxyPrefix: proxyPrefix,
                    rangeHeader: request.headers["range"],
                    isHead: isHead,
                    patchHEV1InitRange: nil,
                    upstreamSession: upstreamSession
                )
            }

        case .remoteDualTrackFallback(let videoURL, let audioURL, let headers, let startPosition):
            await serveRemuxedDualTrack(
                connection: connection,
                videoURL: videoURL,
                audioURL: audioURL,
                headers: headers,
                startPosition: startPosition,
                isHead: isHead
            )
        }
    }

    private static func serveMediaResource(
        connection: NWConnection,
        url: URL,
        headers: [String: String],
        mimeType: String,
        segment: InitSegment?,
        rangeHeader: String?,
        isHead: Bool,
        patchHEV1InitRange: Range<UInt64>?,
        upstreamSession: URLSession
    ) async {
        if let segment, rangeHeader == segment.rangeHeader {
            let head = [
                "HTTP/1.1 206 Partial Content", "Content-Type: \(mimeType)",
                "Accept-Ranges: bytes", "Content-Length: \(segment.data.count)",
                "Content-Range: \(segment.contentRange)", "Connection: close", "", ""
            ].joined(separator: "\r\n")
            guard await send(connection, data: Data(head.utf8)), !isHead else { return }
            var data = segment.data
            if patchHEV1InitRange != nil { patchHEV1ToHVC1IfNeeded(&data) }
            _ = await send(connection, data: data)
        } else if url.isFileURL {
            await serveLocalFile(
                connection: connection,
                fileURL: url,
                mimeType: mimeType,
                rangeHeader: rangeHeader,
                isHead: isHead,
                patchHEV1InitRange: patchHEV1InitRange
            )
        } else {
            await serveRemote(
                connection: connection,
                url: url,
                headers: headers,
                defaultMimeType: mimeType,
                isHLS: false,
                proxyPrefix: "",
                rangeHeader: rangeHeader,
                isHead: isHead,
                patchHEV1InitRange: patchHEV1InitRange,
                upstreamSession: upstreamSession
            )
        }
    }

    private static func serveLocalFile(
        connection: NWConnection,
        fileURL: URL,
        mimeType: String,
        rangeHeader: String?,
        isHead: Bool,
        patchHEV1InitRange: Range<UInt64>?
    ) async {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let fileSize = (attrs[.size] as? NSNumber)?.int64Value,
              fileSize > 0 else {
            await sendSimpleResponse(connection, status: "404 Not Found")
            return
        }

        let range: ByteRange
        let isPartial: Bool
        if let rangeHeader {
            guard let parsed = parseByteRange(rangeHeader, totalLength: fileSize) else {
                await sendSimpleResponse(
                    connection,
                    status: "416 Range Not Satisfiable",
                    extraHeaders: ["Content-Range: bytes */\(fileSize)"]
                )
                return
            }
            range = parsed
            isPartial = true
        } else {
            range = ByteRange(start: 0, end: fileSize - 1)
            isPartial = false
        }

        var headerLines = [
            isPartial ? "HTTP/1.1 206 Partial Content" : "HTTP/1.1 200 OK",
            "Content-Type: \(mimeType)",
            "Accept-Ranges: bytes",
            "Content-Length: \(range.length)",
            "Connection: close"
        ]
        if isPartial {
            headerLines.append("Content-Range: bytes \(range.start)-\(range.end)/\(fileSize)")
        }
        let headerData = Data((headerLines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        guard await send(connection, data: headerData), !isHead else { return }

        do {
            var currentOffset = UInt64(range.start)
            // 若本次请求正好是 init 分片，小体积直接读出并按需修正 hev1 -> hvc1。
            if let initRange = patchHEV1InitRange,
               currentOffset == initRange.lowerBound,
               UInt64(range.end + 1) == initRange.upperBound,
               range.length <= 262_144 {
                var data = try await readFileChunk(at: fileURL, offset: currentOffset, count: Int(range.length))
                if !data.isEmpty {
                    patchHEV1ToHVC1IfNeeded(&data)
                    _ = await send(connection, data: data)
                }
                return
            }
            var remaining = range.length
            let chunkSize = 262_144
            while remaining > 0, !Task.isCancelled {
                let toRead = Int(min(Int64(chunkSize), remaining))
                let chunk = try await readFileChunk(at: fileURL, offset: currentOffset, count: toRead)
                guard !chunk.isEmpty else { break }
                guard await send(connection, data: chunk) else { break }
                currentOffset += UInt64(chunk.count)
                remaining -= Int64(chunk.count)
            }
        } catch {
            return
        }
    }

    private static func serveRemote(
        connection: NWConnection,
        url: URL,
        headers: [String: String],
        defaultMimeType: String,
        isHLS: Bool,
        proxyPrefix: String,
        rangeHeader: String?,
        isHead: Bool,
        patchHEV1InitRange: Range<UInt64>?,
        upstreamSession: URLSession
    ) async {
        var req = URLRequest(url: url)
        req.httpMethod = (isHead && !isHLS) ? "HEAD" : "GET"
        for (key, value) in headers {
            req.setValue(value, forHTTPHeaderField: key)
        }
        if let rangeHeader, !isHLS {
            req.setValue(rangeHeader, forHTTPHeaderField: "Range")
        }

        if isHLS {
            do {
                let (data, response) = try await upstreamSession.data(for: req)
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    await sendSimpleResponse(connection, status: "502 Bad Gateway")
                    return
                }
                let baseURL = http.url ?? url
                let rawText = String(decoding: data, as: UTF8.self)
                let rewritten = rewriteHLSPlaylist(rawText, baseURL: baseURL, proxyPrefix: proxyPrefix)
                await sendStaticData(
                    connection,
                    data: Data(rewritten.utf8),
                    contentType: "application/vnd.apple.mpegurl",
                    isHead: isHead
                )
            } catch {
                await sendSimpleResponse(connection, status: "502 Bad Gateway")
            }
            return
        }

        // 若是 init 分片的小请求，直接读取并按需修正 hev1 -> hvc1。
        let isInitPatchCandidate: Bool = {
            guard let initRange = patchHEV1InitRange, let rangeHeader else { return false }
            let expected = "bytes=\(initRange.lowerBound)-\(initRange.upperBound - 1)"
            return rangeHeader.trimmingCharacters(in: .whitespaces).lowercased() == expected
                && (initRange.upperBound - initRange.lowerBound) <= 262_144
        }()

        if isInitPatchCandidate && !isHead {
            do {
                let (rawData, response) = try await upstreamSession.data(for: req)
                guard let http = response as? HTTPURLResponse else {
                    await sendSimpleResponse(connection, status: "502 Bad Gateway")
                    return
                }
                var data = rawData
                if (200...299).contains(http.statusCode) {
                    patchHEV1ToHVC1IfNeeded(&data)
                }
                var headerLines = [
                    "HTTP/1.1 \(http.statusCode) \(HTTPURLResponse.localizedString(forStatusCode: http.statusCode))",
                    "Content-Type: \(http.value(forHTTPHeaderField: "Content-Type") ?? defaultMimeType)",
                    "Accept-Ranges: bytes",
                    "Content-Length: \(data.count)",
                    "Connection: close"
                ]
                if let cr = http.value(forHTTPHeaderField: "Content-Range") {
                    headerLines.append("Content-Range: \(cr)")
                }
                let head = Data((headerLines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
                guard await send(connection, data: head) else { return }
                _ = await send(connection, data: data)
            } catch {
                await sendSimpleResponse(connection, status: "502 Bad Gateway")
            }
            return
        }

        var didSendHeaders = false
        do {
            let (bytes, response) = try await upstreamSession.bytes(for: req)
            guard let http = response as? HTTPURLResponse else {
                await sendSimpleResponse(connection, status: "502 Bad Gateway")
                return
            }
            let statusLine = "HTTP/1.1 \(http.statusCode) \(HTTPURLResponse.localizedString(forStatusCode: http.statusCode))"
            var headerLines = [
                statusLine,
                "Content-Type: \(http.value(forHTTPHeaderField: "Content-Type") ?? defaultMimeType)",
                "Accept-Ranges: bytes",
                "Connection: close"
            ]
            if let cl = http.value(forHTTPHeaderField: "Content-Length") {
                headerLines.append("Content-Length: \(cl)")
            }
            if let cr = http.value(forHTTPHeaderField: "Content-Range") {
                headerLines.append("Content-Range: \(cr)")
            }
            let headerData = Data((headerLines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
            guard await send(connection, data: headerData) else { return }
            didSendHeaders = true
            guard !isHead else { return }

            var buffer = Data()
            buffer.reserveCapacity(65_536)
            for try await byte in bytes {
                if Task.isCancelled { break }
                buffer.append(byte)
                if buffer.count >= 65_536 {
                    guard await send(connection, data: buffer) else { return }
                    buffer.removeAll(keepingCapacity: true)
                }
            }
            if !buffer.isEmpty, !Task.isCancelled {
                _ = await send(connection, data: buffer)
            }
        } catch {
            if !didSendHeaders {
                await sendSimpleResponse(connection, status: "502 Bad Gateway")
            } else {
                // 响应头已发出时直接中止连接，让下游感知截断重试，绝不向二进制流写入 HTTP 错误文本。
                connection.cancel()
            }
        }
    }

    private static func serveRemuxedDualTrack(
        connection: NWConnection,
        videoURL: URL,
        audioURL: URL?,
        headers: [String: String],
        startPosition: TimeInterval,
        isHead: Bool
    ) async {
        let header = [
            "HTTP/1.1 200 OK",
            "Content-Type: video/mp4",
            "Transfer-Encoding: chunked",
            "Cache-Control: no-cache",
            "Connection: close"
        ].joined(separator: "\r\n") + "\r\n\r\n"
        guard await send(connection, data: Data(header.utf8)), !isHead else { return }

        let gate = LocalMediaProxyServer.BoundedChunkGate(maxPendingBytes: 256 * 1024, lowWatermarkBytes: 128 * 1024)
        let (chunks, continuation) = AsyncStream<Data>.makeStream()
        let cancelled = StreamCancelFlag()
        let isCancelled: @Sendable () -> Bool = { cancelled.value.load(ordering: .sequentiallyConsistent) }

        continuation.onTermination = { _ in
            cancelled.value.store(true, ordering: .sequentiallyConsistent)
            gate.abort()
        }

        DispatchQueue.global(qos: .userInitiated).async {
            defer { continuation.finish() }
            do {
                try DASHCastRemuxer.stream(
                    videoURL: videoURL,
                    audioURL: audioURL,
                    headers: headers,
                    startPosition: startPosition,
                    isCancelled: isCancelled,
                    onChunk: { chunk in
                        guard !isCancelled() else { return false }
                        let framed = encodeChunked(chunk)
                        guard gate.reserve(framed.count) else { return false }
                        continuation.yield(framed)
                        return !isCancelled()
                    }
                )
            } catch {
                cancelled.value.store(true, ordering: .sequentiallyConsistent)
                gate.abort()
            }
        }

        await withTaskCancellationHandler {
            var completedCleanly = true
            for await framed in chunks {
                if Task.isCancelled {
                    completedCleanly = false
                    break
                }
                let ok = await send(connection, data: framed)
                gate.release(framed.count)
                if !ok {
                    completedCleanly = false
                    break
                }
            }
            let producerFailed = cancelled.value.exchange(true, ordering: .sequentiallyConsistent)
            gate.abort()
            if completedCleanly, !producerFailed, !Task.isCancelled {
                _ = await send(connection, data: Data("0\r\n\r\n".utf8))
            }
        } onCancel: {
            cancelled.value.store(true, ordering: .sequentiallyConsistent)
            gate.abort()
            connection.cancel()
        }
    }

    // MARK: - HLS 重写与 HEV1 兼容补丁

    /// 校验直播分片地址：禁止回环/私网/裸 IP，并仅允许授信 CDN 白名单或当前直播流同源域名。
    static func isAllowedSegmentURL(_ target: URL, streamOrigin: URL) -> Bool {
        if HTTPRequestParser.isAllowedUpstreamURL(target) {
            return true
        }
        guard let scheme = target.scheme?.lowercased(), scheme == "http" || scheme == "https",
              target.user == nil, target.password == nil,
              let host = target.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !host.isEmpty,
              !HTTPRequestParser.isLoopbackOrPrivateHost(host),
              !HTTPRequestParser.isIPLiteral(host),
              let originHost = streamOrigin.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !originHost.isEmpty else {
            return false
        }
        return host == originHost
    }

    /// 重写直播 `.m3u8`：同时改写独立分片/子列表行，以及标签行内的所有 `URI="..."` 属性，并拦截非授信地址。
    static func rewriteHLSPlaylist(_ content: String, baseURL: URL, proxyPrefix: String) -> String {
        HLSPlaylistRewriter.rewrite(content, baseURL: baseURL, proxyPrefix: proxyPrefix) { candidate in
            isAllowedSegmentURL(candidate, streamOrigin: baseURL)
        } + "\n"
    }

    /// 苹果 `AVPlayer` 在 HLS fMP4 中要求 HEVC 采样项标记为 `hvc1`；
    /// B 站部分 HEVC DASH 轨道在 init 段的 `stsd` 中写的是 `hev1`（但已含 `hvcC`），此处校验采样项盒边界与 `hvcC` 子盒后原地替换为 `hvc1`。
    static func patchHEV1ToHVC1IfNeeded(_ data: inout Data) {
        let needle = Data("hev1".utf8)
        let replacement = Data("hvc1".utf8)
        let hvccMarker = Data("hvcC".utf8)
        guard data.count >= 94 else { return }
        var searchStart = data.startIndex + 4
        while searchStart < data.endIndex,
              let range = data.range(of: needle, options: [], in: searchStart..<data.endIndex) {
            let sizeOffset = range.lowerBound - 4
            let boxSize: UInt32 = (UInt32(data[sizeOffset]) << 24)
                | (UInt32(data[sizeOffset + 1]) << 16)
                | (UInt32(data[sizeOffset + 2]) << 8)
                | UInt32(data[sizeOffset + 3])
            if boxSize >= 94,
               let boxSpan = Int(exactly: UInt64(sizeOffset - data.startIndex) + UInt64(boxSize)),
               data.startIndex + boxSpan <= data.endIndex,
               data.range(of: hvccMarker, options: [], in: (sizeOffset + 86)..<(data.startIndex + boxSpan)) != nil {
                data.replaceSubrange(range, with: replacement)
            }
            searchStart = range.upperBound
        }
    }

    // MARK: - HTTP 辅助工具

    private static func isLikelyHLS(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ext == "m3u8" || ext == "m3u" { return true }
        return url.absoluteString.lowercased().contains(".m3u8")
    }

    private static func guessMimeType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "m3u8", "m3u": return "application/vnd.apple.mpegurl"
        case "ts": return "video/mp2t"
        case "m4s", "mp4": return "video/mp4"
        default: return "application/octet-stream"
        }
    }

    private static func parseByteRange(_ header: String, totalLength: Int64) -> ByteRange? {
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard trimmed.hasPrefix("bytes=") else { return nil }
        let spec = trimmed.dropFirst("bytes=".count).split(separator: ",").first.map(String.init) ?? ""
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 else { return nil }
        if parts[0].isEmpty {
            guard let suffix = Int64(parts[1]), suffix > 0 else { return nil }
            let start = max(0, totalLength - suffix)
            return ByteRange(start: start, end: totalLength - 1)
        }
        guard let start = Int64(parts[0]), start >= 0, start < totalLength else { return nil }
        let end: Int64
        if parts[1].isEmpty {
            end = totalLength - 1
        } else {
            guard let parsedEnd = Int64(parts[1]), parsedEnd >= start else { return nil }
            end = min(parsedEnd, totalLength - 1)
        }
        return ByteRange(start: start, end: end)
    }

    private static func parseHTTPRequest(_ raw: String) -> ParsedHTTPRequest? {
        let lines = raw.components(separatedBy: "\r\n")
        guard let firstLine = lines.first else { return nil }
        let tokens = firstLine.split(separator: " ")
        guard tokens.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = val
        }
        return ParsedHTTPRequest(method: String(tokens[0]), path: String(tokens[1]), headers: headers)
    }

    private static func readHTTPRequestHeader(from connection: NWConnection) async -> String? {
        var accumulated = Data()
        let delimiter = Data("\r\n\r\n".utf8)
        while accumulated.count < 32_768 {
            let chunk: Data? = await withCheckedContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, isComplete, error in
                    if let data, !data.isEmpty {
                        continuation.resume(returning: data)
                    } else if isComplete || error != nil {
                        continuation.resume(returning: nil)
                    } else {
                        continuation.resume(returning: Data())
                    }
                }
            }
            guard let chunk else { break }
            accumulated.append(chunk)
            if let range = accumulated.range(of: delimiter) {
                return String(decoding: accumulated[..<range.lowerBound], as: UTF8.self)
            }
        }
        return nil
    }

    private static func sendStaticData(
        _ connection: NWConnection,
        data: Data,
        contentType: String,
        isHead: Bool
    ) async {
        let header = [
            "HTTP/1.1 200 OK",
            "Content-Type: \(contentType)",
            "Content-Length: \(data.count)",
            "Cache-Control: no-cache",
            "Connection: close"
        ].joined(separator: "\r\n") + "\r\n\r\n"
        guard await send(connection, data: Data(header.utf8)), !isHead else { return }
        _ = await send(connection, data: data)
    }

    private static func sendSimpleResponse(
        _ connection: NWConnection,
        status: String,
        extraHeaders: [String] = []
    ) async {
        let lines = ["HTTP/1.1 \(status)", "Content-Length: 0", "Connection: close"] + extraHeaders
        _ = await send(connection, data: Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8))
    }

    private static func send(_ connection: NWConnection, data: Data) async -> Bool {
        await withCheckedContinuation { continuation in
            connection.send(content: data, completion: .contentProcessed { error in
                continuation.resume(returning: error == nil)
            })
        }
    }

    private static func readFileChunk(at fileURL: URL, offset: UInt64, count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            fileIOQueue.async {
                do {
                    let handle = try FileHandle(forReadingFrom: fileURL)
                    defer { try? handle.close() }
                    if offset > 0 {
                        try handle.seek(toOffset: offset)
                    }
                    let data = (try handle.read(upToCount: count)) ?? Data()
                    continuation.resume(returning: data)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func encodeChunked(_ data: Data) -> Data {
        var framed = Data("\(String(data.count, radix: 16))\r\n".utf8)
        framed.append(data)
        framed.append(Data("\r\n".utf8))
        return framed
    }

    private static func decodeBase64URL(_ encoded: String) -> URL? {
        var base64 = encoded
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = base64.count % 4
        if rem != 0 {
            base64.append(String(repeating: "=", count: 4 - rem))
        }
        guard let data = Data(base64Encoded: base64),
              let string = String(data: data, encoding: .utf8) else { return nil }
        return URL(string: string)
    }
}
