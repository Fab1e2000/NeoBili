import SwiftUI
import UIKit

extension EnvironmentValues {
    /// 打开「我的」全屏页面，传入触发该转场的头像源标识。由根视图的 `mineSheetHost()` 提供。
    @Entry var openMine: EnvironmentAction<UUID>? = nil
    /// 「我的」全屏页面与各主页右上角头像共用的原生 zoom 转场命名空间。
    @Entry var mineTransitionNamespace: Namespace.ID? = nil
}

// MARK: - 原生大标题

/// 主页面的原生栏内大标题，右侧放置自绘圆形玻璃头像入口。
private struct RootPageChrome: ViewModifier {
    let title: String
    /// 导航栏下方还有常驻的切换条时，顶部安全区要跟着导航栏收起，切换条才会上移。
    let barFollowsCollapse: Bool
    @Environment(AccountStore.self) private var account
    @Environment(\.openMine) private var openMine
    @Environment(\.mineTransitionNamespace) private var mineTransition
    @Environment(AppUpdateStore.self) private var appUpdate: AppUpdateStore?
    @State private var mineSourceID = UUID()

    func body(content: Content) -> some View {
        content
            .navigationTitle(title)
            .toolbarTitleDisplayMode(.inlineLarge)
            .toolbarVisibility(.visible, for: .navigationBar)
            .modifier(MinimizingNavigationBar(adjustsSafeArea: barFollowsCollapse))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    mineButton
                }
                // 系统工具栏玻璃会按内容撑成胶囊；关掉它，圆形玻璃由头像自己绘制。
                .sharedBackgroundVisibility(.hidden)
            }
    }

    @ViewBuilder
    private var mineButton: some View {
        let button = Button { openMine?(mineSourceID) } label: { avatar }
            .buttonStyle(.plain)
            .accessibilityLabel("我的")
            .accessibilityHint("打开个人页面")
        if let mineTransition {
            // 转场源挂在头像按钮本身并固定圆形轮廓，避免 ToolbarItem 容器按方形绘制高亮边框。
            button.matchedTransitionSource(id: mineSourceID, in: mineTransition) { source in
                source
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .circular))
                    .background(.clear)
            }
        } else {
            button
        }
    }

    private var avatar: some View {
        Group {
            if let url = account.profile?.secureAvatarURL {
                BiliImage(url: url, targetSize: CGSize(width: 38, height: 38))
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "person.crop.circle.fill")
                    .resizable()
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 38, height: 38)
        .clipShape(Circle())
        // 头像完整保留在玻璃表面上方，外圈只留一圈细窄的透明间隙。
        .padding(3)
        .frame(width: 44, height: 44)
        .contentShape(Circle())
        .background { Circle().fill(.clear).glassEffect(.clear.interactive(), in: .circle) }
        .overlay { Circle().strokeBorder(.primary.opacity(0.12), lineWidth: 0.5).allowsHitTesting(false) }
        .overlay(alignment: .topTrailing) {
            if appUpdate?.showsUpdateBadge == true {
                Circle()
                    .fill(.red)
                    .frame(width: 9, height: 9)
                    .background {
                        Circle()
                            .fill(Color(uiColor: .secondarySystemGroupedBackground))
                            .padding(-1.5)
                    }
                    .offset(x: -1, y: 1)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("root.mine.updateBadge")
            }
        }
    }
}

/// iOS 27 起随下滑收起导航栏；按页面布局选择是否让顶部安全区同步收缩。
private struct MinimizingNavigationBar: ViewModifier {
    let adjustsSafeArea: Bool

    func body(content: Content) -> some View {
        if #available(iOS 27.0, *) {
            content
                .toolbarMinimizationBehavior(.onScrollDown, for: .navigationBar)
                .toolbarMinimizationSafeAreaAdjustment(adjustsSafeArea ? .enabled : .disabled, for: .navigationBar)
        } else {
            content
        }
    }
}

extension View {
    func rootPageChrome(title: String, barFollowsCollapse: Bool = false) -> some View {
        modifier(RootPageChrome(title: title, barFollowsCollapse: barFollowsCollapse))
    }
}
