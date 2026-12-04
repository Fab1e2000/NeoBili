import NeoBiliDomain
import Foundation

extension VideoService {
    public static func live(client: APIClient, identity: DeviceIdentity) -> Self {
        let api = BiliAPI(client: client, identity: identity)
        return Self(storyboardOperation: { bvid, cid in
            try await client.get(path: "x/player/videoshot", params: ["bvid": bvid, "cid": String(cid), "index": "1"],
                                 additionalHeaders: ["Referer": "https://www.bilibili.com/video/\(bvid)"])
        },
            chaptersOperation: { bvid, cid, sessionID in
                try await api.playerVideoInfo(bvid: bvid, cid: cid, expectedSessionID: sessionID).chapters
            },
            playURLOperation: api.playURL,
            castPlayURLOperation: api.castPlayURL,
            videoDetailOperation: api.videoDetail,
            appRelatedPageOperation: api.appRelatedPage,
            videoTagsOperation: api.videoTags,
            videoRelationOperation: api.videoRelation,
            memberCardOperation: api.memberCard,
            likeVideoOperation: api.likeVideo,
            likeVideoWithContextOperation: api.likeVideo,
            dislikeVideoOperation: api.dislikeVideo,
            tripleActionOperation: api.tripleAction,
            addCoinOperation: api.addCoin,
            updateFavoritesOperation: api.updateFavorites,
            blockUserOperation: api.blockUser,
            modifyRelationOperation: api.modifyRelation
        )
    }
}
