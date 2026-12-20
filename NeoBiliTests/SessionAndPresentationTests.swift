import Foundation
import XCTest
@testable import NeoBili
@testable import NeoBiliDomain

@MainActor
final class SessionAndPresentationTests: XCTestCase {
    func testRuntimeAuthFailureIsThrottledAndExpiresConfirmedSession() async throws {
        let suite = "neobili.tests.auth.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var now = Date(timeIntervalSince1970: 100)
        var calls = 0
        let client = AccountSessionClient(
            credentials: { AccountCredentialsSnapshot(hasCredentials: true, accountID: 42) },
            save: { _, _ in }, clear: {},
            profile: {
                calls += 1
                let json = calls >= 3 ? #"{"isLogin":false}"# : #"{"isLogin":true,"mid":42,"uname":"Test"}"#
                return try JSONDecoder().decode(AccountProfilePayload.self, from: Data(json.utf8))
            }
        )
        let store = AccountStore(client: client, defaults: defaults, monitorNetwork: false,
                                 authFailureCooldownInterval: 5, now: { now })
        await store.restoreSessionIfNeeded()
        XCTAssertTrue(store.isLoggedIn)
        await store.verifySessionAfterAuthFailure()
        await store.verifySessionAfterAuthFailure()
        XCTAssertEqual(calls, 2)
        now = now.addingTimeInterval(6)
        await store.verifySessionAfterAuthFailure()
        XCTAssertFalse(store.isLoggedIn)
        XCTAssertTrue(store.sessionExpired)
        XCTAssertEqual(calls, 3)
    }

    func testOpeningDuringDismissalCancelsOldCleanup() async throws {
        let suite = "neobili.tests.presentation.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = NowPlayingStore(defaults: defaults, dismissalFallbackTimeout: .milliseconds(30),
                                    dependencies: .isolated(defaults: defaults))
        store.open(VideoDetailRoute(bvid: "BV1FIRST", cid: 1, title: "First"), from: "first")
        store.dismissVideoPage()
        XCTAssertTrue(store.isVideoPageDismissalInProgress)
        store.open(VideoDetailRoute(bvid: "BV1SECOND", cid: 2, title: "Second"), from: "second")
        XCTAssertFalse(store.isVideoPageDismissalInProgress)
        XCTAssertFalse(store.holdsTabBarMinimize)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(store.route?.bvid, "BV1SECOND")
        XCTAssertTrue(store.isExpanded)
        XCTAssertFalse(store.holdsTabBarMinimize)
        store.close()
    }
}
