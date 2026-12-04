import NeoBiliDomain
import Foundation

extension CommunityService {
    public static func live(client: APIClient, identity: DeviceIdentity) -> Self {
        let api = BiliAPI(client: client, identity: identity)
        return Self(
            dynamicVoteInfoOperation: api.dynamicVoteInfo,
            submitDynamicVoteOperation: api.submitDynamicVote,
            followedUpsOperation: api.followedUps,
            followingsOperation: api.followings,
            followedDynamicsOperation: api.followedDynamics,
            dynamicDetailOperation: api.dynamicDetail,
            spaceDynamicsOperation: api.spaceDynamics,
            likeDynamicOperation: api.likeDynamic,
            spaceCardOperation: api.spaceCard,
            spaceProfileOperation: api.spaceProfile,
            spaceVideosOperation: api.spaceVideos,
            spaceCollectionsOperation: api.spaceCollections,
            spaceSeasonArchivesOperation: api.spaceSeasonArchives,
            spaceSeriesArchivesOperation: api.spaceSeriesArchives
        )
    }
}
