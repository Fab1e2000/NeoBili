import NeoBiliDomain
import Foundation

/// 持有空间名片、关注状态与投稿，合集和动态各自管理列表状态。
@MainActor
@Observable
final class SpaceViewModel {
    @ObservationIgnored let filtering: VideoFilterDependencies
    @ObservationIgnored private let services: ApplicationServices
    @ObservationIgnored private let relationStore: UserRelationStore
    let mid: Int
    let collections: SpaceCollectionsModel
    let dynamics: DynamicFeedModel

    private(set) var card: SpaceCard?
    struct FollowContext: Hashable {
        let sessionID: UUID
        let isLoggedIn: Bool
        let accountID: Int?
    }

    /// nil 表示关系尚未确认，不能把它当成“未关注”来选择写入方向。
    private(set) var isFollowing: Bool?
    var displayedIsFollowing: Bool? {
        if followContext?.isLoggedIn == false { return false }
        return relationStore.resolvedIsFollowing(mid: mid, serverValue: isFollowing)
    }
    private(set) var followError: String?
    private(set) var isLoadingCard = false
    private(set) var isTogglingFollow = false
    private var followContext: FollowContext?
    private var cardRequestID = UUID()
    private var relationRevision = UUID()
    private var followWriteID = UUID()

    let videoPages = SpacePagination<SpaceVideo>(afterPage: 1)

    init(mid: Int, services: ApplicationServices = .live, filtering: VideoFilterDependencies = .live,
         likeStore: VideoLikeStore = .shared, relationStore: UserRelationStore = .shared) {
        self.filtering = filtering
        self.services = services
        self.relationStore = relationStore
        self.mid = mid
        collections = SpaceCollectionsModel(mid: mid, services: services)
        dynamics = DynamicFeedModel(source: .space(hostMid: mid), likeStore: likeStore, services: services)
    }

    // MARK: - 名片

    func setFollowContext(_ next: FollowContext) {
        guard followContext != next else { return }
        let sessionChanged = followContext?.sessionID != next.sessionID
        followContext = next
        cardRequestID = UUID()
        relationRevision = UUID()
        followWriteID = UUID()
        isFollowing = nil
        followError = nil
        isLoadingCard = false
        isTogglingFollow = false
        if sessionChanged {
            dynamics.resetForCurrentSession()
        }
    }

    func isOwnAccount(_ context: FollowContext) -> Bool {
        context.isLoggedIn && context.accountID == mid
    }

    func loadCard(_ context: FollowContext) async {
        setFollowContext(context)
        guard !isTogglingFollow else { return }
        let request = UUID()
        let revision = relationRevision
        let relationSession = relationStore.sessionID
        cardRequestID = request
        isLoadingCard = true
        followError = nil
        defer { if cardRequestID == request { isLoadingCard = false } }
        do {
            let card = try await services.community.spaceProfile(mid: mid)
            guard followContext == context, cardRequestID == request, !Task.isCancelled else { return }
            self.card = card
            // 旧名片可以更新公开资料，但不能覆盖读取之后刚完成的关注操作。
            if relationRevision == revision {
                isFollowing = context.isLoggedIn ? card.isFollowing : false
                if context.isLoggedIn {
                    relationStore.recordServerValue(mid: mid, isFollowing: card.isFollowing, sessionID: relationSession)
                }
            }
        } catch {
            guard followContext == context, cardRequestID == request,
                  relationRevision == revision, !Task.isCancelled, !error.isCancellation else { return }
            followError = error.localizedDescription
        }
    }

    /// 仅对已知关系写入。失败回滚；旧登录会话的回调不能更新当前会话。
    func setFollow(_ targetFollow: Bool, _ context: FollowContext) async -> String? {
        guard context.isLoggedIn else { return String(localized: "请先登录") }
        guard !isOwnAccount(context) else { return String(localized: "不能关注自己") }
        guard followContext == context, let wasFollowing = displayedIsFollowing else {
            return String(localized: "关注状态尚未加载，请重试")
        }
        guard wasFollowing != targetFollow, !isTogglingFollow else { return nil }
        let relationSession = relationStore.sessionID
        let previousLocal = isFollowing
        let previousOverride = relationStore.overrideValue(for: mid)
        relationRevision = UUID()
        let request = UUID()
        followWriteID = request
        isTogglingFollow = true
        isFollowing = targetFollow
        relationStore.setOverride(mid: mid, isFollowing: targetFollow, sessionID: relationSession)
        defer { if followWriteID == request { isTogglingFollow = false } }
        do {
            try await services.video.modifyRelation(mid: mid, follow: targetFollow)
            guard followContext == context, followWriteID == request, !Task.isCancelled else { return nil }
            return targetFollow
                ? String(localized: "toast.followed", defaultValue: "已关注")
                : String(localized: "已取消关注")
        } catch {
            guard followContext == context, followWriteID == request else { return nil }
            isFollowing = previousLocal
            relationStore.setOverride(mid: mid, isFollowing: previousOverride, sessionID: relationSession)
            return error.isCancellation ? nil : error.localizedDescription
        }
    }

    func toggleFollow(_ context: FollowContext) async -> String? {
        guard context.isLoggedIn else { return String(localized: "请先登录") }
        guard !isOwnAccount(context) else { return String(localized: "不能关注自己") }
        guard followContext == context, let wasFollowing = displayedIsFollowing else {
            return String(localized: "关注状态尚未加载，请重试")
        }
        return await setFollow(!wasFollowing, context)
    }

    // MARK: - 投稿

    func loadVideosIfNeeded() async {
        guard videoPages.items.isEmpty else { return }
        await reloadVideos()
    }

    func reloadVideos() async { await videoPages.reload(stopOnEmptyFailure: true, fetchVideos) }
    func stageVideosRefresh() async -> Bool { await videoPages.stageRefresh(fetchVideos) }

    func loadMoreVideosIfNeeded(current video: SpaceVideo, hidingKnownPortraitVideos: Bool = false) async {
        guard videoPages.canLoadMore,
              videoPages.items.containsInVisibleVideoSuffix(5, hidingPortrait: hidingKnownPortraitVideos,
                  filtering: filtering, where: { $0 == video }) else { return }
        await loadReplacementPage()
    }

    func loadReplacementPage() async { await videoPages.loadMore(fetchVideos) }

    private func fetchVideos(_ page: Int, loadedCount: Int) async throws -> SpacePagination<SpaceVideo>.Page {
        let result = try await services.community.spaceVideos(mid: mid, page: page)
        let incoming = result.videos
        let hasMore = (page == 1 || !incoming.isEmpty)
            && Self.hasMoreVideos(after: result, number: page, receivedCount: loadedCount + incoming.count)
        return .init(items: incoming.filter { !$0.bvid.isEmpty }, rawItemCount: incoming.count,
                     number: result.page?.pn, hasMore: hasMore)
    }

    private static func hasMoreVideos(after response: SpaceVideoPage, number: Int, receivedCount: Int) -> Bool {
        guard let pageSize = response.page?.ps, pageSize > 0 else {
            return response.hasMore(after: receivedCount)
        }
        let (scannedCount, overflow) = number.multipliedReportingOverflow(by: pageSize)
        return !overflow && response.hasMore(after: scannedCount)
    }
}
