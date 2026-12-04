import NeoBiliDomain
import Foundation

/// 关注页头像条中的一个筛选目标：全部动态，或某一位 UP 主。
enum FollowingSelection: Hashable, Identifiable, Sendable {
    enum ID: Hashable, Sendable {
        case all
        case up(Int)
    }

    case all
    case up(FollowedUp)

    var id: ID {
        switch self {
        case .all: .all
        case .up(let up): .up(up.mid)
        }
    }

    var title: String {
        switch self {
        case .all: String(localized: "全部动态")
        case .up(let up): up.uname
        }
    }

    var up: FollowedUp? {
        guard case .up(let up) = self else { return nil }
        return up
    }
}

/// 「关注」页的数据：顶上那排 UP 主头像，加上他们的动态流。
///
/// 动态本身由 `DynamicFeedModel` 管（关注页和 UP 主空间页共用那一套翻页和
/// 点赞逻辑），这里只额外负责头像行。
@MainActor
@Observable
final class FollowingViewModel {
    @ObservationIgnored private let services: ApplicationServices
    private(set) var feed: DynamicFeedModel
    private(set) var ups: [FollowedUp] = []
    let liveDirectory: FollowedLiveDirectory
    private let readStore: FollowingReadStore
    private let accountSessionID: UUID
    private let likeStore: VideoLikeStore
    @ObservationIgnored private var upsRequestSequence = 0
    @ObservationIgnored private var appliedUpsRequestSequence = 0

    init(services: ApplicationServices = .live, readStore: FollowingReadStore = .shared, liveDirectory: FollowedLiveDirectory? = nil,
         likeStore: VideoLikeStore = .shared) {
        self.likeStore = likeStore
        self.accountSessionID = likeStore.sessionID
        self.feed = DynamicFeedModel(source: .following, likeStore: likeStore, services: services)
        self.services = services
        self.readStore = readStore
        self.liveDirectory = liveDirectory ?? FollowedLiveDirectory(loader: { _ in try await services.streaming.followedUsers() })
    }

    func configureAccount(_ accountID: Int?) {
        readStore.configure(accountID: accountID)
    }

    /// 当前提交给下方列表的选择。
    private(set) var selectedTarget: FollowingSelection = .all

    /// 本次进入关注页后看过的 UP 动态。切回时复用已有数据，
    /// 页面本身负责把纵向滚动位置送回顶部。
    private var upFeeds: [Int: DynamicFeedModel] = [:]

    private struct CarouselInputs: Equatable {
        let ups: [FollowedUp]
        let rooms: [LiveRoom]
        let cleared: [Int: Double]
        let priorityUntil: [String: Double]
    }
    @ObservationIgnored private var carouselCache: (inputs: CarouselInputs, items: [FollowingSelection])?

    /// 头像条的全部目标：「全部动态」+ 最近有动态的 UP 主（portal 列表）与开播的关注主播，
    /// 按直播中、有未读、其余分组，每组保持 portal 原顺序。没有近期动态的关注只在「全部关注」里。
    var selectionItems: [FollowingSelection] {
        // Read every dependency even on a cache hit, so Observation still tracks
        // account refreshes, live status, unread changes and priority expiration.
        let inputs = CarouselInputs(ups: ups, rooms: liveDirectory.rooms,
                                    cleared: readStore.cleared,
                                    priorityUntil: readStore.priorityUntil)
        if let carouselCache, carouselCache.inputs == inputs { return carouselCache.items }
        let rooms = Dictionary(liveDirectory.rooms.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })
        var displayed = ups.map { up in
            FollowedUp(mid: up.mid, uname: up.uname, face: up.face,
                       hasUpdate: readStore.hasUpdate(up), liveRoomID: rooms[up.mid]?.roomID)
        }
        let known = Set(ups.map(\.mid))
        // 没有近期动态的已关注主播也能通过直播入口出现。
        displayed += liveDirectory.rooms.filter { !known.contains($0.uid) }.map {
            FollowedUp(mid: $0.uid, uname: $0.username, face: $0.faceURL?.absoluteString ?? "",
                       hasUpdate: false, liveRoomID: $0.roomID)
        }
        let items: [FollowingSelection] = [.all] + FollowedUp.orderedForSelection(displayed, keepsPriority: readStore.keepsPriority)
            .map(FollowingSelection.up)
        carouselCache = (inputs, items)
        return items
    }

    func liveRoom(for up: FollowedUp) -> LiveRoom? {
        liveDirectory.rooms.first { $0.uid == up.mid && $0.isLive }
    }

    var selectedUp: FollowedUp? { selectedTarget.up }

    /// 列表当前用的数据源。
    var activeFeed: DynamicFeedModel {
        switch selectedTarget {
        case .all:
            feed
        case .up(let up):
            upFeeds[up.mid] ?? feed
        }
    }

    /// 只提交选择；数据加载由视图任务调用，便于在页面消失或下一次选择时正常取消等待。
    func select(_ target: FollowingSelection) {
        selectedTarget = target
        _ = feed(for: target)
    }

    /// 轻点头像时立即调用：清除他的红点，并返回他原本是否有更新（有则应重新拉取，
    /// 拉取本身会让服务端清除 portal 红点）。
    func beginSelection(_ target: FollowingSelection) -> Bool {
        guard let up = target.up, readStore.hasUpdate(up) else { return false }
        readStore.markSelected(up)
        return true
    }

    /// 可预先加载目标，而不改变当前展示的数据源。
    func feed(for target: FollowingSelection) -> DynamicFeedModel {
        guard case .up(let up) = target else { return feed }
        if let cached = upFeeds[up.mid] { return cached }
        let model = DynamicFeedModel(source: .followedUp(hostMid: up.mid), likeStore: likeStore, services: services)
        upFeeds[up.mid] = model
        return model
    }

    func loadInitial() async {
        async let upList: Void = loadUpsIfNeeded()
        // FollowingView owns the visibility/foreground-scoped directory task.
        // Starting a second scan here duplicates the first portal request.
        await feed.loadInitial()
        await upList
    }

    func refresh(staged: Bool = false, stagingID: UUID? = nil) async {
        // 选中某个 UP 时，下拉刷新刷的是他那一份，不去动整条关注流。
        if selectedUp != nil {
            await activeFeed.refresh(staged: staged, stagingID: stagingID)
            return
        }
        async let upList: Void = loadUps()
        await feed.refresh(staged: staged, stagingID: stagingID)
        await upList
    }

    /// 账号变化后不能继续展示上一个账号的头像或缓存动态。
    func resetForAccountChange() {
        appliedUpsRequestSequence = upsRequestSequence
        feed = DynamicFeedModel(source: .following, likeStore: likeStore, services: services)
        ups = []
        liveDirectory.reset()
        upFeeds = [:]
        selectedTarget = .all
    }

    private func loadUpsIfNeeded() async {
        guard ups.isEmpty else { return }
        await loadUps()
    }

    /// 头像行失败不该让整页变成错误页，所以这里把错误吞掉：
    /// 动态流本身还能正常显示。
    private func loadUps() async {
        guard likeStore.sessionID == accountSessionID, !Task.isCancelled else { return }
        upsRequestSequence += 1
        let requestSequence = upsRequestSequence
        // 只丢弃落后于已发布快照的响应，新请求失败时首屏结果仍可显示。
        guard let list = try? await services.community.followedUps(),
              requestSequence > appliedUpsRequestSequence,
              likeStore.sessionID == accountSessionID, !Task.isCancelled else { return }
        appliedUpsRequestSequence = requestSequence
        replaceUps(list)
    }

    /// 服务端列表刷新时保留同一个 mid 的选择；如果它已不在可选目标里，
    /// 回退到「全部动态」。这个入口也让纯状态行为可以不经网络地测试。
    func replaceUps(_ list: [FollowedUp]) {
        var seen = Set<Int>()
        let incoming = list.filter { seen.insert($0.mid).inserted }
        readStore.updateServerStatus(incoming)
        // 未读只是展示层的稳定分组，已读后回到首次加载的默认顺序。
        let byID = Dictionary(uniqueKeysWithValues: incoming.map { ($0.mid, $0) })
        let existing = Set(ups.map(\.mid))
        ups = ups.compactMap { byID[$0.mid] } + incoming.filter { !existing.contains($0.mid) }
        reconcileSelection()
    }

    /// 直播轮询更新元数据时保留同一 UP；仅直播目录中的 UP 下播后回到全部。
    func reconcileSelection() {
        guard case .up(let selected) = selectedTarget else { return }
        if let refreshed = selectionItems.first(where: { $0.id == .up(selected.mid) }) {
            selectedTarget = refreshed
        } else {
            selectedTarget = .all
        }
    }

}
