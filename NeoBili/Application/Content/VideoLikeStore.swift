import Foundation

/// 会话内的点赞差量，动态列表、动态详情和视频详情共享。
@MainActor @Observable
private final class VideoLikeSlot {
    var value: Bool?
}

@MainActor
@Observable
final class VideoLikeStore {
    enum Target: Hashable {
        case video(Int)
        case dynamic(String)
    }

    private(set) var sessionID = UUID()
    /// Per-target observation slots: liking 1 item invalidates only that 1 card instead of every mounted feed row.
    @ObservationIgnored private var slots: [Target: VideoLikeSlot] = [:]
    @ObservationIgnored private var dynamicFeedWrites: Set<Target> = []

    private func slot(for target: Target) -> VideoLikeSlot {
        if let existing = slots[target] { return existing }
        let created = VideoLikeSlot()
        slots[target] = created
        return created
    }

    func resetSession() {
        sessionID = UUID()
        for slot in slots.values { slot.value = nil }
        slots.removeAll()
        dynamicFeedWrites.removeAll()
    }

    func isLiked(aid: Int, serverValue: Bool) -> Bool {
        isLiked(.video(aid), serverValue: serverValue)
    }

    func isLiked(_ target: Target, serverValue: Bool) -> Bool {
        overrideValue(for: target) ?? serverValue
    }

    func overrideValue(for target: Target) -> Bool? {
        slot(for: target).value
    }

    func setOverride(aid: Int, liked: Bool, sessionID: UUID? = nil) {
        setOverride(.video(aid), liked: liked, sessionID: sessionID)
    }

    func setOverride(_ target: Target, liked: Bool?, sessionID: UUID?) {
        if let sessionID, sessionID != self.sessionID { return }
        if liked == nil, let existing = slots[target] {
            existing.value = nil
        } else if let liked {
            slot(for: target).value = liked
        }
    }

    func beginDynamicFeedWrite(_ target: Target) -> Bool {
        dynamicFeedWrites.insert(target).inserted
    }

    func finishDynamicFeedWrite(_ target: Target, sessionID: UUID) {
        guard sessionID == self.sessionID else { return }
        dynamicFeedWrites.remove(target)
    }
}
