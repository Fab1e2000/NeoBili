import Foundation
import NeoBiliDomain

typealias HistoryListModel = LibraryListState<HistoryItem, (max: Int, viewAt: Int)>

extension HistoryListModel {
    /// 优先采用本机最新保存的播放进度，其次回退到历史接口进度，供历史列表进度条即时更新。
    func resolvedProgressFraction(for item: HistoryItem, progressStore: PlaybackProgressStore = .shared) -> Double? {
        _ = progressRevision
        let total = Double(item.duration ?? 0)
        guard total > 0 else { return nil }
        if let bvid = item.history.bvid, !bvid.isEmpty {
            let local: TimeInterval
            if let cid = item.history.cid, cid > 0 {
                local = progressStore.resumePosition(bvid: bvid, cid: cid, duration: total)
            } else {
                local = progressStore.latestProgress(bvid: bvid)?.position ?? 0
            }
            if local > 0 {
                return min(max(local / total, 0), 1)
            }
        }
        if let server = item.progress {
            if server < 0 { return 1 }
            if server > 0 { return min(max(Double(server) / total, 0), 1) }
        }
        return nil
    }
    func loadIfNeeded(services: ApplicationServices) async {
        guard items.isEmpty, !isLoading else { return }
        await reload(services: services)
    }

    func stageReload(services: ApplicationServices, feedback: ActionFeedback) async -> Bool {
        await loadFirstPage(staged: true, fetch: { try await fetchPage($0, services: services) }, onFailure: feedback.show)
    }

    func reload(services: ApplicationServices) async {
        await loadFirstPage(staged: false) { try await fetchPage($0, services: services) }
    }

    func loadMoreIfNeeded(services: ApplicationServices, refreshing: Bool) async {
        guard !isSelecting, errorMessage == nil else { return }
        await loadNextPage(services: services, refreshing: refreshing)
    }

    func loadNextPage(services: ApplicationServices, refreshing: Bool) async {
        guard !refreshing else { return }
        await loadNextPage { try await fetchPage($0, services: services) }
    }

    private func fetchPage(_ cursor: Cursor, services: ApplicationServices) async throws -> Page {
        let payload = try await services.library.historyPage(max: cursor.max, viewAt: cursor.viewAt)
        return .init(
            items: payload.allItems.filter(\.isVideo),
            nextCursor: (payload.cursor?.max ?? 0, payload.cursor?.resolvedViewAt ?? 0),
            hasMore: LibraryPageRules.advancesHistory(max: payload.cursor?.max,
                viewAt: payload.cursor?.resolvedViewAt, fromMax: cursor.max, fromViewAt: cursor.viewAt))
    }

    func removeSelected(services: ApplicationServices, account: AccountStore, feedback: ActionFeedback, refreshing: Bool) async {
        guard !refreshing else { return }
        let owner = account.sessionID
        let identitySession = services.session.currentID()
        if let error = await removeBatch(ids: selectedIDs, isCurrent: { account.sessionID == owner },
            confirm: { await feedback.confirmRemoval(String(localized: "已移除历史记录")) },
            write: { try await services.library.deleteHistory(kid: $0.kidParam, expectedSessionID: identitySession) }) {
            feedback.show(error)
        }
    }

    func delete(_ item: HistoryItem, services: ApplicationServices, account: AccountStore, feedback: ActionFeedback, refreshing: Bool) async {
        guard !refreshing else { return }
        let owner = account.sessionID
        let identitySession = services.session.currentID()
        if let error = await remove(item, isCurrent: { account.sessionID == owner },
            confirm: { await feedback.confirmRemoval(String(localized: "已移除历史记录")) },
            write: { try await services.library.deleteHistory(kid: $0.kidParam, expectedSessionID: identitySession) }) {
            feedback.show(error)
        }
    }
}
