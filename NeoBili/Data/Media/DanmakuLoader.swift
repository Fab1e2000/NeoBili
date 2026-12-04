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
    /// 大视频的 XML 可达数 MB，XMLParser 事件式解析内存占用可控。
    nonisolated static func parse(_ data: Data) -> [DanmakuItem] {
        let parser = XMLParser(data: data)
        let delegate = ParserDelegate(limit: maximumItems)
        parser.delegate = delegate
        parser.parse()
        return delegate.sortedItems()
    }

    nonisolated static func parseValidated(_ data: Data) throws -> [DanmakuItem] {
        let parser = XMLParser(data: data)
        let delegate = ParserDelegate(limit: maximumItems)
        parser.delegate = delegate
        guard parser.parse(), delegate.root == "i" else { throw URLError(.cannotParseResponse) }
        return delegate.sortedItems()
    }

    private final class ParserDelegate: NSObject, XMLParserDelegate {
        private let limit: Int
        private var items: [DanmakuItem] = []
        private var pendingAttributes: [String: String]?
        private var text = ""
        private(set) var root: String?

        init(limit: Int) { self.limit = limit }

        func sortedItems() -> [DanmakuItem] {
            items.sort { $0.time < $1.time }
            return items
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            if root == nil { root = elementName }
            guard !Task.isCancelled else { parser.abortParsing(); return }
            guard elementName == "d" else { return }
            pendingAttributes = attributes
            text.removeAll(keepingCapacity: true)
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard !Task.isCancelled else { parser.abortParsing(); return }
            if pendingAttributes != nil { text += string }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
            guard elementName == "d", let attributes = pendingAttributes else { return }
            pendingAttributes = nil
            let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !content.isEmpty, items.count < limit else { return }
            let fields = attributes["p"]?.split(separator: ",", omittingEmptySubsequences: false)
            guard let timeField = fields?.first, let time = Double(timeField), time.isFinite else { return }
            let mode = fields?.count ?? 0 > 1 ? Int(fields![1]) ?? 1 : 1
            // 6/7/8/9（逆向、高级、代码、BAS）不渲染，与 PiliPlus 的映射一致。
            guard [1, 2, 3, 4, 5].contains(mode) else { return }
            let color = fields?.count ?? 0 > 3 ? UInt32(fields![3]) ?? 0xFF_FFFF : 0xFF_FFFF
            items.append(DanmakuItem(time: time, text: content, mode: mode, color: color))
        }
    }
}
