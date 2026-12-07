import SwiftUI

extension View {
    /// 在根视图上统一呈现「我的」全屏页面：从当前主页右上角头像以原生 zoom 动效展开与收起。
    /// 放在根部而不是各页：隐藏某个标签时那一页会被移除，挂在它上面的页面也会被一并关掉。
    func mineSheetHost() -> some View { modifier(MineSheetHost()) }
}

private struct MinePresentation: Identifiable {
    let sourceID: UUID
    var id: UUID { sourceID }
}

private struct MineSheetHost: ViewModifier {
    @Environment(\.offlineCacheNavigation) private var cacheNavigation
    @Environment(NowPlayingStore.self) private var nowPlaying
    @Namespace private var mineTransition
    @State private var presentation: MinePresentation?
    @State private var openAction = EnvironmentAction<UUID> { _ in }

    func body(content: Content) -> some View {
        content
            .environment(\.openMine, openAction)
            .environment(\.mineTransitionNamespace, mineTransition)
            .onAppear {
                openAction.setHandler { [nowPlaying, presentation = $presentation] sourceID in
                    nowPlaying.isServiceSheetPresented = true
                    presentation.wrappedValue = MinePresentation(sourceID: sourceID)
                }
            }
            .onChange(of: cacheNavigation?.requestID) { _, request in
                guard request != nil else { return }
                presentation = nil
                nowPlaying.isServiceSheetPresented = false
            }
            .fullScreenCover(item: $presentation, onDismiss: {
                nowPlaying.isServiceSheetPresented = false
            }) { item in
                MineView()
                    .appTextSize()
                    .tint(.primary)
                    .navigationTransition(.zoom(sourceID: item.sourceID, in: mineTransition))
            }
    }
}
