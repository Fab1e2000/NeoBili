@testable import NeoBiliDomain
import XCTest
@testable import NeoBili

final class CardAnimationSettingsTests: XCTestCase {
    private static let enterSources: [VideoCardAnimationSource] = [.recommendation, .live, .search, .favorites, .history, .watchLater]
    private static let exitSources: [VideoCardAnimationSource] = [.recommendation, .live, .space, .favorites, .history, .watchLater]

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

    func testOnlyAllowedCardEntrancesDefaultToEnabled() throws {
        let suite = "neobili.card-animations.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for category in CardAnimationCategory.allCases {
            for phase in [CardAnimationPhase.enter, .exit] {
                let expected = category == .page || (category == .dynamic && phase == .exit)
                XCTAssertEqual(CardAnimationSettings.isEnabled(category: category, phase: phase, defaults: defaults), expected)
            }
        }
    }

    func testMasterSwitchPreservesIndependentCategoryChoices() throws {
        let suite = "neobili.card-animations.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: CardAnimationSettings.videoEnterKey)
        defaults.set(false, forKey: CardAnimationSettings.dynamicExitKey)
        defaults.set(false, forKey: CardAnimationSettings.masterKey)
        for category in CardAnimationCategory.allCases {
            XCTAssertFalse(CardAnimationSettings.isEnabled(category: category, phase: .enter, defaults: defaults))
            XCTAssertFalse(CardAnimationSettings.isEnabled(category: category, phase: .exit, defaults: defaults))
        }
        defaults.set(true, forKey: CardAnimationSettings.masterKey)
        XCTAssertFalse(CardAnimationSettings.isEnabled(category: .video, phase: .enter, defaults: defaults))
        XCTAssertFalse(CardAnimationSettings.isEnabled(category: .video, phase: .exit, defaults: defaults))
        XCTAssertFalse(CardAnimationSettings.isEnabled(category: .dynamic, phase: .enter, defaults: defaults))
        XCTAssertFalse(CardAnimationSettings.isEnabled(category: .dynamic, phase: .exit, defaults: defaults))
        XCTAssertTrue(CardAnimationSettings.isEnabled(category: .page, phase: .enter, defaults: defaults))
    }

    func testUnconfiguredSourcesPreserveLegacyVideoPreferences() throws {
        let suite = "neobili.card-source.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for source in VideoCardAnimationSource.allCases {
            XCTAssertEqual(CardAnimationSettings.isEnabled(category: .video, phase: .enter, source: source, defaults: defaults),
                           Self.enterSources.contains(source))
            XCTAssertEqual(CardAnimationSettings.isEnabled(category: .video, phase: .exit, source: source, defaults: defaults), Self.exitSources.contains(source))
        }
        defaults.set(false, forKey: CardAnimationSettings.videoEnterKey)
        for source in VideoCardAnimationSource.allCases {
            XCTAssertFalse(CardAnimationSettings.isEnabled(category: .video, phase: .enter, source: source, defaults: defaults))
            XCTAssertEqual(CardAnimationSettings.isEnabled(category: .video, phase: .exit, source: source, defaults: defaults), Self.exitSources.contains(source))
        }
    }

    func testSourceOverridesAreIndependentAndSurviveMasterToggle() throws {
        let suite = "neobili.card-source.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: CardAnimationSettings.videoEnterKey)
        defaults.set(true, forKey: CardAnimationSettings.storageKey(source: .search, phase: .enter))
        defaults.set(false, forKey: CardAnimationSettings.storageKey(source: .history, phase: .exit))
        XCTAssertTrue(CardAnimationSettings.isEnabled(category: .video, phase: .enter, source: .search, defaults: defaults))
        XCTAssertFalse(CardAnimationSettings.isEnabled(category: .video, phase: .enter, source: .recommendation, defaults: defaults))
        XCTAssertFalse(CardAnimationSettings.isEnabled(category: .video, phase: .exit, source: .history, defaults: defaults))
        XCTAssertTrue(CardAnimationSettings.isEnabled(category: .video, phase: .exit, source: .favorites, defaults: defaults))

        defaults.set(false, forKey: CardAnimationSettings.masterKey)
        XCTAssertFalse(CardAnimationSettings.isEnabled(category: .video, phase: .enter, source: .search, defaults: defaults))
        defaults.set(true, forKey: CardAnimationSettings.masterKey)
        XCTAssertTrue(CardAnimationSettings.isEnabled(category: .video, phase: .enter, source: .search, defaults: defaults))
        XCTAssertFalse(CardAnimationSettings.isEnabled(category: .video, phase: .exit, source: .history, defaults: defaults))
    }

    func testVideoSourceDoesNotOverrideDynamicOrPageSettings() throws {
        let suite = "neobili.card-source.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: CardAnimationSettings.storageKey(source: .space, phase: .enter))
        XCTAssertFalse(CardAnimationSettings.isEnabled(category: .dynamic, phase: .enter, source: .space, defaults: defaults))
        defaults.set(false, forKey: CardAnimationSettings.dynamicEnterKey)
        XCTAssertFalse(CardAnimationSettings.isEnabled(category: .dynamic, phase: .enter, source: .space, defaults: defaults))
        XCTAssertTrue(CardAnimationSettings.isEnabled(category: .page, phase: .enter, source: .space, defaults: defaults))
    }

    func testSettingsOnlyExposeExistingCustomAnimationPhases() {
        XCTAssertEqual(VideoCardAnimationSource.recommendation.supportedPhases, [.enter, .exit])
        XCTAssertEqual(VideoCardAnimationSource.live.supportedPhases, [.enter, .exit])
        XCTAssertEqual(VideoCardAnimationSource.search.supportedPhases, [.enter])
        XCTAssertEqual(VideoCardAnimationSource.space.supportedPhases, [.exit])
        for source in [VideoCardAnimationSource.favorites, .history, .watchLater] {
            XCTAssertEqual(source.supportedPhases, [.enter, .exit])
        }
        XCTAssertTrue(VideoCardAnimationSource.collection.supportedPhases.isEmpty)
        XCTAssertTrue(VideoCardAnimationSource.relatedVideos.supportedPhases.isEmpty)
    }
    func testSavedOverridesCannotReenableRemovedEntrances() throws {
        let suite = "neobili.removed-entrances.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: CardAnimationSettings.videoEnterKey)
        defaults.set(true, forKey: CardAnimationSettings.dynamicEnterKey)
        for source in VideoCardAnimationSource.allCases {
            defaults.set(true, forKey: CardAnimationSettings.storageKey(source: source, phase: .enter))
            XCTAssertEqual(CardAnimationSettings.isEnabled(category: .video, phase: .enter, source: source, defaults: defaults),
                           Self.enterSources.contains(source))
            XCTAssertFalse(CardAnimationSettings.isEnabled(category: .dynamic, phase: .enter, source: source, defaults: defaults))
        }
        XCTAssertFalse(CardAnimationSettings.isEnabled(category: .video, phase: .enter, defaults: defaults))
    }

    func testPersonalListsFollowTheirOwnExitSetting() throws {
        let suite = "neobili.personal-exits.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: CardAnimationSettings.videoExitKey)
        for source in [VideoCardAnimationSource.favorites, .history, .watchLater] {
            XCTAssertTrue(CardAnimationSettings.isEnabled(category: .video, phase: .exit, source: source, defaults: defaults))
            defaults.set(false, forKey: CardAnimationSettings.storageKey(source: source, phase: .exit))
            XCTAssertFalse(CardAnimationSettings.isEnabled(category: .video, phase: .exit, source: source, defaults: defaults))
        }
        for source in [VideoCardAnimationSource.relatedVideos, .collection] {
            defaults.set(true, forKey: CardAnimationSettings.storageKey(source: source, phase: .exit))
            XCTAssertFalse(CardAnimationSettings.isEnabled(category: .video, phase: .exit, source: source, defaults: defaults))
        }
    }

}
