import NeoBiliDomain
import Foundation

/// 持有空间名片、关注状态与投稿，合集和动态各自管理列表状态。
@MainActor
@Observable
final class SpaceViewModel {
    @ObservationIgnored let filtering: VideoFilterDependencies
    @ObservationIgnored private let services: ApplicationServices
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
    private(set) var followError: String?
    private(set) var isLoadingCard = false
    private(set) var isTogglingFollow = false
    private var followContext: FollowContext?
    private var cardRequestID = UUID()
    private var relationRevision = UUID()
    private var followWriteID = UUID()

    private(set) var videosGeneration = 0
    private(set) var videos: [SpaceVideo] = []
    private(set) var isLoadingVideos = false
    private(set) var isLoadingMoreVideos = false
    private(set) var videosError: String?

    private var videosRequestID = UUID()
    private var page = 1
    @ObservationIgnored private var videoIDs = Set<String>()
    @ObservationIgnored private var receivedVideoCount = 0
    /// 手动刷新取回但还没换进列表的第一页，由界面在淡出结束后提交。
    private var stagedVideos: (videos: [SpaceVideo], ids: Set<String>, receivedCount: Int, hasMore: Bool)?
    private var hasMoreVideos = true

    init(mid: Int, services: ApplicationServices = .live, filtering: VideoFilterDependencies = .live,
         likeStore: VideoLikeStore = .shared) {
        self.filtering = filtering
        self.services = services
        self.mid = mid
        collections = SpaceCollectionsModel(mid: mid, services: services)
        dynamics = DynamicFeedModel(source: .space(hostMid: mid), likeStore: likeStore, services: services)
    }

    // MARK: - 名片

    func setFollowContext(_ next: FollowContext) {
        guard followContext != next else { return }
        followContext = next
        cardRequestID = UUID()
        relationRevision = UUID()
        followWriteID = UUID()
        isFollowing = nil
        followError = nil
        isLoadingCard = false
        isTogglingFollow = false
    }

    func isOwnAccount(_ context: FollowContext) -> Bool {
        context.isLoggedIn && context.accountID == mid
    }

    func loadCard(_ context: FollowContext) async {
        setFollowContext(context)
        guard !isTogglingFollow else { return }
        let request = UUID()
        let revision = relationRevision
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
            }
        } catch {
            guard followContext == context, cardRequestID == request,
                  relationRevision == revision, !Task.isCancelled, !error.isCancellation else { return }
            followError = error.localizedDescription
        }
    }

    /// 仅对已知关系写入。失败回滚；旧登录会话的回调不能更新当前会话。
    func toggleFollow(_ context: FollowContext) async -> String? {
        guard context.isLoggedIn else { return String(localized: "请先登录") }
        guard !isOwnAccount(context) else { return String(localized: "不能关注自己") }
        guard followContext == context, let wasFollowing = isFollowing else {
            return String(localized: "关注状态尚未加载，请重试")
        }
        guard !isTogglingFollow else { return nil }
        relationRevision = UUID()
        let request = UUID()
        followWriteID = request
        isTogglingFollow = true
        isFollowing = !wasFollowing
        defer { if followWriteID == request { isTogglingFollow = false } }
        do {
            try await services.video.modifyRelation(mid: mid, follow: !wasFollowing)
            guard followContext == context, followWriteID == request, !Task.isCancelled else { return nil }
            return wasFollowing ? String(localized: "已取消关注") : String(localized: "toast.followed", defaultValue: "已关注")
        } catch {
            guard followContext == context, followWriteID == request else { return nil }
            isFollowing = wasFollowing
            return error.isCancellation ? nil : error.localizedDescription
        }
    }

    // MARK: - 投稿

    func loadVideosIfNeeded() async {
        guard videos.isEmpty else { return }
        await reloadVideos()
    }

    func reloadVideos() async {
        _ = await loadFirstVideosPage(staged: false)
    }

    /// 取回第一页投稿但不改动当前列表；成功后由 `commitVideosRefresh()` 换入。
    func stageVideosRefresh() async -> Bool {
        await loadFirstVideosPage(staged: true)
    }

    private func loadFirstVideosPage(staged: Bool) async -> Bool {
        guard !isLoadingVideos, stagedVideos == nil, !Task.isCancelled else { return false }
        let request = UUID()
        videosRequestID = request
        isLoadingMoreVideos = false
        isLoadingVideos = true
        videosError = nil
        defer { if videosRequestID == request { isLoadingVideos = false } }
        do {
            let result = try await services.community.spaceVideos(mid: mid, page: 1)
            guard videosRequestID == request, !Task.isCancelled else { return false }
            let incoming = result.videos
            var seen = Set<String>()
            let list = Self.removingDuplicates(incoming, seen: &seen)
            let hasMore = Self.hasMoreVideos(after: result, number: 1, receivedCount: incoming.count)
            stagedVideos = (list, seen, incoming.count, hasMore)
            if !staged { commitVideosRefresh() }
            return true
        } catch {
            guard videosRequestID == request, !Task.isCancelled, !error.isCancellation else { return false }
            // 刷新失败时保留现有分页游标。首屏加载失败时只允许重试第一页。
            if !staged, videos.isEmpty { hasMoreVideos = false }
            videosError = error.loadFailureDescription
            return false
        }
    }

    func commitVideosRefresh() {
        guard let staged = stagedVideos else { return }
        stagedVideos = nil
        videoIDs = staged.ids
        receivedVideoCount = staged.receivedCount
        page = 1
        hasMoreVideos = staged.hasMore
        videos = staged.videos
        videosGeneration += 1
    }

    func discardVideosRefresh() { stagedVideos = nil }

    func loadMoreVideosIfNeeded(
        current video: SpaceVideo,
        hidingKnownPortraitVideos hidesPortraitVideos: Bool = false
    ) async {
        guard hasMoreVideos, !isLoadingVideos, !isLoadingMoreVideos,
              videos.containsInVisibleVideoSuffix(5, hidingPortrait: hidesPortraitVideos, filtering: filtering,
                                                   where: { $0 == video })
        else { return }

        await loadReplacementPage()
    }

    func loadReplacementPage() async {
        // 刷新已取回、尚未提交时，屏幕仍引用旧投稿，不能再按旧游标发请求。
        guard stagedVideos == nil, hasMoreVideos, !isLoadingVideos, !isLoadingMoreVideos, !Task.isCancelled else { return }
        let request = videosRequestID
        isLoadingMoreVideos = true
        defer { if videosRequestID == request { isLoadingMoreVideos = false } }

        do {
            while hasMoreVideos {
                try Task.checkCancellation()
                let nextPage = page + 1
                let result = try await services.community.spaceVideos(mid: mid, page: nextPage)
                guard videosRequestID == request, !Task.isCancelled else { return }
                if let reportedPage = result.page?.pn, reportedPage > 0, reportedPage != nextPage {
                    hasMoreVideos = false
                    return
                }
                let incoming = result.videos
                page = nextPage
                receivedVideoCount += incoming.count
                hasMoreVideos = !incoming.isEmpty
                    && Self.hasMoreVideos(after: result, number: nextPage, receivedCount: receivedVideoCount)

                // 没有新卡片时，现有尾行不会重新触发分页。
                let additions = Self.removingDuplicates(incoming, seen: &videoIDs)
                if !additions.isEmpty {
                    videos.append(contentsOf: additions)
                    return
                }
            }
        } catch {
            // 翻页失败静默收手，再滚一次会重试。
        }
    }

    private static func hasMoreVideos(after response: SpaceVideoPage, number: Int, receivedCount: Int) -> Bool {
        guard let pageSize = response.page?.ps, pageSize > 0 else {
            return response.hasMore(after: receivedCount)
        }
        let (scannedCount, overflow) = number.multipliedReportingOverflow(by: pageSize)
        return !overflow && response.hasMore(after: scannedCount)
    }

    private static func removingDuplicates(_ videos: [SpaceVideo], seen: inout Set<String>) -> [SpaceVideo] {
        videos.filter { !$0.bvid.isEmpty && seen.insert($0.bvid).inserted }
    }
}
