@testable import NeoBiliDomain
@testable import NeoBiliData
import Foundation
import Synchronization
import XCTest
@testable import NeoBili

@MainActor
final class LinkRoutingTests: XCTestCase {
    func testVideoURLVariantsAndQueryParameters() throws {
        let aid = 170001
        let bvid = try XCTUnwrap(VideoIdentifier.bvid(aid: aid))

        let basic = try XCTUnwrap(CommentLinks.videoRoute(URL(string: "https://www.bilibili.com/video/\(bvid)/?p=1&vd_source=abc")!))
        XCTAssertEqual(basic.bvid, bvid)
        XCTAssertEqual(basic.initialPart, 1)
        XCTAssertNil(basic.initialStartTime)

        let withPartAndTime = try XCTUnwrap(CommentLinks.videoRoute(URL(string: "https://m.bilibili.com/video/\(bvid).html?p=3&t=125.5")!))
        XCTAssertEqual(withPartAndTime.bvid, bvid)
        XCTAssertEqual(withPartAndTime.initialPart, 3)
        XCTAssertEqual(withPartAndTime.initialStartTime, 125.5)

        let withHMS = try XCTUnwrap(CommentLinks.videoRoute(URL(string: "https://www.bilibili.com/s/video/\(bvid)?t=1m35s")!))
        XCTAssertEqual(withHMS.bvid, bvid)
        XCTAssertEqual(withHMS.initialStartTime, 95)

        let withStartProgress = try XCTUnwrap(CommentLinks.videoRoute(URL(string: "https://www.bilibili.com/video/\(bvid)?p=2&start_progress=42500")!))
        XCTAssertEqual(withStartProgress.bvid, bvid)
        XCTAssertEqual(withStartProgress.initialPart, 2)
        XCTAssertEqual(try XCTUnwrap(withStartProgress.initialStartTime), 42.5, accuracy: 0.001)

        let zeroProgress = try XCTUnwrap(CommentLinks.videoRoute(URL(string: "https://www.bilibili.com/video/\(bvid)?start_progress=0")!))
        XCTAssertNil(zeroProgress.initialStartTime)

        let uppercaseAV = try XCTUnwrap(CommentLinks.videoRoute(URL(string: "https://www.bilibili.com/video/AV\(aid)")!))
        XCTAssertEqual(uppercaseAV.bvid, bvid)
        XCTAssertEqual(uppercaseAV.aid, aid)

        let directShort = try XCTUnwrap(CommentLinks.videoRoute(URL(string: "http://b23.tv/\(bvid)?p=2&t=10")!))
        XCTAssertEqual(directShort.bvid, bvid)
        XCTAssertEqual(directShort.initialPart, 2)
        XCTAssertEqual(directShort.initialStartTime, 10)

        let listQuery = try XCTUnwrap(CommentLinks.videoRoute(URL(string: "https://www.bilibili.com/list/watchlater?bvid=\(bvid)&oid=\(aid)")!))
        XCTAssertEqual(listQuery.bvid, bvid)

        let schemeVideo = try XCTUnwrap(CommentLinks.videoRoute(URL(string: "bilibili://video/\(aid)?start_progress=12000&page=4")!))
        XCTAssertEqual(schemeVideo.bvid, bvid)
        XCTAssertEqual(schemeVideo.initialPart, 4)
        XCTAssertEqual(schemeVideo.initialStartTime, 12)
    }

    func testSpaceLiveAndDynamicDestinations() {
        XCTAssertEqual(CommentLinks.destination(URL(string: "https://space.bilibili.com/946974/video")!), .space(mid: 946974))
        XCTAssertEqual(CommentLinks.destination(URL(string: "https://m.bilibili.com/space/946974")!), .space(mid: 946974))
        XCTAssertEqual(CommentLinks.destination(URL(string: "bilibili://space/946974")!), .space(mid: 946974))
        XCTAssertEqual(CommentLinks.destination(URL(string: "bilibili://author/946974")!), .space(mid: 946974))

        XCTAssertEqual(CommentLinks.destination(URL(string: "https://live.bilibili.com/6")!), .live(roomID: 6))
        XCTAssertEqual(CommentLinks.destination(URL(string: "https://live.bilibili.com/h5/21452505")!), .live(roomID: 21452505))
        XCTAssertEqual(CommentLinks.destination(URL(string: "https://live.bilibili.com/blanc/21452505?liteVersion=true")!), .live(roomID: 21452505))
        XCTAssertEqual(CommentLinks.destination(URL(string: "bilibili://live/21452505")!), .live(roomID: 21452505))

        XCTAssertEqual(CommentLinks.destination(URL(string: "https://t.bilibili.com/987654321012345678")!), .dynamic(id: "987654321012345678"))
        XCTAssertEqual(CommentLinks.destination(URL(string: "https://www.bilibili.com/opus/987654321012345678")!), .dynamic(id: "987654321012345678"))
        XCTAssertEqual(CommentLinks.destination(URL(string: "https://m.bilibili.com/dynamic/987654321012345678")!), .dynamic(id: "987654321012345678"))
        XCTAssertEqual(CommentLinks.destination(URL(string: "bilibili://opus/detail/987654321012345678")!), .dynamic(id: "987654321012345678"))
        XCTAssertEqual(CommentLinks.destination(URL(string: "bilibili://following/detail/987654321012345678")!), .dynamic(id: "987654321012345678"))

        XCTAssertEqual(
            CommentLinks.destination(URL(string: "https://search.bilibili.com/all?from_source=webcommentline_search&keyword=%E4%B8%A2%E4%BA%BA%E7%9A%84%E5%AE%B6%E4%BC%99")!),
            .search(keyword: "丢人的家伙")
        )
        XCTAssertEqual(
            CommentLinks.destination(URL(string: "https://search.bilibili.com/video?keyword=C%2B%2B+tutorial")!),
            .search(keyword: "C++ tutorial")
        )
        XCTAssertEqual(
            CommentLinks.destination(URL(string: "https://m.bilibili.com/search?keyword=%E4%B8%A2%E4%BA%BA%E7%9A%84%E5%AE%B6%E4%BC%99")!),
            .search(keyword: "丢人的家伙")
        )
        XCTAssertEqual(
            CommentLinks.destination(URL(string: "https://www.bilibili.com/search?keyword=hello%20world")!),
            .search(keyword: "hello world")
        )
        XCTAssertEqual(
            CommentLinks.destination(URL(string: "bilibili://search?keyword=%E4%B8%A2%E4%BA%BA%E7%9A%84%E5%AE%B6%E4%BC%99")!),
            .search(keyword: "丢人的家伙")
        )
        XCTAssertEqual(
            CommentLinks.destination(URL(string: "bilibili://search?keyword=丢人的家伙")!),
            .search(keyword: "丢人的家伙")
        )
        XCTAssertNil(CommentLinks.destination(URL(string: "https://search.bilibili.com/all?keyword=%20%20")!))
        XCTAssertNil(CommentLinks.destination(URL(string: "https://search.bilibili.com/all")!))
        XCTAssertNil(CommentLinks.destination(URL(string: "https://example.com/search?keyword=test")!))

        XCTAssertNil(CommentLinks.destination(URL(string: "https://example.com/video/BV1GJ411x7h7")!))
        XCTAssertTrue(CommentLinks.isShortLink(URL(string: "http://b23.tv/abc1234")!))
        XCTAssertTrue(CommentLinks.isShortLink(URL(string: "https://bili2233.cn/xyz9876")!))
        XCTAssertFalse(CommentLinks.isShortLink(URL(string: "https://example.com/abc")!))
    }

    func testCommentMetadataAndDynamicRichTextLinks() throws {
        let jumpJSON = #"{"title":"测试视频","app_url_schema":"","pc_url":"//www.bilibili.com/video/BV1GJ411x7h7?p=2"}"#
        let jump = try JSONDecoder().decode(CommentJumpLink.self, from: Data(jumpJSON.utf8))
        let commentLinks = CommentLinks.links(in: "看看这个 https://b23.tv/xyz", metadata: ["https://b23.tv/xyz": jump], includesTimes: false)
        XCTAssertEqual(commentLinks.count, 1)
        XCTAssertEqual(commentLinks[0].title, "测试视频")
        XCTAssertEqual(CommentLinks.videoRoute(commentLinks[0].url)?.initialPart, 2)

        let searchJumpJSON = #"{"title":"丢人的家伙","app_url_schema":"","pc_url":"//search.bilibili.com/all?from_source=webcommentline_search&keyword=%E4%B8%A2%E4%BA%BA%E7%9A%84%E5%AE%B6%E4%BC%99"}"#
        let searchJump = try JSONDecoder().decode(CommentJumpLink.self, from: Data(searchJumpJSON.utf8))
        let searchCommentLinks = CommentLinks.links(in: "丢人的家伙", metadata: ["丢人的家伙": searchJump], includesTimes: false)
        XCTAssertEqual(searchCommentLinks.count, 1)
        XCTAssertEqual(searchCommentLinks[0].title, "丢人的家伙")
        XCTAssertEqual(CommentLinks.destination(searchCommentLinks[0].url), .search(keyword: "丢人的家伙"))

        let dynamicJSON = """
        {
          "id_str": "1234567890",
          "type": "DYNAMIC_TYPE_WORD",
          "basic": { "comment_id_str": "1234567890", "comment_type": 17 },
          "modules": {
            "module_author": { "mid": 1, "name": "UP", "face": "", "pub_time": "刚刚", "pub_ts": 1 },
            "module_dynamic": {
              "desc": {
                "text": "@影视飓风 快看 https://b23.tv/short1",
                "rich_text_nodes": [
                  { "type": "RICH_TEXT_NODE_TYPE_AT", "text": "@影视飓风", "orig_text": "@影视飓风", "rid": "946974" },
                  { "type": "RICH_TEXT_NODE_TYPE_WEB", "text": "网页链接", "orig_text": "https://b23.tv/short1", "jump_url": "//www.bilibili.com/video/BV1GJ411x7h7?t=30" }
                ]
              }
            }
          }
        }
        """
        let item = try JSONDecoder().decode(DynamicItem.self, from: Data(dynamicJSON.utf8))
        let entry = try XCTUnwrap(item.asEntry)
        let detected = CommentLinks.links(in: entry.text, metadata: entry.links, includesTimes: false)
        XCTAssertEqual(detected.count, 2)
        XCTAssertEqual(CommentLinks.destination(detected[0].url), .space(mid: 946974))
        XCTAssertEqual(CommentLinks.videoRoute(detected[1].url)?.bvid, "BV1GJ411x7h7")
        XCTAssertEqual(CommentLinks.videoRoute(detected[1].url)?.initialStartTime, 30)
    }

    func testLinkServiceUpgradesHTTPAndStopsAtFirstNonShortRedirect() async throws {
        ShortLinkMockProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ShortLinkMockProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        ShortLinkMockProtocol.handler.withLock { handler in
            handler = { request in
                let url = request.url!
                if url.host == "b23.tv", url.path == "/short" {
                    let response = HTTPURLResponse(
                        url: url,
                        statusCode: 302,
                        httpVersion: "HTTP/1.1",
                        headerFields: ["Location": "https://www.bilibili.com/video/BV1GJ411x7h7?p=2&start_progress=18000"]
                    )!
                    return (response, Data())
                }
                XCTFail("Resolver should not request target page \(url)")
                return (HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!, Data())
            }
        }

        let resolved = try await LinkService.live(session: session).resolve(URL(string: "http://b23.tv/short")!)
        XCTAssertEqual(resolved?.absoluteString, "https://www.bilibili.com/video/BV1GJ411x7h7?p=2&start_progress=18000")
        let requestedSchemes = ShortLinkMockProtocol.requests.withLock { $0.compactMap { $0.url?.scheme } }
        XCTAssertEqual(requestedSchemes, ["https"])
    }

    func testPlaybackNavigationHistoryClearsLinkStartTimeAndPart() {
        var history = PlaybackNavigationHistory()
        let original = VideoDetailRoute(bvid: "BV1GJ411x7h7", cid: 200, initialPart: 2, initialStartTime: 45)
        history.record(original, activeCid: 200, detail: nil)
        let popped = history.pop()
        XCTAssertEqual(popped?.cid, 200)
        XCTAssertNil(popped?.initialPart)
        XCTAssertNil(popped?.initialStartTime)
    }
}

private final class ShortLinkMockProtocol: URLProtocol, @unchecked Sendable {
    static let requests = Mutex<[URLRequest]>([])
    static let handler = Mutex<(@Sendable (URLRequest) -> (HTTPURLResponse, Data))?>({ _ in
        (HTTPURLResponse(url: URL(string: "https://b23.tv")!, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
    })

    static func reset() {
        requests.withLock { $0.removeAll() }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.withLock { $0.append(request) }
        guard let block = Self.handler.withLock({ $0 }) else { return }
        let (response, data) = block(request)
        if (300...399).contains(response.statusCode),
           let location = response.value(forHTTPHeaderField: "Location"),
           let nextURL = URL(string: location, relativeTo: request.url)?.absoluteURL {
            var nextRequest = request
            nextRequest.url = nextURL
            client?.urlProtocol(self, wasRedirectedTo: nextRequest, redirectResponse: response)
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
