import NeoBiliDomain
import Foundation

/// 首页和搜索页都使用同一种视频路由，避免不同入口给详情页带入不同的导航样式。
struct VideoDetailRoute: Hashable {
    let bvid: String
    var aid: Int?
    var playbackEntry: PlaybackEntry
    /// 推荐列表的卡片本身就带着 cid，可以不等详情接口返回就开始取播放地址，
    /// 详情和播放地址两个请求因此变成并行。搜索结果没有这个值，仍然先取详情。
    var cid: Int?
    /// 列表卡片上那张封面。播放器还没出画面时先显示它，代替一整块黑屏。
    var cover: String?
    /// 列表已知的标题和作者先交给系统媒体中心和播放控件；详情返回后会再用完整信息更新。
    var title: String?
    var artist: String?
    /// 入口视频的编码尺寸（含旋转），仅用于对应分 P。
    var dimension: VideoDimension?
    /// 列表卡片或相关推荐已带出的评论总数，进场首帧即可显示，详情/评论返回后再刷新。
    var replyCount: Int?
    /// 链接指定的 1-based 分 P 序号（如 `?p=2`），待详情返回后映射到对应分 P 的 `cid`。
    var initialPart: Int?
    /// 链接指定的起播时间（秒，如 `?t=` 或 `?start_progress=`），优先于本地续播进度。
    var initialStartTime: TimeInterval?

    init(
        bvid: String,
        cid: Int? = nil,
        cover: String? = nil,
        title: String? = nil,
        artist: String? = nil,
        aid: Int? = nil, playbackEntry: PlaybackEntry = .other, dimension: VideoDimension? = nil,
        replyCount: Int? = nil,
        initialPart: Int? = nil,
        initialStartTime: TimeInterval? = nil
    ) {
        self.bvid = bvid
        self.aid = aid
        self.playbackEntry = playbackEntry
        self.cid = cid.flatMap { $0 > 0 ? $0 : nil }
        self.cover = cover
        self.title = title
        self.artist = artist
        self.dimension = dimension
        self.replyCount = replyCount.flatMap { $0 > 0 ? $0 : nil }
        self.initialPart = initialPart.flatMap { $0 > 0 ? $0 : nil }
        self.initialStartTime = initialStartTime.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    }

    init(video: VideoSummary, playbackEntry: PlaybackEntry? = nil, includesCid: Bool = true) {
        self.init(
            bvid: video.bvid,
            cid: includesCid && video.cid > 0 ? video.cid : nil,
            cover: video.pic.isEmpty ? nil : video.pic,
            title: video.title.isEmpty ? nil : video.title,
            artist: video.owner.name.isEmpty ? nil : video.owner.name,
            aid: video.aid > 0 ? video.aid : nil,
            playbackEntry: playbackEntry ?? video.playbackEntry,
            dimension: video.dimension,
            replyCount: video.stat.reply
        )
    }

    /// A list seed without a CID refers to the default part. Other parts have
    /// their own dimensions, which may differ even within the same video.
    func dimension(for activeCid: Int?, detail: VideoDetail?) -> VideoDimension? {
        let defaultCid = detail?.cid
        let partCid = activeCid ?? cid ?? defaultCid
        if let part = detail?.pages.first(where: { $0.cid == partCid })?.dimension, part.isValid {
            return part
        }
        if partCid == defaultCid, let video = detail?.dimension, video.isValid {
            return video
        }
        guard partCid == (cid ?? defaultCid) else { return nil }
        return dimension
    }

    var secureCoverURL: URL? {
        cover.flatMap { URL.biliSecure($0) }
    }
}

extension VideoDetailRoute: Identifiable {
    var id: String { cid.map { "\(bvid)#\($0)" } ?? bvid }
}
