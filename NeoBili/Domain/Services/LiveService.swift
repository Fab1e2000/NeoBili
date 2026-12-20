import Foundation

public struct LiveService: Sendable {
    public typealias RoomPageOp = @Sendable (Int) async throws -> LiveRoomPage
    public typealias FollowedUsersOp = @Sendable () async throws -> LiveRoomPage
    public typealias RoomInfoOp = @Sendable (Int) async throws -> LiveRoom
    public typealias DanmuInfoOp = @Sendable (Int) async throws -> LiveDanmuInfoPayload
    public typealias SuperChatListOp = @Sendable (Int) async throws -> [[String: Any]]
    public typealias PlaybackOp = @Sendable (Int, Int) async throws -> LivePlayback

    public var recommendedOperation: RoomPageOp
    public var followedOperation: RoomPageOp
    public var followedUsersOperation: FollowedUsersOp
    public var roomInfoOperation: RoomInfoOp
    public var danmuInfoOperation: DanmuInfoOp
    public var superChatListOperation: SuperChatListOp
    public var playbackOperation: PlaybackOp

    public func recommended(page: Int = 1) async throws -> LiveRoomPage { try await recommendedOperation(page) }
    public func followed(page: Int = 1) async throws -> LiveRoomPage { try await followedOperation(page) }
    public func followedUsers() async throws -> LiveRoomPage { try await followedUsersOperation() }
    public func roomInfo(roomID: Int) async throws -> LiveRoom { try await roomInfoOperation(roomID) }
    public func danmuInfo(roomID: Int) async throws -> LiveDanmuInfoPayload { try await danmuInfoOperation(roomID) }
    public func superChatList(roomID: Int) async throws -> [[String: Any]] { try await superChatListOperation(roomID) }
    public func playback(roomID: Int, quality: Int = 10000) async throws -> LivePlayback { try await playbackOperation(roomID, quality) }

    public init(
        recommendedOperation: @escaping RoomPageOp = ServiceError.unconfiguredOp("Live.recommended"),
        followedOperation: @escaping RoomPageOp = ServiceError.unconfiguredOp("Live.followed"),
        followedUsersOperation: @escaping FollowedUsersOp = ServiceError.unconfiguredOp("Live.followedUsers"),
        roomInfoOperation: @escaping RoomInfoOp = ServiceError.unconfiguredOp("Live.roomInfo"),
        danmuInfoOperation: @escaping DanmuInfoOp = ServiceError.unconfiguredOp("Live.danmuInfo"),
        superChatListOperation: @escaping SuperChatListOp = ServiceError.unconfiguredOp("Live.superChatList"),
        playbackOperation: @escaping PlaybackOp = ServiceError.unconfiguredOp("Live.playback")
    ) {
        self.recommendedOperation = recommendedOperation; self.followedOperation = followedOperation
        self.followedUsersOperation = followedUsersOperation; self.roomInfoOperation = roomInfoOperation
        self.danmuInfoOperation = danmuInfoOperation; self.superChatListOperation = superChatListOperation
        self.playbackOperation = playbackOperation
    }
}
