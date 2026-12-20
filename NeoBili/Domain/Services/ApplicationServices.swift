import Foundation

/// Immutable-by-convention dependency graph. Tests create local copies and replace
/// only the operations they exercise; no process-wide override is necessary.
public struct ApplicationServices: Sendable {
    public var currentAppBuvid: @Sendable () async -> String
    public var exportDiagnostics: @Sendable () async throws -> URL
    public var telemetry = TelemetryService()
    public var authentication = AuthenticationService()
    public var session: SessionService
    public var links = LinkService()
    public var search = SearchService()
    public var library = LibraryService()
    public var video = VideoService()
    public var account = AccountService()
    public var comment = CommentService()
    public var streaming = LiveService()
    public var community = CommunityService()
    public var recommendation = RecommendationService()
    public var offlineCache = OfflineCacheService()
    public var cast = CastService()
    public var appUpdate = AppUpdateService()

    public init(
        currentAppBuvid: @escaping @Sendable () async -> String = { "" },
        exportDiagnostics: @escaping @Sendable () async throws -> URL = ServiceError.unconfiguredOp("exportDiagnostics"),
        telemetry: TelemetryService = TelemetryService(),
        authentication: AuthenticationService = AuthenticationService(),
        session: SessionService,
        links: LinkService = LinkService(),
        search: SearchService = SearchService(),
        library: LibraryService = LibraryService(),
        video: VideoService = VideoService(),
        account: AccountService = AccountService(),
        comment: CommentService = CommentService(),
        streaming: LiveService = LiveService(),
        community: CommunityService = CommunityService(),
        recommendation: RecommendationService = RecommendationService(),
        offlineCache: OfflineCacheService = OfflineCacheService(),
        cast: CastService = CastService(),
        appUpdate: AppUpdateService = AppUpdateService()
    ) {
        self.currentAppBuvid = currentAppBuvid
        self.exportDiagnostics = exportDiagnostics
        self.telemetry = telemetry
        self.authentication = authentication
        self.session = session
        self.links = links
        self.search = search
        self.library = library
        self.video = video
        self.account = account
        self.comment = comment
        self.streaming = streaming
        self.community = community
        self.recommendation = recommendation
        self.offlineCache = offlineCache
        self.cast = cast
        self.appUpdate = appUpdate
    }
}

public struct LinkService: Sendable {
    public var resolve: @Sendable (URL) async throws -> URL?

    public init(resolve: @escaping @Sendable (URL) async throws -> URL? = ServiceError.unconfiguredOp("Links.resolve")) {
        self.resolve = resolve
    }
}

public enum RuntimePolicy {
    public static var isRegression: Bool {
        #if NEOBILI_REGRESSION
        true
        #else
        false
        #endif
    }
}

public enum ServiceError: LocalizedError {
    case unconfigured(String)
    public var errorDescription: String? {
        switch self { case .unconfigured(let operation): "Service not configured: \(operation)" }
    }

    public static func unconfiguredOp<R>(_ name: String) -> @Sendable () async throws -> R {
        { throw ServiceError.unconfigured(name) }
    }
    public static func unconfiguredOp<A, R>(_ name: String) -> @Sendable (A) async throws -> R {
        { _ in throw ServiceError.unconfigured(name) }
    }
    public static func unconfiguredOp<A, B, R>(_ name: String) -> @Sendable (A, B) async throws -> R {
        { _, _ in throw ServiceError.unconfigured(name) }
    }
    public static func unconfiguredOp<A, B, C, R>(_ name: String) -> @Sendable (A, B, C) async throws -> R {
        { _, _, _ in throw ServiceError.unconfigured(name) }
    }
    public static func unconfiguredOp<A, B, C, D, R>(_ name: String) -> @Sendable (A, B, C, D) async throws -> R {
        { _, _, _, _ in throw ServiceError.unconfigured(name) }
    }
    public static func unconfiguredOp<A, B, C, D, E, R>(_ name: String) -> @Sendable (A, B, C, D, E) async throws -> R {
        { _, _, _, _, _ in throw ServiceError.unconfigured(name) }
    }
    public static func unconfiguredOp<A, B, C, D, E, F, R>(_ name: String) -> @Sendable (A, B, C, D, E, F) async throws -> R {
        { _, _, _, _, _, _ in throw ServiceError.unconfigured(name) }
    }
    public static func unconfiguredSyncOp<A, B, R>(_ name: String) -> @Sendable (A, B) throws -> R {
        { _, _ in throw ServiceError.unconfigured(name) }
    }
    public static func unconfiguredSyncOp<A, B, C, D, R>(_ name: String) -> @Sendable (A, B, C, D) throws -> R {
        { _, _, _, _ in throw ServiceError.unconfigured(name) }
    }
}
