import Synchronization
import NeoBiliDomain
import Foundation
import Network

/// 本地轻量 HTTP 媒体代理：
/// 1. 向上游 B 站 CDN 注入 Referer / User-Agent（并严格校验 CDN 白名单与禁止内网/回环 IP）；
/// 2. 完整支持 HTTP Range（206 Partial Content），保证点播与离线缓存可自由拖动进度条；
/// 3. 重写直播 HLS (.m3u8) 全部分片及标签内多处 `URI=` 地址；
/// 4. 路由切换或停止时主动断开旧 token 连接并触发离线缓存租约 / 临时混流文件清理。
actor LocalMediaProxyServer {
    enum Route: Sendable {
        case localFile(url: URL, mimeType: String)
        case remoteMedia(url: URL, headers: [String: String], mimeType: String, isHLS: Bool)
        case remoteDualTrack(videoURL: URL, audioURL: URL?, headers: [String: String], startPosition: TimeInterval)
    }

    typealias ByteRange = HTTPRequestParser.ByteRange
    typealias ParsedHTTPRequest = HTTPRequestParser.ParsedHTTPRequest

    private struct ActiveConnection {
        let task: Task<Void, Never>
        let box: SendableConnectionBox
        var token: String?
    }

    private static let fileIOQueue = DispatchQueue(
        label: "com.elsterlee.NeoBili.cast-proxy.file-io",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private let queue = DispatchQueue(label: "com.elsterlee.NeoBili.cast-proxy", qos: .userInitiated)
    private let upstreamSession: URLSession
    private let allowedUpstreamDomains: Set<String>
    private let headerReadTimeout: Duration
    private var listener: NWListener?
    private var port: UInt16?
    private var routes: [String: Route] = [:]
    private var routeReleases: [String: @Sendable () async -> Void] = [:]
    private var activeConnections: [UUID: ActiveConnection] = [:]

    init(
        upstreamSession: URLSession? = nil,
        allowedUpstreamDomains: Set<String> = HTTPRequestParser.defaultAllowedDomainSuffixes,
        headerReadTimeout: Duration = .seconds(10)
    ) {
        self.allowedUpstreamDomains = allowedUpstreamDomains
        self.headerReadTimeout = headerReadTimeout
        if let upstreamSession {
            self.upstreamSession = upstreamSession
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 15
            config.timeoutIntervalForResource = 0
            config.httpMaximumConnectionsPerHost = 6
            self.upstreamSession = URLSession(configuration: config)
        }
    }

    func ensureStarted() async throws -> UInt16 {
        if let port, let currentListener = listener, currentListener.state == .ready {
            return port
        }
        if let stale = listener {
            stale.cancel()
            listener = nil
            port = nil
        }
        let newListener: NWListener
        do {
            newListener = try NWListener(using: .tcp)
        } catch {
            throw CastError.proxyStartFailed(error.localizedDescription)
        }

        let boundPort: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let resumed = ProxyFlag()
            let claim: @Sendable () -> Bool = { !resumed.value.exchange(true, ordering: .sequentiallyConsistent) }
            newListener.stateUpdateHandler = { [weak self, weak newListener] state in
                switch state {
                case .ready:
                    if claim() {
                        if let rawPort = newListener?.port?.rawValue, rawPort > 0 {
                            continuation.resume(returning: rawPort)
                        } else {
                            continuation.resume(throwing: CastError.proxyStartFailed("无法分配本地端口"))
                        }
                    }
                case .failed(let error):
                    if claim() {
                        continuation.resume(throwing: CastError.proxyStartFailed(error.localizedDescription))
                    } else if let dead = newListener {
                        Task { [weak self] in
                            await self?.invalidateListener(dead)
                        }
                    }
                case .cancelled:
                    if claim() {
                        continuation.resume(throwing: CastError.proxyStartFailed("本地服务已取消"))
                    } else if let dead = newListener {
                        Task { [weak self] in
                            await self?.invalidateListener(dead)
                        }
                    }
                default:
                    break
                }
            }

            let session = upstreamSession
            let allowedDomains = allowedUpstreamDomains
            let timeout = headerReadTimeout
            newListener.newConnectionHandler = { [weak self, weak newListener] connection in
                let box = SendableConnectionBox(connection)
                Task { [weak self, weak newListener] in
                    guard let self, let newListener else {
                        box.connection.cancel()
                        return
                    }
                    await self.startConnection(
                        box,
                        from: newListener,
                        upstreamSession: session,
                        allowedDomains: allowedDomains,
                        headerReadTimeout: timeout
                    )
                }
            }

            newListener.start(queue: queue)
        }

        listener = newListener
        port = boundPort
        return boundPort
    }

    func publish(
        _ route: Route,
        host: String,
        onRelease: (@Sendable () async -> Void)? = nil
    ) async throws -> URL {
        try validateRoute(route)
        let boundPort = try await ensureStarted()
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()

        let oldReleases = Array(routeReleases.values)
        routeReleases.removeAll()
        routes = [token: route]
        if let onRelease {
            routeReleases[token] = onRelease
        }
        disconnectConnections(excludingToken: token)

        for release in oldReleases {
            await release()
        }

        let fileName: String
        switch route {
        case .localFile(let url, _):
            let rawExt = url.pathExtension.lowercased()
            let ext = (rawExt.isEmpty || rawExt == "m4s") ? "mp4" : rawExt
            fileName = "media.\(ext)"
        case .remoteMedia(_, _, _, let isHLS):
            fileName = isHLS ? "live.m3u8" : "media.mp4"
        case .remoteDualTrack:
            fileName = "dash.mp4"
        }
        guard let url = URL(string: "http://\(host):\(boundPort)/cast/\(token)/\(fileName)") else {
            await revoke(token: token)
            throw CastError.proxyStartFailed("无法生成本地代理地址")
        }
        return url
    }

    func revoke(token: String) async {
        routes.removeValue(forKey: token)
        let release = routeReleases.removeValue(forKey: token)
        for (id, entry) in activeConnections where entry.token == token {
            entry.task.cancel()
            entry.box.connection.cancel()
            activeConnections.removeValue(forKey: id)
        }
        await release?()
    }

    func stop() async {
        routes.removeAll()
        let releases = Array(routeReleases.values)
        routeReleases.removeAll()
        disconnectConnections(excludingToken: nil)
        listener?.cancel()
        listener = nil
        port = nil
        for release in releases {
            await release()
        }
    }

    var activeConnectionCount: Int {
        activeConnections.count
    }

    private func validateRoute(_ route: Route) throws {
        switch route {
        case .localFile:
            return
        case .remoteMedia(let url, _, _, _):
            guard HTTPRequestParser.isAllowedUpstreamURL(url, allowedDomainSuffixes: allowedUpstreamDomains) else {
                throw CastError.mediaUnavailable(String(localized: "投屏媒体源地址不受信任"))
            }
        case .remoteDualTrack(let videoURL, let audioURL, _, _):
            guard HTTPRequestParser.isAllowedUpstreamURL(videoURL, allowedDomainSuffixes: allowedUpstreamDomains) else {
                throw CastError.mediaUnavailable(String(localized: "投屏视频流地址不受信任"))
            }
            if let audioURL,
               !HTTPRequestParser.isAllowedUpstreamURL(audioURL, allowedDomainSuffixes: allowedUpstreamDomains) {
                throw CastError.mediaUnavailable(String(localized: "投屏音频流地址不受信任"))
            }
        }
    }

    private func disconnectConnections(excludingToken activeToken: String?) {
        for (id, entry) in activeConnections {
            if let activeToken, entry.token == activeToken { continue }
            entry.task.cancel()
            entry.box.connection.cancel()
            activeConnections.removeValue(forKey: id)
        }
    }

    private func invalidateListener(_ dead: NWListener) {
        guard listener === dead else { return }
        dead.stateUpdateHandler = nil
        dead.newConnectionHandler = nil
        dead.cancel()
        listener = nil
        port = nil
    }

    func simulateListenerDropForTesting() {
        listener?.cancel()
    }

    private func startConnection(
        _ box: SendableConnectionBox,
        from source: NWListener,
        upstreamSession: URLSession,
        allowedDomains: Set<String>,
        headerReadTimeout: Duration
    ) {
        guard listener === source else { box.connection.cancel(); return }
        let id = UUID()
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            let connection = box.connection
            await withTaskCancellationHandler {
                guard !Task.isCancelled else { return }
                connection.start(queue: DispatchQueue.global(qos: .userInitiated))
                await Self.handleConnection(
                    connection,
                    connectionID: id,
                    server: self,
                    upstreamSession: upstreamSession,
                    allowedDomains: allowedDomains,
                    headerReadTimeout: headerReadTimeout
                )
            } onCancel: {
                box.connection.cancel()
            }
            connection.cancel()
            await self?.removeConnection(id)
        }
        activeConnections[id] = ActiveConnection(task: task, box: box, token: nil)
    }

    private func removeConnection(_ id: UUID) {
        activeConnections.removeValue(forKey: id)
    }

    private func bindAndResolveRoute(connectionID: UUID, token: String) -> Route? {
        guard let route = routes[token] else { return nil }
        if var entry = activeConnections[connectionID] {
            entry.token = token
            activeConnections[connectionID] = entry
        }
        return route
    }

    // MARK: - HTTP Request Handling

    private static func handleConnection(
        _ connection: NWConnection,
        connectionID: UUID,
        server: LocalMediaProxyServer?,
        upstreamSession: URLSession,
        allowedDomains: Set<String>,
        headerReadTimeout: Duration
    ) async {
        guard let rawRequest = await readHTTPRequestHeader(from: connection, timeout: headerReadTimeout),
              let request = parseHTTPRequest(rawRequest) else {
            return
        }

        let method = request.method.uppercased()
        guard method == "GET" || method == "HEAD" else {
            await sendSimpleResponse(connection, status: "405 Method Not Allowed")
            return
        }

        let isHead = (method == "HEAD")
        guard let urlComponents = URLComponents(string: request.path) else {
            await sendSimpleResponse(connection, status: "400 Bad Request")
            return
        }
        let segments = urlComponents.path.split(separator: "/").map(String.init)
        guard segments.count >= 3, segments[0] == "cast" else {
            await sendSimpleResponse(connection, status: "404 Not Found")
            return
        }
        let token = segments[1]
        let leaf = segments[2]

        guard let route = await server?.bindAndResolveRoute(connectionID: connectionID, token: token) else {
            await sendSimpleResponse(connection, status: "404 Not Found")
            return
        }

        let hostHeader = request.headers["host"]
        let proxyPrefix = hostHeader.map { "http://\($0)/cast/\(token)" } ?? "/cast/\(token)"

        if leaf == "seg",
           let encoded = urlComponents.queryItems?.first(where: { $0.name == "u" })?.value {
            guard let targetURL = decodeBase64URL(encoded),
                  HTTPRequestParser.isAllowedUpstreamURL(targetURL, allowedDomainSuffixes: allowedDomains),
                  case .remoteMedia(_, let headers, _, _) = route else {
                await sendSimpleResponse(connection, status: "403 Forbidden")
                return
            }
            await serveRemote(
                connection: connection,
                url: targetURL,
                headers: headers,
                defaultMimeType: guessMimeType(for: targetURL),
                isHLS: targetURL.pathExtension.lowercased() == "m3u8",
                proxyPrefix: proxyPrefix,
                rangeHeader: request.headers["range"],
                isHead: isHead,
                upstreamSession: upstreamSession,
                allowedDomains: allowedDomains
            )
            return
        }

        switch route {
        case .localFile(let fileURL, let mimeType):
            await serveLocalFile(
                connection: connection,
                fileURL: fileURL,
                mimeType: mimeType,
                rangeHeader: request.headers["range"],
                isHead: isHead
            )
        case .remoteMedia(let remoteURL, let headers, let mimeType, let isHLS):
            await serveRemote(
                connection: connection,
                url: remoteURL,
                headers: headers,
                defaultMimeType: mimeType,
                isHLS: isHLS,
                proxyPrefix: proxyPrefix,
                rangeHeader: request.headers["range"],
                isHead: isHead,
                upstreamSession: upstreamSession,
                allowedDomains: allowedDomains
            )
        case .remoteDualTrack(let videoURL, let audioURL, let headers, let startPosition):
            await serveRemoteDualTrack(
                connection: connection,
                videoURL: videoURL,
                audioURL: audioURL,
                headers: headers,
                startPosition: startPosition,
                isHead: isHead
            )
        }
    }

    private static func serveRemoteDualTrack(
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
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")
        guard await send(Data(header.utf8), over: connection) else { return }
        guard !isHead else { return }

        let gate = BoundedChunkGate(maxPendingBytes: 256 * 1024, lowWatermarkBytes: 128 * 1024)
        let (chunks, continuation) = AsyncStream<Data>.makeStream()
        let cancelled = ProxyFlag()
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
                        let frame = Self.makeHTTPChunk(chunk)
                        guard gate.reserve(frame.count) else { return false }
                        continuation.yield(frame)
                        return !isCancelled()
                    }
                )
            } catch {
                // 上游断开、音轨打开失败或客户端中止时结束 chunked 流（不发终结块以让客户端识别中断）。
                cancelled.value.store(true, ordering: .sequentiallyConsistent)
                gate.abort()
            }
        }

        await withTaskCancellationHandler {
            var completedCleanly = true
            for await frame in chunks {
                if Task.isCancelled {
                    completedCleanly = false
                    break
                }
                let ok = await send(frame, over: connection)
                gate.release(frame.count)
                if !ok {
                    completedCleanly = false
                    break
                }
            }
            if completedCleanly, !isCancelled(), !Task.isCancelled {
                _ = await send(Data("0\r\n\r\n".utf8), over: connection)
            } else {
                cancelled.value.store(true, ordering: .sequentiallyConsistent)
                gate.abort()
            }
        } onCancel: {
            cancelled.value.store(true, ordering: .sequentiallyConsistent)
            gate.abort()
        }
    }

    private static let crlfBytes = Data("\r\n".utf8)

    private static func makeHTTPChunk(_ payload: Data) -> Data {
        let hexLen = String(payload.count, radix: 16)
        var framed = Data(capacity: hexLen.utf8.count + payload.count + 4)
        framed.append(contentsOf: hexLen.utf8)
        framed.append(crlfBytes)
        framed.append(payload)
        framed.append(crlfBytes)
        return framed
    }

    private static func serveLocalFile(
        connection: NWConnection,
        fileURL: URL,
        mimeType: String,
        rangeHeader: String?,
        isHead: Bool
    ) async {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let fileSize = (attrs[.size] as? NSNumber)?.int64Value,
              fileSize >= 0 else {
            await sendSimpleResponse(connection, status: "404 Not Found")
            return
        }

        var byteRange: ByteRange?
        if let rangeHeader {
            guard let parsed = parseByteRange(rangeHeader, totalLength: fileSize) else {
                let header = [
                    "HTTP/1.1 416 Range Not Satisfiable",
                    "Content-Range: bytes */\(fileSize)",
                    "Content-Length: 0",
                    "Connection: close",
                    "",
                    ""
                ].joined(separator: "\r\n")
                _ = await send(Data(header.utf8), over: connection)
                return
            }
            byteRange = parsed
        }

        let start = byteRange?.start ?? 0
        let length = byteRange?.length ?? fileSize
        var headerLines: [String] = []
        if let byteRange {
            headerLines.append("HTTP/1.1 206 Partial Content")
            headerLines.append("Content-Range: bytes \(byteRange.start)-\(byteRange.end)/\(fileSize)")
        } else {
            headerLines.append("HTTP/1.1 200 OK")
        }
        headerLines.append("Content-Type: \(mimeType)")
        headerLines.append("Content-Length: \(length)")
        headerLines.append("Accept-Ranges: bytes")
        headerLines.append("Connection: close")
        headerLines.append("")
        headerLines.append("")

        guard await send(Data(headerLines.joined(separator: "\r\n").utf8), over: connection) else { return }
        guard !isHead, length > 0 else { return }

        var currentOffset = UInt64(start)
        var remaining = length
        let chunkSize = 262_144
        while remaining > 0, !Task.isCancelled {
            let toRead = Int(min(Int64(chunkSize), remaining))
            guard let chunk = await readFileChunk(at: fileURL, offset: currentOffset, count: toRead),
                  !chunk.isEmpty else { break }
            guard await send(chunk, over: connection) else { break }
            currentOffset += UInt64(chunk.count)
            remaining -= Int64(chunk.count)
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
        upstreamSession: URLSession,
        allowedDomains: Set<String>
    ) async {
        guard HTTPRequestParser.isAllowedUpstreamURL(url, allowedDomainSuffixes: allowedDomains) else {
            await sendSimpleResponse(connection, status: "403 Forbidden")
            return
        }
        var upstreamRequest = URLRequest(url: url)
        upstreamRequest.httpMethod = isHead && !isHLS ? "HEAD" : "GET"
        for (key, value) in headers {
            upstreamRequest.setValue(value, forHTTPHeaderField: key)
        }
        if let rangeHeader, !isHLS {
            upstreamRequest.setValue(rangeHeader, forHTTPHeaderField: "Range")
        }

        let (events, continuation) = AsyncThrowingStream<UpstreamEvent, any Error>.makeStream()
        let delegate = UpstreamDelegate(continuation: continuation, allowedDomains: allowedDomains)
        let task = upstreamSession.dataTask(with: upstreamRequest)
        task.delegate = delegate
        continuation.onTermination = { _ in
            task.cancel()
        }
        defer { task.cancel() }

        if isHLS {
            do {
                try Task.checkCancellation()
                task.resume()
                var stream = events.makeAsyncIterator()
                guard case .response(let http)? = try await stream.next(),
                      (200..<300).contains(http.statusCode) else {
                    await sendSimpleResponse(connection, status: "502 Bad Gateway")
                    return
                }
                var data = Data()
                let maxPlaylistBytes = 4 * 1024 * 1024
                while case .chunk(let chunk)? = try await stream.next() {
                    try Task.checkCancellation()
                    data.append(chunk)
                    delegate.didForward(chunk.count, from: task)
                    guard data.count <= maxPlaylistBytes else {
                        await sendSimpleResponse(connection, status: "502 Bad Gateway")
                        return
                    }
                }
                let playlist = String(decoding: data, as: UTF8.self)
                let finalBase = http.url ?? url
                let rewritten = HLSPlaylistRewriter.rewrite(
                    playlist,
                    baseURL: finalBase,
                    proxyPrefix: proxyPrefix,
                    isAllowedURL: { HTTPRequestParser.isAllowedUpstreamURL($0, allowedDomainSuffixes: allowedDomains) }
                )
                let payload = Data(rewritten.utf8)
                let header = [
                    "HTTP/1.1 200 OK",
                    "Content-Type: application/vnd.apple.mpegurl",
                    "Content-Length: \(payload.count)",
                    "Cache-Control: no-cache",
                    "Connection: close",
                    "",
                    ""
                ].joined(separator: "\r\n")
                guard await send(Data(header.utf8), over: connection) else { return }
                if !isHead {
                    _ = await send(payload, over: connection)
                }
            } catch {
                if !Task.isCancelled {
                    await sendSimpleResponse(connection, status: "502 Bad Gateway")
                }
            }
            return
        }

        var sentHeaders = false
        do {
            try Task.checkCancellation()
            task.resume()
            var stream = events.makeAsyncIterator()
            let response = try await stream.next()
            try Task.checkCancellation()
            guard case .response(let http)? = response else {
                await sendSimpleResponse(connection, status: "502 Bad Gateway")
                return
            }
            let statusCode = http.statusCode
            let reason = HTTPURLResponse.localizedString(forStatusCode: statusCode)
            let contentType = http.value(forHTTPHeaderField: "Content-Type") ?? defaultMimeType

            var headerLines = [
                "HTTP/1.1 \(statusCode) \(reason)",
                "Content-Type: \(contentType)",
                "Accept-Ranges: bytes",
                "Connection: close"
            ]
            if let contentLength = http.value(forHTTPHeaderField: "Content-Length") {
                headerLines.append("Content-Length: \(contentLength)")
            }
            if let contentRange = http.value(forHTTPHeaderField: "Content-Range") {
                headerLines.append("Content-Range: \(contentRange)")
            }
            headerLines.append("")
            headerLines.append("")

            sentHeaders = true
            guard await send(Data(headerLines.joined(separator: "\r\n").utf8), over: connection) else { return }
            guard !isHead else { return }

            while case .chunk(let data)? = try await stream.next() {
                try Task.checkCancellation()
                guard await send(data, over: connection) else { return }
                delegate.didForward(data.count, from: task)
            }
        } catch {
            if !sentHeaders, !Task.isCancelled {
                await sendSimpleResponse(connection, status: "502 Bad Gateway")
            }
        }
    }

    // MARK: - Delegated Pure Helpers

    static func parseHTTPRequest(_ raw: String) -> ParsedHTTPRequest? {
        HTTPRequestParser.parse(raw)
    }

    static func parseByteRange(_ header: String, totalLength: Int64) -> ByteRange? {
        HTTPRequestParser.parseByteRange(header, totalLength: totalLength)
    }

    static func rewriteHLSPlaylist(_ playlist: String, baseURL: URL, proxyPrefix: String) -> String {
        HLSPlaylistRewriter.rewrite(playlist, baseURL: baseURL, proxyPrefix: proxyPrefix)
    }

    static func encodeBase64URL(_ url: URL) -> String {
        HLSPlaylistRewriter.encodeBase64URL(url)
    }

    static func decodeBase64URL(_ encoded: String) -> URL? {
        HLSPlaylistRewriter.decodeBase64URL(encoded)
    }

    private static func readFileChunk(at fileURL: URL, offset: UInt64, count: Int) async -> Data? {
        await withCheckedContinuation { continuation in
            fileIOQueue.async {
                guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
                    continuation.resume(returning: nil)
                    return
                }
                defer { try? handle.close() }
                if offset > 0, (try? handle.seek(toOffset: offset)) == nil {
                    continuation.resume(returning: nil)
                    return
                }
                let data = try? handle.read(upToCount: count)
                continuation.resume(returning: data)
            }
        }
    }

    private static func guessMimeType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "m3u8": "application/vnd.apple.mpegurl"
        case "ts": "video/mp2t"
        case "m4s", "mp4": "video/mp4"
        case "flv": "video/x-flv"
        default: "application/octet-stream"
        }
    }

    // MARK: - Low-Level NWConnection I/O

    private static func readHTTPRequestHeader(from connection: NWConnection, timeout: Duration) async -> String? {
        let box = SendableConnectionBox(connection)
        let timedOut = ProxyFlag()
        let watchdog = Task.detached(priority: .utility) {
            do {
                try await Task.sleep(for: timeout)
                timedOut.value.store(true, ordering: .sequentiallyConsistent)
                box.connection.cancel()
            } catch {}
        }
        defer { watchdog.cancel() }

        var accumulated = Data()
        let delimiter = Data("\r\n\r\n".utf8)
        let maxHeaderBytes = 32_768

        while accumulated.count < maxHeaderBytes, !Task.isCancelled, !timedOut.value.load(ordering: .sequentiallyConsistent) {
            let chunk: Data? = await withCheckedContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, isComplete, error in
                    if let data, !data.isEmpty {
                        continuation.resume(returning: data)
                    } else if isComplete || error != nil {
                        continuation.resume(returning: nil)
                    } else {
                        continuation.resume(returning: Data())
                    }
                }
            }
            guard !timedOut.value.load(ordering: .sequentiallyConsistent), let chunk else { return nil }
            if chunk.isEmpty { continue }
            accumulated.append(chunk)
            if let range = accumulated.range(of: delimiter) {
                return String(decoding: accumulated[..<range.upperBound], as: UTF8.self)
            }
        }
        return nil
    }

    private static func send(_ data: Data, over connection: NWConnection) async -> Bool {
        await withCheckedContinuation { continuation in
            connection.send(content: data, completion: .contentProcessed { error in
                continuation.resume(returning: error == nil)
            })
        }
    }

    private static func sendSimpleResponse(_ connection: NWConnection, status: String) async {
        let response = "HTTP/1.1 \(status)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        _ = await send(Data(response.utf8), over: connection)
    }
}

private final class SendableConnectionBox: @unchecked Sendable {
    let connection: NWConnection
    init(_ connection: NWConnection) {
        self.connection = connection
    }
}

private final class ProxyFlag: Sendable {
    let value = Atomic(false)
}
