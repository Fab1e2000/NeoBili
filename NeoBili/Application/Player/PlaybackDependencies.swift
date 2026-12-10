import NeoBiliDomain
import Foundation

/// One playback graph is passed through the persistent media owner to its children.
@MainActor
struct PlaybackDependencies {
    let watchReports = PlaybackWatchReportSender.Registry()
    let watchProgress = PlaybackWatchProgressSender.Registry()
    let services: ApplicationServices
    let preparation: VideoPreparationCache
    let progress: PlaybackProgressStore
    let likes: VideoLikeStore
    var relations: UserRelationStore = .shared
    let systemMedia: any SystemMediaControlling
    var cachedDimension: (String, Int?) -> VideoDimension? = { _, _ in nil }
    var offlineProgress: PlaybackProgressStore? = nil
    var loadDanmaku: @Sendable (Int) async throws -> [DanmakuItem] = ApplicationServices.loadDanmaku
}
