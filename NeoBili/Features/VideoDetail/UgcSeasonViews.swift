import NeoBiliDomain
import SwiftUI

/// 合集分集使用与搜索结果一致的独立卡片。
struct UgcSeasonSheet: View {
    let season: UgcSeason
    /// 当前播放的稿件 bvid，用来高亮。
    let currentBvid: String?
    let onSelect: (UgcSeasonEpisode) -> Void

    @Environment(\.videoFiltering) private var filtering
    @Environment(\.hidesPortraitVideos) private var hidesPortraitVideos

    var body: some View {
        let episodes = season.episodes
        let visibleEpisodes = episodes.hidingKnownPortraitVideos(hidesPortraitVideos, filtering: filtering)
        let currentID = currentBvid.flatMap { bvid in visibleEpisodes.first { $0.bvid == bvid }?.id }
        VideoPickerSheet(title: season.title ?? String(localized: "合集"), items: visibleEpisodes,
                         selectedID: currentID, onSelect: onSelect) { episode in
            VideoListCard(coverURL: episode.secureCoverURL, title: episode.title ?? "",
                          author: episode.id == currentID ? String(localized: "正在播放") : (season.title ?? String(localized: "合集")),
                          playCount: -1, durationText: episode.formattedDuration, showsCardChrome: false)
        } empty: {
            if episodes.hasPendingVideoDimensions(hidesPortraitVideos, filtering: filtering) {
                LoadingTaskAnchor()
            } else {
                ContentUnavailableView("没有可显示的分集", systemImage: "rectangle.slash")
            }
        }
        .resolvePortraitVideos(episodes)
        .videoCardAnimationSource(.collection)
    }
}

/// The presented list retains its original season while replacement details load.
/// Only playback identity follows the live store, so repeated selections keep
/// the same sheet and scroll surface alive.
struct UgcSeasonPlaybackSheet: View {
    let season: UgcSeason
    @Environment(NowPlayingStore.self) private var store

    var body: some View {
        UgcSeasonSheet(season: season, currentBvid: store.route?.bvid) { episode in
            guard episode.bvid != nil else { return }
            if episode.bvid != store.route?.bvid { store.openEpisode(episode) }
            store.requestPlayback()
        }
    }
}
