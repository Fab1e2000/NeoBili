import Foundation

public struct AuthenticationService: Sendable {
    public typealias PrepareOp = @Sendable () async throws -> SMSLoginModels.Context
    public typealias CountriesOp = @Sendable () async throws -> [SMSLoginModels.Country]
    public typealias SendOp = @Sendable (SMSLoginModels.Context, String, Int, SMSLoginModels.Captcha?, SMSLoginModels.ChallengeResult?) async throws -> SMSLoginModels.SendOutcome
    public typealias LoginOp = @Sendable (SMSLoginModels.Context, String, Int, String, String) async throws -> SMSLoginModels.LoginOutcome
    public typealias ExchangeOp = @Sendable (SMSLoginModels.Context, String) async throws -> SMSLoginModels.LoginOutcome
    public typealias SecurityRequestOp = @Sendable (URL, String, String, SMSLoginModels.Context) throws -> [String: String]

    public var prepareOperation: PrepareOp
    public var countriesOperation: CountriesOp
    public var sendOperation: SendOp
    public var loginOperation: LoginOp
    public var exchangeOperation: ExchangeOp
    public var securityRequestOperation: SecurityRequestOp

    public func prepare() async throws -> SMSLoginModels.Context { try await prepareOperation() }
    public func countries() async throws -> [SMSLoginModels.Country] { try await countriesOperation() }
    public func send(context: SMSLoginModels.Context, phone: String, country: Int, captcha: SMSLoginModels.Captcha? = nil, result: SMSLoginModels.ChallengeResult? = nil) async throws -> SMSLoginModels.SendOutcome {
        try await sendOperation(context, phone, country, captcha, result)
    }
    public func login(context: SMSLoginModels.Context, phone: String, country: Int, code: String, key: String) async throws -> SMSLoginModels.LoginOutcome {
        try await loginOperation(context, phone, country, code, key)
    }
    public func exchange(context: SMSLoginModels.Context, code: String) async throws -> SMSLoginModels.LoginOutcome { try await exchangeOperation(context, code) }
    public func securityRequest(url: URL, method: String, body: String, context: SMSLoginModels.Context) throws -> [String: String] {
        try securityRequestOperation(url, method, body, context)
    }

    public init(
        prepareOperation: @escaping PrepareOp = ServiceError.unconfiguredOp("Authentication.prepare"),
        countriesOperation: @escaping CountriesOp = ServiceError.unconfiguredOp("Authentication.countries"),
        sendOperation: @escaping SendOp = ServiceError.unconfiguredOp("Authentication.send"),
        loginOperation: @escaping LoginOp = ServiceError.unconfiguredOp("Authentication.login"),
        exchangeOperation: @escaping ExchangeOp = ServiceError.unconfiguredOp("Authentication.exchange"),
        securityRequestOperation: @escaping SecurityRequestOp = ServiceError.unconfiguredSyncOp("Authentication.securityRequest")
    ) {
        self.prepareOperation = prepareOperation; self.countriesOperation = countriesOperation
        self.sendOperation = sendOperation; self.loginOperation = loginOperation
        self.exchangeOperation = exchangeOperation; self.securityRequestOperation = securityRequestOperation
    }
}
