import SwiftUI

extension EnvironmentValues {
    /// 根层「我的」全屏页是否处于呈现状态，供缩略播放条、视频页宿主与首页曝光只读查询。
    @Entry var isMinePresented = false
}

extension View {
    /// 在根视图上统一呈现「我的」全屏页面：从当前主页右上角头像以原生 zoom 动效展开与收起。
    /// 放在根部而不是各页：隐藏某个标签时那一页会被移除，挂在它上面的页面也会被一并关掉。
    func mineSheetHost(isPresented: Binding<Bool>) -> some View {
        modifier(MineSheetHost(isPresented: isPresented))
    }
}

private struct MinePresentation: Identifiable {
    let sourceID: UUID
    var id: UUID { sourceID }
}

private struct MineSheetHost: ViewModifier {
    @Binding var isPresented: Bool
    @Environment(\.offlineCacheNavigation) private var cacheNavigation
    @Environment(\.searchTabNavigation) private var searchTabNavigation
    @Namespace private var mineTransition
    @State private var presentation: MinePresentation?
    @State private var openAction = EnvironmentAction<UUID> { _ in }

    func body(content: Content) -> some View {
        content
            .environment(\.openMine, openAction)
            .environment(\.mineTransitionNamespace, mineTransition)
            .onAppear {
                openAction.setHandler { [isPresented = $isPresented, presentation = $presentation] sourceID in
                    isPresented.wrappedValue = true
                    presentation.wrappedValue = MinePresentation(sourceID: sourceID)
                }
            }
            .onChange(of: presentation != nil, initial: true) { _, active in
                if isPresented != active {
                    isPresented = active
                }
            }
            .onChange(of: isPresented) { _, active in
                if !active, presentation != nil {
                    presentation = nil
                }
            }
            .onChange(of: cacheNavigation?.requestID) { _, request in
                guard request != nil else { return }
                presentation = nil
                isPresented = false
            }
            .onChange(of: searchTabNavigation?.request?.id) { _, request in
                guard request != nil else { return }
                presentation = nil
                isPresented = false
            }
            .fullScreenCover(item: $presentation, onDismiss: {
                isPresented = false
            }) { item in
                MineView()
                    .environment(\.isMinePresented, presentation != nil)
                    .appTextSize()
                    .tint(.primary)
                    .navigationTransition(.zoom(sourceID: item.sourceID, in: mineTransition))
            }
    }
}
