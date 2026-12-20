import NeoBiliDomain
import Foundation

struct BiliResponse<T: Decodable>: Decodable {
    let code: Int
    let message: String
    let data: T?

    private enum CodingKeys: String, CodingKey { case code, message, data }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        code = try container.decode(Int.self, forKey: .code)
        message = try container.decodeIfPresent(String.self, forKey: .message) ?? ""
        // 错误响应的 data 可能是字符串或诊断对象，不能先按成功模型解码，
        // 否则 -101 等业务错误会被吞成解析失败，账号失效处理也不会执行。
        data = code == 0 ? try container.decodeIfPresent(T.self, forKey: .data) : nil
    }
}

/// 校验调用方账号会话并调度网页、App HTTP 和只读 gRPC 请求，统一处理业务响应与重试策略。
public struct APIClient: Sendable {

    private static let baseURL = URL(string: "https://api.bilibili.com")!
    let signWebParameters: @Sendable ([String: String]) async throws -> [String: String]
    private let invalidateWebSigner: @Sendable () async -> Void
    private let transport: HTTPTransport
    private let appEncoder: any AppRequestEncoding
    private let authentication: @Sendable () async -> DeviceIdentity.AuthenticatedRequestSnapshot
    private let appAuthentication: @Sendable () async -> DeviceIdentity.AppRequestAccount
    private let appHeaders: @Sendable (UUID) async throws -> [String: String]
    private let onAuthFailure: (@Sendable () -> Void)?

    public init(transport: HTTPTransport,
         appEncoder: any AppRequestEncoding = AppRequestEncoder(),
         authentication: @escaping @Sendable () async -> DeviceIdentity.AuthenticatedRequestSnapshot,
         appAuthentication: @escaping @Sendable () async -> DeviceIdentity.AppRequestAccount,
         appHeaders: @escaping @Sendable (UUID) async throws -> [String: String],
         signWebParameters: @escaping @Sendable ([String: String]) async throws -> [String: String],
         invalidateWebSigner: @escaping @Sendable () async -> Void = {},
         onAuthFailure: (@Sendable () -> Void)? = nil) {
        self.transport = transport
        self.signWebParameters = signWebParameters
        self.invalidateWebSigner = invalidateWebSigner
        self.appEncoder = appEncoder
        self.authentication = authentication
        self.appAuthentication = appAuthentication
        self.appHeaders = appHeaders
        self.onAuthFailure = onAuthFailure
    }

    /// 在实际读取 App 凭据时校验调用方绑定的会话；不能在异步调度之后
    /// 重新绑定到当前账号，否则旧点击可能使用新登录的 access_key。
    func appAccount(expectedSessionID: UUID? = nil) async throws -> DeviceIdentity.AppRequestAccount {
        let account = await appAuthentication()
        try Task.checkCancellation()
        if let expectedSessionID, account.sessionID != expectedSessionID { throw CancellationError() }
        return account
    }

    /// Performs a GET request against `path` with `params`, optionally WBI-signing
    /// the query first, and decodes the `data` field of the response envelope.
    func get<T: Decodable>(
        path: String,
        params: [String: String] = [:],
        requiresWBI: Bool = false,
        additionalHeaders: [String: String] = [:],
        expectedSessionID: UUID? = nil
    ) async throws -> T {
        do {
            return try await performGet(
                path: path,
                params: params,
                requiresWBI: requiresWBI,
                additionalHeaders: additionalHeaders,
                expectedSessionID: expectedSessionID
            )
        } catch BiliAPIError.apiError(let code, _) where requiresWBI && (code == -352 || code == -403) {
            await invalidateWebSigner()
            return try await performGet(
                path: path,
                params: params,
                requiresWBI: requiresWBI,
                additionalHeaders: additionalHeaders,
                expectedSessionID: expectedSessionID
            )
        }
    }

    private func performGet<T: Decodable>(
        path: String,
        params: [String: String],
        requiresWBI: Bool,
        additionalHeaders: [String: String],
        expectedSessionID: UUID?
    ) async throws -> T {
        var finalParams = params
        if requiresWBI {
            finalParams = try await signWebParameters(params)
        }

        guard var components = URLComponents(url: Self.baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false) else {
            throw BiliAPIError.invalidURL
        }
        // 签名与 URL 使用同一套 WBI 转义，避免 URLComponents 改变参与签名的字节。
        components.percentEncodedQueryItems = finalParams
            .sorted { $0.key < $1.key }
            .map { key, value in
                URLQueryItem(
                    name: key,
                    value: value.addingPercentEncoding(withAllowedCharacters: .wbiQueryValueAllowed) ?? value
                )
            }

        guard let url = components.url else {
            throw BiliAPIError.invalidURL
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        let account = await authentication()
        try Task.checkCancellation()
        if let expectedSessionID, account.sessionID != expectedSessionID { throw CancellationError() }
        request.httpShouldHandleCookies = false
        request.setValue(BiliHeaders.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(BiliHeaders.referer, forHTTPHeaderField: "Referer")
        if !account.cookieHeader.isEmpty { request.setValue(account.cookieHeader, forHTTPHeaderField: "Cookie") }
        // 搜索等接口会校验自己的网页来源。调用方最后覆盖默认值，既让普通
        // API 继续共用全站 Referer，也不必为了一个特殊接口复制整段传输代码。
        for (name, value) in additionalHeaders {
            request.setValue(value, forHTTPHeaderField: name)
        }
        let result: T = try await perform(request, retries: 2)
        if let expectedSessionID { _ = try await appAccount(expectedSessionID: expectedSessionID) }
        return result
    }

    /// 少数接口不在 api.bilibili.com 上，返回体也没有 `{code, message, data}`
    /// 这层信封——搜索联想就是这样：结果直接挂在 `result` 上，而且没有候选词
    /// 时连 `code` 都不是 0。这里只负责带上公共请求头并把整个响应体解出来，
    /// 具体形状由调用方自己定义。
    func getRaw<T: Decodable>(
        url: URL,
        additionalHeaders: [String: String] = [:]
    ) async throws -> T {
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        await applyCommonHeaders(to: &request)
        for (name, value) in additionalHeaders {
            request.setValue(value, forHTTPHeaderField: name)
        }

        let (data, response) = try await data(for: request, retries: 2)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw BiliAPIError.httpStatus((response as? HTTPURLResponse)?.statusCode ?? -1)
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw BiliAPIError.decoding(error)
        }
    }

    /// Performs a POST with a form-encoded body. Used by the logged-in write
    /// operations (取消收藏、删除历史、移出稍后再看)： response data carries
    /// nothing useful beyond the envelope's `code`/`message`, so it is decoded
    /// into an empty placeholder and only the business code is checked.
    func post(
        path: String,
        query: [String: String] = [:],
        form: [String: String] = [:],
        additionalHeaders: [String: String] = [:],
        expectedSessionID: UUID? = nil
    ) async throws {
        let _: BiliEmptyData = try await post(
            path: path,
            query: query,
            form: form,
            additionalHeaders: additionalHeaders,
            expectedSessionID: expectedSessionID
        )
    }

    /// 同上，但把响应的 `data` 解出来。点赞这类接口会在 data 里回一段提示文案。
    func post<T: Decodable>(
        path: String,
        query: [String: String] = [:],
        form: [String: String] = [:],
        additionalHeaders: [String: String] = [:],
        expectedSessionID: UUID? = nil
    ) async throws -> T {
        try await performPost(
            path: path,
            query: query,
            form: form,
            jsonBody: nil,
            additionalHeaders: additionalHeaders,
            expectedSessionID: expectedSessionID
        )
    }

    /// 自动读取并校验同一份登录快照中的 CSRF（`bili_jct`）后发送表单 POST，消除各端点的空字符串 CSRF 模板代码。
    func postAuthenticated(
        path: String,
        query: [String: String] = [:],
        form: [String: String] = [:],
        additionalHeaders: [String: String] = [:],
        expectedSessionID: UUID? = nil
    ) async throws {
        let _: BiliEmptyData = try await postAuthenticated(
            path: path,
            query: query,
            form: form,
            additionalHeaders: additionalHeaders,
            expectedSessionID: expectedSessionID
        )
    }

    func postAuthenticated<T: Decodable>(
        path: String,
        query: [String: String] = [:],
        form: [String: String] = [:],
        additionalHeaders: [String: String] = [:],
        expectedSessionID: UUID? = nil
    ) async throws -> T {
        try await performPost(
            path: path,
            query: query,
            form: form,
            jsonBody: nil,
            requiresCSRF: true,
            additionalHeaders: additionalHeaders,
            expectedSessionID: expectedSessionID
        )
    }

    /// 部分网页端接口已迁移为 JSON body（如动态点赞 `dyn/thumb`，
    /// 表单编码会被判成参数错误 4100001）。PiliPlus 用的就是这个格式：
    /// csrf 走 query，业务参数走 JSON body。
    func postJSON(
        path: String,
        query: [String: String] = [:],
        json: [String: Any],
        additionalHeaders: [String: String] = [:],
        expectedSessionID: UUID? = nil
    ) async throws {
        let _: BiliEmptyData = try await postJSON(
            path: path,
            query: query,
            json: json,
            additionalHeaders: additionalHeaders,
            expectedSessionID: expectedSessionID
        )
    }

    func postJSON<T: Decodable>(
        path: String,
        query: [String: String] = [:],
        json: [String: Any],
        additionalHeaders: [String: String] = [:],
        expectedSessionID: UUID? = nil
    ) async throws -> T {
        try await performPost(
            path: path,
            query: query,
            form: nil,
            jsonBody: json,
            additionalHeaders: additionalHeaders,
            expectedSessionID: expectedSessionID
        )
    }

    func postAuthenticatedJSON(
        path: String,
        query: [String: String] = [:],
        includeCSRFInBody: Bool = false,
        json: [String: Any],
        additionalHeaders: [String: String] = [:],
        expectedSessionID: UUID? = nil
    ) async throws {
        let _: BiliEmptyData = try await performPost(
            path: path,
            query: query,
            form: nil,
            jsonBody: json,
            requiresCSRF: true,
            injectCSRFIntoQuery: true,
            injectCSRFIntoJSONBody: includeCSRFInBody,
            additionalHeaders: additionalHeaders,
            expectedSessionID: expectedSessionID
        )
    }

    private func performPost<T: Decodable>(
        path: String,
        query: [String: String],
        form: [String: String]?,
        jsonBody: [String: Any]?,
        requiresCSRF: Bool = false,
        injectCSRFIntoQuery: Bool = false,
        injectCSRFIntoJSONBody: Bool = false,
        additionalHeaders: [String: String],
        expectedSessionID: UUID? = nil
    ) async throws -> T {
        let identity = await authentication()
        try Task.checkCancellation()
        if let expectedSessionID,
           (!identity.isLoggedIn || identity.sessionID != expectedSessionID) {
            throw CancellationError()
        }

        var resolvedQuery = query
        var resolvedForm = form
        var resolvedJSON = jsonBody

        if requiresCSRF {
            guard identity.isLoggedIn, let csrf = identity.csrfToken, !csrf.isEmpty else {
                if identity.isLoggedIn { notifyAuthFailureIfNeeded(for: nil) }
                throw BiliAPIError.apiError(code: -101, message: String(localized: "账号未登录"))
            }
            if injectCSRFIntoQuery, resolvedQuery["csrf"] == nil {
                resolvedQuery["csrf"] = csrf
            }
            if var bodyForm = resolvedForm, bodyForm["csrf"] == nil {
                bodyForm["csrf"] = csrf
                resolvedForm = bodyForm
            }
            if injectCSRFIntoJSONBody, var bodyJSON = resolvedJSON {
                if bodyJSON["csrf"] == nil { bodyJSON["csrf"] = csrf }
                if bodyJSON["csrf_token"] == nil { bodyJSON["csrf_token"] = csrf }
                resolvedJSON = bodyJSON
            }
        }

        guard var components = URLComponents(
            url: Self.baseURL.appendingPathComponent(path),
            resolvingAgainstBaseURL: false
        ) else {
            throw BiliAPIError.invalidURL
        }
        if !resolvedQuery.isEmpty {
            components.queryItems = resolvedQuery
                .sorted { $0.key < $1.key }
                .map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = components.url else {
            throw BiliAPIError.invalidURL
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue(BiliHeaders.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(BiliHeaders.referer, forHTTPHeaderField: "Referer")
        if !identity.cookieHeader.isEmpty {
            request.setValue(identity.cookieHeader, forHTTPHeaderField: "Cookie")
        }
        // 关注等接口会校验自己的来源站点，调用方最后覆盖默认的全站 Referer。
        for (name, value) in additionalHeaders {
            request.setValue(value, forHTTPHeaderField: name)
        }

        if let resolvedJSON {
            guard JSONSerialization.isValidJSONObject(resolvedJSON),
                  let data = try? JSONSerialization.data(withJSONObject: resolvedJSON) else {
                throw BiliAPIError.invalidURL
            }
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = data
        } else {
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            let bodyItems = (resolvedForm ?? [:])
                .sorted { $0.key < $1.key }
                .map { URLQueryItem(name: $0.key, value: $0.value) }
            var formComponents = URLComponents()
            formComponents.queryItems = bodyItems
            request.httpBody = formComponents.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        }

        let result: T = try await perform(request)
        if let expectedSessionID {
            let after = await authentication()
            try Task.checkCancellation()
            if !after.isLoggedIn || after.sessionID != expectedSessionID {
                throw CancellationError()
            }
        }
        return result
    }

    /// App GET 接口，照 PiliPlus 的账号拦截器：有 access_key 就带上，没有就按访客请求；
    /// 整组参数用 iOS 密钥签名。`headers` 是接口自带的请求头，可以覆盖账号相关的通用头
    /// （首页推荐补充 buvid、会话与追踪标识）。
    func getApp<T: Decodable>(path: String, params: [String: String],
                              headers: [String: String] = [:], retries: Int = 2,
                              expectedSessionID: UUID? = nil, requiresAccountCredential: Bool = false, usesAPIHost: Bool = false) async throws -> T {
        let account = try await appAccount(expectedSessionID: expectedSessionID)
        let request = try await encodeAppRequest(.get(path: path, parameters: params,
            requiresAccountCredential: requiresAccountCredential, usesAPIHost: usesAPIHost), context: .init(account: account, headers: headers))
        let result: T = try await perform(request, retries: retries)
        _ = try await appAccount(expectedSessionID: account.sessionID)
        return result
    }

    /// Unary App gRPC uses the same account/device as recommendation and watch feedback.
    /// Credentials are read only after checking the entry's login session.
    func appGRPC(path: String, payload: Data, expectedSessionID: UUID,
                 headers: [String: String]) async throws -> Data {
        let account = try await appAccount(expectedSessionID: expectedSessionID)
        let request = try await encodeAppRequest(.grpc(path: path, payload: payload),
            context: .init(account: account, headers: headers))
        // View and RelatesFeed are read-only; never retry a behavioral write here.
        let (body, response) = try await data(for: request, retries: 2)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw BiliAPIError.httpStatus((response as? HTTPURLResponse)?.statusCode ?? -1)
        }
        if let status = http.value(forHTTPHeaderField: "grpc-status"), status != "0" {
            throw BiliAPIError.apiError(code: Int(status) ?? -1, message: "App 请求失败")
        }
        _ = try await appAccount(expectedSessionID: expectedSessionID)
        return try AppProto.unframe(body)
    }

    /// Confirmed home-card event transport. No automatic retry of an ambiguous write.
    func postRecommendationClick(body: Data, eventCount: Int, expectedSessionID: UUID, realtime: Bool = false) async throws {
        let account = try await appAccount(expectedSessionID: expectedSessionID)
        let operation: AppRequest = realtime ? .realtimeLog(body: body, eventCount: eventCount) : .unrealtimeLog(body: body, eventCount: eventCount)
        let request = try await encodeAppRequest(operation, context: .init(account: account, headers: [:]))
        let (body, response) = try await data(for: request, retries: 0)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw BiliAPIError.httpStatus((response as? HTTPURLResponse)?.statusCode ?? -1)
        }
        if let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
           let code = json["code"] as? Int, code != 0 {
            if code == -101 { notifyAuthFailureIfNeeded(for: request.url) }
            throw BiliAPIError.apiError(code: code, message: "点击上报失败")
        }
    }

    /// APP 端接口（app.bilibili.com）。
    ///
    /// 和网页端是完全两套认证：这里不发 Cookie，改用 `access_key` 表明身份，
    /// 再用 appkey/appsec 给整组参数签名（见 `AppSigner`）。UA 也必须换成
    /// 与 AppClientIdentity 配套的 iPhone 身份。
    ///
    /// 「点踩」等 App 写接口要求具备 App 登录凭据。
    func postApp(
        path: String,
        form: [String: String] = [:],
        expectedSessionID: UUID? = nil,
        usesAPIHost: Bool = false, headers: [String: String] = [:]
    ) async throws {
        let _: BiliEmptyData = try await postAppData(path: path, form: form, expectedSessionID: expectedSessionID,
            usesAPIHost: usesAPIHost, headers: headers)
    }

    func postAppData<T: Decodable>(path: String, form: [String: String], expectedSessionID: UUID?,
                                  usesAPIHost: Bool, headers: [String: String]) async throws -> T {
        let account = try await appAccount(expectedSessionID: expectedSessionID)
        let request = try await encodeAppRequest(.form(path: path, parameters: form, usesAPIHost: usesAPIHost),
            context: .init(account: account, headers: headers))

        let result: T = try await perform(request)
        _ = try await appAccount(expectedSessionID: expectedSessionID)
        return result
    }

    private func encodeAppRequest(_ operation: AppRequest, context: AppRequestContext) async throws -> URLRequest {
        // An injected codec can change bytes, never bypass the credential policy.
        try operation.validate(account: context.account)
        var resolved = context
        let common = try await appHeaders(context.account.sessionID)
        _ = try await appAccount(expectedSessionID: context.account.sessionID)
        // Common identity is present even when a feature has no custom headers.
        // Match HTTP field names case-insensitively before endpoint overrides.
        var merged = Dictionary(common.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { _, last in last })
        for (key, value) in context.headers { merged[key.lowercased()] = value }
        resolved.headers = merged
        return try appEncoder.encode(operation, context: resolved)
    }

    /// Cookie（含登录态）与 UA/Referer 是每个请求的公共部分，集中在这里拼。
    ///
    /// 同时关掉系统的自动 Cookie：登录态由 App 自己保管（Keychain + 下面这个
    /// 手写的 Cookie 头）。如果放任 `HTTPCookieStorage` 也往请求上贴，退出登录
    /// 之后共享罐里残留的 SESSDATA 会继续被发出去——界面显示已退出，接口那边
    /// 却还是登录态，重新登录时两份凭据还会互相打架。
    private func applyCommonHeaders(to request: inout URLRequest) async {
        request.httpShouldHandleCookies = false
        request.setValue(BiliHeaders.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(BiliHeaders.referer, forHTTPHeaderField: "Referer")
        let cookie = await authentication().cookieHeader
        if !cookie.isEmpty {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
    }

    /// 照 PiliPlus 的 RetryInterceptor：只读请求遇到连不上、超时这类网络错误时自动重试，
    /// 最多 2 次，间隔 0.5 秒、1 秒。连接中途断开不重试，请求可能已经到了服务端。
    private func data(for request: URLRequest, retries: Int) async throws -> (Data, URLResponse) {
        try await transport.data(for: request, retries: retries)
    }

    static func isRetryable(_ error: URLError) -> Bool { HTTPTransport.isRetryable(error) }

    private func perform<T: Decodable>(_ request: URLRequest, retries: Int = 0) async throws -> T {
        let (data, response) = try await data(for: request, retries: retries)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw BiliAPIError.httpStatus(status)
        }

        do {
            let decoded = try JSONDecoder().decode(BiliResponse<T>.self, from: data)
            guard decoded.code == 0 else {
                if decoded.code == -101 {
                    notifyAuthFailureIfNeeded(for: request.url)
                }
                throw BiliAPIError.apiError(code: decoded.code, message: decoded.message)
            }
            guard let payload = decoded.data else {
                // 关注、点踩这类写接口成功时根本不返回 data。调用方要的是
                // `BiliEmptyData` 之类的占位类型时，用空对象把它补出来即可；
                // 真正需要内容的类型仍会解码失败，落到下面的错误分支。
                if T.self == BiliEmptyData.self, let empty = BiliEmptyData() as? T {
                    return empty
                }
                if let placeholder = try? JSONDecoder().decode(T.self, from: Data("{}".utf8)) {
                    return placeholder
                }
                throw BiliAPIError.apiError(code: decoded.code, message: String(localized: "响应缺少 data 字段"))
            }
            return payload
        } catch let error as BiliAPIError {
            throw error
        } catch {
            throw BiliAPIError.decoding(error)
        }
    }

    private func notifyAuthFailureIfNeeded(for url: URL?) {
        // /nav 是 AccountStore 用来主动核验登录态的接口，跳过回调防止递归重入。
        if url?.path.hasSuffix("/x/web-interface/nav") == true { return }
        if let onAuthFailure {
            onAuthFailure()
        } else {
            NotificationCenter.default.post(name: .runtimeAuthFailureDetected, object: nil)
        }
    }
}

/// POST 写操作响应的 data 基本没有内容（`{}`）；占位类型让解码忽略全部字段。
struct BiliEmptyData: Decodable {}
