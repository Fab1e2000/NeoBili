import Combine
import Foundation
import Observation

/// Coordinates list updates while each model translates its own page and cursor.
@MainActor @Observable
final class LibraryListState<Item: Identifiable, Cursor> where Item.ID: Sendable {
    typealias Page = PagedFeedState<Item, Cursor>.PageBatch
    private let pages: PagedFeedState<Item, Cursor>
    private let firstCursor: Cursor
    private var loadID = UUID()
    @ObservationIgnored private var progressObserver: AnyCancellable?

    var items: [Item] { pages.items }
    var hasLoaded: Bool { pages.hasLoaded }
    var hasMore: Bool { pages.hasMore }
    private(set) var isLoading = false
    private(set) var isLoadingMore = false
    private(set) var isRemovingBatch = false
    private(set) var removals = ListRemovalState<Item.ID>()
    var errorMessage: String?
    var isSelecting = false
    var selectedIDs: Set<Item.ID> = []
    /// A first-page replacement restarts card entrance animations.
    var entranceGeneration: Int { pages.generation }
    /// Row changes invalidate the view's filtering cache.
    private(set) var contentRevision = 0
    /// Incremented when local playback progress broadcasts an update so History / WatchLater views refresh progress bars.
    private(set) var progressRevision = 0

    init(firstCursor: Cursor, hasMore: Bool = true, notificationCenter: NotificationCenter = .default) {
        self.firstCursor = firstCursor
        pages = PagedFeedState(initialCursor: firstCursor, hasMore: hasMore)
        progressObserver = notificationCenter.publisher(for: .playbackProgressDidChange)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, !self.items.isEmpty else { return }
                    self.progressRevision &+= 1
                    self.contentRevision += 1
                }
            }
    }

    func reset(hasMore: Bool = true) {
        loadID = UUID()
        pages.reset(cursor: firstCursor, hasMore: hasMore)
        selectedIDs = []
        isSelecting = false
        contentRevision += 1
        isLoading = false
        isLoadingMore = false
        isRemovingBatch = false
        removals = ListRemovalState()
        errorMessage = nil
    }

    func discardStagedPage() { pages.discardStagedRefresh() }

    @discardableResult
    func loadFirstPage(
        staged: Bool, isCurrent: () -> Bool = { true }, exitsEmptySelection: Bool = true,
        fetch: @MainActor (Cursor) async throws -> Page, onFailure: ((String) -> Void)? = nil
    ) async -> Bool {
        guard !removals.hasPending else { return false }
        discardStagedPage()
        return await loadPage(from: firstCursor, loadingMore: false, isCurrent: isCurrent, fetch: fetch) { page in
            pages.stagePage(page)
            if !staged { commitStagedPage(exitsEmptySelection: exitsEmptySelection) }
        } onFailure: { message in
            if let onFailure { onFailure(message) }
            else if items.isEmpty { errorMessage = message }
        }
    }

    @discardableResult
    func commitStagedPage(exitsEmptySelection: Bool = true) -> Bool {
        guard pages.commitStagedRefresh() else { return false }
        if !selectedIDs.isEmpty { selectedIDs = selectedIDs.filter(pages.contains) }
        if exitsEmptySelection, selectedIDs.isEmpty { isSelecting = false }
        didPublishPage()
        return true
    }

    func loadNextPage(
        isCurrent: () -> Bool = { true }, prunesSelection: Bool = false,
        fetch: @MainActor (Cursor) async throws -> Page
    ) async {
        guard !removals.hasPending, !pages.hasStagedRefresh, hasMore, !isLoading, !isLoadingMore else { return }
        errorMessage = nil
        await loadPage(from: pages.cursor, loadingMore: !items.isEmpty, isCurrent: isCurrent, fetch: fetch) { page in
            pages.appendPage(page)
            if prunesSelection, !selectedIDs.isEmpty { selectedIDs = selectedIDs.filter(pages.contains) }
            didPublishPage()
        } onFailure: { errorMessage = $0 }
    }

    @discardableResult
    private func loadPage(
        from cursor: Cursor, loadingMore: Bool, isCurrent: () -> Bool,
        fetch: @MainActor (Cursor) async throws -> Page, apply: (Page) -> Void, onFailure: (String) -> Void
    ) async -> Bool {
        let request = UUID()
        // A removal invalidates a page even if its undo or rollback has already finished.
        let revision = removals.revision
        loadID = request
        isLoading = !loadingMore
        isLoadingMore = loadingMore
        defer {
            if loadID == request {
                isLoading = false
                isLoadingMore = false
            }
        }
        do {
            let page = try await fetch(cursor)
            guard loadID == request, removals.revision == revision, isCurrent(), !Task.isCancelled else { return false }
            apply(page)
            return true
        } catch {
            guard loadID == request, removals.revision == revision, isCurrent(), !error.isCancellation else { return false }
            onFailure(error.loadFailureDescription)
            return false
        }
    }

    private func didPublishPage() {
        contentRevision += 1
        errorMessage = nil
    }

    func remove(
        _ item: Item, isCurrent: @MainActor () -> Bool, confirm: @MainActor () async -> Bool,
        write: @MainActor (Item) async throws -> Void
    ) async -> String? {
        let removals = removals
        guard !isRemovingBatch, pages.contains(item.id), removals.begin(item.id) else { return nil }
        discardStagedPage()
        removals.hide(item.id)
        let index = pages.editItems { removals.remove(item.id, from: &$0) }
        contentRevision += 1
        let result = await LibraryBatchRemoval.perform(ids: [item.id],
            isCurrent: { self.removals === removals && isCurrent() }, confirm: confirm, remove: { _ in try await write(item) })
        guard self.removals === removals, isCurrent() else { return nil }
        if result.succeeded.isEmpty, let index {
            pages.editItems { removals.restore(item, at: index, in: &$0) }
            contentRevision += 1
        } else {
            finishRemoval(of: result.succeeded)
        }
        removals.finish(item.id)
        return result.error
    }

    func removeBatch(
        ids: Set<Item.ID>, canRemove: (Item) -> Bool = { _ in true },
        isCurrent: @MainActor () -> Bool, confirm: @MainActor () async -> Bool,
        write: @MainActor (Item) async throws -> Void
    ) async -> String? {
        guard !removals.hasPending, !isLoading, !isLoadingMore else { return nil }
        let snapshot = items
        let targets = snapshot.filter { ids.contains($0.id) && canRemove($0) }
        guard !targets.isEmpty else { return nil }
        let removals = removals
        discardStagedPage()
        isRemovingBatch = true
        let targetIDs = targets.map(\.id)
        removals.beginAndHide(targetIDs)
        pages.editItems { rows in rows.removeAll { removals.hiddenIDs.contains($0.id) } }
        contentRevision += 1
        let byID = Dictionary(uniqueKeysWithValues: targets.map { ($0.id, $0) })
        let result = await LibraryBatchRemoval.perform(ids: targetIDs,
            isCurrent: { self.removals === removals && isCurrent() }, confirm: confirm,
            remove: { id in
                if let item = byID[id] { try await write(item) }
            })
        guard self.removals === removals, isCurrent() else { return nil }
        pages.editItems { rows in rows = snapshot.filter { !result.succeeded.contains($0.id) } }
        finishRemoval(of: result.succeeded)
        removals.finish(targetIDs)
        isRemovingBatch = false
        return result.error
    }

    private func finishRemoval(of ids: Set<Item.ID>) {
        contentRevision += 1
        selectedIDs.subtract(ids)
        if selectedIDs.isEmpty { isSelecting = false }
    }
}
