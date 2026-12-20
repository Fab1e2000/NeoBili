import NeoBiliDomain
import SwiftUI
import UIKit

/// 资料库分页视频列表（稍后再看、历史记录、收藏夹详情）共用的完整壳层：
/// 统一承载空态/过滤态/错误重试、短距离下拉刷新淡出、补位动画、长按上下文菜单、多选工具栏与底部批量移除栏。
struct SelectableVideoList<Item: Identifiable, Row: View>: View where Item.ID: Hashable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let allItemIDs: [Item.ID]
    let visibleItems: [Item]
    let hasPendingDimensions: Bool
    let isInitialLoading: Bool
    let errorMessage: String?
    let hasMore: Bool
    let isLoadingMore: Bool
    let contentRevision: Int
    let entranceGeneration: Int
    let entrancePrefix: String
    let animationSource: VideoCardAnimationSource
    let refresh: ListRefreshController
    let canRefresh: Bool
    let refreshAccessibilityTitle: LocalizedStringKey
    let emptyTitle: LocalizedStringKey
    var filteredEmptyTitle: LocalizedStringKey = "没有可显示的视频"
    let emptySymbol: String
    let filteredEmptySymbol: String
    let initialFailureTitle: LocalizedStringKey
    let paginationFailureTitle: LocalizedStringKey
    let menuRegistry: ResolvedMenuRegistry<Item.ID>
    let rowMenu: (Item.ID) -> UIMenu

    @Binding var isSelecting: Bool
    @Binding var selectedIDs: Set<Item.ID>
    let isSelectionDisabled: Bool
    let isSelectionBusy: Bool
    let selectButtonIdentifier: String
    var removeBarTitle: LocalizedStringKey = "移出所选"
    let confirmAlertTitle: LocalizedStringKey
    let confirmActionTitle: (Int) -> LocalizedStringKey
    let confirmAlertMessage: (Int) -> Text

    let onRetryInitial: () -> Void
    let onRetryPagination: () -> Void
    let onAutoPaginate: () async -> Void
    let onStartRefresh: () -> Void
    let onConfirmBatchRemoval: (Set<Item.ID>) -> Void
    @ViewBuilder let rowContent: (Item, Bool) -> Row

    @State private var confirmsBatchRemoval = false

    private var animatesExit: Bool {
        !reduceMotion && animationSource.supportedPhases.contains(.exit)
    }

    var body: some View {
        Group {
            if visibleItems.isEmpty, hasPendingDimensions {
                LoadingTaskAnchor()
            } else if let errorMessage, allItemIDs.isEmpty {
                ContentUnavailableView {
                    Label(initialFailureTitle, systemImage: AppSymbol.loadFailure)
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("重试", action: onRetryInitial)
                        .secondaryActionGlassStyle()
                }
            } else if !isInitialLoading, !hasMore, visibleItems.isEmpty, errorMessage == nil {
                ContentUnavailableView(
                    allItemIDs.isEmpty ? emptyTitle : filteredEmptyTitle,
                    systemImage: allItemIDs.isEmpty ? emptySymbol : filteredEmptySymbol
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        PaginatedVideoList(
                            items: visibleItems,
                            footer: PaginatedLoadMoreFooter(
                                isLoadingMore: isLoadingMore,
                                paginationError: allItemIDs.isEmpty ? nil : errorMessage,
                                failureTitle: paginationFailureTitle,
                                isRetryDisabled: isInitialLoading || isLoadingMore,
                                onLoadMore: onRetryPagination,
                                automaticLoadID: hasMore && !isSelecting && errorMessage == nil ? contentRevision : nil,
                                onAutomaticLoad: onAutoPaginate,
                                verticalPadding: 12
                            )
                        ) { item, nearEnd in
                            rowContent(item, nearEnd).removalFillTransition()
                        }
                    }
                    .background {
                        ResolvedMenuInstaller(registry: menuRegistry, menu: rowMenu)
                    }
                    // 删除看源列表的身份：过滤只改可见行，不触发补位。翻页是末尾追加，同样不动画。
                    .removalFill(ids: allItemIDs, enabled: animatesExit, scope: .removalAndInlineRestore)
                    // 与推荐页一致：松手后旧卡片淡出，新内容到了再换入。
                    .opacity(animatesExit ? refresh.contentOpacity : 1)
                    .allowsHitTesting(refresh.contentOpacity == 1)
                    .background {
                        ListPullRefresh(enabled: canRefresh, onRefresh: onStartRefresh)
                    }
                }
                .scrollEdgeEffectHidden(!isSelecting, for: .bottom)
                .scrollBounceBehavior(.always, axes: .vertical)
                .accessibilityAction(named: refreshAccessibilityTitle, onStartRefresh)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemGroupedBackground))
        // 左缘一小条是触控死区：点击不生效，避免滑动返回时误触卡片。
        .leftEdgeTapDeadZone()
        .overlay {
            if isInitialLoading, allItemIDs.isEmpty {
                LoadingTaskAnchor()
            }
        }
        .listEntrance(
            ids: visibleItems.map { "\(entrancePrefix):\($0.id)" },
            generation: entranceGeneration,
            source: animationSource
        )
        .videoCardAnimationSource(animationSource)
        .toolbar {
            if !visibleItems.isEmpty || isSelecting {
                ToolbarItem(placement: .topBarTrailing) {
                    LibrarySelectionToolbarButton(
                        isSelecting: isSelecting,
                        isDisabled: isSelectionDisabled,
                        identifier: selectButtonIdentifier
                    ) {
                        isSelecting.toggle()
                        selectedIDs = []
                    }
                }
            }
        }
        .safeAreaBar(edge: .bottom) {
            if isSelecting {
                let selectableIDs = Set(visibleItems.map(\.id))
                LibrarySelectionBar(
                    count: selectedIDs.count,
                    totalCount: selectableIDs.count,
                    isBusy: isSelectionBusy,
                    removeTitle: removeBarTitle,
                    toggleAll: {
                        AppHaptics.selection()
                        if selectableIDs.isSubset(of: selectedIDs), !selectableIDs.isEmpty {
                            selectedIDs.subtract(selectableIDs)
                        } else {
                            selectedIDs.formUnion(selectableIDs)
                        }
                    },
                    done: {
                        isSelecting = false
                        selectedIDs = []
                    }
                ) {
                    confirmsBatchRemoval = true
                }
            }
        }
        .alert(confirmAlertTitle, isPresented: $confirmsBatchRemoval) {
            Button("取消", role: .cancel) {}
            Button(confirmActionTitle(selectedIDs.count), role: .destructive) {
                onConfirmBatchRemoval(selectedIDs)
            }
        } message: {
            confirmAlertMessage(selectedIDs.count)
        }
    }
}

/// Keep rows and the paging footer in the parent lazy stack. Library selection
/// and the search/space headers stay outside this shared content.
struct PaginatedVideoList<Item: Identifiable, Row: View>: View {
    let items: [Item]
    let footer: PaginatedLoadMoreFooter?
    @ViewBuilder let row: (Item, Bool) -> Row

    var body: some View {
        let lastIDs = Set(items.suffix(5).map(\.id))
        ForEach(items) { item in
            row(item, lastIDs.contains(item.id))
        }
        footer
    }
}

/// 搜索结果、空间投稿与合集分集共用的标准单列视频卡片行（含按压圆角、复制 BV 号/稍后再看菜单、缩放转场源与滚动停稳预取）。
struct PaginatedVideoCardRow: View {
    @Environment(\.videoPreparation) private var preparation
    @Environment(\.videoTransitionNamespace) private var videoTransition

    let bvid: String
    var aid: Int? = nil
    let coverURL: URL?
    let title: String
    let author: String
    let playCount: Int
    let durationText: String
    let transitionSourceID: String
    var entranceIdentity: String? = nil
    var animatesEntrance: Bool = true
    var horizontalInset: CGFloat = VideoListCardLayout.pageHorizontalInset
    let onTap: () -> Void

    var body: some View {
        let base = Button(action: onTap) {
            VideoListCard(
                coverURL: coverURL,
                title: title,
                author: author,
                playCount: playCount,
                durationText: durationText,
                animatesEntrance: animatesEntrance
            )
        }
        .buttonStyle(CardPressStyle(cornerRadius: VideoListCardLayout.cardCornerRadius))
        .contextMenu {
            CopyBvidMenuButton(bvid: bvid)
            WatchLaterMenuButton(aid: (aid ?? 0) > 0 ? aid : nil, bvid: bvid)
        }

        Group {
            if let entranceIdentity {
                base.videoEntranceIdentity(entranceIdentity)
            } else {
                base
            }
        }
        .videoTransitionSource(transitionSourceID, in: videoTransition)
        .padding(.horizontal, horizontalInset)
        .padding(.vertical, VideoListCardLayout.cardVerticalSpacing)
        .task {
            await preparation.prefetchWhenSettled(bvid: bvid)
        }
    }
}

/// 空间投稿、合集分集与搜索列表共用的分页尾部状态（加载中菊花、加载更多失败重试胶囊、手动加载更多按钮）。
struct PaginatedLoadMoreFooter: View {
    let isLoadingMore: Bool
    let paginationError: String?
    let failureTitle: LocalizedStringKey
    var isRetryDisabled: Bool = false
    var showsManualLoadMore: Bool = false
    let onLoadMore: () -> Void
    var automaticLoadID: Int? = nil
    var onAutomaticLoad: (() async -> Void)? = nil
    var verticalPadding: CGFloat = 16

    var body: some View {
        if let automaticLoadID, let onAutomaticLoad, paginationError == nil {
            LoadingTaskAnchor()
                .frame(maxWidth: .infinity)
                .padding(.vertical, verticalPadding)
                .task(id: automaticLoadID) { await onAutomaticLoad() }
        } else if isLoadingMore {
            LoadingTaskAnchor()
                .frame(maxWidth: .infinity)
                .padding(.vertical, verticalPadding)
        } else if let paginationError {
            InlineLoadFailure(
                title: failureTitle,
                message: paginationError,
                isRetryDisabled: isRetryDisabled,
                onRetry: onLoadMore
            )
        } else if showsManualLoadMore {
            Button("加载更多", action: onLoadMore)
                .secondaryActionGlassStyle()
                .padding()
        }
    }
}
