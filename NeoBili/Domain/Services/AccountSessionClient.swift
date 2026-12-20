import Foundation

extension Notification.Name {
    public static let appCredentialStateDidChange = Notification.Name("NeoBili.appCredentialStateDidChange")
    public static let runtimeAuthFailureDetected = Notification.Name("NeoBili.runtimeAuthFailureDetected")
}

public struct AccountCredentialsSnapshot: Sendable {
    public let hasCredentials: Bool
    public var hasAppCredential = false
    public var needsAppReauthorization = false
    public var needsAppCredentialMigration = false
    public let accountID: Int?

    public init(
        hasCredentials: Bool,
        hasAppCredential: Bool = false,
        needsAppReauthorization: Bool = false,
        needsAppCredentialMigration: Bool = false,
        accountID: Int? = nil
    ) {
        self.hasCredentials = hasCredentials
        self.hasAppCredential = hasAppCredential
        self.needsAppReauthorization = needsAppReauthorization
        self.needsAppCredentialMigration = needsAppCredentialMigration
        self.accountID = accountID
    }
}

/// 可以注入内存凭据与假接口，回归测试不接触用户的 Keychain。
@MainActor
public struct AccountSessionClient {
    public var credentials: @MainActor () async -> AccountCredentialsSnapshot
    public var save: @MainActor (LoginModels.LoginCookies, String?) async throws -> Void
    public var clear: @MainActor () async -> Void
    public var profile: @MainActor () async throws -> AccountProfilePayload
    /// 兼容补授权操作；生产适配器提示使用当前账号的短信验证码。
    public var exchangeAppCredential: @MainActor () async throws -> Void
    public var saveAppAuthorization: @MainActor (String, Int) async throws -> Void
    public var saveSMS: (@MainActor (SMSLoginModels.Credentials, UUID, Bool) async throws -> Void)? = nil

    public init(
        credentials: @escaping @MainActor () async -> AccountCredentialsSnapshot,
        save: @escaping @MainActor (LoginModels.LoginCookies, String?) async throws -> Void,
        clear: @escaping @MainActor () async -> Void,
        profile: @escaping @MainActor () async throws -> AccountProfilePayload,
        exchangeAppCredential: @escaping @MainActor () async throws -> Void = {},
        saveAppAuthorization: @escaping @MainActor (String, Int) async throws -> Void = { _, _ in throw BiliAPIError.missingAccessKey },
        saveSMS: (@MainActor (SMSLoginModels.Credentials, UUID, Bool) async throws -> Void)? = nil
    ) {
        self.credentials = credentials
        self.save = save
        self.clear = clear
        self.profile = profile
        self.exchangeAppCredential = exchangeAppCredential
        self.saveAppAuthorization = saveAppAuthorization
        self.saveSMS = saveSMS
    }
}

public struct AccountService: Sendable {
    public var myProfileOperation: @Sendable () async throws -> AccountProfilePayload
    public func myProfile() async throws -> AccountProfilePayload { try await myProfileOperation() }

    public init(myProfileOperation: @escaping @Sendable () async throws -> AccountProfilePayload = ServiceError.unconfiguredOp("Account.myProfile")) {
        self.myProfileOperation = myProfileOperation
    }
}

public struct SessionService: Sendable {
    public var currentID: @Sendable () -> UUID
    public var homeAccount: @Sendable () async -> HomeFeedAccount

    public init(
        currentID: @escaping @Sendable () -> UUID,
        homeAccount: @escaping @Sendable () async -> HomeFeedAccount
    ) {
        self.currentID = currentID
        self.homeAccount = homeAccount
    }
}
