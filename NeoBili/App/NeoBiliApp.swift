import NeoBiliData
import NeoBiliDomain
import SwiftUI

@main
struct NeoBiliApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let identityResetFailed: Bool

    init() {
        #if DEBUG && NEOBILI_IDENTITY_RESET_DIAGNOSTIC && !targetEnvironment(simulator)
        do {
            if !AppNetwork.isRegression {
                try IdentityResetDiagnostic.resetOnce(defaults: .standard, credentials: .keychain,
                    sequenceDefaults: UserDefaults(suiteName: "com.elsterlee.NeoBili.behavior-sequence") ?? .standard,
                    clearNetworking: IdentityResetDiagnostic.clearNetworkingCaches)
            }
            identityResetFailed = false
        } catch { identityResetFailed = true }
        #else
        identityResetFailed = false
        #endif
        // stdout is fully buffered off a terminal, so `print()` debug logs
        // just sit unflushed instead of reaching `devicectl --console`.
        setvbuf(stdout, nil, _IONBF, 0)
        // 记下本次启动的语言，设置页据此提示「重新打开后生效」。
        _ = AppLanguage.launched
        _ = AppFontStyle.launched
        AppFont.applyChromeAppearance()
        _ = RecommendationSourcePreference.launched

        // 封面与头像的压缩响应由 AppNetwork.session 的 URLCache 缓存；解码位图使用独立内存缓存。
        URLCache.shared = URLCache(memoryCapacity: 64 * 1024 * 1024,
                                   diskCapacity: 256 * 1024 * 1024,
                                   directory: nil)

        // 后台预热网页设备标识和 WBI 密钥，减少首次需要它们的请求等待。
        if !isTestHost, !identityResetFailed, !capturedDeviceUnavailable {
            RecommendationExperiment.configure(environment: ProcessInfo.processInfo.environment)
            DeviceIdentity.shared.warmUp()
            WBISigner.shared.warmUp()
        }

    }

    private var isTestHost: Bool {
        AppNetwork.isRegression || ProcessInfo.processInfo.environment["NEOBILI_TEST_HOST"] == "1"
    }

    private var capturedDeviceUnavailable: Bool {
        !isTestHost && CapturedDeviceDiagnostic.isEnabled && CapturedDeviceDiagnostic.configuration == nil
    }

    var body: some Scene {
        WindowGroup {
            if capturedDeviceUnavailable {
                ContentUnavailableView("设备对照信息未准备", systemImage: "exclamationmark.triangle",
                    description: Text("请安装包含本机对照信息的测试版本。"))
            } else if identityResetFailed {
                ContentUnavailableView("身份重置未完成", systemImage: "exclamationmark.triangle",
                    description: Text("请解锁手机后重新打开 NeoBili。原有登录不会继续使用。"))
            } else if isTestHost {
                Color.clear
            } else {
                RootView()
                    #if PERFORMANCE_DEMO
                    .modifier(StallMonitoringLifecycle())
                    #endif
                    .onChange(of: scenePhase) { _, phase in
                        if phase == .background {
                            AppRecommendationSession.shared.didEnterBackground()
                            Task { await AppBehaviorReporter.shared.setBackground(true) }
                        }
                        else if phase == .active {
                            AppRecommendationSession.shared.didBecomeActive()
                            Task {
                                await AppBehaviorReporter.shared.setBackground(false)
                                await DeviceIdentity.shared.refreshAppServices(validateCredential: true)
                            }
                        }
                    }
            }
        }
    }
}

#if PERFORMANCE_DEMO
// Keep defaults observation local to monitoring. Rebuilding the entire WindowGroup
// for a preference notification also reinitializes the root's model arguments.
private struct StallMonitoringLifecycle: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(StallMonitor.enabledKey) private var enabled = StallMonitor.defaultEnabled

    func body(content: Content) -> some View {
        content
            .onChange(of: enabled, initial: true) { _, enabled in
                SystemHangSubscriber.shared.setEnabled(enabled)
            }
            .onChange(of: enabled && scenePhase == .active, initial: true) { _, active in
                StallMonitor.shared.setActive(active)
            }
    }
}
#endif
