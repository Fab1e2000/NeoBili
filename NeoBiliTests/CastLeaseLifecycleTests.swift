import Foundation
import XCTest
@testable import NeoBili

final class CastLeaseLifecycleTests: XCTestCase {
    private actor LeaseLog {
        var released: [UUID] = []
        func record(_ id: UUID) { released.append(id) }
        func snapshot() -> [UUID] { released }
    }

    func testFailedSecondTrackReleasesFirstLease() async {
        let video = URL(fileURLWithPath: "/offline/video")
        let audio = URL(fileURLWithPath: "/offline/audio")
        let lease = UUID()
        let log = LeaseLog()
        do {
            _ = try await LiveCastBackend.acquireLeases(for: [video, audio], acquire: { $0 == video ? lease : nil }, release: { await log.record($0) })
            XCTFail("A missing audio lease must prevent casting")
        } catch {
            let released = await log.snapshot()
            XCTAssertEqual(released, [lease])
        }
    }

    func testProxyRouteReplacementAndStopReleaseLeasesOnce() async throws {
        let server = LocalMediaProxyServer()
        let log = LeaseLog()
        let first = UUID()
        let second = UUID()
        let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString + ".mp4")
        try Data([0]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let route = LocalMediaProxyServer.Route.localFile(url: file, mimeType: "video/mp4")
        _ = try await server.publish(route, host: "127.0.0.1") { await log.record(first) }
        _ = try await server.publish(route, host: "127.0.0.1") { await log.record(second) }
        let afterReplacement = await log.snapshot()
        XCTAssertEqual(afterReplacement, [first])
        await server.stop()
        await server.stop()
        let afterStop = await log.snapshot()
        XCTAssertEqual(afterStop, [first, second])
    }
}
