import UIKit

/// One vertical section with exact heights. Content queries visit only the items
/// intersecting the viewport and never ask a cell to measure itself.
final class CommentCollectionLayout: UICollectionViewLayout {
    private struct Metrics {
        let width: CGFloat
        let offsets: [CGFloat]
        var count: Int { offsets.count - 1 }
        var height: CGFloat { offsets.last ?? 0 }

        @MainActor
        func attributes(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
            let index = indexPath.item
            guard indexPath.section == 0, index >= 0, index < count else { return nil }
            let attributes = UICollectionViewLayoutAttributes(forCellWith: indexPath)
            attributes.frame = CGRect(x: 0, y: offsets[index], width: width, height: offsets[index + 1] - offsets[index])
            return attributes
        }
    }

    var shrinksDeletedItems = false
    private var deleted: Set<IndexPath> = []
    private var active = Metrics(width: 0, offsets: [0])
    private var staged: Metrics?
    private var beforeUpdate: Metrics?

    var contentHeight: CGFloat { staged?.height ?? active.height }

    private var itemCount: Int {
        guard let collectionView, collectionView.numberOfSections > 0 else { return 0 }
        return collectionView.numberOfItems(inSection: 0)
    }

    func stageHeights(_ heights: [CGFloat], width: CGFloat, reservation: CGFloat) {
        var offsets = [reservation]
        offsets.reserveCapacity(heights.count + 1)
        for height in heights { offsets.append(offsets[offsets.count - 1] + height) }
        staged = Metrics(width: width, offsets: offsets)
    }

    override func prepare() {
        super.prepare()
        // Diffable updates can query old attributes before installing the new
        // item count. Keep that geometry active until UIKit consumes the update.
        guard let staged, staged.count == itemCount else { return }
        if shrinksDeletedItems, beforeUpdate == nil { beforeUpdate = active }
        active = staged
        self.staged = nil
    }

    override var collectionViewContentSize: CGSize {
        CGSize(width: active.width, height: active.offsets[min(itemCount, active.count)])
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard indexPath.section == 0, indexPath.item >= 0, indexPath.item < itemCount else { return nil }
        return active.attributes(at: indexPath)
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        let offsets = active.offsets
        let count = min(itemCount, active.count)
        var start = 0
        var end = count
        while start < end {
            let middle = (start + end) / 2
            if offsets[middle + 1] <= rect.minY { start = middle + 1 }
            else { end = middle }
        }
        var result: [UICollectionViewLayoutAttributes] = []
        for index in start..<count {
            guard offsets[index] < rect.maxY else { break }
            guard offsets[index + 1] > offsets[index] else { continue }
            if let attributes = active.attributes(at: IndexPath(item: index, section: 0)) { result.append(attributes) }
        }
        return result
    }

    override func prepare(forCollectionViewUpdates updateItems: [UICollectionViewUpdateItem]) {
        super.prepare(forCollectionViewUpdates: updateItems)
        deleted = Set(updateItems.filter { $0.updateAction == .delete }.compactMap(\.indexPathBeforeUpdate))
    }

    override func finalizeCollectionViewUpdates() {
        super.finalizeCollectionViewUpdates()
        deleted.removeAll()
        beforeUpdate = nil
    }

    override func finalLayoutAttributesForDisappearingItem(at itemIndexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        let attributes = super.finalLayoutAttributesForDisappearingItem(at: itemIndexPath)
        guard shrinksDeletedItems, deleted.contains(itemIndexPath),
              let shrinking = beforeUpdate?.attributes(at: itemIndexPath)
                ?? attributes?.copy() as? UICollectionViewLayoutAttributes else { return attributes }
        shrinking.alpha = 0
        shrinking.transform = CGAffineTransform(scaleX: RemovalFill.scale, y: RemovalFill.scale)
        return shrinking
    }
}

final class CommentCollectionScrollView: UICollectionView {
    var onWidthChange: ((CGFloat) -> Void)?
    private var reportedWidth: CGFloat = 0

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        guard width > 0, width != reportedWidth else { return }
        reportedWidth = width
        onWidthChange?(width)
    }
}
