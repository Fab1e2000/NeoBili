import NeoBiliDomain

/// Freeze the part being viewed when a route is pushed; return in LIFO order.
struct PlaybackNavigationHistory {
    private var routes: [VideoDetailRoute] = []
    var canGoBack: Bool { !routes.isEmpty }

    mutating func record(_ route: VideoDetailRoute, activeCid: Int?, detail: VideoDetail? = nil) {
        var snapshot = route
        snapshot.dimension = route.dimension(for: activeCid, detail: detail)
        snapshot.cid = activeCid ?? route.cid
        snapshot.initialPart = nil
        snapshot.initialStartTime = nil
        if let detail {
            if snapshot.aid == nil, detail.aid > 0 { snapshot.aid = detail.aid }
            if snapshot.cover == nil, !detail.pic.isEmpty { snapshot.cover = detail.pic }
            if snapshot.title == nil, !detail.title.isEmpty { snapshot.title = detail.title }
            if snapshot.artist == nil, !detail.owner.name.isEmpty { snapshot.artist = detail.owner.name }
            if detail.stat.reply > 0 { snapshot.replyCount = detail.stat.reply }
        }
        routes.append(snapshot)
    }

    mutating func pop() -> VideoDetailRoute? { routes.popLast() }
    mutating func reset() { routes.removeAll() }
}
