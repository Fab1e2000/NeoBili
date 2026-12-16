import NeoBiliDomain

typealias FavoriteFolderListModel = LibraryListState<FavMedia, Int>

extension FavoriteFolderListModel {
    func loadIfNeeded(services: ApplicationServices, folder: FavFolder) async {
        guard items.isEmpty, !isLoading else { return }
        await reload(services: services, folder: folder)
    }

    func stageReload(services: ApplicationServices, feedback: ActionFeedback, folder: FavFolder) async -> Bool {
        await loadFirstPage(staged: true, fetch: { try await fetchPage($0, services: services, folder: folder) },
                            onFailure: feedback.show)
    }

    func reload(services: ApplicationServices, folder: FavFolder) async {
        await loadFirstPage(staged: false) { try await fetchPage($0, services: services, folder: folder) }
    }

    func loadMoreIfNeeded(services: ApplicationServices, folder: FavFolder, refreshing: Bool) async {
        guard !isSelecting, errorMessage == nil else { return }
        await loadNextPage(services: services, folder: folder, refreshing: refreshing)
    }

    func loadNextPage(services: ApplicationServices, folder: FavFolder, refreshing: Bool) async {
        guard !refreshing else { return }
        await loadNextPage { try await fetchPage($0, services: services, folder: folder) }
    }

    private func fetchPage(_ page: Int, services: ApplicationServices, folder: FavFolder) async throws -> Page {
        let payload = try await services.library.favoriteVideos(folderID: folder.id, page: page)
        let rawItems = payload.medias ?? []
        return .init(items: rawItems.filter(\.isVideo), nextCursor: page + 1,
                     hasMore: LibraryPageRules.hasMoreFavorites(rawCount: rawItems.count))
    }

    @discardableResult
    func removeSelected(services: ApplicationServices, account: AccountStore, feedback: ActionFeedback, folder: FavFolder, refreshing: Bool) async -> Int {
        guard !refreshing else { return 0 }
        let owner = account.sessionID
        let identitySession = services.session.currentID()
        let beforeCount = items.count
        if let error = await removeBatch(ids: selectedIDs, isCurrent: { account.sessionID == owner },
            confirm: { await feedback.confirmRemoval(String(localized: "已移出收藏夹")) },
            write: { try await services.library.removeFavorite(folderID: folder.id, aid: $0.id, expectedSessionID: identitySession) }) {
            feedback.show(error)
        }
        return account.sessionID == owner ? max(0, beforeCount - items.count) : 0
    }

    @discardableResult
    func remove(_ media: FavMedia, services: ApplicationServices, account: AccountStore, feedback: ActionFeedback, folder: FavFolder, refreshing: Bool) async -> Int {
        guard !refreshing else { return 0 }
        let owner = account.sessionID
        let identitySession = services.session.currentID()
        let beforeCount = items.count
        if let error = await remove(media, isCurrent: { account.sessionID == owner },
            confirm: { await feedback.confirmRemoval(String(localized: "已移出收藏夹")) },
            write: { try await services.library.removeFavorite(folderID: folder.id, aid: $0.id, expectedSessionID: identitySession) }) {
            feedback.show(error)
        }
        return account.sessionID == owner ? max(0, beforeCount - items.count) : 0
    }
}
