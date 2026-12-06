import NeoBiliDomain
import Foundation

/// 拉取整段弹幕历史。XML 端点一次返回全部弹幕，不需要 WBI 签名；
/// 解析是纯 CPU 工作，整体留在非主线程执行。
public enum DanmakuLoader {
    static let maximumItems = 20_000

    @concurrent public static func load(cid: Int, session: URLSession) async throws -> [DanmakuItem] {
        guard cid > 0 else { return [] }
        guard let url = URL(string: "https://api.bilibili.com/x/v1/dm/list.so?oid=\(cid)") else { return [] }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 12
        request.setValue(BiliHeaders.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return [] }
        try Task.checkCancellation()
        let items = Self.parse(data)
        try Task.checkCancellation()
        return items
    }

    /// list.so 返回 XML：<d p="时间,类型,字号,颜色,发送时间,池,哈希,弹幕id">文本</d>。
    /// 单遍 UTF-8 字节扫描：零字典/数组临时分配，达到上限立刻停止，速度比 XMLParser 快一个量级。
    nonisolated static func parse(_ data: Data) -> [DanmakuItem] {
        (try? scanXML(data, validated: false)) ?? []
    }

    nonisolated static func parseValidated(_ data: Data) throws -> [DanmakuItem] {
        try scanXML(data, validated: true)
    }

    private nonisolated static func scanXML(_ data: Data, validated: Bool) throws -> [DanmakuItem] {
        try data.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            let count = bytes.count
            var i = 0

            // Skip UTF-8 BOM
            if count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF { i = 3 }

            @inline(__always)
            func isSpace(_ b: UInt8) -> Bool {
                b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D
            }

            // Locate root element (skipping whitespace, <?xml ...?>, <!-- ... -->, <!DOCTYPE ...>)
            var foundRoot = false
            var selfClosingRoot = false
            while i < count {
                while i < count && isSpace(bytes[i]) { i += 1 }
                guard i < count else { break }
                if bytes[i] != 0x3C /* '<' */ {
                    if validated { throw URLError(.cannotParseResponse) }
                    i += 1
                    continue
                }
                if i + 1 < count, bytes[i + 1] == 0x3F /* '?' */ {
                    // <? ... ?>
                    i += 2
                    while i + 1 < count && !(bytes[i] == 0x3F && bytes[i + 1] == 0x3E) { i += 1 }
                    guard i + 1 < count else {
                        if validated { throw URLError(.cannotParseResponse) }
                        return []
                    }
                    i += 2
                    continue
                }
                if i + 3 < count, bytes[i + 1] == 0x21 /* '!' */, bytes[i + 2] == 0x2D, bytes[i + 3] == 0x2D {
                    // <!-- ... -->
                    i += 4
                    while i + 2 < count && !(bytes[i] == 0x2D && bytes[i + 1] == 0x2D && bytes[i + 2] == 0x3E) { i += 1 }
                    guard i + 2 < count else {
                        if validated { throw URLError(.cannotParseResponse) }
                        return []
                    }
                    i += 3
                    continue
                }
                if i + 1 < count, bytes[i + 1] == 0x21 /* '!' */ {
                    i += 2
                    while i < count && bytes[i] != 0x3E { i += 1 }
                    guard i < count else {
                        if validated { throw URLError(.cannotParseResponse) }
                        return []
                    }
                    i += 1
                    continue
                }
                // Check root tag name == "i"
                guard i + 2 < count, bytes[i + 1] == 0x69 /* 'i' */ else {
                    if validated { throw URLError(.cannotParseResponse) }
                    return []
                }
                let afterI = bytes[i + 2]
                guard afterI == 0x3E /* '>' */ || afterI == 0x2F /* '/' */ || isSpace(afterI) else {
                    if validated { throw URLError(.cannotParseResponse) }
                    return []
                }
                i += 2
                var tagEnd = i
                while tagEnd < count && bytes[tagEnd] != 0x3E { tagEnd += 1 }
                guard tagEnd < count else {
                    if validated { throw URLError(.cannotParseResponse) }
                    return []
                }
                selfClosingRoot = tagEnd > i && bytes[tagEnd - 1] == 0x2F /* '/' */
                i = tagEnd + 1
                foundRoot = true
                break
            }

            guard foundRoot else {
                if validated { throw URLError(.cannotParseResponse) }
                return []
            }
            if selfClosingRoot { return [] }

            var items: [DanmakuItem] = []
            items.reserveCapacity(min(maximumItems, max(64, count / 80)))
            var closedRoot = false
            var cancelCounter = 0

            while i < count {
                // Fast-forward to '<'
                while i < count && bytes[i] != 0x3C { i += 1 }
                guard i + 1 < count else { break }

                // Check closing </i>
                if bytes[i + 1] == 0x2F /* '/' */ {
                    if i + 3 < count, bytes[i + 2] == 0x69 /* 'i' */, bytes[i + 3] == 0x3E /* '>' */ {
                        closedRoot = true
                        break
                    }
                    // Skip other closing tags
                    i += 2
                    while i < count && bytes[i] != 0x3E { i += 1 }
                    if i < count { i += 1 }
                    continue
                }

                // Check <d ...>
                if bytes[i + 1] == 0x64 /* 'd' */, i + 2 < count, isSpace(bytes[i + 2]) || bytes[i + 2] == 0x3E {
                    let tagStart = i
                    i += 2
                    // Find end of <d ...> while locating p="..."
                    var pStart = -1
                    var pEnd = -1
                    var tagClosed = false
                    var selfClosing = false
                    while i < count {
                        let b = bytes[i]
                        if b == 0x3E /* '>' */ {
                            selfClosing = i > tagStart + 1 && bytes[i - 1] == 0x2F
                            tagClosed = true
                            i += 1
                            break
                        }
                        if pStart < 0, b == 0x70 /* 'p' */, i > tagStart + 1, isSpace(bytes[i - 1]) {
                            var j = i + 1
                            while j < count && isSpace(bytes[j]) { j += 1 }
                            if j < count && bytes[j] == 0x3D /* '=' */ {
                                j += 1
                                while j < count && isSpace(bytes[j]) { j += 1 }
                                if j < count && (bytes[j] == 0x22 /* '"' */ || bytes[j] == 0x27 /* '\'' */) {
                                    let quote = bytes[j]
                                    j += 1
                                    pStart = j
                                    while j < count && bytes[j] != quote { j += 1 }
                                    guard j < count else {
                                        if validated { throw URLError(.cannotParseResponse) }
                                        return sorted(items)
                                    }
                                    pEnd = j
                                    i = j + 1
                                    continue
                                }
                            }
                        }
                        i += 1
                    }
                    guard tagClosed else {
                        if validated { throw URLError(.cannotParseResponse) }
                        break
                    }
                    if selfClosing { continue }

                    // Find </d>
                    let contentStart = i
                    var contentEnd = -1
                    while i < count {
                        if bytes[i] == 0x3C /* '<' */ {
                            if i + 3 < count, bytes[i + 1] == 0x2F, bytes[i + 2] == 0x64, bytes[i + 3] == 0x3E {
                                contentEnd = i
                                i += 4
                                break
                            }
                            // Malformed nested tag inside <d>
                            if validated { throw URLError(.cannotParseResponse) }
                        }
                        i += 1
                    }
                    guard contentEnd >= contentStart else {
                        if validated { throw URLError(.cannotParseResponse) }
                        break
                    }

                    cancelCounter += 1
                    if cancelCounter & 255 == 0, Task.isCancelled { break }

                    if items.count < maximumItems, pStart >= 0, pEnd > pStart {
                        // Trim ASCII whitespace around content first
                        var cs = contentStart
                        var ce = contentEnd
                        while cs < ce && isSpace(bytes[cs]) { cs += 1 }
                        while ce > cs && isSpace(bytes[ce - 1]) { ce -= 1 }
                        if cs < ce, let parsed = parseAttributes(bytes, start: pStart, end: pEnd) {
                            let content = decodeText(bytes, start: cs, end: ce)
                            if !content.isEmpty {
                                items.append(DanmakuItem(time: parsed.time, text: content, mode: parsed.mode, color: parsed.color))
                                if !validated && items.count >= maximumItems {
                                    break
                                }
                            }
                        }
                    }
                    continue
                }

                // Skip any other tag (<chatserver>, <chatid>, etc.)
                i += 1
                var foundClose = false
                while i < count {
                    if bytes[i] == 0x3E { foundClose = true; i += 1; break }
                    i += 1
                }
                if !foundClose {
                    if validated { throw URLError(.cannotParseResponse) }
                    break
                }
            }

            if validated && !closedRoot {
                throw URLError(.cannotParseResponse)
            }
            return sorted(items)
        }
    }

    private nonisolated static func sorted(_ items: [DanmakuItem]) -> [DanmakuItem] {
        var result = items
        result.sort { $0.time < $1.time }
        return result
    }

    /// Parses fields 0 (time: Double), 1 (mode: Int), and 3 (color: UInt32) directly from UTF-8 bytes.
    private nonisolated static func parseAttributes(
        _ bytes: UnsafeBufferPointer<UInt8>, start: Int, end: Int
    ) -> (time: Double, mode: Int, color: UInt32)? {
        var idx = start
        // Field 0: time (Double)
        let f0Start = idx
        while idx < end && bytes[idx] != 0x2C /* ',' */ { idx += 1 }
        guard let time = parseASCIIDouble(bytes, start: f0Start, end: idx), time.isFinite else { return nil }

        // Field 1: mode (Int, default 1)
        var mode = 1
        if idx < end {
            idx += 1 // skip ','
            let f1Start = idx
            while idx < end && bytes[idx] != 0x2C { idx += 1 }
            if let m = parseASCIIInt(bytes, start: f1Start, end: idx) { mode = m }
        }
        // 6/7/8/9（逆向、高级、代码、BAS）不渲染，与 PiliPlus 的映射一致。
        guard (1...5).contains(mode) else { return nil }

        // Field 2: fontSize (skip)
        var color: UInt32 = 0xFF_FFFF
        if idx < end {
            idx += 1
            while idx < end && bytes[idx] != 0x2C { idx += 1 }
            // Field 3: color (UInt32)
            if idx < end {
                idx += 1
                let f3Start = idx
                while idx < end && bytes[idx] != 0x2C { idx += 1 }
                if let c = parseASCIIUInt32(bytes, start: f3Start, end: idx) { color = c }
            }
        }
        return (time, mode, color)
    }

    private nonisolated static func parseASCIIDouble(_ bytes: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> Double? {
        guard start < end else { return nil }
        var i = start
        var negative = false
        if bytes[i] == 0x2D /* '-' */ { negative = true; i += 1 }
        else if bytes[i] == 0x2B /* '+' */ { i += 1 }
        guard i < end else { return nil }

        var intPart: UInt64 = 0
        var digits = 0
        while i < end {
            let b = bytes[i]
            if b >= 0x30 && b <= 0x39 {
                if intPart < 1_000_000_000_000_000 { intPart = intPart * 10 + UInt64(b - 0x30) }
                digits += 1
                i += 1
            } else { break }
        }
        var value = Double(intPart)
        if i < end && bytes[i] == 0x2E /* '.' */ {
            i += 1
            var frac: Double = 0
            var scale: Double = 0.1
            while i < end {
                let b = bytes[i]
                if b >= 0x30 && b <= 0x39 {
                    frac += Double(b - 0x30) * scale
                    scale *= 0.1
                    digits += 1
                    i += 1
                } else { break }
            }
            value += frac
        }
        guard digits > 0 else { return nil }
        if i == end { return negative ? -value : value }
        // Fallback for scientific notation
        let slice = UnsafeBufferPointer(rebasing: bytes[start..<end])
        return Double(String(decoding: slice, as: UTF8.self))
    }

    private nonisolated static func parseASCIIInt(_ bytes: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> Int? {
        guard start < end else { return nil }
        var i = start
        var negative = false
        if bytes[i] == 0x2D { negative = true; i += 1 }
        guard i < end else { return nil }
        var value = 0
        while i < end {
            let b = bytes[i]
            guard b >= 0x30 && b <= 0x39 else { return nil }
            let (next, overflow) = value.multipliedReportingOverflow(by: 10)
            if overflow { return nil }
            let (sum, overflow2) = next.addingReportingOverflow(Int(b - 0x30))
            if overflow2 { return nil }
            value = sum
            i += 1
        }
        return negative ? -value : value
    }

    private nonisolated static func parseASCIIUInt32(_ bytes: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> UInt32? {
        guard start < end else { return nil }
        var value: UInt32 = 0
        var i = start
        while i < end {
            let b = bytes[i]
            guard b >= 0x30 && b <= 0x39 else { return nil }
            let (next, overflow) = value.multipliedReportingOverflow(by: 10)
            if overflow { return nil }
            let (sum, overflow2) = next.addingReportingOverflow(UInt32(b - 0x30))
            if overflow2 { return nil }
            value = sum
            i += 1
        }
        return value
    }

    private nonisolated static func decodeText(_ bytes: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> String {
        var hasAmpersand = false
        var j = start
        while j < end {
            if bytes[j] == 0x26 /* '&' */ { hasAmpersand = true; break }
            j += 1
        }
        let slice = UnsafeBufferPointer(rebasing: bytes[start..<end])
        let raw = String(decoding: slice, as: UTF8.self)
        let decoded = hasAmpersand ? unescapeXML(raw) : raw
        // Trim any non-ASCII whitespace/newlines if present
        if let first = decoded.first, first.isWhitespace || first.isNewline {
            return decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let last = decoded.last, last.isWhitespace || last.isNewline {
            return decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return decoded
    }

    private nonisolated static func unescapeXML(_ text: String) -> String {
        var output = ""
        output.reserveCapacity(text.utf8.count)
        var i = text.startIndex
        while i < text.endIndex {
            if text[i] == "&", let semi = text[i...].firstIndex(of: ";") {
                let entity = text[text.index(after: i)..<semi]
                switch entity {
                case "amp": output.append("&"); i = text.index(after: semi); continue
                case "lt": output.append("<"); i = text.index(after: semi); continue
                case "gt": output.append(">"); i = text.index(after: semi); continue
                case "quot": output.append("\""); i = text.index(after: semi); continue
                case "apos": output.append("'"); i = text.index(after: semi); continue
                default:
                    if entity.hasPrefix("#") {
                        let body = entity.dropFirst()
                        let code: UInt32?
                        if body.hasPrefix("x") || body.hasPrefix("X") {
                            code = UInt32(body.dropFirst(), radix: 16)
                        } else {
                            code = UInt32(body)
                        }
                        if let code, let scalar = UnicodeScalar(code) {
                            output.unicodeScalars.append(scalar)
                            i = text.index(after: semi)
                            continue
                        }
                    }
                }
            }
            output.append(text[i])
            i = text.index(after: i)
        }
        return output
    }
}
