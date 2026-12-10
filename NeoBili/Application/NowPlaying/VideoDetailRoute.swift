import NeoBiliDomain
import Foundation

/// 首页和搜索页都使用同一种视频路由，避免不同入口给详情页带入不同的导航样式。
struct VideoDetailRoute: Hashable {
    /// 列表卡片自带的可复用展示信息：在详情接口返回前用于撑起真实布局、减少骨架闪烁与高度跳变。
    struct PreviewMetadata: Hashable {
        var ownerMid: Int?
        var ownerFace: String?
        var viewCount: Int?
        var playText: String?
        var danmakuCount: Int?
        var likeCount: Int?
        var coinCount: Int?
        var favoriteCount: Int?
        var shareCount: Int?
        var pubdate: Int?
        var publishedText: String?
        var desc: String?

        var secureAvatarURL: URL? {
            ownerFace.flatMap { URL.biliSecure($0) }
        }

        /// 只拼接已拿到的有效字段，缺省项不硬凑 0，避免先显示「0播放 · 0弹幕」再跳成真实数字。
        var metadataText: String {
            var parts: [String] = []
            if let viewCount, viewCount > 0 {
                parts.append(String(localized: "\(viewCount.biliCountText)播放"))
            } else if let playText, !playText.isEmpty {
                parts.append(playText.hasSuffix("播放") ? playText : String(localized: "\(playText)播放"))
            }
            if let danmakuCount, danmakuCount > 0 {
                parts.append(String(localized: "\(danmakuCount.biliCountText)弹幕"))
            }
            if let pubdate, pubdate > 0 {
                parts.append(pubdate.biliPubdateText)
            } else if let publishedText, !publishedText.isEmpty {
                parts.append(publishedText)
            }
            return parts.joined(separator: " · ")
        }
    }

    let bvid: String
    var aid: Int?
    var playbackEntry: PlaybackEntry
    /// 推荐列表的卡片本身就带着 cid，可以不等详情接口返回就开始取播放地址，
    /// 详情和播放地址两个请求因此变成并行。搜索结果没有这个值，仍然先取详情。
    var cid: Int?
    /// 列表卡片上那张封面。播放器还没出画面时先显示它，代替一整块黑屏。
    var cover: String?
    /// 列表已知的标题和作者先交给系统媒体中心和首屏预览；详情返回后会再用完整信息更新。
    var title: String?
    var artist: String?
    /// 入口视频的编码尺寸（含旋转），仅用于对应分 P。
    var dimension: VideoDimension?
    /// 列表卡片或相关推荐已带出的评论总数，进场首帧即可显示，详情/评论返回后再刷新。
    var replyCount: Int?
    /// 列表卡片已带出的 UP 主头像、统计和发布时间等预览数据。
    var preview: PreviewMetadata?

    init(
        bvid: String,
        cid: Int? = nil,
        cover: String? = nil,
        title: String? = nil,
        artist: String? = nil,
        aid: Int? = nil, playbackEntry: PlaybackEntry = .other, dimension: VideoDimension? = nil,
        replyCount: Int? = nil,
        preview: PreviewMetadata? = nil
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
        self.preview = preview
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
            replyCount: video.stat.reply,
            preview: PreviewMetadata(
                ownerMid: video.owner.mid > 0 ? video.owner.mid : nil,
                ownerFace: video.owner.face.isEmpty ? nil : video.owner.face,
                viewCount: video.stat.view > 0 ? video.stat.view : nil,
                danmakuCount: video.stat.danmaku > 0 ? video.stat.danmaku : nil,
                likeCount: video.stat.like > 0 ? video.stat.like : nil,
                coinCount: video.stat.coin > 0 ? video.stat.coin : nil,
                favoriteCount: video.stat.favorite > 0 ? video.stat.favorite : nil,
                shareCount: video.stat.share > 0 ? video.stat.share : nil,
                pubdate: video.pubdate > 0 ? video.pubdate : nil,
                desc: video.desc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : video.desc
            )
        )
    }

    var hasPreviewContent: Bool {
        if let title, !title.isEmpty { return true }
        if let artist, !artist.isEmpty { return true }
        return false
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
