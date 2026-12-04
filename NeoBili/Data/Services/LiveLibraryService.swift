import NeoBiliDomain
import Foundation

extension LibraryService {
    public static func live(client: APIClient, identity: DeviceIdentity) -> Self {
        let api = BiliAPI(client: client, identity: identity)
        return Self(
            historyPageOperation: api.historyPage,
            reportWatchProgressOperation: api.reportWatchProgress,
            deleteHistoryOperation: api.deleteHistory,
            reportAppWatchOperation: api.reportAppWatch,
            favoriteFoldersOperation: api.favoriteFolders,
            favoriteVideosOperation: api.favoriteVideos,
            removeFavoriteOperation: api.removeFavorite,
            unfavoriteEverywhereOperation: api.unfavoriteEverywhere,
            deleteFavoriteFoldersOperation: api.deleteFavoriteFolders,
            addFavoriteFolderOperation: api.addFavoriteFolder,
            editFavoriteFolderOperation: api.editFavoriteFolder,
            addWatchLaterOperation: api.addWatchLater,
            watchLaterPageOperation: api.watchLaterPage,
            removeWatchLaterOperation: api.removeWatchLater
        )
    }
}
