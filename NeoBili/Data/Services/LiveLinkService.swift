import NeoBiliDomain
import Foundation

extension LinkService {
    private static let shortLinkHosts: Set<String> = [
        "b23.tv", "www.b23.tv",
        "bili2233.cn", "www.bili2233.cn",
        "acg.tv", "www.acg.tv",
        "b22.top", "www.b22.top"
    ]

    public static func live(session: URLSession) -> Self {
        Self(resolve: { url in
            try await resolveRedirect(for: url, session: session)
        })
    }

    private static func resolveRedirect(for original: URL, session: URLSession) async throws -> URL? {
        var current = upgradingToHTTPS(original)
        for _ in 0..<5 {
            let next: URL?
            if let headTarget = try? await nextHop(for: current, method: "HEAD", session: session) {
                next = headTarget
            } else {
                try Task.checkCancellation()
                next = try await nextHop(for: current, method: "GET", session: session)
            }
            if let next {
                current = upgradingToHTTPS(next)
                if !isShortLinkHost(current) {
                    return current
                }
                continue
            }
            return isShortLinkHost(current) ? nil : current
        }
        return isShortLinkHost(current) ? nil : current
    }

    private static func nextHop(for url: URL, method: String, session: URLSession) async throws -> URL? {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 10
        request.setValue(BiliHeaders.userAgent, forHTTPHeaderField: "User-Agent")
        let capturer = SingleRedirectCapturer()
        let (_, response) = try await session.data(for: request, delegate: capturer)
        if let redirected = capturer.redirectURL {
            return redirected
        }
        if let http = response as? HTTPURLResponse {
            if (300...399).contains(http.statusCode),
               let location = http.value(forHTTPHeaderField: "Location"),
               let target = URL(string: location, relativeTo: url)?.absoluteURL {
                return target
            }
            guard (200...299).contains(http.statusCode) else {
                return nil
            }
        }
        if let finalURL = response.url, finalURL != url {
            return finalURL
        }
        return nil
    }

    private static func upgradingToHTTPS(_ url: URL) -> URL {
        guard url.scheme?.lowercased() == "http",
              var components = URLComponents(url: url, resolvingAgainstBaseURL: true) else {
            return url
        }
        components.scheme = "https"
        return components.url ?? url
    }

    private static func isShortLinkHost(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return shortLinkHosts.contains(host)
    }
}

private final class SingleRedirectCapturer: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var captured: URL?

    var redirectURL: URL? {
        lock.withLock { captured }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        if let url = request.url {
            lock.withLock { captured = url }
        }
        // 拿到跳转目标后立刻停止，避免再去下载整个目标网页或触发风控重定向。
        completionHandler(nil)
    }
}
