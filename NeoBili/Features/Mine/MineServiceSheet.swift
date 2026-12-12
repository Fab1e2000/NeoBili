import SwiftUI

enum MineService: String, Identifiable, Hashable {
    case favorites, history, watchLater, settings, offlineCache
    var id: String { rawValue }
}

/// 「我的」全屏导航栈内推入的二级页面目标。
struct MineServiceDestination: View {
    let service: MineService

    var body: some View {
        switch service {
        case .favorites: FavoritesView()
        case .history: HistoryView()
        case .watchLater: WatchLaterView()
        case .settings: SettingsView()
        case .offlineCache: OfflineCacheView()
        }
    }
}
