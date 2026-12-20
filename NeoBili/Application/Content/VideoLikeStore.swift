import Foundation

/// 会话内的点赞差量，动态列表、动态详情和视频详情共享。
@MainActor @Observable
private final class VideoLikeSlot {
    var value: Bool?
    @ObservationIgnored var accessOrder: UInt64 = 0
}

@MainActor
@Observable
final class VideoLikeStore {
    enum Target: Hashable {
        case video(Int)
        case dynamic(String)
    }

    static let defaultMaxEmptySlots = 256

    private(set) var sessionID = UUID()
    private let maxEmptySlots: Int
    /// Per-target observation slots: liking 1 item invalidates only that 1 card instead of every mounted feed row.
    @ObservationIgnored private var slots: [Target: VideoLikeSlot] = [:]
    @ObservationIgnored private var dynamicFeedWrites: Set<Target> = []
    @ObservationIgnored private var accessCounter: UInt64 = 0

    var slotCountForTesting: Int { slots.count }

    init(maxEmptySlots: Int = VideoLikeStore.defaultMaxEmptySlots) {
        self.maxEmptySlots = max(16, maxEmptySlots)
    }

    private func slot(for target: Target) -> VideoLikeSlot {
        accessCounter &+= 1
        if let existing = slots[target] {
            existing.accessOrder = accessCounter
            return existing
        }
        pruneEmptySlotsIfNeeded(allowingNewSlot: true)
        let created = VideoLikeSlot()
        created.accessOrder = accessCounter
        slots[target] = created
        return created
    }

    private func pruneEmptySlotsIfNeeded(allowingNewSlot: Bool = false) {
        let limit = allowingNewSlot ? max(1, maxEmptySlots - 1) : maxEmptySlots
        let emptyTargets = slots.compactMap { key, slot -> (Target, UInt64)? in
            guard slot.value == nil, !dynamicFeedWrites.contains(key) else { return nil }
            return (key, slot.accessOrder)
        }
        guard emptyTargets.count > limit else { return }
        let excess = emptyTargets.count - limit
        let evicted = emptyTargets.sorted { $0.1 < $1.1 }.prefix(excess)
        for (target, _) in evicted {
            slots.removeValue(forKey: target)
        }
    }

    func resetSession() {
        sessionID = UUID()
        for slot in slots.values { slot.value = nil }
        slots.removeAll()
        dynamicFeedWrites.removeAll()
        accessCounter = 0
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

    func setOverride(aid: Int, liked: Bool?, sessionID: UUID? = nil) {
        setOverride(.video(aid), liked: liked, sessionID: sessionID)
    }

    func setOverride(_ target: Target, liked: Bool?, sessionID: UUID?) {
        if let sessionID, sessionID != self.sessionID { return }
        if let liked {
            slot(for: target).value = liked
        } else if let existing = slots[target] {
            existing.value = nil
            pruneEmptySlotsIfNeeded()
        }
    }

    func beginDynamicFeedWrite(_ target: Target) -> Bool {
        dynamicFeedWrites.insert(target).inserted
    }

    func finishDynamicFeedWrite(_ target: Target, sessionID: UUID) {
        guard sessionID == self.sessionID else { return }
        dynamicFeedWrites.remove(target)
        pruneEmptySlotsIfNeeded()
    }
}
