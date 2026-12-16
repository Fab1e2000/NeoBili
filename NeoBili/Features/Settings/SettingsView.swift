import NeoBiliDomain
import SwiftUI

/// 设置目录只负责导航与摘要；存储键和默认值由各设置类型维护。
struct SettingsView: View {
    @AppStorage(AppTheme.storageKey) private var themeID = AppTheme.defaultID
    @AppStorage(AppFontStyle.storageKey) private var fontStyleRaw = AppFontStyle.standard.rawValue
    @AppStorage(MainTabSettings.orderKey) private var tabOrder = MainTabSettings.stored(MainTabSettings.defaultOrder)
    @AppStorage(MainTabSettings.hiddenKey) private var hiddenTabs: String?
    @AppStorage(PortraitVideoFilterSettings.storageKey) private var hidesPortraitVideos = PortraitVideoFilterSettings.defaultValue
    @AppStorage(RecommendationFilter.minLikeRatioKey) private var minLikeRatio = 0
    @AppStorage(RecommendationFilter.minDurationKey) private var minDuration = 0
    @AppStorage(RecommendationFilter.minPlayKey) private var minPlay = 0
    @AppStorage(RecommendationFilter.titleBanWordKey) private var titleKeywords = ""
    @AppStorage(RecommendationFilter.zoneBanWordKey) private var zoneKeywords = ""
    @Environment(\.videoFiltering) private var filtering
    @Environment(AppUpdateStore.self) private var appUpdate: AppUpdateStore?
    private var durationFilter: VideoDurationFilterSettings { filtering.duration }
    @AppStorage(AppLanguage.storageKey) private var language = AppLanguage.system

    var body: some View {
        Form {
            ForEach(SettingsCategory.allCases) { category in
                Section(category.title) {
                    ForEach(category.destinations) { destination in
                        NavigationLink {
                            destinationView(destination)
                        } label: {
                            if destination == .about,
                               appUpdate?.showsUpdateBadge == true,
                               let release = appUpdate?.availableRelease {
                                LabeledContent(destination.title) {
                                    HStack(spacing: 6) {
                                        Circle()
                                            .fill(.red)
                                            .frame(width: 8, height: 8)
                                        Text("v\(release.version)")
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            } else if let summary = summary(for: destination) {
                                LabeledContent(destination.title, value: summary)
                            } else { Text(destination.title) }
                        }
                        .accessibilityIdentifier("settings.\(destination.rawValue)")
                    }
                }
            }
        }
        .leftEdgeTapDeadZone()
        .navigationTitle("系统设置")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var contentFilterSummary: String {
        let active = [hidesPortraitVideos, durationFilter.minimumMinutes > 0,
                      minLikeRatio > 0, minDuration > 0, minPlay > 0,
                      !titleKeywords.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      !zoneKeywords.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty].filter { $0 }.count
        return active == 0 ? String(localized: "未开启") : String(localized: "\(active) 项")
    }

    private var tabBarSummary: String {
        let visible = MainTabSettings.visible(order: tabOrder, hidden: hiddenTabs)
        if visible.count <= 4 {
            return visible.map(\.title).joined(separator: " · ")
        }
        let head = visible.prefix(3).map(\.title).joined(separator: " · ")
        return String(localized: "\(head) 等 \(visible.count) 项")
    }

    private func summary(for destination: SettingsDestination) -> String? {
        switch destination {
        case .theme: AppTheme.selected(themeID).name
        case .fontStyle: (AppFontStyle(rawValue: fontStyleRaw) ?? .standard).title
        case .language: language.title
        case .tabBar: tabBarSummary
        case .contentFilter: contentFilterSummary
        default: nil
        }
    }

    @ViewBuilder
    private func destinationView(_ destination: SettingsDestination) -> some View {
        switch destination {
        case .theme: ThemeSettingsView()
        case .fontStyle: FontStyleSettingsView()
        case .language: LanguageSettingsView()
        case .tabBar: TabBarSettingsView()
        case .contentFilter: ContentFilterSettingsView()
        case .recommendation: RecommendationSettingsView()
        case .playback: PlaybackSettingsView()
        case .danmaku: DanmakuSettingsView()
        case .deviceIdentity: DeviceIdentitySettingsView()
        case .account: AccountSettingsView()
        case .about: AboutSettingsView()
        #if PERFORMANCE_DEMO
        case .stalls: StallDiagnosticsView()
        case .diagnostics: RecommendationDiagnosticsView()
        #endif
        }
    }
}
