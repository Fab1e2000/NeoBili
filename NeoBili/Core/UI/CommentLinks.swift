import NeoBiliDomain
import SwiftUI

/// Link ranges are selected before replacing titles, so URL timestamps and title
/// text can never become accidental playback links. All ranges use UTF-16.
enum CommentLinks {
    private static let detector = try! NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    private static let videoID = try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9])(?:BV[1-9A-HJ-NP-Za-km-z]{10}|av[0-9]+)(?![A-Za-z0-9])"#)

    private struct CacheInputs: Hashable {
        let text: String
        let includesTimes: Bool
        let metadata: [String: CommentJumpLink]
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

    static func webURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw.hasPrefix("//") ? "https:" + raw : raw),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        return url
    }

    static func videoRoute(_ url: URL) -> VideoDetailRoute? {
        let scheme = url.scheme?.lowercased()
        let host = url.host?.lowercased()
        let token: String
        if scheme == "bilibili", host == "video" {
            token = url.pathComponents.dropFirst().first ?? ""
        } else if ["http", "https"].contains(scheme ?? ""),
                  ["bilibili.com", "www.bilibili.com", "m.bilibili.com"].contains(host ?? ""),
                  url.pathComponents.count >= 3, url.pathComponents[1] == "video" {
            token = url.pathComponents[2]
        } else { return nil }
        // 分享链接常带 p=1，那就是第一集，和默认打开是同一处。
        // 其他分 P 或起播时间不能静默落到第一集开头，那些仍交给浏览器。
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if query.contains(where: { item in
            if item.name == "t" || item.name == "start_progress" { return true }
            return item.name == "p" && item.value != "1"
        }) { return nil }
        if token.range(of: #"^BV[1-9A-HJ-NP-Za-km-z]{10}$"#, options: .regularExpression) != nil {
            return VideoDetailRoute(bvid: token)
        }
        let digits = token.hasPrefix("av") ? String(token.dropFirst(2)) : token
        if let aid = Int(digits), let bvid = VideoIdentifier.bvid(aid: aid) {
            return VideoDetailRoute(bvid: bvid, aid: aid)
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
            case "V" where previous == "B", "v" where previous == "a":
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
                let appURL = value.appURLSchema.flatMap(URL.init(string:))
                let destination = appURL.flatMap { videoRoute($0) == nil ? nil : $0 } ?? webURL(token)
                guard let destination else { continue }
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
        if hints.hasURLPunctuation {
            let matches = detector.matches(in: text, range: full)
            detectedLinkRanges.reserveCapacity(matches.count)
            for match in matches {
                detectedLinkRanges.append(match.range)
                guard let url = match.url, webURL(url.absoluteString) != nil else { continue }
                insert(match.range, title: source.substring(with: match.range), url: url)
            }
        }
        if hints.hasVideoIDPrefix {
            for match in videoID.matches(in: text, range: full) {
                let token = source.substring(with: match.range)
                insert(match.range, title: token, url: URL(string: "https://www.bilibili.com/video/\(token)")!)
            }
        }
        if includesTimes && hints.hasColon {
            for match in CommentTimeLinks.matches(in: text, excludingLinkRanges: detectedLinkRanges) {
                insert(match.range, title: source.substring(with: match.range),
                       url: URL(string: "neobili://comment-time/\(match.seconds)")!)
            }
        }
        return links.sorted { $0.range.location < $1.range.location }
    }

    static func attributed(_ text: String, metadata: [String: CommentJumpLink], includesTimes: Bool) -> AttributedString {
        let hints = scanHints(text)
        if metadata.isEmpty && !hints.hasURLPunctuation && !hints.hasVideoIDPrefix && !(includesTimes && hints.hasColon) {
            return AttributedString(text)
        }
        let key = CacheKey(CacheInputs(text: text, includesTimes: includesTimes, metadata: metadata))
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
                span.foregroundColor = .blue
                result += span
                cursor = NSMaxRange(link.range)
            }
            result += AttributedString(source.substring(from: cursor))
        }
        cache.setObject(CachedText(result), forKey: key, cost: text.utf16.count * 8 + 128)
        return result
    }
}
