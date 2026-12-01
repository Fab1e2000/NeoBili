import XCTest
@testable import NeoBili

final class StallDiagnosticsTests: XCTestCase {
    @MainActor
    func testBlockedMainRunLoopRecordsOnceWithBothContextsAndStops() {
        var events: [StallEvent] = []
        let monitor = StallMonitor { events.append($0) }
        let start = StallContext(selectedTab: "home")
        let recovery = StallContext(selectedTab: "home", playerExpanded: true, playing: true)
        monitor.context = start
        monitor.setActive(true)
        monitor.setActive(true)
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue) {
            Thread.sleep(forTimeInterval: 0.15)
            monitor.context = recovery
            CFRunLoopStop(CFRunLoopGetMain())
        }
        CFRunLoopRunInMode(.defaultMode, 1, false)
        monitor.setActive(false)
        XCTAssertEqual(events.count, 1)
        XCTAssertGreaterThanOrEqual(events.first?.durationMs ?? 0, 150)
        XCTAssertEqual(events.first?.contextAtStart, start)
        XCTAssertEqual(events.first?.contextAtRecovery, recovery)
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue) {
            Thread.sleep(forTimeInterval: 0.12)
            CFRunLoopStop(CFRunLoopGetMain())
        }
        CFRunLoopRunInMode(.defaultMode, 1, false)
        XCTAssertEqual(events.count, 1)
    }

    func testBoundedReportsSurviveRelaunchAndExportReadableStacks() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StallReportStore(directory: directory, exportDirectory: directory)
        let empty = try await store.export()
        XCTAssertNil(empty)
        for index in 0...StallReportStore.eventLimit {
            let context = StallContext(selectedTab: "search")
            try await store.append(StallEvent(startedAt: Date(), durationMs: 100 + index,
                contextAtStart: context, contextAtRecovery: context, lowPowerMode: true, thermalState: 0,
                appVersion: "1", build: "20", osVersion: "iOS"))
        }
        for index in 0...8 {
            try await store.appendSystemHang(JSONSerialization.data(withJSONObject: ["durationMs": index, "callStackTree": ["frames": [1]]]))
        }
        let reopened = StallReportStore(directory: directory, exportDirectory: directory)
        let file = try await reopened.export()
        let url = try XCTUnwrap(file)
        let report = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let events = try XCTUnwrap(report["mainRunLoopStalls"] as? [[String: Any]])
        XCTAssertEqual(events.count, StallReportStore.eventLimit)
        XCTAssertEqual(events.first?["durationMs"] as? Int, 101)
        let hangs = try XCTUnwrap(report["systemHangDiagnostics"] as? [[String: Any]])
        XCTAssertEqual(hangs.count, 8)
        XCTAssertEqual(hangs.first?["durationMs"] as? Int, 1)
        XCTAssertEqual(hangs.last?["callStackTree"] as? [String: [Int]], ["frames": [1]])
    }
}
