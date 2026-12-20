import NeoBiliDomain
import SwiftUI

enum BiliLinkDestination: Equatable {
    case video(VideoDetailRoute)
    case space(mid: Int)
    case live(roomID: Int)
    case dynamic(id: String)
    case search(keyword: String)
}

/// Link ranges are selected before replacing titles, so URL timestamps and title
/// text can never become accidental playback links. All ranges use UTF-16.
enum CommentLinks {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    private static let videoID = try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9])(?:BV[1-9A-HJ-NP-Za-km-z]{10}|[Aa][Vv][0-9]+)(?![A-Za-z0-9])"#)
    private static let shortLinkHosts: Set<String> = [
        "b23.tv", "www.b23.tv",
        "bili2233.cn", "www.bili2233.cn",
        "acg.tv", "www.acg.tv",
        "b22.top", "www.b22.top"
    ]
    private static let bilibiliWebHosts: Set<String> = [
        "bilibili.com", "www.bilibili.com", "m.bilibili.com", "mobile.bilibili.com"
    ]
    private static let directVideoShortHosts: Set<String> = [
        "b23.tv", "www.b23.tv", "acg.tv", "www.acg.tv"
    ]

    private struct CacheInputs: Hashable {
        let text: String
        let includesTimes: Bool
        let metadata: [String: CommentJumpLink]
        let themeKey: String
    }

    private final class CacheKey: NSObject {
        let inputs: CacheInputs
        private let cachedHash: Int
        init(_ inputs: CacheInputs) {
            self.inputs = inputs
            self.cachedHash = inputs.hashValue
        }
        override var hash: Int { cachedHash }
        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? CacheKey else { return false }
            return cachedHash == other.cachedHash && inputs == other.inputs
        }
    }

    private final class CachedText: NSObject {
        let value: AttributedString
        init(_ value: AttributedString) { self.value = value }
    }
    nonisolated(unsafe) private static let cache: NSCache<CacheKey, CachedText> = {
        let cache = NSCache<CacheKey, CachedText>()
        cache.countLimit = 512
        cache.totalCostLimit = 2 * 1024 * 1024
        return cache
    }()

    struct Link {
        let range: NSRange
        let title: String
        let url: URL
    }

    // 正文及跳转词已在输入处解码。路由和重定向只解析 URL，避免将字面 &amp;t 误当作时间参数。
    static func webURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed.hasPrefix("//") ? "https:" + trimmed : trimmed),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        return url
    }

    static func isShortLink(_ url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host?.lowercased() else { return false }
        return shortLinkHosts.contains(host)
    }

    static func destination(_ url: URL) -> BiliLinkDestination? {
        if let route = videoRoute(url) { return .video(route) }
        if let mid = spaceMid(url) { return .space(mid: mid) }
        if let roomID = liveRoomID(url) { return .live(roomID: roomID) }
        if let dynamicID = dynamicID(url) { return .dynamic(id: dynamicID) }
        if let keyword = searchKeyword(url) { return .search(keyword: keyword) }
        return nil
    }

    static func videoRoute(_ url: URL) -> VideoDetailRoute? {
        let scheme = url.scheme?.lowercased() ?? ""
        let host = url.host?.lowercased() ?? ""
        let segments = normalizedPathSegments(url)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []

        var rawToken: String?
        var allowsBareDigits = false

        if scheme == "bilibili", host == "video" || host == "story" {
            rawToken = segments.first
            allowsBareDigits = true
        } else if ["http", "https"].contains(scheme), bilibiliWebHosts.contains(host) {
            if segments.count >= 2, segments[0].lowercased() == "video" {
                rawToken = segments[1]
            } else if segments.count >= 3, segments[0].lowercased() == "s", segments[1].lowercased() == "video" {
                rawToken = segments[2]
            } else if let first = segments.first, parseVideoIdentifier(first, allowsBareDigits: false) != nil {
                rawToken = first
            }
        } else if ["http", "https"].contains(scheme), directVideoShortHosts.contains(host) {
            if segments.count >= 2, segments[0].lowercased() == "video" {
                rawToken = segments[1]
            } else if let first = segments.first {
                rawToken = first
            }
        } else {
            return nil
        }

        let identifier: (bvid: String, aid: Int?)
        if let rawToken, let parsed = parseVideoIdentifier(rawToken, allowsBareDigits: allowsBareDigits) {
            identifier = parsed
        } else if (scheme == "bilibili" && (host == "video" || host == "story"))
                    || (["http", "https"].contains(scheme) && bilibiliWebHosts.contains(host)) {
            let queryBvid = queryValue(named: ["bvid"], in: query)
            let queryAid = queryValue(named: ["aid", "avid"], in: query)
            if let queryBvid, let parsed = parseVideoIdentifier(queryBvid, allowsBareDigits: false) {
                identifier = parsed
            } else if let queryAid, let parsed = parseVideoIdentifier(queryAid, allowsBareDigits: true) {
                identifier = parsed
            } else {
                return nil
            }
        } else {
            return nil
        }

        let cid = queryValue(named: ["cid"], in: query).flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil }
        let part = queryValue(named: ["p", "page"], in: query).flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil }
        let startTime = parseStartTime(from: query)
        return VideoDetailRoute(
            bvid: identifier.bvid,
            cid: cid,
            aid: identifier.aid,
            initialPart: part,
            initialStartTime: startTime
        )
    }

    static func spaceMid(_ url: URL) -> Int? {
        let scheme = url.scheme?.lowercased() ?? ""
        let host = url.host?.lowercased() ?? ""
        let segments = normalizedPathSegments(url)

        if scheme == "bilibili", host == "space" || host == "author" {
            return segments.first.flatMap(positiveInt)
        }
        guard ["http", "https"].contains(scheme) else { return nil }
        if host == "space.bilibili.com" {
            return segments.first.flatMap(positiveInt)
        }
        if bilibiliWebHosts.contains(host), segments.count >= 2, segments[0].lowercased() == "space" {
            return positiveInt(segments[1])
        }
        return nil
    }

    static func liveRoomID(_ url: URL) -> Int? {
        let scheme = url.scheme?.lowercased() ?? ""
        let host = url.host?.lowercased() ?? ""
        let segments = normalizedPathSegments(url)

        if scheme == "bilibili", host == "live" {
            return segments.first.flatMap(positiveInt)
        }
        guard ["http", "https"].contains(scheme), host == "live.bilibili.com" else { return nil }
        if let first = segments.first, let id = positiveInt(first) {
            return id
        }
        if segments.count >= 2, ["h5", "blanc"].contains(segments[0].lowercased()) {
            return positiveInt(segments[1])
        }
        return nil
    }

    static func dynamicID(_ url: URL) -> String? {
        let scheme = url.scheme?.lowercased() ?? ""
        let host = url.host?.lowercased() ?? ""
        let segments = normalizedPathSegments(url)

        if scheme == "bilibili" {
            if (host == "opus" || host == "following"), segments.count >= 2, segments[0].lowercased() == "detail" {
                return digitsOnlyID(segments[1])
            }
            if host == "dynamic", let first = segments.first {
                return digitsOnlyID(first)
            }
            return nil
        }
        guard ["http", "https"].contains(scheme) else { return nil }
        if host == "t.bilibili.com", let first = segments.first {
            return digitsOnlyID(first)
        }
        if bilibiliWebHosts.contains(host), segments.count >= 2,
           ["opus", "dynamic"].contains(segments[0].lowercased()) {
            return digitsOnlyID(segments[1])
        }
        return nil
    }

    static func searchKeyword(_ url: URL) -> String? {
        let scheme = url.scheme?.lowercased() ?? ""
        let host = url.host?.lowercased() ?? ""
        let segments = normalizedPathSegments(url)

        let isSearchURL: Bool
        if scheme == "bilibili" {
            isSearchURL = host == "search"
        } else if ["http", "https"].contains(scheme) {
            if host == "search.bilibili.com" {
                isSearchURL = true
            } else if bilibiliWebHosts.contains(host),
                      segments.first?.lowercased() == "search" {
                isSearchURL = true
            } else {
                isSearchURL = false
            }
        } else {
            isSearchURL = false
        }

        guard isSearchURL,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }

        let rawKeyword = formDecodedQueryValue(named: ["keyword", "q", "query", "search_word"], in: components)
        let keyword = rawKeyword?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return keyword.isEmpty ? nil : keyword
    }

    private static func normalizedPathSegments(_ url: URL) -> [String] {
        url.pathComponents
            .filter { $0 != "/" && !$0.isEmpty }
            .map { segment in
                let lower = segment.lowercased()
                if lower.hasSuffix(".html") {
                    return String(segment.dropLast(5))
                }
                if lower.hasSuffix(".htm") {
                    return String(segment.dropLast(4))
                }
                return segment
            }
    }

    private static func parseVideoIdentifier(_ raw: String, allowsBareDigits: Bool) -> (bvid: String, aid: Int?)? {
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return nil }
        if token.count == 12,
           token.prefix(2).lowercased() == "bv" {
            let suffix = String(token.dropFirst(2))
            if suffix.range(of: #"^[1-9A-HJ-NP-Za-km-z]{10}$"#, options: .regularExpression) != nil {
                return ("BV" + suffix, nil)
            }
        }
        if token.prefix(2).lowercased() == "av" {
            let digits = String(token.dropFirst(2))
            if let aid = Int(digits), aid > 0, let bvid = VideoIdentifier.bvid(aid: aid) {
                return (bvid, aid)
            }
        } else if allowsBareDigits, let aid = Int(token), aid > 0, let bvid = VideoIdentifier.bvid(aid: aid) {
            return (bvid, aid)
        }
        return nil
    }

    private static func positiveInt(_ raw: String) -> Int? {
        guard !raw.isEmpty, raw.allSatisfy(\.isASCII), raw.allSatisfy(\.isNumber),
              let value = Int(raw), value > 0 else { return nil }
        return value
    }

    private static func digitsOnlyID(_ raw: String) -> String? {
        guard !raw.isEmpty, raw.allSatisfy(\.isASCII), raw.allSatisfy(\.isNumber) else { return nil }
        return raw
    }

    private static func queryValue(named names: [String], in items: [URLQueryItem]) -> String? {
        let lowerNames = Set(names.map { $0.lowercased() })
        return items.first(where: { lowerNames.contains($0.name.lowercased()) })?.value
    }

    /// 兼容表单编码（`+` 表示空格、`%2B` 表示字面 `+`）与标准百分号编码。
    private static func formDecodedQueryValue(named names: [String], in components: URLComponents) -> String? {
        let lowerNames = Set(names.map { $0.lowercased() })
        if let encodedItems = components.percentEncodedQueryItems,
           let raw = encodedItems.first(where: { lowerNames.contains($0.name.lowercased()) })?.value {
            return raw.replacingOccurrences(of: "+", with: "%20").removingPercentEncoding ?? raw
        }
        return components.queryItems.flatMap { queryValue(named: names, in: $0) }
    }

    private static func parseStartTime(from query: [URLQueryItem]) -> TimeInterval? {
        if let rawT = queryValue(named: ["t"], in: query), let seconds = parseTimestampSeconds(rawT) {
            return seconds
        }
        if let rawProgress = queryValue(named: ["start_progress"], in: query),
           let milliseconds = Double(rawProgress), milliseconds.isFinite, milliseconds > 0 {
            return milliseconds / 1000.0
        }
        return nil
    }

    private static func parseTimestampSeconds(_ raw: String) -> TimeInterval? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }
        if let value = Double(trimmed), value.isFinite, value >= 0 {
            return value
        }
        var total = 0.0
        var number = ""
        var matchedUnit = false
        for char in trimmed {
            if char.isNumber || char == "." {
                number.append(char)
            } else if let value = Double(number), value.isFinite, value >= 0 {
                switch char {
                case "h": total += value * 3600; matchedUnit = true
                case "m": total += value * 60; matchedUnit = true
                case "s": total += value; matchedUnit = true
                default: return nil
                }
                number = ""
            } else {
                return nil
            }
        }
        if !number.isEmpty {
            guard matchedUnit, let value = Double(number), value.isFinite, value >= 0 else { return nil }
            total += value
        }
        return matchedUnit ? total : nil
    }

    private static func metadataDestination(token: String, value: CommentJumpLink) -> URL? {
        if let rawApp = value.appURLSchema.map(CommentTextEntities.decode),
           let appURL = URL(string: rawApp), destination(appURL) != nil {
            return appURL
        }
        if let rawURL = value.url.map(CommentTextEntities.decode) {
            if let direct = URL(string: rawURL), destination(direct) != nil { return direct }
            if let web = webURL(rawURL) { return web }
        }
        if let direct = URL(string: token), destination(direct) != nil { return direct }
        if let web = webURL(token) { return web }
        if let parsed = parseVideoIdentifier(token, allowsBareDigits: false) {
            return URL(string: "https://www.bilibili.com/video/\(parsed.bvid)")
        }
        if !token.contains("://"),
           let candidate = webURL("https://" + token),
           destination(candidate) != nil || isShortLink(candidate) {
            return candidate
        }
        return nil
    }

    private struct ScanHints {
        var hasURLPunctuation = false
        var hasVideoIDPrefix = false
        var hasColon = false

        var mayContainLink: Bool { hasURLPunctuation || hasVideoIDPrefix || hasColon }
    }

    private static func scanHints(_ text: String) -> ScanHints {
        var hints = ScanHints()
        var previous: Unicode.Scalar?
        for scalar in text.unicodeScalars {
            switch scalar {
            case ".", "/", "@":
                hints.hasURLPunctuation = true
            case ":":
                hints.hasURLPunctuation = true
                hints.hasColon = true
            case "：":
                hints.hasColon = true
            case "。", "．", "｡":
                // Fullwidth dots only matter for domain-like patterns if ASCII follows; keep cheap check.
                if let previous, previous.isASCII && (previous.properties.isAlphabetic || ("0"..."9").contains(previous)) {
                    hints.hasURLPunctuation = true
                }
            case "V" where previous == "B", "v" where previous == "a", "V" where previous == "A":
                hints.hasVideoIDPrefix = true
            default:
                break
            }
            previous = scalar
        }
        return hints
    }

    static func links(in text: String, metadata: [String: CommentJumpLink], includesTimes: Bool) -> [Link] {
        let hints = scanHints(text)
        guard !metadata.isEmpty || hints.hasURLPunctuation || hints.hasVideoIDPrefix || (includesTimes && hints.hasColon) else {
            return []
        }
        return detectLinks(in: text, metadata: metadata, includesTimes: includesTimes, hints: hints)
    }

    static func mayContainLink(_ text: String) -> Bool {
        scanHints(text).mayContainLink
    }

    static func detectLinks(in text: String, metadata: [String: CommentJumpLink], includesTimes: Bool) -> [Link] {
        detectLinks(in: text, metadata: metadata, includesTimes: includesTimes, hints: scanHints(text))
    }

    private static func detectLinks(in text: String, metadata: [String: CommentJumpLink],
                                    includesTimes: Bool, hints: ScanHints) -> [Link] {
        let source = text as NSString
        let full = NSRange(location: 0, length: source.length)
        var links: [Link] = []
        func insert(_ range: NSRange, title: String, url: URL) {
            guard !links.contains(where: { NSIntersectionRange($0.range, range).length > 0 }) else { return }
            links.append(Link(range: range, title: title, url: url))
        }
        if !metadata.isEmpty {
            for (token, value) in metadata.sorted(by: { $0.key.count > $1.key.count || ($0.key.count == $1.key.count && $0.key < $1.key) }) {
                guard !token.isEmpty else { continue }
                guard let destination = metadataDestination(token: token, value: value) else { continue }
                var search = full
                while search.length > 0 {
                    let range = source.range(of: token, range: search)
                    guard range.location != NSNotFound else { break }
                    let title = value.title.flatMap { $0.isEmpty ? nil : $0 } ?? token
                    insert(range, title: title, url: destination)
                    search = NSRange(location: NSMaxRange(range), length: source.length - NSMaxRange(range))
                }
            }
        }
        var detectedLinkRanges: [NSRange] = []
        if hints.hasURLPunctuation, let detector {
            let matches = detector.matches(in: text, range: full)
            detectedLinkRanges.reserveCapacity(matches.count)
            for match in matches {
                detectedLinkRanges.append(match.range)
                let matchedText = source.substring(with: match.range)
                let candidateURL = webURL(matchedText) ?? match.url.flatMap { webURL($0.absoluteString) }
                guard let url = candidateURL else { continue }
                insert(match.range, title: matchedText, url: url)
            }
        }
        if hints.hasVideoIDPrefix, let videoID {
            for match in videoID.matches(in: text, range: full) {
                let token = source.substring(with: match.range)
                if let url = URL(string: "https://www.bilibili.com/video/\(token)") {
                    insert(match.range, title: token, url: url)
                }
            }
        }
        if includesTimes && hints.hasColon {
            for match in CommentTimeLinks.matches(in: text, excludingLinkRanges: detectedLinkRanges) {
                if let url = URL(string: "neobili://comment-time/\(match.seconds)") {
                    insert(match.range, title: source.substring(with: match.range), url: url)
                }
            }
        }
        return links.sorted { $0.range.location < $1.range.location }
    }

    static func attributed(
        _ text: String,
        metadata: [String: CommentJumpLink],
        includesTimes: Bool,
        linkColor: Color = AppTheme.current.color,
        themeKey: String = AppTheme.current.id
    ) -> AttributedString {
        let hints = scanHints(text)
        if metadata.isEmpty && !hints.hasURLPunctuation && !hints.hasVideoIDPrefix && !(includesTimes && hints.hasColon) {
            return AttributedString(text)
        }
        let key = CacheKey(CacheInputs(text: text, includesTimes: includesTimes, metadata: metadata, themeKey: themeKey))
        if let cached = cache.object(forKey: key) { return cached.value }
        let links = detectLinks(in: text, metadata: metadata, includesTimes: includesTimes, hints: hints)
        var result: AttributedString
        if links.isEmpty {
            result = AttributedString(text)
        } else {
            let source = text as NSString
            result = AttributedString()
            var cursor = 0
            for link in links {
                result += AttributedString(source.substring(with: NSRange(location: cursor, length: link.range.location - cursor)))
                var span = AttributedString(link.title)
                span.link = link.url
                span.foregroundColor = linkColor
                result += span
                cursor = NSMaxRange(link.range)
            }
            result += AttributedString(source.substring(from: cursor))
        }
        cache.setObject(CachedText(result), forKey: key, cost: text.utf16.count * 8 + 128)
        return result
    }
}
