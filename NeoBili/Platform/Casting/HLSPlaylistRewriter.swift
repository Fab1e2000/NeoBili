import Foundation

/// 零网络依赖的 HLS (.m3u8) 播放列表重写器：
/// 重写全部分片行及同一标签行内的所有 `URI="..."` 属性，使 DLNA 设备请求继续经过本地代理并受上游域名校验保护。
enum HLSPlaylistRewriter {
    static func rewrite(
        _ playlist: String,
        baseURL: URL,
        proxyPrefix: String,
        isAllowedURL: (URL) -> Bool = { HTTPRequestParser.isAllowedUpstreamURL($0) }
    ) -> String {
        let lines = playlist.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        let rewritten = lines.map { line -> String in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { return line }
            if trimmed.hasPrefix("#") {
                return rewriteAllTagURIs(in: line, baseURL: baseURL, proxyPrefix: proxyPrefix, isAllowedURL: isAllowedURL)
            }
            guard let resolved = URL(string: trimmed, relativeTo: baseURL)?.absoluteURL,
                  isAllowedURL(resolved) else {
                return "\(proxyPrefix)/blocked"
            }
            return "\(proxyPrefix)/seg?u=\(encodeBase64URL(resolved))"
        }
        return rewritten.joined(separator: "\n")
    }

    static func rewriteAllTagURIs(
        in line: String,
        baseURL: URL,
        proxyPrefix: String,
        isAllowedURL: (URL) -> Bool = { HTTPRequestParser.isAllowedUpstreamURL($0) }
    ) -> String {
        guard line.contains("URI=\"") else { return line }
        var output = ""
        var cursor = line.startIndex
        while cursor < line.endIndex,
              let uriRange = line.range(of: "URI=\"", range: cursor..<line.endIndex) {
            output.append(contentsOf: line[cursor..<uriRange.upperBound])
            let valueStart = uriRange.upperBound
            guard let closeQuote = line[valueStart...].firstIndex(of: "\"") else {
                output.append(contentsOf: line[valueStart...])
                return output
            }
            let rawURI = String(line[valueStart..<closeQuote])
            if let resolved = URL(string: rawURI, relativeTo: baseURL)?.absoluteURL,
               isAllowedURL(resolved) {
                output.append("\(proxyPrefix)/seg?u=\(encodeBase64URL(resolved))")
            } else {
                output.append("\(proxyPrefix)/blocked")
            }
            output.append("\"")
            cursor = line.index(after: closeQuote)
        }
        if cursor < line.endIndex {
            output.append(contentsOf: line[cursor...])
        }
        return output
    }

    static func encodeBase64URL(_ url: URL) -> String {
        Data(url.absoluteString.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decodeBase64URL(_ encoded: String) -> URL? {
        var base64 = encoded
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder != 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        guard let data = Data(base64Encoded: base64),
              let text = String(data: data, encoding: .utf8),
              let url = URL(string: text),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        return url
    }
}
