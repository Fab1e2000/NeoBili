import NeoBiliDomain
import SwiftUI

/// 推荐流或链接点开的图文卡：按编号取动态详情，复用关注页的动态详情页。
/// 图文详情通过 sheet 呈现，右上角关闭按钮收起面板。
struct RecommendedDynamicSheet: View {
    @Environment(\.applicationServices) private var services
    @Environment(\.applicationStores) private var stores
    @Environment(NowPlayingStore.self) private var nowPlaying
    @Environment(\.searchTabNavigation) private var searchTabNavigation
    let id: String
    /// 当自身位于已展开的视频页之上时，不再重复挂接视频缩放容器，
    /// 而是在用户切换视频或进入直播间时收起当前面板交回底层播放页。
    var hostsVideoPresentation = true
    @State private var detail: (entry: DynamicEntry, feed: DynamicFeedModel)?
    @State private var errorMessage: String?
    @State private var canRetry = false
    @State private var retryGeneration = 0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        sheetBody
            .actionFeedbackOverlay()
            .modifier(OptionalModalVideoPresenter(enabled: hostsVideoPresentation))
            .onChange(of: nowPlaying.descriptionScroll.id) {
                if !hostsVideoPresentation { dismiss() }
            }
            .onChange(of: nowPlaying.openEventRevision) {
                if !hostsVideoPresentation { dismiss() }
            }
            .onChange(of: nowPlaying.livePlayer.map(ObjectIdentifier.init)) { _, live in
                if !hostsVideoPresentation, live != nil { dismiss() }
            }
            .onChange(of: searchTabNavigation?.request?.id) { _, requestID in
                if requestID != nil { dismiss() }
            }
            .presentationDragIndicator(.visible)
            .presentationBackground(Color(uiColor: .systemBackground))
            .task(id: [id, String(retryGeneration)]) {
                detail = nil
                errorMessage = nil
                canRetry = false
                do {
                    let item = try await services.community.dynamicDetail(id: id)
                    try Task.checkCancellation()
                    if let loaded = item.asEntry {
                        detail = (loaded, DynamicFeedModel(source: .following, likeStore: stores.likes, services: services))
                    } else {
                        errorMessage = String(localized: "暂不支持这种动态")
                    }
                } catch {
                    guard !Task.isCancelled, !error.isCancellation else { return }
                    canRetry = true
                    errorMessage = error.loadFailureDescription
                }
            }
    }

    private var sheetBody: some View {
        NavigationStack {
            if let detail {
                DynamicDetailView(entry: detail.entry, feed: detail.feed, services: services)
            } else {
                Group {
                    if let errorMessage {
                        ContentUnavailableView {
                            Label("无法打开这条动态", systemImage: "exclamationmark.triangle")
                        } description: {
                            Text(errorMessage)
                        } actions: {
                            if canRetry {
                                Button("重试") { retryGeneration += 1 }
                                    .secondaryActionGlassStyle()
                            }
                        }
                    } else {
                        LoadingTaskAnchor()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(uiColor: .systemBackground))
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("关闭动态", systemImage: "xmark") { dismiss() }
                            .labelStyle(.iconOnly)
                            .tint(.primary)
                    }
                }
            }
        }
    }
}

/// 推荐菜单或链接触发的「访问 UP 主页」通过独立导航栈的 sheet 呈现。
struct RecommendedSpaceSheet: View {
    let up: FollowedUp
    var hostsVideoPresentation = true
    @Environment(NowPlayingStore.self) private var nowPlaying
    @Environment(\.searchTabNavigation) private var searchTabNavigation
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SpaceView(up: up)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("关闭", systemImage: "xmark") { dismiss() }
                            .labelStyle(.iconOnly)
                            .tint(.primary)
                    }
                }
        }
        .actionFeedbackOverlay()
        .modifier(OptionalModalVideoPresenter(enabled: hostsVideoPresentation))
        .onChange(of: nowPlaying.descriptionScroll.id) {
            if !hostsVideoPresentation { dismiss() }
        }
        .onChange(of: nowPlaying.openEventRevision) {
            if !hostsVideoPresentation { dismiss() }
        }
        .onChange(of: nowPlaying.livePlayer.map(ObjectIdentifier.init)) { _, live in
            if !hostsVideoPresentation, live != nil { dismiss() }
        }
        .onChange(of: searchTabNavigation?.request?.id) { _, requestID in
            if requestID != nil { dismiss() }
        }
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(uiColor: .systemGroupedBackground))
    }
}

/// 评论、简介或动态里的搜索链接通过独立导航栈的 sheet 呈现，看完关闭回到原页面。
struct RecommendedSearchSheet: View {
    let keyword: String
    var hostsVideoPresentation = true
    @Environment(NowPlayingStore.self) private var nowPlaying
    @Environment(\.searchTabNavigation) private var searchTabNavigation
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VideoTagSearchPage(keyword: keyword, onOpenVideo: hostsVideoPresentation ? nil : { dismiss() })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(uiColor: .systemGroupedBackground))
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("关闭", systemImage: "xmark") { dismiss() }
                            .labelStyle(.iconOnly)
                            .tint(.primary)
                    }
                }
        }
        .actionFeedbackOverlay()
        .modifier(OptionalModalVideoPresenter(enabled: hostsVideoPresentation))
        .onChange(of: nowPlaying.descriptionScroll.id) {
            if !hostsVideoPresentation { dismiss() }
        }
        .onChange(of: nowPlaying.openEventRevision) {
            if !hostsVideoPresentation { dismiss() }
        }
        .onChange(of: nowPlaying.livePlayer.map(ObjectIdentifier.init)) { _, live in
            if !hostsVideoPresentation, live != nil { dismiss() }
        }
        .onChange(of: searchTabNavigation?.request?.id) { _, requestID in
            if requestID != nil { dismiss() }
        }
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(uiColor: .systemGroupedBackground))
    }
}

private struct OptionalModalVideoPresenter: ViewModifier {
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.modalVideoPagePresenter()
        } else {
            content
        }
    }
}
