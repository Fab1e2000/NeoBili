import NeoBiliDomain
import SwiftUI

/// 首页推荐的数据来源与账号授权。
struct RecommendationSettingsView: View {
    @Environment(AccountStore.self) private var account
    /// 设置页盖在主界面之上，全局提示条看不到，失败原因直接写在分组说明里。
    @State private var credentialError: String?
    @State private var showsAppAuthorization = false
    @AppStorage(RecommendationRequest.sourceKey) private var savedSource = ""
    @AppStorage(RecommendationFilter.appRecommendKey) private var legacyUsesApp = true
    private var source: Binding<RecommendationRequest.Source> {
        Binding(get: { RecommendationRequest.savedSource(rawValue: savedSource, legacyUsesApp: legacyUsesApp) },
                set: { savedSource = $0.rawValue })
    }

    var body: some View {
        Form {
            Section {
                Picker(selection: source) {
                    Text("移动端推荐").tag(RecommendationRequest.Source.app)
                    Text("网页推荐").tag(RecommendationRequest.Source.web)
                    Text("混合推荐").tag(RecommendationRequest.Source.merged)
                } label: { Text("推荐来源") }
                if account.isLoggedIn { appCredentialRow }
            } footer: {
                appCredentialFooterView
            }
        }
        .settingsPage("推荐流")
        .sheet(isPresented: $showsAppAuthorization) {
            SMSLoginSheet(appAuthorizationOnly: true).appTextSize()
        }
    }

    /// 缺少 App 凭据时打开当前账号的短信授权表单。
    @ViewBuilder
    private var appCredentialRow: some View {
        if account.hasAppCredential {
            LabeledContent("App 登录凭据", value: String(localized: "已获取"))
        } else {
            LabeledContent("App 登录凭据") {
                if account.isExchangingAppCredential {
                    ProgressView()
                } else {
                    VStack(alignment: .trailing, spacing: 8) {
                        Button("验证码授权") { showsAppAuthorization = true }
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
    }

    @ViewBuilder
    private var appCredentialFooterView: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("切换后重新打开 NeoBili 生效。")
                .foregroundStyle(
                    source.wrappedValue != RecommendationSourcePreference.launched
                        ? AnyShapeStyle(Color.settingsRelaunchNotice)
                        : AnyShapeStyle(.secondary)
                )
            if account.isLoggedIn, !account.hasAppCredential {
                if account.needsAppReauthorization {
                    Text("App 授权已失效，请重新授权。")
                        .foregroundStyle(.red)
                } else {
                    Text("移动端推荐需要当前账号的验证码授权。")
                    if let error = credentialError ?? account.appCredentialError {
                        Text("获取失败：\(error)")
                            .foregroundStyle(.red)
                    }
                }
            }
        }
    }

}
