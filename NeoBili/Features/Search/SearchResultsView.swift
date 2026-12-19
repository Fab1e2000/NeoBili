import NeoBiliDomain
import SwiftUI

/// 搜索结果列表。
///
/// 它不含搜索框；搜索 Tab 或标签搜索页负责输入，这里只展示结果。
struct SearchResultsView: View {
    /// 和搜索入口共用视图模型，保留查询与结果状态。
    let viewModel: SearchViewModel
    var onOpenVideo: (() -> Void)? = nil

    @Environment(\.videoPreparation) private var preparation
    @Environment(NowPlayingStore.self) private var nowPlaying
    @Environment(\.videoTransitionNamespace) private var videoTransition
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
                ForEach(visibleResults) { item in
                    Group {
                        Button {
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
                        } label: {
                            VideoListCard(
                                coverURL: item.secureCoverURL,
                                title: item.plainTitle,
                                author: item.author,
                                playCount: item.play,
                                durationText: item.duration
                            )
                        }
                        .buttonStyle(CardPressStyle(cornerRadius: VideoListCardLayout.cardCornerRadius))
                        // 搜索结果没有 avid，稍后再看接口用 bvid 也能加。
                        .contextMenu {
                            CopyBvidMenuButton(bvid: item.bvid)
                            WatchLaterMenuButton(bvid: item.bvid)
                        }
                        // 与首页完全同款的转场源挂载（紧跟 buttonStyle）。
                        .videoEntranceIdentity(item.bvid)
                        .videoTransitionSource("search-\(item.bvid)", in: videoTransition)
                        .padding(.horizontal, VideoListCardLayout.pageHorizontalInset)
                        .padding(.vertical, VideoListCardLayout.cardVerticalSpacing)
                        // 搜索结果里没有 cid，所以预取要先取一次详情再取播放地址。
                        // 详情会一起缓存下来，进入视频页时不会重复请求。
                        .task { await preparation.prefetchWhenSettled(bvid: item.bvid) }
                    }
                }
                if !visibleResults.isEmpty {
                    if let message = viewModel.loadMoreError {
                        InlineLoadFailure(title: "无法加载更多搜索结果", message: message) {
                            Task { await viewModel.loadMore() }
                        }
                    } else if viewModel.hasMore {
                        LoadingTaskAnchor()
                            .frame(maxWidth: .infinity)
                            .padding()
                            .task(id: viewModel.pageNumber) { await viewModel.loadMore() }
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
                if viewModel.results.isEmpty {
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
