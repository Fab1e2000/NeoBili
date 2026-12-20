import NeoBiliData
import NeoBiliDomain
import Foundation
import AVFAudio

extension ApplicationServices {
    private static let liveCastBackend = LiveCastBackend(offlineCache: OfflineCacheComposition.repository.service)

    static let live = makeLive(identity: .shared, client: .shared, session: AppNetwork.session,
                              diagnostics: .shared, network: .shared, recommendationSession: .shared,
                              reporter: .shared, clickReporter: .shared,
                              offlineCache: OfflineCacheComposition.repository.service,
                              cast: liveCastBackend.makeService())

    static func makeLive(identity: DeviceIdentity, client: APIClient, session: URLSession,
                         diagnostics: RecommendationDiagnostics, network: AppNetworkMetadata,
                         recommendationSession: AppRecommendationSession, reporter: AppBehaviorReporter,
                         clickReporter: RecommendationClickReporter,
                         offlineCache: OfflineCacheService = OfflineCacheService(),
                         cast: CastService = CastService(),
                         filter: @escaping @Sendable () -> RecommendationFilter = { .current() }) -> Self {
        Self(
            currentAppBuvid: { await identity.appBuvid() },
            exportDiagnostics: { try await diagnostics.export() },
            telemetry: .live(identity: identity, reporter: reporter, clickReporter: clickReporter),
            authentication: .live(session: session, identity: identity),
            session: .live(identity: identity),
            links: .live(session: session),
            search: .live(client: client),
            library: .live(client: client, identity: identity),
            video: .live(client: client, identity: identity),
            account: .live(client: client),
            comment: .live(client: client, identity: identity),
            streaming: .live(client: client, identity: identity, session: session),
            community: .live(client: client, identity: identity),
            recommendation: .live(client: client, identity: identity, session: recommendationSession,
                                  network: network, clickReporter: clickReporter, filter: filter),
            offlineCache: offlineCache,
            cast: cast,
            appUpdate: .live(session: session)
        )
    }
}

extension HomeFeedAccount {
    static func current() async -> Self {
        return await ApplicationServices.live.session.homeAccount()
    }
}

extension ApplicationServices {
    @MainActor static func makeLiveDanmakuStream() -> any LiveDanmakuStreaming { LiveDanmakuConnection(identity: .shared, client: .shared) }
}

extension ApplicationServices {
    @MainActor static func recordExposure(_ event: RecommendationExposureEvent) { LiveExposureReporting.record(event, currentSessionID: live.session.currentID(), reporter: .shared) }
    static func loadDanmaku(cid: Int) async throws -> [DanmakuItem] { try await DanmakuLoader.load(cid: cid, session: AppNetwork.session) }
}

extension ApplicationServices {
    private static let imageDataLoader = BiliImageDataLoader(session: AppNetwork.session)
    static func imageData(_ url: URL) async throws -> Data { try await imageDataLoader.data(for: url) }
}


extension PlaybackDependencies {
    @MainActor static let live = Self(
        services: .live,
        preparation: ApplicationServices.playbackPreparation,
        progress: PlaybackProgressStore(),
        likes: .shared,
        relations: .shared,
        systemMedia: SystemNowPlayingCenter.shared,
        cachedDimension: { PortraitVideoStore.shared.dimension(bvid: $0, cid: $1) },
        offlineProgress: PlaybackProgressStore.offline()
    )
}

extension ApplicationServices {
    static let playbackPreparation = VideoPreparationCache(
            detailLoader: { try await ApplicationServices.live.video.videoDetail(bvid: $0) },
            playbackLoader: { try await ApplicationServices.live.video.playURL(bvid: $0, cid: $1) },
            sessionProvider: { ApplicationServices.live.session.currentID() }
        )
}

// Compatibility entry points resolve to the same production graph.
extension PlaybackProgressStore {
    static var shared: PlaybackProgressStore { PlaybackDependencies.live.progress }
}
extension VideoPreparationCache {
    static var shared: VideoPreparationCache { ApplicationServices.playbackPreparation }
}

extension SystemNowPlayingCenter {
    @MainActor static let shared = SystemNowPlayingCenter(
        output: .system(), notifications: .default,
        interruptionObject: AVAudioSession.sharedInstance(), idleTimer: PlaybackIdleTimer(),
        artworkLoader: { url in
            // Lock-screen artwork needs a bounded bitmap for both cached files and network covers.
            let pixels = ImagePixelSize(points: CGSize(width: 512, height: 512), scale: 1)
            return try await BiliImageLoader.load(url, pixelSize: pixels)
        }
    )
}

extension PlaybackWatchProgressSender {
    static func shared(loginSessionID: UUID, bvid: String, cid: Int,
                       report: @escaping @Sendable (Double) async -> Void) -> PlaybackWatchProgressSender {
        PlaybackDependencies.live.watchProgress.sender(loginSessionID: loginSessionID, bvid: bvid, cid: cid, report: report)
    }
}
extension PlaybackWatchReportSender {
    static func shared(loginSessionID: UUID, bvid: String, cid: Int,
                       report: @escaping @Sendable (PlaybackWatchReport) async -> Void) -> PlaybackWatchReportSender {
        PlaybackDependencies.live.watchReports.sender(loginSessionID: loginSessionID, bvid: bvid, cid: cid, report: report)
    }
    static func shared(loginSessionID: UUID, bvid: String, cid: Int,
                       serverReport: @escaping @Sendable (PlaybackWatchReport) async -> Int?) -> PlaybackWatchReportSender {
        PlaybackDependencies.live.watchReports.sender(loginSessionID: loginSessionID, bvid: bvid, cid: cid, serverReport: serverReport)
    }
}

extension ApplicationStores {
    @MainActor static let live = Self(likes: VideoLikeStore(), relations: UserRelationStore(),
                                      followingRead: FollowingReadStore(), searchHistory: SearchHistory())
}
extension VideoLikeStore {
    static var shared: VideoLikeStore { ApplicationStores.live.likes }
}
extension UserRelationStore {
    static var shared: UserRelationStore { ApplicationStores.live.relations }
}
extension FollowingReadStore {
    static var shared: FollowingReadStore { ApplicationStores.live.followingRead }
}
extension SearchHistory {
    static var shared: SearchHistory { ApplicationStores.live.searchHistory }
}

extension VideoFilterDependencies {
    @MainActor static let live = Self(duration: VideoDurationFilterSettings(), metadata: PortraitVideoStore(metadataLoader: loadMetadata))

    private static func loadMetadata(_ bvid: String) async throws -> PortraitVideoStore.Metadata {
        let detail = try await ApplicationServices.playbackPreparation.detail(for: bvid)
        let dimension = VideoDetailRoute(bvid: bvid).dimension(for: detail.cid, detail: detail)
        return .init(cid: detail.cid, dimension: dimension, durationSeconds: detail.duration)
    }
}
extension VideoDurationFilterSettings {
    static var shared: VideoDurationFilterSettings { VideoFilterDependencies.live.duration }
}
extension PortraitVideoStore {
    static var shared: PortraitVideoStore { VideoFilterDependencies.live.metadata }
}

extension OwnerAvatarCache {
    static let shared = OwnerAvatarCache(loader: { mid in
        try await ApplicationServices.live.community.spaceCard(mid: mid).secureAvatarURL
    })
}
extension PlaybackAudioSession {
    @MainActor static let shared = PlaybackAudioSession(endpoint: .live)
}
extension PlaybackModePreferences {
    @MainActor static let shared = PlaybackModePreferences()
}

extension AppRecommendationSession {
    static let shared = AppRecommendationSession()
}

extension RecommendationClickReporter {
    static let shared = RecommendationClickReporter(directory: AppNetwork.isRegression ? nil :
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RecommendationClickQueue", isDirectory: true), identity: .shared, client: .shared)
}

extension RecommendationDiagnostics {
    static let shared = RecommendationDiagnostics()
}

extension AppBehaviorReporter {
    static let shared = AppBehaviorReporter(identity: .shared, client: .shared, directory: AppNetwork.isRegression ? nil :
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BehaviorQueue", isDirectory: true))
}

extension APIClient {
    static let shared = APIClient()
}

extension WBISigner {
    static let shared = WBISigner()
}

extension AppNetworkMetadata {
    static let shared = AppNetworkMetadata(monitoring: !AppNetwork.isRegression)
}

extension DeviceIdentity {
    static let shared = DeviceIdentity(randomBuvidExperiment: !AppNetwork.isRegression && DeviceIdentityPreferences.launchCustomBuvid == nil,
                                       customBuvid: AppNetwork.isRegression ? nil : DeviceIdentityPreferences.launchCustomBuvid,
                                       credentials: AppNetwork.isRegression ? .memory() : .keychain,
                                       allowsNetwork: !AppNetwork.isRegression,
                                       eventSerialDefaults: AppNetwork.isRegression ? nil :
                                        UserDefaults(suiteName: "com.elsterlee.NeoBili.behavior-sequence"))
}

extension ImageViewerFileAccess {
    static let live = cached(in: ImageFileCache(download: { try await AppNetwork.session.data(for: $0) }))

    static func cached(in cache: ImageFileCache) -> Self {
        Self(localFile: { try await cache.localFile(for: $0, owner: $1) },
             invalidate: { await cache.invalidate($0, file: $1) },
             release: { await cache.release(owner: $0) })
    }
}

// The UI image graph shares one production budget and admits independent test graphs.
extension BiliImagePipeline {
    static let live = BiliImagePipeline(download: ApplicationServices.imageData)
}
extension BiliImageCache {
    static var shared: BiliImageCache { BiliImagePipeline.live.cache }
}
@MainActor extension CommentEmoteStore {
    static let shared = CommentEmoteStore()
}

@MainActor extension OrientationLock {
    static let shared = OrientationLock()
}
#if DEBUG
@MainActor extension SearchLatencyProbe {
    static let shared = SearchLatencyProbe()
}
#endif
#if PERFORMANCE_DEMO
extension PerformanceFeedSource {
    static let shared = PerformanceFeedSource(loader: ApplicationServices.live.recommendation.recommendFeed)
}
@MainActor extension PerformanceDemo {
    static let shared = PerformanceDemo()
}
#endif
extension ApplicationServices {
    static var homeRecommendations: @Sendable (RecommendationRequest) async throws -> RecommendationBatch {
        #if PERFORMANCE_DEMO
        if ProcessInfo.processInfo.arguments.contains("--feed-record") || ProcessInfo.processInfo.arguments.contains("--feed-replay") {
            return { try await PerformanceFeedSource.shared.fetch($0) }
        }
        #endif
        return live.recommendation.recommendFeed
    }
}

extension TelemetryService {
    static var live: Self { live(identity: .shared, reporter: .shared, clickReporter: .shared) }
}

extension AccountSessionClient {
    static var live: AccountSessionClient { live(identity: .shared, client: .shared) }
}

extension AuthenticationService {
    static var live: Self { live(session: AppNetwork.session, identity: .shared) }
}

extension LinkService {
    static var live: Self { live(session: AppNetwork.session) }
}

extension AppNetwork {
    static let session = makeSession()
}
