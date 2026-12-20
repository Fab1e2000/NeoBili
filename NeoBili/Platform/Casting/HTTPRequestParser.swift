import Darwin
import Foundation

/// 零网络依赖的轻量 HTTP 请求头、Range 与上游安全域名/IP 校验器。
enum HTTPRequestParser {
    struct ParsedHTTPRequest: Equatable, Sendable {
        let method: String
        let path: String
        let headers: [String: String]
    }

    struct ByteRange: Equatable, Sendable {
        let start: Int64
        let end: Int64
        var length: Int64 { end - start + 1 }
    }

    static let defaultAllowedDomainSuffixes: Set<String> = [
        "bilivideo.com",
        "bilivideo.cn",
        "hdslb.com",
        "bilibili.com",
        "biliapi.net",
        "biliapi.com",
        "akamaized.net",
        "szbdyd.com",
        "smtcdns.net",
        "bdydns.com",
        "ovscdns.com",
        "cdnhwc2.com",
        "alicdn.com",
        "myqcloud.com",
        "ksyungslb.com"
    ]

    static func parse(_ raw: String) -> ParsedHTTPRequest? {
        let lines = raw.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0])
        let path = String(parts[1])
        guard !method.isEmpty, path.hasPrefix("/") else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if line.isEmpty { break }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !key.isEmpty {
                headers[key] = value
            }
        }
        return ParsedHTTPRequest(method: method, path: path, headers: headers)
    }

    static func parseByteRange(_ header: String, totalLength: Int64) -> ByteRange? {
        guard totalLength > 0 else { return nil }
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("bytes=") else { return nil }
        let spec = String(trimmed.dropFirst("bytes=".count))
            .split(separator: ",").first
            .map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        guard let dash = spec.firstIndex(of: "-") else { return nil }
        let startPart = String(spec[..<dash])
        let endPart = String(spec[spec.index(after: dash)...])

        if startPart.isEmpty {
            guard let suffix = Int64(endPart), suffix > 0 else { return nil }
            let start = max(0, totalLength - suffix)
            return ByteRange(start: start, end: totalLength - 1)
        }
        guard let start = Int64(startPart), start >= 0, start < totalLength else { return nil }
        if endPart.isEmpty {
            return ByteRange(start: start, end: totalLength - 1)
        }
        guard let rawEnd = Int64(endPart), rawEnd >= start else { return nil }
        return ByteRange(start: start, end: min(rawEnd, totalLength - 1))
    }

    /// 校验投屏代理允许访问的上游媒体地址：拒绝回环/内网/链路本地 IP 与非白名单域名，防止局域网 SSRF。
    static func isAllowedUpstreamURL(
        _ url: URL,
        allowedDomainSuffixes: Set<String> = defaultAllowedDomainSuffixes
    ) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.user == nil, url.password == nil,
              let rawHost = url.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawHost.isEmpty else {
            return false
        }
        let host = normalizeHost(rawHost)
        guard !host.isEmpty, !isLoopbackOrPrivateHost(host), !isIPLiteral(host) else {
            return false
        }
        return allowedDomainSuffixes.contains { domain in
            let normalizedDomain = domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return host == normalizedDomain || host.hasSuffix("." + normalizedDomain)
        }
    }

    static func isLoopbackOrPrivateHost(_ rawHost: String) -> Bool {
        let host = normalizeHost(rawHost)
        guard !host.isEmpty else { return true }
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") {
            return true
        }
        if let ipv4 = parseIPv4(host) {
            return isRestrictedIPv4(ipv4)
        }
        if let ipv6 = parseIPv6(host) {
            return isRestrictedIPv6(ipv6)
        }
        return false
    }

    static func isIPLiteral(_ rawHost: String) -> Bool {
        let host = normalizeHost(rawHost)
        return parseIPv4(host) != nil || parseIPv6(host) != nil
    }

    private static func normalizeHost(_ rawHost: String) -> String {
        var host = rawHost.lowercased()
        if host.hasPrefix("["), host.hasSuffix("]"), host.count >= 2 {
            host.removeFirst()
            host.removeLast()
        }
        if let percent = host.firstIndex(of: "%") {
            host = String(host[..<percent])
        }
        while host.hasSuffix(".") {
            host.removeLast()
        }
        return host
    }

    private static func parseIPv4(_ host: String) -> UInt32? {
        var addr = in_addr()
        guard host.withCString({ inet_pton(AF_INET, $0, &addr) }) == 1 else {
            // 同时防御八进制 / 单整数形式的 IPv4 变形（如 2130706433、0177.0.0.1）。
            var legacy = in_addr()
            if host.allSatisfy({ $0.isNumber || $0 == "." || $0 == "x" || ("a"..."f").contains($0) }),
               host.withCString({ inet_aton($0, &legacy) }) == 1 {
                return UInt32(bigEndian: legacy.s_addr)
            }
            return nil
        }
        return UInt32(bigEndian: addr.s_addr)
    }

    private static func parseIPv6(_ host: String) -> [UInt8]? {
        var addr = in6_addr()
        guard host.withCString({ inet_pton(AF_INET6, $0, &addr) }) == 1 else { return nil }
        return withUnsafeBytes(of: &addr) { Array($0) }
    }

    private static func isRestrictedIPv4(_ ip: UInt32) -> Bool {
        let b0 = (ip >> 24) & 0xFF
        let b1 = (ip >> 16) & 0xFF
        if b0 == 0 || b0 == 10 || b0 == 127 { return true }
        if b0 == 169 && b1 == 254 { return true }
        if b0 == 172 && (16...31).contains(b1) { return true }
        if b0 == 192 && b1 == 168 { return true }
        if b0 == 100 && (64...127).contains(b1) { return true }
        if b0 >= 224 { return true }
        return false
    }

    private static func isRestrictedIPv6(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == 16 else { return true }
        // :: (unspecified) or ::1 (loopback)
        if bytes.dropLast().allSatisfy({ $0 == 0 }) && (bytes[15] == 0 || bytes[15] == 1) {
            return true
        }
        // IPv4-mapped IPv6 ::ffff:x.x.x.x or IPv4-compatible ::x.x.x.x
        if bytes[0..<10].allSatisfy({ $0 == 0 }),
           (bytes[10] == 0 && bytes[11] == 0) || (bytes[10] == 0xFF && bytes[11] == 0xFF) {
            let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            return isRestrictedIPv4(v4)
        }
        // Unique Local fc00::/7
        if (bytes[0] & 0xFE) == 0xFC { return true }
        // Link-Local fe80::/10
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return true }
        // Multicast ff00::/8
        if bytes[0] == 0xFF { return true }
        return false
    }
}
