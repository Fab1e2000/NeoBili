import XCTest
@testable import NeoBili

final class CastRequestParsingTests: XCTestCase {
    func testRequestParsingAndRanges() {
        let request = HTTPRequestParser.parse("GET /video HTTP/1.1\r\nRange: bytes=2-5\r\n\r\n")
        XCTAssertEqual(request?.path, "/video")
        XCTAssertEqual(request?.headers["range"], "bytes=2-5")
        XCTAssertEqual(HTTPRequestParser.parseByteRange("bytes=-3", totalLength: 10), .init(start: 7, end: 9))
        XCTAssertNil(HTTPRequestParser.parseByteRange("bytes=10-", totalLength: 10))
    }

    func testUpstreamAllowlistRejectsHostConfusionAndIPAddresses() {
        XCTAssertTrue(HTTPRequestParser.isAllowedUpstreamURL(URL(string: "https://cdn.bilivideo.com/video")!))
        for value in ["http://127.0.0.1/video", "http://192.168.1.1/video", "https://bilivideo.com.evil.example/video", "https://evil.example@bilivideo.com/video"] {
            XCTAssertFalse(HTTPRequestParser.isAllowedUpstreamURL(URL(string: value)!), value)
        }
    }

    func testPlaylistRewritesEveryURIAndBlocksUntrustedHosts() {
        let base = URL(string: "https://cdn.bilivideo.com/live/index.m3u8")!
        let input = "#EXT-X-TEST:URI=\"first.ts\",URI=\"https://evil.example/a\"\nsegment.ts"
        let output = HLSPlaylistRewriter.rewrite(input, baseURL: base, proxyPrefix: "/proxy")
        XCTAssertTrue(output.contains("URI=\"/proxy/seg?u="))
        XCTAssertTrue(output.contains("URI=\"/proxy/blocked\""))
        XCTAssertTrue(output.contains("\n/proxy/seg?u="))
        XCTAssertFalse(output.contains("evil.example"))
    }
}
