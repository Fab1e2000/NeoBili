import NeoBiliDomain
import Foundation

extension CommentService {
    public static func live(client: APIClient, identity: DeviceIdentity) -> Self {
        let api = BiliAPI(client: client, identity: identity)
        return Self(
            shootDanmakuOperation: api.shootDanmaku,
            commentsOperation: api.comments,
            sendCommentOperation: api.sendComment,
            commentRepliesOperation: api.commentReplies,
            deleteCommentOperation: api.deleteComment,
            likeCommentOperation: api.likeComment
        )
    }
}
