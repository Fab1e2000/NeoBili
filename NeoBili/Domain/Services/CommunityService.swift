import Foundation

public struct CommunityService: Sendable {
    public typealias DynamicVoteInfoOp = @Sendable (Int) async throws -> DynamicVoteResponse
    public typealias SubmitDynamicVoteOp = @Sendable (Int, [Int], Int, String) async throws -> Void
    public typealias FollowedUpsOp = @Sendable () async throws -> [FollowedUp]
    public typealias FollowingsOp = @Sendable (Int, Int) async throws -> FollowingsPage
    public typealias FollowedDynamicsOp = @Sendable (Int, String?, Int?) async throws -> DynamicFeedPage
    public typealias DynamicDetailOp = @Sendable (String) async throws -> DynamicItem
    public typealias SpaceDynamicsOp = @Sendable (Int, String?) async throws -> DynamicFeedPage
    public typealias LikeDynamicOp = @Sendable (String, Bool) async throws -> Void
    public typealias SpaceCardOp = @Sendable (Int) async throws -> SpaceCard
    public typealias SpaceVideosOp = @Sendable (Int, Int) async throws -> SpaceVideoPage
    public typealias SpaceCollectionsOp = @Sendable (Int, Int) async throws -> SpaceCollectionListPage
    public typealias SpaceCollectionArchivesOp = @Sendable (Int, Int, Int, Bool) async throws -> SpaceCollectionArchivePage

    public var dynamicVoteInfoOperation: DynamicVoteInfoOp
    public var submitDynamicVoteOperation: SubmitDynamicVoteOp
    public var followedUpsOperation: FollowedUpsOp
    public var followingsOperation: FollowingsOp
    public var followedDynamicsOperation: FollowedDynamicsOp
    public var dynamicDetailOperation: DynamicDetailOp
    public var spaceDynamicsOperation: SpaceDynamicsOp
    public var likeDynamicOperation: LikeDynamicOp
    public var spaceCardOperation: SpaceCardOp
    public var spaceProfileOperation: SpaceCardOp
    public var spaceVideosOperation: SpaceVideosOp
    public var spaceCollectionsOperation: SpaceCollectionsOp
    public var spaceSeasonArchivesOperation: SpaceCollectionArchivesOp
    public var spaceSeriesArchivesOperation: SpaceCollectionArchivesOp

    public func dynamicVoteInfo(id: Int) async throws -> DynamicVoteResponse { try await dynamicVoteInfoOperation(id) }
    public func submitDynamicVote(id: Int, options: [Int], voterMID: Int, dynamicID: String) async throws { try await submitDynamicVoteOperation(id, options, voterMID, dynamicID) }
    public func followedUps() async throws -> [FollowedUp] { try await followedUpsOperation() }
    public func followings(mid: Int, page: Int) async throws -> FollowingsPage { try await followingsOperation(mid, page) }
    public func followedDynamics(page: Int, offset: String?, hostMid: Int? = nil) async throws -> DynamicFeedPage { try await followedDynamicsOperation(page, offset, hostMid) }
    public func dynamicDetail(id: String) async throws -> DynamicItem { try await dynamicDetailOperation(id) }
    public func spaceDynamics(hostMid: Int, offset: String?) async throws -> DynamicFeedPage { try await spaceDynamicsOperation(hostMid, offset) }
    public func likeDynamic(id: String, like: Bool) async throws { try await likeDynamicOperation(id, like) }
    public func spaceCard(mid: Int) async throws -> SpaceCard { try await spaceCardOperation(mid) }
    public func spaceProfile(mid: Int) async throws -> SpaceCard { try await spaceProfileOperation(mid) }
    public func spaceVideos(mid: Int, page: Int) async throws -> SpaceVideoPage { try await spaceVideosOperation(mid, page) }
    public func spaceCollections(mid: Int, page: Int) async throws -> SpaceCollectionListPage { try await spaceCollectionsOperation(mid, page) }
    public func spaceSeasonArchives(mid: Int, seasonID: Int, page: Int, sortReverse: Bool) async throws -> SpaceCollectionArchivePage { try await spaceSeasonArchivesOperation(mid, seasonID, page, sortReverse) }
    public func spaceSeriesArchives(mid: Int, seriesID: Int, page: Int, sortReverse: Bool) async throws -> SpaceCollectionArchivePage { try await spaceSeriesArchivesOperation(mid, seriesID, page, sortReverse) }

    public init(
        dynamicVoteInfoOperation: @escaping DynamicVoteInfoOp = ServiceError.unconfiguredOp("Community.dynamicVoteInfo"),
        submitDynamicVoteOperation: @escaping SubmitDynamicVoteOp = ServiceError.unconfiguredOp("Community.submitDynamicVote"),
        followedUpsOperation: @escaping FollowedUpsOp = ServiceError.unconfiguredOp("Community.followedUps"),
        followingsOperation: @escaping FollowingsOp = ServiceError.unconfiguredOp("Community.followings"),
        followedDynamicsOperation: @escaping FollowedDynamicsOp = ServiceError.unconfiguredOp("Community.followedDynamics"),
        dynamicDetailOperation: @escaping DynamicDetailOp = ServiceError.unconfiguredOp("Community.dynamicDetail"),
        spaceDynamicsOperation: @escaping SpaceDynamicsOp = ServiceError.unconfiguredOp("Community.spaceDynamics"),
        likeDynamicOperation: @escaping LikeDynamicOp = ServiceError.unconfiguredOp("Community.likeDynamic"),
        spaceCardOperation: @escaping SpaceCardOp = ServiceError.unconfiguredOp("Community.spaceCard"),
        spaceProfileOperation: @escaping SpaceCardOp = ServiceError.unconfiguredOp("Community.spaceProfile"),
        spaceVideosOperation: @escaping SpaceVideosOp = ServiceError.unconfiguredOp("Community.spaceVideos"),
        spaceCollectionsOperation: @escaping SpaceCollectionsOp = ServiceError.unconfiguredOp("Community.spaceCollections"),
        spaceSeasonArchivesOperation: @escaping SpaceCollectionArchivesOp = ServiceError.unconfiguredOp("Community.spaceSeasonArchives"),
        spaceSeriesArchivesOperation: @escaping SpaceCollectionArchivesOp = ServiceError.unconfiguredOp("Community.spaceSeriesArchives")
    ) {
        self.dynamicVoteInfoOperation = dynamicVoteInfoOperation; self.submitDynamicVoteOperation = submitDynamicVoteOperation
        self.followedUpsOperation = followedUpsOperation; self.followingsOperation = followingsOperation
        self.followedDynamicsOperation = followedDynamicsOperation; self.dynamicDetailOperation = dynamicDetailOperation
        self.spaceDynamicsOperation = spaceDynamicsOperation; self.likeDynamicOperation = likeDynamicOperation
        self.spaceCardOperation = spaceCardOperation; self.spaceProfileOperation = spaceProfileOperation
        self.spaceVideosOperation = spaceVideosOperation; self.spaceCollectionsOperation = spaceCollectionsOperation
        self.spaceSeasonArchivesOperation = spaceSeasonArchivesOperation; self.spaceSeriesArchivesOperation = spaceSeriesArchivesOperation
    }
}
