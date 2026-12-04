@testable import NeoBiliDomain
import XCTest
@testable import NeoBili

final class CardAnimationSettingsTests: XCTestCase {
    @MainActor func testSkippedEntranceCannotReplayWhenRecycled() {
        let clock = VideoEntranceClock()
        clock.prepare(ids: ["first", "second"], generation: 0, reset: true)
        XCTAssertNil(clock.start(for: "second"))
        clock.admit(["first"], animated: false)
        XCTAssertEqual(clock.start(for: "first"), 0, "A recycled card can first observe its slot after admission")
        clock.admit(["first", "second"])
        XCTAssertEqual(clock.starts["first"], 0)
        XCTAssertGreaterThan(clock.starts["second"] ?? 0, 0)
        XCTAssertEqual(clock.start(for: "second"), clock.starts["second"])
        clock.finishAnimations()
        clock.admit(["first", "second"])
        XCTAssertTrue(clock.starts.values.allSatisfy { $0 == 0 })
        clock.prepare(ids: ["second"], generation: 1, reset: true)
        XCTAssertNil(clock.start(for: "first"))
        XCTAssertNil(clock.start(for: "second"))
    }
}
