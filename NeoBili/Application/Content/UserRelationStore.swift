import Foundation

/// 按 UP 主 `mid` 隔离观察的关注状态槽位：变更单个 UP 主关系只刷新关联视图，不惊动整棵视图树。
@MainActor @Observable
private final class UserRelationSlot {
    var overrideValue: Bool?
    var serverValue: Bool?
}

/// 会话内的 UP 主关注关系共享中心，同步视频详情页、个人空间页与直播间的关注状态。
@MainActor
@Observable
final class UserRelationStore {
    private(set) var sessionID = UUID()
    @ObservationIgnored private var slots: [Int: UserRelationSlot] = [:]

    private func slot(for mid: Int) -> UserRelationSlot {
        if let existing = slots[mid] { return existing }
        let created = UserRelationSlot()
        slots[mid] = created
        return created
    }

    func resetSession() {
        sessionID = UUID()
        for slot in slots.values {
            slot.overrideValue = nil
            slot.serverValue = nil
        }
        slots.removeAll()
    }

    /// 本地显式关注/取关覆盖值；未发生本地写入时为 `nil`。
    func overrideValue(for mid: Int) -> Bool? {
        guard mid > 0 else { return nil }
        return slot(for: mid).overrideValue
    }

    /// 当前会话内已知的关注状态（本地覆盖优先，其次为任意页面已加载的服务端快照）。
    func knownValue(for mid: Int) -> Bool? {
        guard mid > 0 else { return nil }
        let current = slot(for: mid)
        return current.overrideValue ?? current.serverValue
    }

    /// 结合当前页面持有的服务端值解析最终展示状态：
    /// 本地覆盖 > 当前页服务端快照 > 同会话其它页面已缓存的服务端快照。
    func resolvedIsFollowing(mid: Int, serverValue: Bool?) -> Bool? {
        guard mid > 0 else { return serverValue }
        let current = slot(for: mid)
        return current.overrideValue ?? serverValue ?? current.serverValue
    }

    /// 记录服务端返回的关注快照；旧登录会话的迟到响应直接丢弃。
    func recordServerValue(mid: Int, isFollowing: Bool, sessionID: UUID? = nil) {
        guard mid > 0 else { return }
        if let sessionID, sessionID != self.sessionID { return }
        slot(for: mid).serverValue = isFollowing
    }

    /// 写入或回滚本地关注覆盖值；旧登录会话的迟到写入直接丢弃。
    func setOverride(mid: Int, isFollowing: Bool?, sessionID: UUID? = nil) {
        guard mid > 0 else { return }
        if let sessionID, sessionID != self.sessionID { return }
        if isFollowing == nil, let existing = slots[mid] {
            existing.overrideValue = nil
        } else if let isFollowing {
            slot(for: mid).overrideValue = isFollowing
        }
    }
}
