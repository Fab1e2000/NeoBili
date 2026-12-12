import SwiftUI
import Synchronization
import UIKit
import XCTest
@testable import NeoBili
@testable import NeoBiliData
@testable import NeoBiliDomain

@MainActor
final class UserRelationStoreTests: XCTestCase {
    func testVideoDetailPendingRelationStaysNilUntilLoadedAndSyncsAcrossSpaceAndLive() async throws {
        let creatorMid = 8801
        let accountSession = UUID()
        let likeStore = VideoLikeStore()
        let relationStore = UserRelationStore()
        let recordedWrites = Mutex<[(Int, Bool)]>([])

        var services = ApplicationServices(
            session: .init(
                currentID: { accountSession },
                homeAccount: { .init(accountID: 42, hasAppCredential: true) }
            )
        )
        services.video.videoTagsOperation = { _ in [] }
        services.video.memberCardOperation = { _ in
            try JSONDecoder().decode(MemberCard.self, from: Data(#"{"mid":"8801","name":"测试UP","follower":1200}"#.utf8))
        }
        services.video.modifyRelationOperation = { mid, follow in
            recordedWrites.withLock { $0.append((mid, follow)) }
        }
        services.community.spaceProfileOperation = { mid in
            Self.makeSpaceCard(mid: mid, isFollowing: true)
        }

        let detail = Self.makeDetail(bvid: "BV1follow1", aid: 101, ownerMid: creatorMid)
        let detailModel = VideoDetailViewModel(
            bvid: detail.bvid,
            aid: detail.aid,
            likeStore: likeStore,
            relationStore: relationStore,
            services: services,
            cachedDetail: detail,
            fetchDetail: { _ in detail },
            fetchRelation: { _, _ in VideoRelation(attention: true) }
        )

        // 关系接口返回前为 nil（pending），不会把已关注 UP 主误判为 false 闪出“关注”。
        XCTAssertNil(detailModel.displayedFollowState)

        await detailModel.loadExtras()
        XCTAssertEqual(detailModel.displayedFollowState, true)
        XCTAssertEqual(relationStore.knownValue(for: creatorMid), true)

        // 进入空间页与直播间时，名片尚未返回即可直接复用同会话已确认的关注状态。
        let spaceContext = SpaceViewModel.FollowContext(sessionID: accountSession, isLoggedIn: true, accountID: 42)
        let spaceModel = SpaceViewModel(
            mid: creatorMid,
            services: services,
            likeStore: likeStore,
            relationStore: relationStore
        )
        spaceModel.setFollowContext(spaceContext)
        XCTAssertEqual(spaceModel.displayedIsFollowing, true)

        let liveContext = LiveRoomFollowModel.Context(
            mid: creatorMid,
            sessionID: accountSession,
            isLoggedIn: true,
            accountID: 42
        )
        let liveModel = LiveRoomFollowModel(
            relationStore: relationStore,
            cardLoader: { Self.makeSpaceCard(mid: $0, isFollowing: true) },
            relationWriter: { mid, follow in recordedWrites.withLock { $0.append((mid, follow)) } }
        )
        await liveModel.load(liveContext)
        XCTAssertEqual(liveModel.displayedIsFollowing, true)

        // 在空间页取关后，视频详情页与直播间立即同步为未关注。
        let unfollowToast = await spaceModel.setFollow(false, spaceContext)
        XCTAssertEqual(unfollowToast, String(localized: "已取消关注"))
        XCTAssertEqual(spaceModel.displayedIsFollowing, false)
        XCTAssertEqual(detailModel.displayedFollowState, false)
        XCTAssertEqual(liveModel.displayedIsFollowing, false)

        // 在直播间重新关注后，三处同步变为已关注，且后续旧快照不会覆盖本地写入。
        let followToast = await liveModel.setFollow(true, liveContext)
        XCTAssertNotNil(followToast)
        XCTAssertEqual(spaceModel.displayedIsFollowing, true)
        XCTAssertEqual(detailModel.displayedFollowState, true)
        XCTAssertEqual(liveModel.displayedIsFollowing, true)

        let secondDetail = Self.makeDetail(bvid: "BV1follow2", aid: 102, ownerMid: creatorMid)
        let secondVideoModel = VideoDetailViewModel(
            bvid: secondDetail.bvid,
            aid: secondDetail.aid,
            likeStore: likeStore,
            relationStore: relationStore,
            services: services,
            cachedDetail: secondDetail,
            fetchDetail: { _ in secondDetail },
            fetchRelation: { _, _ in VideoRelation(attention: false) }
        )
        await secondVideoModel.loadExtras()
        XCTAssertEqual(secondVideoModel.displayedFollowState, true, "同会话内显式关注应优先于延迟刷新的旧服务端快照")
        let writes = recordedWrites.withLock { $0 }
        XCTAssertEqual(writes.count, 2)
        XCTAssertEqual(writes[0].0, creatorMid)
        XCTAssertEqual(writes[0].1, false)
        XCTAssertEqual(writes[1].1, true)
    }

    func testFailedFollowModificationRollsBackLocalAndSharedRelationStore() async {
        let creatorMid = 9902
        let accountSession = UUID()
        let likeStore = VideoLikeStore()
        let relationStore = UserRelationStore()

        var services = ApplicationServices(
            session: .init(
                currentID: { accountSession },
                homeAccount: { .init(accountID: 42, hasAppCredential: true) }
            )
        )
        services.video.videoTagsOperation = { _ in [] }
        services.video.memberCardOperation = { _ in
            try JSONDecoder().decode(MemberCard.self, from: Data(#"{"mid":"9902","name":"UP"}"#.utf8))
        }
        services.video.modifyRelationOperation = { _, _ in
            throw URLError(.notConnectedToInternet)
        }

        let detail = Self.makeDetail(bvid: "BV1rollback", aid: 201, ownerMid: creatorMid)
        let detailModel = VideoDetailViewModel(
            bvid: detail.bvid,
            aid: detail.aid,
            likeStore: likeStore,
            relationStore: relationStore,
            services: services,
            cachedDetail: detail,
            fetchDetail: { _ in detail },
            fetchRelation: { _, _ in VideoRelation(attention: true) }
        )
        await detailModel.loadExtras()
        XCTAssertEqual(detailModel.displayedFollowState, true)

        await detailModel.setFollow(false, isLoggedIn: true, currentAccountID: 42)
        XCTAssertEqual(detailModel.displayedFollowState, true, "取关请求失败后必须回滚本地与共享状态")
        XCTAssertNil(relationStore.overrideValue(for: creatorMid))
        XCTAssertEqual(relationStore.knownValue(for: creatorMid), true)
        XCTAssertNotNil(detailModel.actionMessage)
    }

    func testOwnAccountRejectsFollowMutationOnVideoSpaceAndLive() async {
        let myMid = 42
        let accountSession = UUID()
        let writeCount = Mutex(0)
        let relationStore = UserRelationStore()

        var services = ApplicationServices(
            session: .init(
                currentID: { accountSession },
                homeAccount: { .init(accountID: myMid, hasAppCredential: true) }
            )
        )
        services.video.modifyRelationOperation = { _, _ in writeCount.withLock { $0 += 1 } }

        let detail = Self.makeDetail(bvid: "BV1self", aid: 301, ownerMid: myMid)
        let detailModel = VideoDetailViewModel(
            bvid: detail.bvid,
            aid: detail.aid,
            likeStore: VideoLikeStore(),
            relationStore: relationStore,
            services: services,
            cachedDetail: detail,
            fetchDetail: { _ in detail },
            fetchRelation: { _, _ in VideoRelation(attention: false) }
        )
        await detailModel.setFollow(true, isLoggedIn: true, currentAccountID: myMid)
        XCTAssertEqual(writeCount.withLock { $0 }, 0)
        XCTAssertEqual(detailModel.actionMessage, String(localized: "不能关注自己"))

        let spaceContext = SpaceViewModel.FollowContext(sessionID: accountSession, isLoggedIn: true, accountID: myMid)
        let spaceModel = SpaceViewModel(mid: myMid, services: services, likeStore: VideoLikeStore(), relationStore: relationStore)
        spaceModel.setFollowContext(spaceContext)
        let spaceMessage = await spaceModel.setFollow(true, spaceContext)
        XCTAssertEqual(spaceMessage, String(localized: "不能关注自己"))
        XCTAssertEqual(writeCount.withLock { $0 }, 0)

        let liveContext = LiveRoomFollowModel.Context(mid: myMid, sessionID: accountSession, isLoggedIn: true, accountID: myMid)
        let liveModel = LiveRoomFollowModel(
            relationStore: relationStore,
            cardLoader: { Self.makeSpaceCard(mid: $0, isFollowing: false) },
            relationWriter: { _, _ in writeCount.withLock { $0 += 1 } }
        )
        let liveMessage = await liveModel.setFollow(true, liveContext)
        XCTAssertEqual(liveMessage, String(localized: "不能关注自己"))
        XCTAssertEqual(writeCount.withLock { $0 }, 0)
    }

    func testAccountLogoutResetsUserRelationStoreAndDropsLateSessionWrites() async throws {
        let suite = "neobili.relation-session.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let likeStore = VideoLikeStore()
        let relationStore = UserRelationStore()
        let profile = try JSONDecoder().decode(
            AccountProfilePayload.self,
            from: Data(#"{"isLogin":true,"mid":42,"uname":"Tester"}"#.utf8)
        )
        let client = AccountSessionClient(
            credentials: { AccountCredentialsSnapshot(hasCredentials: true, accountID: 42) },
            save: { _, _ in },
            clear: {},
            profile: { profile }
        )
        let account = AccountStore(
            client: client,
            defaults: defaults,
            likeStore: likeStore,
            relationStore: relationStore,
            monitorNetwork: false
        )
        await account.restoreSessionIfNeeded()

        let oldRelationSession = relationStore.sessionID
        relationStore.recordServerValue(mid: 777, isFollowing: true, sessionID: oldRelationSession)
        relationStore.setOverride(mid: 778, isFollowing: true, sessionID: oldRelationSession)
        XCTAssertEqual(relationStore.knownValue(for: 777), true)
        XCTAssertEqual(relationStore.knownValue(for: 778), true)

        await account.logout()
        XCTAssertNotEqual(relationStore.sessionID, oldRelationSession)
        XCTAssertNil(relationStore.knownValue(for: 777))
        XCTAssertNil(relationStore.knownValue(for: 778))

        // 旧登录会话迟到的响应和写入不得污染新会话。
        relationStore.recordServerValue(mid: 777, isFollowing: true, sessionID: oldRelationSession)
        relationStore.setOverride(mid: 778, isFollowing: true, sessionID: oldRelationSession)
        XCTAssertNil(relationStore.knownValue(for: 777))
        XCTAssertNil(relationStore.knownValue(for: 778))
    }

    func testFollowCapsuleButtonMaintainsUniformHeightAcrossAllPhases() {
        let phases: [FollowButtonPhase] = [.pending, .retry, .notFollowing, .following]

        for compact in [false, true] {
            let heights = phases.map { phase -> CGFloat in
                let host = UIHostingController(
                    rootView: FollowCapsuleButton(
                        phase: phase,
                        targetName: "测试UP",
                        compact: compact,
                        onFollow: {},
                        onUnfollow: {},
                        onRetry: {}
                    )
                )
                host.loadViewIfNeeded()
                let size = host.sizeThatFits(in: CGSize(width: 320, height: 120))
                return size.height
            }

            guard let minHeight = heights.min(), let maxHeight = heights.max() else {
                XCTFail("未能测量 FollowCapsuleButton 高度")
                return
            }
            XCTAssertGreaterThan(minHeight, compact ? 24 : 30)
            XCTAssertLessThan(maxHeight - minHeight, 0.5, "compact=\(compact) 各阶段胶囊高度必须一致，避免切换时上下跳动: \(heights)")
        }
    }

    nonisolated private static func makeDetail(bvid: String, aid: Int, ownerMid: Int) -> VideoDetail {
        VideoDetail(
            bvid: bvid,
            aid: aid,
            cid: 11,
            title: "测试视频",
            desc: "简介",
            pic: "",
            duration: 60,
            pubdate: 0,
            owner: .init(mid: ownerMid, name: "测试UP", face: ""),
            stat: .init(view: 100, danmaku: 10, like: 20, favorite: 5, coin: 3, share: 1, reply: 2),
            pages: [.init(cid: 11, page: 1, part: "P1", duration: 60)],
            tname: nil,
            copyright: nil,
            ugcSeason: nil
        )
    }

    nonisolated private static func makeSpaceCard(mid: Int, isFollowing: Bool) -> SpaceCard {
        SpaceCard(
            mid: mid,
            name: "测试UP",
            face: "",
            sign: "",
            level: 6,
            isVIP: false,
            banner: nil,
            follower: 1200,
            followingCount: 10,
            likeCount: 5000,
            archiveCount: 30,
            isFollowing: isFollowing
        )
    }
}
