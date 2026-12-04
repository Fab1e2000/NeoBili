import NeoBiliDomain
import Foundation

extension LiveService {
    public static func live(client: APIClient, identity: DeviceIdentity, session: URLSession) -> Self {
        let api = LiveAPI(client: client, identity: identity)
        return Self(
            recommendedOperation: api.recommended,
            followedOperation: api.followed,
            followedUsersOperation: api.followedUsers,
            roomInfoOperation: api.roomInfo,
            danmuInfoOperation: api.danmuInfo,
            superChatListOperation: { roomID in
                try await LiveAPI.superChatList(roomID: roomID, session: session)
            },
            playbackOperation: api.playback
        )
    }
}
