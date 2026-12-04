@testable import NeoBiliDomain
import SwiftUI
import UIKit
import XCTest
@testable import NeoBili

@MainActor
final class SettingsOrganizationTests: XCTestCase {
    private struct SizeProbe: View {
        @Environment(\.dynamicTypeSize) private var size
        let report: (DynamicTypeSize) -> Void

        var body: some View {
            Color.clear.frame(height: 1).onAppear { report(size) }
        }
    }

    func testAppearanceFollowsSystemSizeThroughXXXLargeDespiteSavedSliderValue() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.keyWindow
        let suite = "settings-text-size.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(0, forKey: "neobili.textSize")
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
            defaults.removePersistentDomain(forName: suite)
        }

        let sizes = DynamicTypeSize.allCases
        let appeared = expectation(description: "Read each effective content size")
        appeared.expectedFulfillmentCount = sizes.count
        window.rootViewController = UIHostingController(rootView: VStack {
            ForEach(sizes, id: \.self) { size in
                SizeProbe { effective in
                    XCTAssertEqual(effective, min(size, .xxxLarge))
                    appeared.fulfill()
                }
                .appTextSize()
                .environment(\.dynamicTypeSize, size)
            }
        }.defaultAppStorage(defaults))
        window.makeKeyAndVisible()
        await fulfillment(of: [appeared], timeout: 3)
    }

    func testSettingsDirectory() {
        #if PERFORMANCE_DEMO
        let advanced: [SettingsDestination] = [.deviceIdentity, .stalls, .diagnostics]
        #else
        let advanced: [SettingsDestination] = [.deviceIdentity]
        #endif
        XCTAssertEqual(SettingsCategory.allCases.map(\.destinations), [
            [.theme, .fontStyle, .language], [.tabBar, .contentFilter, .recommendation],
            [.playback, .danmaku], [.account], advanced, [.about]
        ])
    }

    func testSettingsAndSharedFilterKeepExistingPreferencesAcrossPresentation() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.keyWindow
        let suite = "settings-organization.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); previous?.makeKey() }
        defaults.set(5, forKey: RecommendationFilter.minLikeRatioKey)
        defaults.set("test|sample", forKey: RecommendationFilter.titleBanWordKey)
        for (name, scheme, size, frame) in [
            ("light-portrait", ColorScheme.light, DynamicTypeSize.large, CGRect(x: 0, y: 0, width: 390, height: 844)),
            ("dark-large-landscape", .dark, .accessibility3, CGRect(x: 0, y: 0, width: 844, height: 390))
        ] {
            for (page, content) in [("root", AnyView(SettingsView())), ("filter", AnyView(RecommendationFilterSettingsView())),
                                    ("playback", AnyView(PlaybackSettingsView()))] {
                let window = UIWindow(windowScene: scene)
                let host = UIHostingController(rootView: NavigationStack { content }
                    .defaultAppStorage(defaults).preferredColorScheme(scheme).environment(\.dynamicTypeSize, size))
                window.frame = frame; window.rootViewController = host; window.makeKeyAndVisible()
                defer { window.isHidden = true; window.rootViewController = nil }
                try await Task.sleep(for: .milliseconds(250))
                window.layoutIfNeeded()
                XCTAssertTrue(window.isKeyWindow)
                XCTAssertFalse(host.view.hasAmbiguousLayout)
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                let attachment = XCTAttachment(image: image)
                attachment.name = "settings-\(page)-\(name)"; attachment.lifetime = .keepAlways; add(attachment)
                if let data = image.pngData() {
                    try data.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("neobili-settings-\(page)-\(name).png"))
                }
                XCTAssertEqual(defaults.integer(forKey: RecommendationFilter.minLikeRatioKey), 5)
                XCTAssertEqual(defaults.string(forKey: RecommendationFilter.titleBanWordKey), "test|sample")
            }
        }
    }
}
