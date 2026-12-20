import Foundation

public struct LibraryService: Sendable {
    public typealias HistoryPageOp = @Sendable (Int, Int) async throws -> HistoryCursorPage
    public typealias ReportWatchProgressOp = @Sendable (String, Int, Double, UUID) async throws -> Void
    public typealias DeleteHistoryOp = @Sendable (String, UUID?) async throws -> Void
    public typealias ReportAppWatchOp = @Sendable (String, Int, Int, PlaybackWatchReport, UUID) async throws -> Int?
    public typealias FavoriteFoldersOp = @Sendable (Int, Int?) async throws -> [FavFolder]
    public typealias FavoriteVideosOp = @Sendable (Int, Int) async throws -> FavResourceList
    public typealias RemoveFavoriteOp = @Sendable (Int, Int, UUID?) async throws -> Void
    public typealias UnfavoriteEverywhereOp = @Sendable (Int) async throws -> Void
    public typealias DeleteFavoriteFoldersOp = @Sendable ([Int], UUID?) async throws -> Void
    public typealias AddFavoriteFolderOp = @Sendable (String, String, Bool, UUID?) async throws -> FavFolder
    public typealias EditFavoriteFolderOp = @Sendable (Int, String, String, Bool, String, UUID?) async throws -> FavFolder
    public typealias AddWatchLaterOp = @Sendable (Int?, String?) async throws -> Void
    public typealias WatchLaterPageOp = @Sendable (String, String, UUID) async throws -> WatchLaterListPage
    public typealias RemoveWatchLaterOp = @Sendable (Int, UUID?) async throws -> Void

    public var historyPageOperation: HistoryPageOp
    public var reportWatchProgressOperation: ReportWatchProgressOp
    public var deleteHistoryOperation: DeleteHistoryOp
    public var reportAppWatchOperation: ReportAppWatchOp
    public var favoriteFoldersOperation: FavoriteFoldersOp
    public var favoriteVideosOperation: FavoriteVideosOp
    public var removeFavoriteOperation: RemoveFavoriteOp
    public var unfavoriteEverywhereOperation: UnfavoriteEverywhereOp
    public var deleteFavoriteFoldersOperation: DeleteFavoriteFoldersOp
    public var addFavoriteFolderOperation: AddFavoriteFolderOp
    public var editFavoriteFolderOperation: EditFavoriteFolderOp
    public var addWatchLaterOperation: AddWatchLaterOp
    public var watchLaterPageOperation: WatchLaterPageOp
    public var removeWatchLaterOperation: RemoveWatchLaterOp

    public func historyPage(max: Int, viewAt: Int) async throws -> HistoryCursorPage { try await historyPageOperation(max, viewAt) }
    public func reportWatchProgress(bvid: String, cid: Int, playedTime: Double, expectedSessionID: UUID) async throws { try await reportWatchProgressOperation(bvid, cid, playedTime, expectedSessionID) }
    public func deleteHistory(kid: String, expectedSessionID: UUID? = nil) async throws { try await deleteHistoryOperation(kid, expectedSessionID) }
    public func reportAppWatch(bvid: String, aid: Int, cid: Int, report: PlaybackWatchReport, expectedSessionID: UUID) async throws -> Int? { try await reportAppWatchOperation(bvid, aid, cid, report, expectedSessionID) }
    public func favoriteFolders(ownerMid: Int, videoAid: Int? = nil) async throws -> [FavFolder] { try await favoriteFoldersOperation(ownerMid, videoAid) }
    public func favoriteVideos(folderID: Int, page: Int) async throws -> FavResourceList { try await favoriteVideosOperation(folderID, page) }
    public func removeFavorite(folderID: Int, aid: Int, expectedSessionID: UUID? = nil) async throws { try await removeFavoriteOperation(folderID, aid, expectedSessionID) }
    public func unfavoriteEverywhere(aid: Int) async throws { try await unfavoriteEverywhereOperation(aid) }
    public func deleteFavoriteFolders(folderIDs: [Int], expectedSessionID: UUID? = nil) async throws { try await deleteFavoriteFoldersOperation(folderIDs, expectedSessionID) }
    public func addFavoriteFolder(title: String, intro: String, isPublic: Bool, expectedSessionID: UUID? = nil) async throws -> FavFolder { try await addFavoriteFolderOperation(title, intro, isPublic, expectedSessionID) }
    public func editFavoriteFolder(folderID: Int, title: String, intro: String, isPublic: Bool, cover: String = "", expectedSessionID: UUID? = nil) async throws -> FavFolder { try await editFavoriteFolderOperation(folderID, title, intro, isPublic, cover, expectedSessionID) }
    public func addWatchLater(aid: Int?, bvid: String?) async throws { try await addWatchLaterOperation(aid, bvid) }
    public func watchLaterPage(startKey: String, splitKey: String, expectedSessionID: UUID) async throws -> WatchLaterListPage { try await watchLaterPageOperation(startKey, splitKey, expectedSessionID) }
    public func removeWatchLater(aid: Int, expectedSessionID: UUID? = nil) async throws { try await removeWatchLaterOperation(aid, expectedSessionID) }

    public init(
        historyPageOperation: @escaping HistoryPageOp = ServiceError.unconfiguredOp("Library.historyPage"),
        reportWatchProgressOperation: @escaping ReportWatchProgressOp = ServiceError.unconfiguredOp("Library.reportWatchProgress"),
        deleteHistoryOperation: @escaping DeleteHistoryOp = ServiceError.unconfiguredOp("Library.deleteHistory"),
        reportAppWatchOperation: @escaping ReportAppWatchOp = ServiceError.unconfiguredOp("Library.reportAppWatch"),
        favoriteFoldersOperation: @escaping FavoriteFoldersOp = ServiceError.unconfiguredOp("Library.favoriteFolders"),
        favoriteVideosOperation: @escaping FavoriteVideosOp = ServiceError.unconfiguredOp("Library.favoriteVideos"),
        removeFavoriteOperation: @escaping RemoveFavoriteOp = ServiceError.unconfiguredOp("Library.removeFavorite"),
        unfavoriteEverywhereOperation: @escaping UnfavoriteEverywhereOp = ServiceError.unconfiguredOp("Library.unfavoriteEverywhere"),
        deleteFavoriteFoldersOperation: @escaping DeleteFavoriteFoldersOp = ServiceError.unconfiguredOp("Library.deleteFavoriteFolders"),
        addFavoriteFolderOperation: @escaping AddFavoriteFolderOp = ServiceError.unconfiguredOp("Library.addFavoriteFolder"),
        editFavoriteFolderOperation: @escaping EditFavoriteFolderOp = ServiceError.unconfiguredOp("Library.editFavoriteFolder"),
        addWatchLaterOperation: @escaping AddWatchLaterOp = ServiceError.unconfiguredOp("Library.addWatchLater"),
        watchLaterPageOperation: @escaping WatchLaterPageOp = ServiceError.unconfiguredOp("Library.watchLaterPage"),
        removeWatchLaterOperation: @escaping RemoveWatchLaterOp = ServiceError.unconfiguredOp("Library.removeWatchLater")
    ) {
        self.historyPageOperation = historyPageOperation; self.reportWatchProgressOperation = reportWatchProgressOperation
        self.deleteHistoryOperation = deleteHistoryOperation; self.reportAppWatchOperation = reportAppWatchOperation
        self.favoriteFoldersOperation = favoriteFoldersOperation; self.favoriteVideosOperation = favoriteVideosOperation
        self.removeFavoriteOperation = removeFavoriteOperation; self.unfavoriteEverywhereOperation = unfavoriteEverywhereOperation
        self.deleteFavoriteFoldersOperation = deleteFavoriteFoldersOperation; self.addFavoriteFolderOperation = addFavoriteFolderOperation
        self.editFavoriteFolderOperation = editFavoriteFolderOperation; self.addWatchLaterOperation = addWatchLaterOperation
        self.watchLaterPageOperation = watchLaterPageOperation; self.removeWatchLaterOperation = removeWatchLaterOperation
    }
}
