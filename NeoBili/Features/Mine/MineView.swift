import NeoBiliDomain
import SwiftUI

/// 由主页面右上角头像以 zoom 动效展开的全屏个人页面，提供账号、资料库和设置入口。
/// 各类服务与设置均在全屏导航栈内左右推入，支持边缘左滑返回「我的」。
struct MineView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appThemeColor) private var themeColor
    @Environment(AccountStore.self) private var account
    @Environment(NowPlayingStore.self) private var nowPlaying
    @Environment(AppUpdateStore.self) private var appUpdate: AppUpdateStore?
    @Namespace private var videoTransition

    private enum LoginSheet: String, Identifiable {
        case sms

        var id: String { rawValue }
    }

    @State private var loginSheet: LoginSheet?
    @ScaledMetric(relativeTo: .largeTitle) private var loggedOutIconSize: CGFloat = 54
    @State private var path = NavigationPath()
    @State private var activeService: MineService?
    @State private var confirmLogout = false

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let profile = account.profile {
                    loggedInView(profile)
                } else if account.isRestoringSession {
                    VStack { LoadingTaskAnchor(); standaloneOfflineEntry.padding() }
                } else if account.isLoggedIn {
                    ContentUnavailableView {
                        Label("账号信息暂未加载", systemImage: AppSymbol.networkFailure)
                    } description: {
                        Text(account.sessionError ?? String(localized: "登录信息已保留，可以重试加载。"))
                    } actions: {
                        Button("重试") { Task { await account.refreshProfile() } }
                            .disabled(account.isRefreshingProfile)
                        Button("退出登录", role: .destructive) { confirmLogout = true }
                        standaloneOfflineEntry
                    }
                } else {
                    loggedOutView
                }
            }
            // 左缘一小条是触控死区：点击不生效，避免滑动返回时误触入口行。
            .leftEdgeTapDeadZone()
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("我的")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { pushService(.settings) } label: {
                        Image(systemName: "gearshape")
                            .overlay(alignment: .topTrailing) {
                                if appUpdate?.showsUpdateBadge == true {
                                    Circle()
                                        .fill(.red)
                                        .frame(width: 8, height: 8)
                                        .offset(x: 3, y: -3)
                                        .allowsHitTesting(false)
                                }
                            }
                    }
                    .accessibilityLabel("系统设置")
                    .accessibilityValue(appUpdate?.showsUpdateBadge == true ? String(localized: "有可用更新") : "")
                    .accessibilityIdentifier("mine.settings")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭", systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly)
                }
            }
            .navigationDestination(for: MineService.self) { service in
                MineServiceDestination(service: service)
                    .onAppear { activeService = service }
            }
        }
        .environment(\.videoTransitionNamespace, videoTransition)
        .actionFeedbackOverlay()
        .miniPlayerHost(isActive: { nowPlaying.isServiceSheetPresented }, transitionNamespace: videoTransition)
        .videoPagePresenter(isActive: { nowPlaying.isServiceSheetPresented }, namespace: videoTransition)
        // 二级及更深子页面或视频页展开时禁用外层「我的」fullScreenCover 的 zoom 退出手势，
        // 让右滑只由内层 NavigationStack 或视频页导航容器负责返回上一级。
        .interactiveDismissDisabled(!path.isEmpty || nowPlaying.isExpanded)
        .background {
            PlayerReturnGestureGuard(enabled: !path.isEmpty || nowPlaying.isExpanded)
                .allowsHitTesting(false)
        }
        .accountLogoutConfirmation(isPresented: $confirmLogout)
        .onChange(of: path.count) { _, count in
            if count == 0 { activeService = nil }
        }
        .onChange(of: account.sessionID) {
            guard activeService != .offlineCache else { return }
            path = NavigationPath()
            activeService = nil
        }
        .sheet(item: $loginSheet) { sheet in
            switch sheet {
            // sheet 有自己的 UIHostingController，文字档位要在根部重新注入。
            case .sms: SMSLoginSheet().appTextSize()
            }
        }
    }

    // MARK: - 未登录

    private var loggedOutView: some View {
        VStack(spacing: 14) {
            Image(systemName: "person.crop.circle.badge.exclamationmark")
                .resizable()
                .scaledToFit()
                .frame(width: min(loggedOutIconSize, 72), height: min(loggedOutIconSize, 72))
                .foregroundStyle(.secondary)

            Text("尚未登录")
                .font(.app(.title3, weight: .semibold))

            Button("短信验证码登录") { loginSheet = .sms }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .padding(.top, 4)

            standaloneOfflineEntry
                .padding(.top, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 已登录

    private func loggedInView(_ profile: AccountStore.Profile) -> some View {
        List {
            if let message = account.sessionError {
                Section {
                    Text(message).font(.app(.footnote)).foregroundStyle(.secondary)
                    Button("重新连接") { Task { await account.refreshProfile() } }
                        .disabled(account.isRefreshingProfile)
                }
            }
            Section {
                profileCard(profile)
            }
            // 头部是一张自己排版的卡片，不该套 List 行那套内边距、分隔线和
            // 点按高亮，所以把行样式整个撤掉，由卡片自己决定留白。
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 16, trailing: 16))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            Section {
                serviceRow(
                    icon: MainTab.offlineCache.systemImage,
                    color: themeColor,
                    title: String(localized: "离线缓存"),
                    service: .offlineCache
                )
                serviceRow(
                    icon: MainTab.favorites.systemImage,
                    color: themeColor,
                    title: String(localized: "收藏"),
                    service: .favorites
                )
                serviceRow(
                    icon: MainTab.history.systemImage,
                    color: themeColor,
                    title: String(localized: "历史记录"),
                    service: .history
                )
                serviceRow(
                    icon: MainTab.watchLater.systemImage,
                    color: themeColor,
                    title: String(localized: "稍后再看"),
                    service: .watchLater
                )
            } header: {
                Text("我的服务")
            }
        }
    }

    /// 未登录或会话恢复阶段使用的独立离线缓存入口按钮。
    private var standaloneOfflineEntry: some View {
        Button { pushService(.offlineCache) } label: {
            Label("离线缓存", systemImage: AppSymbol.cacheFill)
        }
        .buttonStyle(.bordered)
        .tint(themeColor)
    }

    /// 个人资料竖排展示，昵称与等级、会员和硬币徽章各占一行。
    private func profileCard(_ profile: AccountStore.Profile) -> some View {
        VStack(spacing: 12) {
            BiliImage(url: profile.secureAvatarURL)
                .aspectRatio(contentMode: .fill)
                .frame(width: 72, height: 72)
                .clipShape(Circle())
                .overlay {
                    Circle().stroke(Color(uiColor: .separator).opacity(0.5), lineWidth: 0.5)
                }

            Text(profile.name)
                .font(.app(.title3, weight: .semibold))
                .lineLimit(1)

            HStack(spacing: 8) {
                badge("LV\(profile.level)", background: Color(uiColor: .systemGray))

                if profile.isVIP {
                    badge(String(localized: "大会员"), background: Color(red: 0.98, green: 0.45, blue: 0.09))
                }

                badge(
                    String(format: String(localized: "%.1f 硬币"), profile.coins),
                    background: Color(uiColor: .tertiarySystemFill),
                    foreground: .secondary
                )
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }

    /// 资料徽章共用字号、内边距和圆角。
    private func badge(
        _ text: String,
        background: Color,
        foreground: Color = .white
    ) -> some View {
        Text(text)
            .font(.app(.caption2, weight: .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(background, in: Capsule())
    }

    /// 系统设置风格的服务入口行：圆角彩色底 + SF Symbol + 标题，点击推入下一级页面。
    private func serviceRow(
        icon: String,
        color: Color,
        title: String,
        service: MineService
    ) -> some View {
        NavigationLink(value: service) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.app(.subheadline, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(color, in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                Text(title)
                    .font(.app(.subheadline))
                    .foregroundStyle(.primary)
            }
            .padding(.vertical, 2)
        }
    }

    private func pushService(_ service: MineService) {
        activeService = service
        path.append(service)
    }
}
