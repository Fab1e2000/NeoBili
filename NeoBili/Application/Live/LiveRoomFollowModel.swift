import NeoBiliDomain
import Foundation
import Observation

@MainActor
@Observable
final class LiveRoomFollowModel {
    struct Context: Hashable, Sendable {
        let mid: Int
        let sessionID: UUID
        let isLoggedIn: Bool
        let accountID: Int?
        var isOwnAccount: Bool { accountID == mid && isLoggedIn }
    }

    typealias CardLoader = @Sendable (Int) async throws -> SpaceCard
    typealias RelationWriter = @Sendable (Int, Bool) async throws -> Void

    private(set) var card: SpaceCard?
    private(set) var isFollowing: Bool?
    var displayedIsFollowing: Bool? {
        guard let context else { return isFollowing }
        if !context.isLoggedIn { return false }
        return relationStore.resolvedIsFollowing(mid: context.mid, serverValue: isFollowing)
    }
    private(set) var isLoading = false
    private(set) var isToggling = false
    private(set) var errorMessage: String?
    private var context: Context?
    private var readID = UUID()
    private var writeID = UUID()
    @ObservationIgnored private var relationStore: UserRelationStore
    private let cardLoader: CardLoader
    private let relationWriter: RelationWriter

    init(relationStore: UserRelationStore = .shared,
         cardLoader: @escaping CardLoader = { try await ApplicationServices.live.community.spaceCard(mid: $0) },
         relationWriter: @escaping RelationWriter = { try await ApplicationServices.live.video.modifyRelation(mid: $0, follow: $1) }) {
        self.relationStore = relationStore
        self.cardLoader = cardLoader
        self.relationWriter = relationWriter
    }

    func bindRelationStore(_ store: UserRelationStore) {
        relationStore = store
    }

    func load(_ next: Context, force: Bool = false) async {
        let changed = context != next
        guard changed || force || card == nil && !isLoading else { return }
        if changed {
            if context?.mid != next.mid { card = nil }
            context = next
            writeID = UUID()
            isToggling = false
            isFollowing = next.isLoggedIn ? nil : false
        } else if isToggling { return }
        let request = UUID()
        let relationSession = relationStore.sessionID
        readID = request
        errorMessage = nil
        guard next.mid > 0 else { isLoading = false; return }
        isLoading = true
        defer { if readID == request { isLoading = false } }
        do {
            let card = try await cardLoader(next.mid)
            guard context == next, readID == request, !Task.isCancelled else { return }
            self.card = card
            isFollowing = next.isLoggedIn ? card.isFollowing : false
            if next.isLoggedIn {
                relationStore.recordServerValue(mid: next.mid, isFollowing: card.isFollowing, sessionID: relationSession)
            }
        } catch {
            guard context == next, readID == request, !error.isCancellation else { return }
            errorMessage = error.localizedDescription
        }
    }

    func setFollow(_ targetFollow: Bool, _ current: Context) async -> String? {
        guard current.isLoggedIn else { return String(localized: "请先登录") }
        guard current.mid > 0 else { return String(localized: "主播资料尚未加载") }
        guard !current.isOwnAccount else { return String(localized: "不能关注自己") }
        guard context == current, let previous = displayedIsFollowing else {
            return String(localized: "关注状态尚未加载，请重试")
        }
        guard previous != targetFollow, !isToggling else { return nil }
        let relationSession = relationStore.sessionID
        let previousLocal = isFollowing
        let previousOverride = relationStore.overrideValue(for: current.mid)
        // 写入开始后旧名片响应不能把已关注状态覆盖回去。
        readID = UUID()
        isLoading = false
        let request = UUID()
        writeID = request
        isToggling = true
        isFollowing = targetFollow
        relationStore.setOverride(mid: current.mid, isFollowing: targetFollow, sessionID: relationSession)
        defer { if writeID == request { isToggling = false } }
        do {
            try await relationWriter(current.mid, targetFollow)
            guard context == current, writeID == request, !Task.isCancelled else { return nil }
            return targetFollow
                ? String(localized: "toast.followed", defaultValue: "已关注")
                : String(localized: "已取消关注")
        } catch {
            guard context == current, writeID == request else { return nil }
            isFollowing = previousLocal
            relationStore.setOverride(mid: current.mid, isFollowing: previousOverride, sessionID: relationSession)
            return error.isCancellation ? nil : error.localizedDescription
        }
    }

    func toggleFollow(_ current: Context) async -> String? {
        guard current.isLoggedIn else { return String(localized: "请先登录") }
        guard current.mid > 0 else { return String(localized: "主播资料尚未加载") }
        guard !current.isOwnAccount else { return String(localized: "不能关注自己") }
        guard context == current, let previous = displayedIsFollowing else {
            return String(localized: "关注状态尚未加载，请重试")
        }
        return await setFollow(!previous, current)
    }
}
