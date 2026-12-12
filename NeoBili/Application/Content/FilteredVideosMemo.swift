import NeoBiliDomain
import Foundation

/// 列表页的过滤结果缓存。body 会在刷新淡入、选择模式等无关状态变化时反复求值，
/// 列表内容、过滤开关、最低时长和元数据版本不变时直接复用上次的结果。
@MainActor
final class FilteredVideosMemo<Element: VideoDimensionProviding> {
    private struct Key: Equatable {
        let revision: Int
        let hidesPortraitVideos: Bool
        let minimumSeconds: Int
        let metadataRevision: Int
    }

    private var cache: (key: Key, videos: [Element])?
#if NEOBILI_REGRESSION
    private(set) var recomputationCount = 0
#endif

    /// 仅在过滤开关打开时才登记元数据版本观察；关闭过滤时不受全局后台补查干扰。
    func videos(_ videos: [Element], revision: Int, hidesPortraitVideos: Bool,
                filtering: VideoFilterDependencies) -> [Element] {
        let minimumSeconds = filtering.duration.minimumSeconds
        let filtersVideos = hidesPortraitVideos || minimumSeconds > 0
        let key = Key(revision: revision,
                      hidesPortraitVideos: hidesPortraitVideos,
                      minimumSeconds: minimumSeconds,
                      metadataRevision: filtersVideos ? filtering.metadata.metadataRevision : 0)
        if let cache, cache.key == key { return cache.videos }
        let filtered = filtersVideos ? videos.hidingKnownPortraitVideos(hidesPortraitVideos, filtering: filtering) : videos
#if NEOBILI_REGRESSION
        recomputationCount += 1
#endif
        cache = (key, filtered)
        return filtered
    }
}
