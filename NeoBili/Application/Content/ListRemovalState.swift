import Foundation
import Observation

/// 删除跨越动画和网络等待时只保存 ID；快照版本避免旧刷新把已删除条目放回来。
@MainActor
@Observable
final class ListRemovalState<ID: Hashable> {
    private(set) var hiddenIDs: Set<ID> = []
    private(set) var revision = UUID()
    private var pendingIDs: Set<ID> = []
    @ObservationIgnored private var originalOrder: [ID: Int]?

    func begin(_ id: ID) -> Bool {
        guard pendingIDs.insert(id).inserted else { return false }
        revision = UUID()
        return true
    }

    var hasPending: Bool { !pendingIDs.isEmpty }

    func hide(_ id: ID) { hiddenIDs.insert(id) }

    func beginAndHide(_ ids: [ID]) {
        guard !ids.isEmpty else { return }
        pendingIDs.formUnion(ids)
        hiddenIDs.formUnion(ids)
        revision = UUID()
    }

    func finish(_ id: ID) {
        pendingIDs.remove(id)
        hiddenIDs.remove(id)
        if pendingIDs.isEmpty { originalOrder = nil }
        revision = UUID()
    }

    func finish(_ ids: [ID]) {
        guard !ids.isEmpty else { return }
        pendingIDs.subtract(ids)
        hiddenIDs.subtract(ids)
        if pendingIDs.isEmpty { originalOrder = nil }
        revision = UUID()
    }

    @discardableResult
    func remove<Item: Identifiable>(_ id: ID, from items: inout [Item]) -> Int? where Item.ID == ID {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        if originalOrder == nil, pendingIDs.contains(id) {
            originalOrder = Dictionary(items.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: min)
        }
        items.removeAll { $0.id == id }
        return index
    }

    func restore<Item: Identifiable>(_ item: Item, at index: Int, in items: inout [Item]) where Item.ID == ID {
        // Overlapping deletions can record the same visible index. Keep that
        // index when it agrees with the order before the first deletion.
        let originalPosition = originalOrder?[item.id]
        let fallback = min(max(index, 0), items.count)
        var lowerBound = 0
        var upperBound = items.count
        for (offset, current) in items.enumerated() {
            guard current.id != item.id else { return }
            guard let originalPosition, let currentPosition = originalOrder?[current.id] else { continue }
            if currentPosition < originalPosition {
                lowerBound = offset + 1
            } else {
                upperBound = min(upperBound, offset)
            }
        }
        let insertion = lowerBound <= upperBound ? min(max(fallback, lowerBound), upperBound) : fallback
        items.insert(item, at: insertion)
    }
}
