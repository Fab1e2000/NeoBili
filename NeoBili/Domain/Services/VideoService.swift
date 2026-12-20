import Foundation

public struct VideoService: Sendable {
    public typealias StoryboardOp = @Sendable (String, Int) async throws -> VideoStoryboard
    public typealias ChaptersOp = @Sendable (String, Int, UUID) async throws -> [VideoChapter]
    public typealias PlayURLOp = @Sendable (String, Int, Int) async throws -> PlayURLData
    public typealias VideoDetailOp = @Sendable (String) async throws -> VideoDetail
    public typealias AppRelatedPageOp = @Sendable (String, Int, PlaybackEntry, String, UUID, Data?) async throws -> AppRelatedPage
    public typealias VideoTagsOp = @Sendable (Int) async throws -> [VideoTag]
    public typealias VideoRelationOp = @Sendable (Int, String) async throws -> VideoRelation
    public typealias MemberCardOp = @Sendable (Int) async throws -> MemberCard
    public typealias LikeVideoOp = @Sendable (Int, Bool) async throws -> Void
    public typealias LikeVideoWithContextOp = @Sendable (Int, Bool, PlaybackEntry, UUID?) async throws -> Void
    public typealias DislikeVideoOp = @Sendable (Int, Bool, PlaybackEntry?, UUID?) async throws -> Void
    public typealias TripleActionOp = @Sendable (Int, PlaybackEntry, UUID?) async throws -> TripleResult
    public typealias AddCoinOp = @Sendable (Int, Int, Bool, PlaybackEntry, UUID?) async throws -> Void
    public typealias UpdateFavoritesOp = @Sendable (Int, [Int], [Int], UUID?) async throws -> Void
    public typealias BlockUserOp = @Sendable (Int) async throws -> Void
    public typealias ModifyRelationOp = @Sendable (Int, Bool) async throws -> Void

    public var storyboardOperation: StoryboardOp
    public var chaptersOperation: ChaptersOp
    public var playURLOperation: PlayURLOp
    public var castPlayURLOperation: PlayURLOp
    public var videoDetailOperation: VideoDetailOp
    public var appRelatedPageOperation: AppRelatedPageOp
    public var videoTagsOperation: VideoTagsOp
    public var videoRelationOperation: VideoRelationOp
    public var memberCardOperation: MemberCardOp
    public var likeVideoOperation: LikeVideoOp
    public var likeVideoWithContextOperation: LikeVideoWithContextOp
    public var dislikeVideoOperation: DislikeVideoOp
    public var tripleActionOperation: TripleActionOp
    public var addCoinOperation: AddCoinOp
    public var updateFavoritesOperation: UpdateFavoritesOp
    public var blockUserOperation: BlockUserOp
    public var modifyRelationOperation: ModifyRelationOp

    public func storyboard(bvid: String, cid: Int) async throws -> VideoStoryboard { try await storyboardOperation(bvid, cid) }
    public func chapters(bvid: String, cid: Int, expectedSessionID: UUID) async throws -> [VideoChapter] { try await chaptersOperation(bvid, cid, expectedSessionID) }
    public func playURL(bvid: String, cid: Int, quality: Int = 127) async throws -> PlayURLData { try await playURLOperation(bvid, cid, quality) }
    public func castPlayURL(bvid: String, cid: Int, quality: Int = 80) async throws -> PlayURLData { try await castPlayURLOperation(bvid, cid, quality) }
    public func videoDetail(bvid: String) async throws -> VideoDetail { try await videoDetailOperation(bvid) }
    public func appRelatedPage(bvid: String, aid: Int = 0, entry: PlaybackEntry = .other, playbackSession: String, expectedSessionID: UUID, pagination: Data? = nil) async throws -> AppRelatedPage {
        try await appRelatedPageOperation(bvid, aid, entry, playbackSession, expectedSessionID, pagination)
    }
    public func videoTags(aid: Int) async throws -> [VideoTag] { try await videoTagsOperation(aid) }
    public func videoRelation(aid: Int, bvid: String) async throws -> VideoRelation { try await videoRelationOperation(aid, bvid) }
    public func memberCard(mid: Int) async throws -> MemberCard { try await memberCardOperation(mid) }
    public func likeVideo(aid: Int, like: Bool) async throws { try await likeVideoOperation(aid, like) }
    public func likeVideo(aid: Int, like: Bool, entry: PlaybackEntry, expectedSessionID: UUID? = nil) async throws { try await likeVideoWithContextOperation(aid, like, entry, expectedSessionID) }
    public func dislikeVideo(aid: Int, dislike: Bool, entry: PlaybackEntry? = nil, expectedSessionID: UUID? = nil) async throws { try await dislikeVideoOperation(aid, dislike, entry, expectedSessionID) }
    public func tripleAction(aid: Int, entry: PlaybackEntry = .other, expectedSessionID: UUID? = nil) async throws -> TripleResult { try await tripleActionOperation(aid, entry, expectedSessionID) }
    public func addCoin(aid: Int, multiply: Int, selectLike: Bool = false, entry: PlaybackEntry = .other, expectedSessionID: UUID? = nil) async throws { try await addCoinOperation(aid, multiply, selectLike, entry, expectedSessionID) }
    public func updateFavorites(aid: Int, addFolderIDs: [Int], removeFolderIDs: [Int], expectedSessionID: UUID? = nil) async throws { try await updateFavoritesOperation(aid, addFolderIDs, removeFolderIDs, expectedSessionID) }
    public func blockUser(mid: Int) async throws { try await blockUserOperation(mid) }
    public func modifyRelation(mid: Int, follow: Bool) async throws { try await modifyRelationOperation(mid, follow) }

    public init(
        storyboardOperation: @escaping StoryboardOp = ServiceError.unconfiguredOp("Video.storyboard"),
        chaptersOperation: @escaping ChaptersOp = ServiceError.unconfiguredOp("Video.chapters"),
        playURLOperation: @escaping PlayURLOp = ServiceError.unconfiguredOp("Video.playURL"),
        castPlayURLOperation: @escaping PlayURLOp = ServiceError.unconfiguredOp("Video.castPlayURL"),
        videoDetailOperation: @escaping VideoDetailOp = ServiceError.unconfiguredOp("Video.videoDetail"),
        appRelatedPageOperation: @escaping AppRelatedPageOp = ServiceError.unconfiguredOp("Video.appRelatedPage"),
        videoTagsOperation: @escaping VideoTagsOp = ServiceError.unconfiguredOp("Video.videoTags"),
        videoRelationOperation: @escaping VideoRelationOp = ServiceError.unconfiguredOp("Video.videoRelation"),
        memberCardOperation: @escaping MemberCardOp = ServiceError.unconfiguredOp("Video.memberCard"),
        likeVideoOperation: @escaping LikeVideoOp = ServiceError.unconfiguredOp("Video.likeVideo"),
        likeVideoWithContextOperation: @escaping LikeVideoWithContextOp = ServiceError.unconfiguredOp("Video.likeVideo"),
        dislikeVideoOperation: @escaping DislikeVideoOp = ServiceError.unconfiguredOp("Video.dislikeVideo"),
        tripleActionOperation: @escaping TripleActionOp = ServiceError.unconfiguredOp("Video.tripleAction"),
        addCoinOperation: @escaping AddCoinOp = ServiceError.unconfiguredOp("Video.addCoin"),
        updateFavoritesOperation: @escaping UpdateFavoritesOp = ServiceError.unconfiguredOp("Video.updateFavorites"),
        blockUserOperation: @escaping BlockUserOp = ServiceError.unconfiguredOp("Video.blockUser"),
        modifyRelationOperation: @escaping ModifyRelationOp = ServiceError.unconfiguredOp("Video.modifyRelation")
    ) {
        self.storyboardOperation = storyboardOperation; self.chaptersOperation = chaptersOperation
        self.playURLOperation = playURLOperation; self.castPlayURLOperation = castPlayURLOperation
        self.videoDetailOperation = videoDetailOperation; self.appRelatedPageOperation = appRelatedPageOperation
        self.videoTagsOperation = videoTagsOperation; self.videoRelationOperation = videoRelationOperation
        self.memberCardOperation = memberCardOperation; self.likeVideoOperation = likeVideoOperation
        self.likeVideoWithContextOperation = likeVideoWithContextOperation; self.dislikeVideoOperation = dislikeVideoOperation
        self.tripleActionOperation = tripleActionOperation; self.addCoinOperation = addCoinOperation
        self.updateFavoritesOperation = updateFavoritesOperation; self.blockUserOperation = blockUserOperation
        self.modifyRelationOperation = modifyRelationOperation
    }
}
