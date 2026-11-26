import Foundation
import XCTest
@testable import NeoBili
@testable import NeoBiliDomain

final class CastTransportOrderingTests: XCTestCase {
    @MainActor
    func testDelayedPauseCannotPauseTheNextMedia() async throws {
        let device = receiver("shared")
        let firstMedia = media("first")
        let latestMedia = media("latest")
        let pauseStarted = expectation(description: "First media pause reached the receiver")
        let pauseGate = AsyncStream<Void>.makeStream()
        defer { pauseGate.continuation.finish() }

        let log = CastTransportCallLog()
        let service = CastService(
            startCastingOperation: { _, media in
                await log.append("playing:\(media.id)")
            },
            pauseOperation: { _ in
                pauseStarted.fulfill()
                for await _ in pauseGate.stream {}
                await log.append("paused")
            }
        )
        let model = CastSessionModel(service: service, pollInterval: .seconds(60), recentDefaults: nil)

        let firstStarted = await model.startCasting(device: device, media: firstMedia)
        XCTAssertTrue(firstStarted)
        let pause = Task { await model.togglePlayPause() }
        await fulfillment(of: [pauseStarted], timeout: 2)

        let latest = Task { await model.startCasting(device: device, media: latestMedia) }
        try await waitUntil { model.activeMedia?.id == latestMedia.id }
        XCTAssertEqual(model.phase, .connecting)
        pauseGate.continuation.finish()

        await pause.value
        let latestStarted = await latest.value
        let calls = await log.calls
        XCTAssertTrue(latestStarted)
        XCTAssertEqual(model.transportState, .playing)
        XCTAssertEqual(calls, ["playing:first", "paused", "playing:latest"])
    }

    @MainActor
    func testSupersededStartAndDelayedCleanupKeepReceiverCommandsInOrder() async throws {
        let firstDevice = receiver("first")
        let skippedDevice = receiver("skipped")
        let latestDevice = receiver("latest")
        let firstMedia = media("first")
        let skippedMedia = media("skipped")
        let latestMedia = media("latest")
        let firstStarted = expectation(description: "First start reached the receiver")
        let cleanupStarted = expectation(description: "Proxy cleanup started")
        let firstGate = AsyncStream<Void>.makeStream()
        let cleanupGate = AsyncStream<Void>.makeStream()
        defer {
            firstGate.continuation.finish()
            cleanupGate.continuation.finish()
        }

        let log = CastTransportCallLog()
        let service = CastService(
            startCastingOperation: { device, _ in
                await log.append("start:\(device.id)")
                if device.id == firstDevice.id {
                    firstStarted.fulfill()
                    for await _ in firstGate.stream {}
                }
                await log.append("started:\(device.id)")
            },
            stopOperation: { device in
                await log.append("stop:\(device.id)")
            },
            stopServerOperation: {
                await log.append("cleanup")
                cleanupStarted.fulfill()
                for await _ in cleanupGate.stream {}
                await log.append("cleaned")
            }
        )
        let model = CastSessionModel(service: service, pollInterval: .seconds(60), recentDefaults: nil)

        let first = Task { await model.startCasting(device: firstDevice, media: firstMedia) }
        await fulfillment(of: [firstStarted], timeout: 2)
        let skipped = Task { await model.startCasting(device: skippedDevice, media: skippedMedia) }
        try await waitUntil { model.activeMedia?.id == skippedMedia.id }
        let stop = Task { await model.exitCasting(for: skippedMedia.id) }
        try await waitUntil { model.phase == .idle }

        firstGate.continuation.finish()
        await fulfillment(of: [cleanupStarted], timeout: 2)
        let latest = Task { await model.startCasting(device: latestDevice, media: latestMedia) }
        try await waitUntil { model.activeMedia?.id == latestMedia.id }
        cleanupGate.continuation.finish()

        let firstResult = await first.value
        let skippedResult = await skipped.value
        let stopResult = await stop.value
        let latestResult = await latest.value
        let calls = await log.calls
        XCTAssertFalse(firstResult)
        XCTAssertFalse(skippedResult)
        XCTAssertNil(stopResult)
        XCTAssertTrue(latestResult)
        XCTAssertEqual(model.activeDevice, latestDevice)
        XCTAssertEqual(model.phase, .casting)
        XCTAssertEqual(calls, ["start:first", "started:first", "stop:first", "cleanup", "cleaned", "start:latest", "started:latest"])
    }

    private func receiver(_ id: String) -> CastDevice {
        let endpoint = URL(string: "http://receiver.example/\(id)")!
        return CastDevice(id: id, name: id, location: endpoint, avTransportControlURL: endpoint)
    }

    private func media(_ id: String) -> CastMediaRequest {
        CastMediaRequest(
            id: id, title: id, kind: .video,
            source: .localFile(url: URL(fileURLWithPath: "/\(id).mp4"), mimeType: "video/mp4")
        )
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        while !condition() {
            guard clock.now < deadline else { throw CastRequestTimedOut() }
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    private struct CastRequestTimedOut: Error {}
}

private actor CastTransportCallLog {
    private(set) var calls: [String] = []

    func append(_ call: String) {
        calls.append(call)
    }
}
