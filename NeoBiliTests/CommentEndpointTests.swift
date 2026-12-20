@testable import NeoBiliDomain
@testable import NeoBiliData
import UIKit
import XCTest
import Synchronization
@testable import NeoBili

@MainActor
final class CommentEndpointTests: XCTestCase {
    func testInlineEmoteDimensionsAndBaselines() throws {
        let font = UIFont.systemFont(ofSize: 16)
        for (metadata, expectedRatio, large) in [
            (#""width":"120","height":40"#, 3.0, false),
            (#""width":9999,"height":1,"meta":{"size":2}"#, 4.0, true),
            (#""width":60,"height":0"#, 1.0, false),
            (#""size":2"#, 1.0, true)
        ] {
            let data = Data("{\"url\":\"https://example.com/e.png\",\(metadata)}".utf8)
            let emote = try JSONDecoder().decode(CommentEmote.self, from: data)
            let points = CommentEmoteText.renderSize(for: emote, font: font, scale: 3).points
            XCTAssertEqual(points.width / points.height, expectedRatio, accuracy: 0.01)
            let baseline = CommentEmoteText.baseline(for: emote, height: points.height, font: font)
            let center = large ? font.capHeight / 2 : (font.ascender + font.descender) / 2
            XCTAssertEqual(baseline + points.height / 2, center, accuracy: 0.5)
        }
    }

    func testCommentEmoteRendersInTextKit() throws {
        let fixture = #"{"rpid":1,"ctime":0,"like":0,"rcount":0,"member":{"uname":"白毛","avatar":""},"content":{"message":"人坏，狐狸好。[doge]","emote":{"[doge]":{"url":"https://example.com/doge.png"}}}}"#
        let comment = try JSONDecoder().decode(Comment.self, from: Data(fixture.utf8))
        let environment = CommentGeometryEnvironment(width: 300, size: .large, scale: 3, bold: false,
            scheme: .light, theme: .blue, includesTimes: false, allowsReply: true)
        let layout = CommentTextLayout.prepared(comment: comment, width: 300, environment: environment, prefix: false)
        let placement = try XCTUnwrap(layout.emotes.first)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 160, height: layout.height), format: format)
        func render(_ image: UIImage?) -> UIImage {
            renderer.image { context in
                UIColor.white.setFill()
                context.fill(context.cgContext.boundingBoxOfClipPath)
                layout.draw(theme: .blue, images: image.map { [placement.emote: $0] } ?? [:], in: context.cgContext.boundingBoxOfClipPath)
            }
        }
        let placeholder = render(nil)
        let bitmap = UIGraphicsImageRenderer(size: placement.emote.size.points).image { context in
            UIColor.red.setFill()
            context.fill(context.cgContext.boundingBoxOfClipPath)
        }
        XCTAssertNotEqual(render(bitmap).pngData(), placeholder.pngData())
        XCTAssertEqual(render(nil).pngData(), placeholder.pngData())
    }

    func testSortingUsesServerParametersForVideosAndDynamics() async throws {
        let context = try await makeContext()
        defer { context.close() }
        let service = CommentService.live(client: context.client, identity: context.identity)
        _ = try await service.comments(oid: 99, type: 1, page: 2)
        _ = try await service.comments(oid: 88, type: 17, page: 1, sort: .latest)
        let requests = CommentEndpointProtocol.requests.withLock { $0 }
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests.map { $0.httpMethod }, ["GET", "GET"])
        XCTAssertEqual(requests.map { $0.url?.path }, ["/x/v2/reply", "/x/v2/reply"])
        XCTAssertEqual(parameters(requests[0]), ["oid": "99", "type": "1", "pn": "2", "ps": "20", "sort": "1"])
        XCTAssertEqual(parameters(requests[1]), ["oid": "88", "type": "17", "pn": "1", "ps": "20", "sort": "0"])
    }

    func testDeleteUsesBoundSessionCSRFAndSinglePost() async throws {
        let context = try await makeContext()
        defer { context.close() }
        let service = CommentService.live(client: context.client, identity: context.identity)
        try await service.deleteComment(oid: 88, type: 17, rpid: 99, expectedSessionID: context.identity.loginSessionID)
        let requests = CommentEndpointProtocol.requests.withLock { $0 }
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/x/v2/reply/del")
        XCTAssertEqual(parameters(request), ["oid": "88", "type": "17", "rpid": "99", "csrf": "fixture-csrf"])
        XCTAssertTrue(request.value(forHTTPHeaderField: "Cookie")?.contains("SESSDATA=fixture-session") == true)
        XCTAssertFalse(request.httpShouldHandleCookies)
    }

    func testSessionChangeBetweenCSRFAndCookieReadSendsNoDelete() async throws {
        for account in ["42", "7"] {
            let context = try await makeContext()
            defer { context.close() }
            let confirmed = context.identity.loginSessionID
            let identity = context.identity
            let client = APIClient(session: context.session, authentication: {
                await identity.saveLogin(.init(sessdata: "new-session", biliJct: "new-csrf", dedeUserID: account), accessKey: nil)
                return await identity.authenticatedRequestSnapshot()
            })
            do {
                try await CommentService.live(client: client, identity: identity)
                    .deleteComment(oid: 1, type: 1, rpid: 2, expectedSessionID: confirmed)
                XCTFail("An old confirmation must not use a later login")
            } catch { XCTAssertTrue(error.isCancellation) }
            XCTAssertTrue(CommentEndpointProtocol.requests.withLock { $0.isEmpty })
        }
    }

    func testServerDeleteFailureIsPropagatedWithoutRetry() async throws {
        let context = try await makeContext()
        defer { context.close() }
        CommentEndpointProtocol.failure.withLock { $0 = true }
        do {
            try await CommentService.live(client: context.client, identity: context.identity)
                .deleteComment(oid: 1, type: 1, rpid: 2, expectedSessionID: context.identity.loginSessionID)
            XCTFail("Server rejection must keep the comment visible")
        } catch { XCTAssertFalse(error.isCancellation) }
        XCTAssertEqual(CommentEndpointProtocol.requests.withLock { $0.count }, 1)
    }

    func testSendCommentPostsExpectedParametersAndPropagatesCaptchaRequirement() async throws {
        let context = try await makeContext()
        defer { context.close() }
        let service = CommentService.live(client: context.client, identity: context.identity)
        CommentEndpointProtocol.submissionBody.withLock {
            $0 = #"{"code":0,"data":{"success_toast":"发送成功","reply":{"rpid":301,"ctime":0,"like":0,"rcount":0,"member":{"uname":"测试用户","avatar":""},"content":{"message":"你好世界"}}}}"#
        }
        let submission = try await service.sendComment(oid: 88, type: 1, message: "你好世界", root: 100, parent: 200)
        XCTAssertEqual(submission.reply?.rpid, 301)
        XCTAssertEqual(submission.successToast, "发送成功")

        let requests = CommentEndpointProtocol.requests.withLock { $0 }
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/x/v2/reply/add")
        XCTAssertEqual(parameters(request), [
            "oid": "88", "type": "1", "message": "你好世界",
            "root": "100", "parent": "200", "plat": "1", "csrf": "fixture-csrf"
        ])

        CommentEndpointProtocol.submissionBody.withLock {
            $0 = #"{"code":0,"data":{"need_captcha":true}}"#
        }
        do {
            _ = try await service.sendComment(oid: 88, type: 1, message: "触发验证", root: 0, parent: 0)
            XCTFail("Captcha requirement must throw verificationRequired")
        } catch let error as CommentSubmissionError {
            XCTAssertEqual(error, .verificationRequired)
        }
    }

    func testDraftIsolationSessionClearanceAndSubmissionAcceptance() throws {
        let model = CommentsViewModel(oid: 42, type: 1)
        let rootDraft = model.commentDraft(root: 0)
        let threadDraft = model.commentDraft(root: 500)
        rootDraft.text = "主评论草稿"
        rootDraft.target = CommentReplyTarget(root: 10, parent: 10, name: "甲")
        threadDraft.text = "楼中楼草稿"
        threadDraft.target = CommentReplyTarget(root: 500, parent: 501, name: "乙")

        XCTAssertTrue(model.commentDraft(root: 0) === rootDraft)
        XCTAssertEqual(model.commentDraft(root: 500).text, "楼中楼草稿")

        let rootJson = #"{"rpid":701,"ctime":0,"like":0,"rcount":0,"member":{"uname":"甲","avatar":""},"content":{"message":"已发布主评"}}"#
        let rootComment = try JSONDecoder().decode(Comment.self, from: Data(rootJson.utf8))
        model.acceptSubmission(rootComment, root: nil)
        model.acceptSubmission(rootComment, root: nil)
        XCTAssertEqual(model.comments.map(\.rpid), [701])
        XCTAssertEqual(model.totalCount, 1)

        let replyJson = #"{"rpid":702,"ctime":0,"like":0,"rcount":0,"member":{"uname":"乙","avatar":""},"content":{"message":"已发布回复"}}"#
        let replyComment = try JSONDecoder().decode(Comment.self, from: Data(replyJson.utf8))
        model.acceptSubmission(replyComment, root: 701)
        XCTAssertEqual(model.submittedReplies[701]?.map(\.rpid), [702])

        model.clearCommentDrafts()
        XCTAssertEqual(rootDraft.text, "")
        XCTAssertNil(rootDraft.target)
        XCTAssertEqual(threadDraft.text, "")
        XCTAssertNil(threadDraft.target)
        XCTAssertTrue(model.commentDraft(root: 0) === rootDraft)
    }

    private func parameters(_ request: URLRequest) -> [String: String] {
        var components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
        if request.httpMethod == "POST" {
            XCTAssertNil(components?.query, "评论正文和 CSRF 只能出现在请求体里")
            XCTAssertTrue(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("application/x-www-form-urlencoded") == true)
            components?.percentEncodedQuery = request.httpBody.flatMap { String(data: $0, encoding: .utf8) }
        }
        let items = components?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.compactMap { item in item.value.map { (item.name, $0) } })
    }
    private struct Context {
        let identity: DeviceIdentity
        let session: URLSession
        let client: APIClient
        let defaults: UserDefaults
        let suite: String
        func close() { session.invalidateAndCancel(); defaults.removePersistentDomain(forName: suite) }
    }
    private func makeContext() async throws -> Context {
        let suite = "neobili.comment-endpoint.tests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let identity = DeviceIdentity(defaults: defaults, credentials: .memory(), allowsNetwork: false, purgeCookies: {})
        await identity.saveLogin(.init(sessdata: "fixture-session", biliJct: "fixture-csrf", dedeUserID: "42"), accessKey: nil)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CommentEndpointProtocol.self]
        let session = URLSession(configuration: configuration)
        CommentEndpointProtocol.requests.withLock { $0 = [] }
        CommentEndpointProtocol.failure.withLock { $0 = false }
        CommentEndpointProtocol.submissionBody.withLock { $0 = nil }
        let client = APIClient(session: session, authentication: { await identity.authenticatedRequestSnapshot() })
        return Context(identity: identity, session: session, client: client, defaults: defaults, suite: suite)
    }
}

private final class CommentEndpointProtocol: URLProtocol, @unchecked Sendable {
    static let requests = Mutex<[URLRequest]>([])
    static let failure = Mutex(false)
    static let submissionBody = Mutex<String?>(nil)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var captured = request
        if captured.httpBody == nil, let stream = captured.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var bytes = Data()
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                bytes.append(contentsOf: buffer.prefix(count))
            }
            captured.httpBody = bytes
        }
        Self.requests.withLock { $0.append(captured) }
        let body: String
        if Self.failure.withLock({ $0 }) { body = #"{"code":12002,"message":"fixture rejection"}"# }
        else if request.url?.path == "/x/v2/reply/add", let custom = Self.submissionBody.withLock({ $0 }) {
            body = custom
        } else if request.url?.path == "/x/v2/reply" {
            body = #"{"code":0,"data":{"page":{"num":1,"size":20,"count":0},"replies":[]}}"#
        } else { body = #"{"code":0,"data":{}}"# }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
