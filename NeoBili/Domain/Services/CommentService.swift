import Foundation

public struct CommentService: Sendable {
    public typealias ShootDanmakuOp = @Sendable (Int, String, String, TimeInterval, Int) async throws -> Int?
    public typealias CommentsOp = @Sendable (Int, Int, Int, CommentSort) async throws -> CommentPage
    public typealias SendCommentOp = @Sendable (Int, Int, String, Int, Int) async throws -> CommentSubmission
    public typealias CommentRepliesOp = @Sendable (Int, Int, Int, Int) async throws -> CommentReplyPage
    public typealias DeleteCommentOp = @Sendable (Int, Int, Int, UUID) async throws -> Void
    public typealias LikeCommentOp = @Sendable (Int, Int, Int, Bool) async throws -> Void

    public var shootDanmakuOperation: ShootDanmakuOp
    public var commentsOperation: CommentsOp
    public var sendCommentOperation: SendCommentOp
    public var commentRepliesOperation: CommentRepliesOp
    public var deleteCommentOperation: DeleteCommentOp
    public var likeCommentOperation: LikeCommentOp

    public func deleteComment(oid: Int, type: Int, rpid: Int, expectedSessionID: UUID) async throws { try await deleteCommentOperation(oid, type, rpid, expectedSessionID) }
    public func shootDanmaku(cid: Int, bvid: String, message: String, progress: TimeInterval, mode: Int) async throws -> Int? { try await shootDanmakuOperation(cid, bvid, message, progress, mode) }
    public func comments(oid: Int, type: Int, page: Int, sort: CommentSort = .hot) async throws -> CommentPage { try await commentsOperation(oid, type, page, sort) }
    public func sendComment(oid: Int, type: Int, message: String, root: Int, parent: Int) async throws -> CommentSubmission { try await sendCommentOperation(oid, type, message, root, parent) }
    public func commentReplies(oid: Int, type: Int, rootId: Int, page: Int) async throws -> CommentReplyPage { try await commentRepliesOperation(oid, type, rootId, page) }
    public func likeComment(oid: Int, type: Int, rpid: Int, like: Bool) async throws { try await likeCommentOperation(oid, type, rpid, like) }

    public init(
        shootDanmakuOperation: @escaping ShootDanmakuOp = ServiceError.unconfiguredOp("Comment.shootDanmaku"),
        commentsOperation: @escaping CommentsOp = ServiceError.unconfiguredOp("Comment.comments"),
        sendCommentOperation: @escaping SendCommentOp = ServiceError.unconfiguredOp("Comment.sendComment"),
        commentRepliesOperation: @escaping CommentRepliesOp = ServiceError.unconfiguredOp("Comment.commentReplies"),
        deleteCommentOperation: @escaping DeleteCommentOp = ServiceError.unconfiguredOp("Comment.deleteComment"),
        likeCommentOperation: @escaping LikeCommentOp = ServiceError.unconfiguredOp("Comment.likeComment")
    ) {
        self.shootDanmakuOperation = shootDanmakuOperation; self.commentsOperation = commentsOperation
        self.sendCommentOperation = sendCommentOperation; self.commentRepliesOperation = commentRepliesOperation
        self.deleteCommentOperation = deleteCommentOperation; self.likeCommentOperation = likeCommentOperation
    }
}
