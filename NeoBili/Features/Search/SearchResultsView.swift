import NeoBiliDomain
import SwiftUI

/// 搜索结果列表。
///
/// 它不含搜索框；搜索 Tab 或标签搜索页负责输入，这里只展示结果。
struct SearchResultsView: View {
    /// 和搜索入口共用视图模型，保留查询与结果状态。
    let viewModel: SearchViewModel
    var onOpenVideo: (() -> Void)? = nil

    @Environment(NowPlayingStore.self) private var nowPlaying
    @Environment(\.videoFiltering) private var filtering
    @Environment(\.hidesPortraitVideos) private var hidesPortraitVideos
    @State private var filterMemo = FilteredVideosMemo<SearchResultItem>()

    private var visibleResults: [SearchResultItem] {
        filterMemo.videos(viewModel.results, revision: viewModel.resultsRevision,
                          hidesPortraitVideos: hidesPortraitVideos, filtering: filtering)
    }

    var body: some View {
        let visibleResults = self.visibleResults
        ScrollView {
            LazyVStack(spacing: 0) {
                PaginatedVideoList(items: visibleResults, footer: visibleResults.isEmpty ? nil : PaginatedLoadMoreFooter(
                        isLoadingMore: false,
                        paginationError: viewModel.loadMoreError,
                        failureTitle: "无法加载更多搜索结果",
                        onLoadMore: { Task { await viewModel.loadMore() } },
                        automaticLoadID: viewModel.hasMore ? viewModel.pageNumber : nil,
                        onAutomaticLoad: { await viewModel.loadMore() }
                    )) { item, _ in
                    PaginatedVideoCardRow(
                        bvid: item.bvid,
                        coverURL: item.secureCoverURL,
                        title: item.plainTitle,
                        author: item.author,
                        playCount: item.play,
                        durationText: item.duration,
                        transitionSourceID: "search-\(item.bvid)",
                        entranceIdentity: item.bvid
                    ) {
                        nowPlaying.open(
                            VideoDetailRoute(
                                bvid: item.bvid,
                                cover: item.pic,
                                title: item.plainTitle,
                                artist: item.author, playbackEntry: .search,
                                dimension: item.dimension,
                                replyCount: item.review
                            ),
                            from: "search-\(item.bvid)"
                        )
                        onOpenVideo?()
                    }
                }
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .background(Color(uiColor: .systemGroupedBackground))
        // 左缘一小条是触控死区：点击不生效，避免滑动返回时误触卡片。
        .leftEdgeTapDeadZone()
        .overlay {
            if viewModel.isLoading || (visibleResults.isEmpty && (viewModel.isLoadingMore || viewModel.results.hasPendingVideoDimensions(hidesPortraitVideos, filtering: filtering))) {
                LoadingTaskAnchor()
            } else if let message = viewModel.errorMessage {
                ContentUnavailableView {
                    Label("搜索失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("重试", action: viewModel.retryInitialSearch)
                        .secondaryActionGlassStyle()
                }
            } else if visibleResults.isEmpty {
                if viewModel.results.isEmpty && !viewModel.hasMore && viewModel.loadMoreError == nil {
                    ContentUnavailableView.search(text: viewModel.submittedKeyword)
                } else if let message = viewModel.loadMoreError {
                    ContentUnavailableView {
                        Label("无法加载更多搜索结果", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("重试") { Task { await viewModel.loadMore() } }
                            .secondaryActionGlassStyle()
                    }
                } else {
                    ContentUnavailableView {
                        Label("没有可显示的视频", systemImage: "rectangle.slash")
                    } actions: {
                        if viewModel.hasMore {
                            Button("加载更多") { Task { await viewModel.loadMore() } }
                                .secondaryActionGlassStyle()
                        }
                    }

                }
            }
        }
        .resolvePortraitVideos(viewModel.results, batchID: viewModel.resultsGeneration) {
            await viewModel.loadMore()
            return viewModel.results
        }
        .videoCardAnimationSource(.search)
    }
}
