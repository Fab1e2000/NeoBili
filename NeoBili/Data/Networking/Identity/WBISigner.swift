import NeoBiliDomain
import Foundation
import CryptoKit
import Network

/// Implements Bilibili's "WBI" request signing scheme.
///
/// The web frontend derives a per-session "mixin key" from two key fragments
/// (`img_key` / `sub_key`) embedded in the URLs returned by the nav endpoint,
/// shuffles them through a fixed permutation table, and uses the result to
/// MD5-sign every query string (plus a `wts` timestamp) into a `w_rid` value.
/// Endpoints under `.../wbi/...` reject requests that don't carry a valid
/// `wts`/`w_rid` pair.
public actor WBISigner {

    private static let mixinKeyEncTab: [Int] = [
        46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35,
        27, 43, 5, 49, 33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13,
        37, 48, 7, 16, 24, 55, 40, 61, 26, 17, 0, 1, 60, 51, 30, 4,
        22, 25, 54, 21, 56, 59, 6, 63, 57, 62, 11, 36, 20, 34, 44, 52
    ]

    private let defaults: UserDefaults
    private let session: URLSession
    private let cookieHeader: @Sendable () async -> String
    private let nowProvider: @Sendable () -> Date
    private let monotonicClock: @Sendable () -> TimeInterval
    private let mixinKeyDefaultsKey = "neobili.wbi.mixinKey"
    private let savedAtDefaultsKey = "neobili.wbi.mixinKeySavedAt"

    private var cachedMixinKey: String?
    private var cachedAt: Date?
    /// 同一时间只允许一个 nav 请求。多个接口同时启动时，其余的会复用这一个结果，
    /// 否则首屏会连着发好几次相同的密钥请求，把真正要用的接口挤到后面。
    private var refreshTask: Task<String, Error>?
    private var generation: UInt64 = 0
    private var networkMonitor: NWPathMonitor?

    deinit {
        networkMonitor?.cancel()
    }
    public init(session: URLSession, defaults: UserDefaults = .standard,
         cookieHeader: @escaping @Sendable () async -> String,
         nowProvider: @escaping @Sendable () -> Date = { Date() },
         monotonicClock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.session = session
        self.defaults = defaults
        self.cookieHeader = cookieHeader
        self.nowProvider = nowProvider
        self.monotonicClock = monotonicClock
        // 密钥写进本地存储，冷启动时不必再等一次 nav 请求。
        cachedMixinKey = defaults.string(forKey: mixinKeyDefaultsKey)
        let savedAt = defaults.double(forKey: savedAtDefaultsKey)
        cachedAt = savedAt > 0 ? Date(timeIntervalSince1970: savedAt) : nil
    }

    /// App 启动时先把密钥准备好，第一次视频请求就不用排在 nav 请求后面。
    public nonisolated func warmUp() {
        Task {
            await startNetworkMonitorIfNeeded()
            _ = try? await sign(params: [:])
        }
    }

    private func startNetworkMonitorIfNeeded() {
        guard !AppNetwork.isRegression, networkMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { [weak self] in await self?.clearFailureCooldown() }
        }
        monitor.start(queue: DispatchQueue(label: "com.neobili.wbi.network"))
        networkMonitor = monitor
    }

    /// 清除失败冷却（例如网络重新连接后），不丢弃已缓存的有效密钥。
    public func clearFailureCooldown() {
        lastFailedUptime = nil
        lastError = nil
    }

    /// 主动失效当前 WBI 密钥与失败冷却（例如接口返回 -352 / -403 疑似密钥轮换时调用）。
    public func invalidate() async {
        generation &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        cachedMixinKey = nil
        cachedAt = nil
        lastFailedUptime = nil
        lastError = nil
        defaults.removeObject(forKey: mixinKeyDefaultsKey)
        defaults.removeObject(forKey: savedAtDefaultsKey)
    }

    /// Returns the query items with `wts` and `w_rid` appended, signed with the
    /// current mixin key.
    public func sign(params: [String: String]) async throws -> [String: String] {
        try Task.checkCancellation()
        let mixinKey = try await mixinKeyValue()
        // 共享 nav 请求不能被单个调用方取消，但它结束后已取消的调用方
        // 必须退出，避免继续把搜索/推荐的过期请求发出去。
        try Task.checkCancellation()
        // 过滤要在签名之前做，而且**过滤后的值也要原样发出去**：
        // 摘要是按这些值算的，发别的就对不上了。
        var signedParams = params.mapValues(sanitize)
        let wts = String(Int(nowProvider().timeIntervalSince1970))
        signedParams["wts"] = wts

        let sortedKeys = signedParams.keys.sorted()
        let queryString = sortedKeys
            .map { key -> String in
                let value = signedParams[key] ?? ""
                let encoded = value.addingPercentEncoding(withAllowedCharacters: .wbiQueryValueAllowed) ?? value
                return "\(key)=\(encoded)"
            }
            .joined(separator: "&")

        let digestInput = queryString + mixinKey
        let wRid = Insecure.MD5.hash(data: Data(digestInput.utf8))
            .map { String(format: "%02x", $0) }
            .joined()

        signedParams["w_rid"] = wRid
        return signedParams
    }

    /// Strips characters Bilibili's own signer filters out of values before hashing.
    private func sanitize(_ value: String) -> String {
        value.filter { !"!'()*".contains($0) }
    }

    private func mixinKeyValue() async throws -> String {
        if let cached = cachedMixinKey,
           let cachedAt,
           Self.isValidKey(cached),
           Self.isCacheFresh(savedAt: cachedAt, now: nowProvider()) {
            return cached
        }
        // 断网/风控期间 nav 必失败：使用单调时钟记录冷却窗口，防止系统墙钟回拨把冷却期无限拉长。
        if let lastFailedUptime,
           let lastError {
            let elapsed = monotonicClock() - lastFailedUptime
            if elapsed >= 0, elapsed < Self.navFailureCooldown {
                if let refreshTask { return try await refreshTask.value }
                throw lastError
            }
        }
        if let refreshTask {
            return try await refreshTask.value
        }

        let capturedGeneration = generation
        let task = Task { () throws -> String in
            let (imgKey, subKey) = try await fetchKeyFragments()
            return try Self.makeMixinKey(imgKey: imgKey, subKey: subKey)
        }
        refreshTask = task
        defer {
            if generation == capturedGeneration {
                refreshTask = nil
            }
        }

        do {
            let key = try await task.value
            guard generation == capturedGeneration else {
                return try await mixinKeyValue()
            }
            let now = nowProvider()
            cachedMixinKey = key
            cachedAt = now
            lastFailedUptime = nil
            lastError = nil
            defaults.set(key, forKey: mixinKeyDefaultsKey)
            defaults.set(now.timeIntervalSince1970, forKey: savedAtDefaultsKey)
            return key
        } catch {
            if generation == capturedGeneration {
                lastFailedUptime = monotonicClock()
                lastError = error
            }
            throw error
        }
    }

    /// nav 最近一次失败的单调时钟时刻与错误；短暂冷却期内合并突发请求，网络恢复后立即清空。
    private var lastFailedUptime: TimeInterval?
    private var lastError: Error?
    static let navFailureCooldown: TimeInterval = 5

    static let beijingCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? TimeZone(secondsFromGMT: 8 * 3600)!
        return calendar
    }()

    private static func isValidKey(_ key: String) -> Bool {
        key.utf8.count == 32 && key.utf8.allSatisfy {
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }
    }

    static func makeMixinKey(imgKey: String, subKey: String) throws -> String {
        guard isValidKey(imgKey), isValidKey(subKey) else { throw BiliAPIError.missingWbiKeys }
        let raw = Array((imgKey + subKey).utf8)
        return String(decoding: mixinKeyEncTab.prefix(32).map { raw[$0] }, as: UTF8.self)
    }

    /// WBI 图片密钥并不需要按小时刷新。PiliPlus 也是把同一天拿到的密钥直接
    /// 持久复用；这样重新打开 App 后，首页推荐和第一个视频都能立刻签名，
    /// 不会因为上次启动已超过一小时而先串行等待一次 `/nav`。
    ///
    /// 单独保留成纯函数，既能固定“跨自然日才过期”的语义，也便于单元测试。
    static func isCacheFresh(
        savedAt: Date,
        now: Date = Date(),
        calendar: Calendar = WBISigner.beijingCalendar
    ) -> Bool {
        calendar.isDate(savedAt, inSameDayAs: now)
    }

    private struct NavResponse: Decodable {
        struct WbiImg: Decodable {
            let imgUrl: String
            let subUrl: String
            enum CodingKeys: String, CodingKey {
                case imgUrl = "img_url"
                case subUrl = "sub_url"
            }
        }
        struct DataPayload: Decodable {
            let wbiImg: WbiImg
            enum CodingKeys: String, CodingKey {
                case wbiImg = "wbi_img"
            }
        }
        let code: Int
        let data: DataPayload?
    }

    private func fetchKeyFragments() async throws -> (imgKey: String, subKey: String) {
        guard let url = URL(string: "https://api.bilibili.com/x/web-interface/nav") else {
            throw BiliAPIError.invalidURL
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.httpShouldHandleCookies = false
        request.setValue(BiliHeaders.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(BiliHeaders.referer, forHTTPHeaderField: "Referer")
        let cookie = await cookieHeader()
        if !cookie.isEmpty {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw BiliAPIError.httpStatus((response as? HTTPURLResponse)?.statusCode ?? -1)
        }
        let decoded = try JSONDecoder().decode(NavResponse.self, from: data)
        guard let wbiImg = decoded.data?.wbiImg else {
            throw BiliAPIError.missingWbiKeys
        }
        let imgKey = filename(from: wbiImg.imgUrl)
        let subKey = filename(from: wbiImg.subUrl)
        guard !imgKey.isEmpty, !subKey.isEmpty else {
            throw BiliAPIError.missingWbiKeys
        }
        return (imgKey, subKey)
    }

    private func filename(from urlString: String) -> String {
        guard let url = URL(string: urlString) else { return "" }
        return url.deletingPathExtension().lastPathComponent
    }
}

extension CharacterSet {
    /// WBI 查询值仅保留字母、数字与 -_.~，签名与传输必须使用同一份转义规则。
    static let wbiQueryValueAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-_.~")
        return set
    }()
}
