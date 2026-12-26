import NeoBiliDomain
import SwiftUI

struct SMSLoginSheet: View {
    @Environment(\.applicationServices) private var services
    var appAuthorizationOnly = false
    @Environment(AccountStore.self) private var account
    @Environment(\.dismiss) private var dismiss
    @State private var model = SMSLoginModel()
    @State private var expectedSession = UUID()
    @State private var completionError: String?
    @FocusState private var focusedField: Field?
    private enum Field { case phone, code }

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                Section {
                    Picker("国家或地区", selection: $model.country) {
                        ForEach(model.countries) { country in
                            Text("\(country.cname) +\(country.countryId)").tag(country.id)
                        }
                    }
                    TextField("手机号", text: $model.phone)
                        .keyboardType(.phonePad)
                        .textContentType(.telephoneNumber)
                        .focused($focusedField, equals: .phone)
                        .accessibilityIdentifier("sms.phone")
                    TextField("短信验证码", text: $model.code)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                        .focused($focusedField, equals: .code)
                        .accessibilityIdentifier("sms.code")
                }
                .disabled(model.busy || model.credentials != nil)
                Section {
                    TimelineView(.periodic(from: .now, by: 1)) { time in
                        let remaining = max(0, Int(ceil(model.resendAt.timeIntervalSince(time.date))))
                        Button(remaining > 0 ? String(localized: "\(remaining) 秒后重新获取") : String(localized: "获取验证码")) {
                            focusedField = nil
                            Task { await model.sendCode() }
                        }
                        .disabled(!model.validPhone || model.busy || remaining > 0 || model.credentials != nil)
                        .accessibilityIdentifier("sms.send")
                    }
                    Button("登录") {
                        focusedField = nil
                        completionError = nil
                        Task { await model.submit() }
                    }
                    .disabled(!model.canLogin || model.credentials != nil)
                    .accessibilityIdentifier("sms.login")
                }
                if model.busy || model.isCompleting { Section { HStack { ProgressView(); Text("正在处理") } } }
                if model.sent { Section { Text("验证码已发送，请在五分钟内填写。") } }
                if let error = completionError ?? model.completionError ?? model.error {
                    Section { Text(error).foregroundStyle(.red) }
                }
                if model.canRetryCompletion {
                    Section {
                        Button("重试完成登录") { model.retryCompletion() }
                            .accessibilityIdentifier("sms.complete.retry")
                        Button("重新验证手机号") { model.resetPhone(); completionError = nil }
                            .accessibilityIdentifier("sms.complete.restart")
                    }
                }
                if appAuthorizationOnly {
                    Section { Text("请使用当前账号绑定的手机号完成验证。") }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("短信验证码登录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭", systemImage: "xmark") { model.cancel(); dismiss() }
                        .labelStyle(.iconOnly)
                        .tint(.primary)
                }
            }
            .task {
                expectedSession = account.sessionID
                await model.loadCountries()
            }
            .onChange(of: model.phone) { model.resetPhone(); completionError = nil }
            .onChange(of: model.country) { model.resetPhone(); completionError = nil }
            .task(id: model.completionAttemptID) {
                guard model.credentials != nil else { return }
                let completed = await model.completeLogin(
                    expectedSession: expectedSession,
                    currentSession: { account.sessionID },
                    currentIdentitySession: { services.session.currentID() },
                    authorizationAccountID: appAuthorizationOnly ? account.accountID : nil
                ) { value, identitySession in
                    try await account.completeSMSLogin(value, expectedSessionID: expectedSession,
                        expectedIdentitySession: identitySession, authorizationOnly: appAuthorizationOnly)
                }
                if completed, !Task.isCancelled { dismiss() }
            }
            .sheet(item: $model.captcha) { challenge in
                NavigationStack {
                    GeetestView(gt: challenge.gt, challenge: challenge.challenge) { result in
                        model.captcha = nil
                        guard let result else { return }
                        Task { await model.sendCode(result: .init(challenge: result.challenge, validate: result.validate, seccode: result.seccode), challenge: challenge) }
                    }
                    .navigationTitle("安全验证")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("关闭", systemImage: "xmark") { model.captcha = nil }
                                .labelStyle(.iconOnly)
                                .tint(.primary)
                        }
                    }
                }
                .presentationDragIndicator(.visible)
                .presentationBackground(Color(uiColor: .systemBackground))
                .appTextSize()
            }
            .sheet(item: $model.verification) { verification in
                NavigationStack {
                    SMSSecurityContainerView(url: verification.url, loginContext: verification.context) { code in
                        Task { await model.completeVerification(code) }
                    }
                    .navigationTitle("安全验证")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("关闭", systemImage: "xmark") { model.verification = nil }
                                .labelStyle(.iconOnly)
                                .tint(.primary)
                        }
                    }
                }
                .presentationDragIndicator(.visible)
                .presentationBackground(Color(uiColor: .systemBackground))
                .appTextSize()
            }
            .onDisappear { model.cancel() }
        }
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(uiColor: .systemGroupedBackground))
    }
}

private struct SMSSecurityContainerView: View {
    private enum LoadState { case loading, ready, failed }
    let url: URL
    let loginContext: SMSLoginModels.Context
    let onCode: (String) -> Void
    @State private var state: LoadState = .loading
    @State private var attempt = UUID()

    var body: some View {
        SMSSecurityView(
            url: url,
            loginContext: loginContext,
            onCode: onCode,
            onReady: { if state != .failed { state = .ready } },
            onError: { state = .failed }
        )
        .id(attempt)
        .task(id: attempt) {
            guard state == .loading else { return }
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            if state == .loading { state = .failed }
        }
        .allowsHitTesting(state == .ready)
        .background(Color(uiColor: .systemBackground))
        .overlay {
            switch state {
            case .loading:
                ProgressView("正在加载安全验证")
            case .ready:
                EmptyView()
            case .failed:
                ContentUnavailableView {
                    Label("安全验证加载失败", systemImage: AppSymbol.loadFailure)
                } description: {
                    Text("请检查网络连接后重试。")
                } actions: {
                    Button("重试") {
                        state = .loading
                        attempt = UUID()
                    }
                    .secondaryActionGlassStyle()
                }
                .background(Color(uiColor: .systemBackground))
            }
        }
    }
}
