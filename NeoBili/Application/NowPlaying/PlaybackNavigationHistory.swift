import NeoBiliDomain

/// Freeze the part being viewed when a route is pushed; return in LIFO order.
struct PlaybackNavigationHistory {
    private var routes: [VideoDetailRoute] = []
    var canGoBack: Bool { !routes.isEmpty }

    mutating func record(_ route: VideoDetailRoute, activeCid: Int?, detail: VideoDetail? = nil) {
        var snapshot = route
        snapshot.dimension = route.dimension(for: activeCid, detail: detail)
        snapshot.cid = activeCid ?? route.cid
        if let detail {
            if snapshot.aid == nil, detail.aid > 0 { snapshot.aid = detail.aid }
            if snapshot.cover == nil, !detail.pic.isEmpty { snapshot.cover = detail.pic }
            if snapshot.title == nil, !detail.title.isEmpty { snapshot.title = detail.title }
            if snapshot.artist == nil, !detail.owner.name.isEmpty { snapshot.artist = detail.owner.name }
            if detail.stat.reply > 0 { snapshot.replyCount = detail.stat.reply }
            var preview = snapshot.preview ?? .init()
            if detail.owner.mid > 0 { preview.ownerMid = detail.owner.mid }
            if !detail.owner.face.isEmpty { preview.ownerFace = detail.owner.face }
            if detail.stat.view > 0 { preview.viewCount = detail.stat.view }
            if detail.stat.danmaku > 0 { preview.danmakuCount = detail.stat.danmaku }
            if detail.stat.like > 0 { preview.likeCount = detail.stat.like }
            if detail.stat.coin > 0 { preview.coinCount = detail.stat.coin }
            if detail.stat.favorite > 0 { preview.favoriteCount = detail.stat.favorite }
            if detail.stat.share > 0 { preview.shareCount = detail.stat.share }
            if detail.pubdate > 0 { preview.pubdate = detail.pubdate }
            if !detail.desc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { preview.desc = detail.desc }
            snapshot.preview = preview
        }
        routes.append(snapshot)
    }

    mutating func pop() -> VideoDetailRoute? { routes.popLast() }
    mutating func reset() { routes.removeAll() }
}
