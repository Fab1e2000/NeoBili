import NeoBiliDomain
import SwiftUI

/// 稍后再看按 v2 游标分页，批量操作只覆盖选中条目；转场源挂在卡片 Button 上。
struct WatchLaterView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(AccountStore.self) private var account
    @Environment(\.videoPreparation) private var preparation
    @Environment(NowPlayingStore.self) private var nowPlaying
    @Environment(ActionFeedback.self) private var feedback
    @Environment(\.videoTransitionNamespace) private var videoTransition
    @Environment(\.videoFiltering) private var filtering
    @Environment(\.hidesPortraitVideos) private var hidesPortraitVideos
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var model = WatchLaterModel()
    @State private var refresh = ListRefreshController()
    @State private var menuRegistry = ResolvedMenuRegistry<Int>()
    @State private var filterMemo = FilteredVideosMemo<WatchLaterItem>()

    private var items: [WatchLaterItem] { model.items }
    private var isLoading: Bool { model.isLoading }
    private var errorMessage: String? { model.errorMessage }

    private var visibleItems: [WatchLaterItem] {
        filterMemo.videos(items, revision: model.contentRevision,
                          hidesPortraitVideos: hidesPortraitVideos, filtering: filtering)
    }

    var body: some View {
        let visibleItems = visibleItems
        let busy = model.isRemoving || isLoading || refresh.isRefreshing
        SelectableVideoList(
            allItemIDs: items.map(\.id),
            visibleItems: visibleItems,
            hasPendingDimensions: items.hasPendingVideoDimensions(hidesPortraitVideos, filtering: filtering),
            isInitialLoading: isLoading,
            errorMessage: errorMessage,
            hasMore: model.hasMore,
            isLoadingMore: isLoading && !items.isEmpty,
            contentRevision: model.contentRevision,
            entranceGeneration: model.entranceGeneration,
            entrancePrefix: "wl",
            animationSource: .watchLater,
            refresh: refresh,
            canRefresh: canRefresh,
            refreshAccessibilityTitle: "刷新稍后再看",
            emptyTitle: "稍后再看是空的",
            emptySymbol: AppSymbol.watchLater,
            filteredEmptySymbol: AppSymbol.filteredEmpty,
            initialFailureTitle: "稍后再看加载失败",
            paginationFailureTitle: model.failedRefresh ? "稍后再看未能刷新" : "无法加载更多稍后再看视频",
            menuRegistry: menuRegistry,
            rowMenu: rowMenu,
            isSelecting: $model.isSelecting,
            selectedIDs: $model.selectedIDs,
            isSelectionDisabled: items.isEmpty || busy,
            isSelectionBusy: busy,
            selectButtonIdentifier: "watchlater.select",
            confirmAlertTitle: "移出所选视频？",
            confirmActionTitle: { "移出 \($0) 项" },
            confirmAlertMessage: { Text("将从稍后再看移出已选的 \($0) 个视频。") },
            onRetryInitial: { Task { await model.load(refresh: true) } },
            onRetryPagination: { Task { await model.load() } },
            onAutoPaginate: { await model.load() },
            onStartRefresh: startRefresh,
            onConfirmBatchRemoval: { ids in Task { await remove(ids: ids) } },
            rowContent: row
        )
        .navigationTitle("稍后再看")
        .task(id: account.sessionID) {
            if account.isLoggedIn {
                await model.loadInitial()
            } else {
                model.reset()
            }
        }
        .onDisappear { refresh.reset(discard: model.discardStagedRefresh) }
        .onChange(of: account.sessionID) { refresh.reset(discard: model.discardStagedRefresh) }
        .resolvePortraitVideos(items, batchID: model.entranceGeneration, providesEntrance: false) {
            guard !refresh.isRefreshing, model.hasMore, model.errorMessage == nil else { return model.items }
            await model.load()
            return model.items
        }
    }

    private var animatesExit: Bool { !reduceMotion && VideoCardAnimationSource.watchLater.supportedPhases.contains(.exit) }

    private var canRefresh: Bool { !refresh.isRefreshing && !isLoading && !model.isRemoving }

    private func startRefresh() {
        guard canRefresh else { return }
        refresh.start(hasContent: !items.isEmpty, animatesExit: animatesExit, source: .watchLater,
                      fetch: { await model.stageRefresh(onFailure: feedback.show) },
                      commit: model.commitStagedRefresh,
                      discard: model.discardStagedRefresh)
    }

    private func row(_ item: WatchLaterItem, loadsNextPage: Bool) -> some View {
        let summary = item.asVideoSummary

        return LibraryVideoCardButton(
            id: item.id, registry: menuRegistry,
            isSelecting: model.isSelecting, isSelected: model.selectedIDs.contains(item.id)
        ) {
            if model.isSelecting {
                AppHaptics.selection()
                model.toggle(item)
                return
            }
            guard let summary else { return }
            nowPlaying.open(
                VideoDetailRoute(video: summary, playbackEntry: .watchLater),
                from: "wl-\(summary.bvid)"
            )
        } label: {
            if dynamicTypeSize.isAccessibilitySize {
                AccessibleVideoListCard(coverURL: summary?.secureCoverURL, title: item.title,
                                        author: item.upper?.name ?? "", durationText: summary?.formattedDuration ?? "")
            } else {
                VideoListCard(
                    coverURL: summary?.secureCoverURL,
                    title: item.title,
                    author: item.upper?.name ?? "",
                    playCount: -1,
                    durationText: summary?.formattedDuration ?? ""
                )
                .videoEntranceIdentity("wl:\(item.id)")
            }
        }
        .videoTransitionSource(summary.map { "wl-\($0.bvid)" } ?? "", in: videoTransition)
        .padding(.horizontal, VideoListCardLayout.pageHorizontalInset)
        .padding(.vertical, VideoListCardLayout.cardVerticalSpacing)
        .task {
            if loadsNextPage, !model.isSelecting, model.errorMessage == nil { await model.load() }
            if !model.isSelecting, let summary {
                await preparation.prefetchWhenSettled(
                    bvid: summary.bvid,
                    cid: summary.cid > 0 ? summary.cid : nil
                )
            }
        }
    }

    private func rowMenu(for id: Int) -> UIMenu {
        let busy = model.isRemoving || isLoading || refresh.isRefreshing
        let bvid = items.first(where: { $0.id == id })?.asVideoSummary?.bvid
        var actions: [UIAction] = []
        if !model.isSelecting {
            actions.append(menuRegistry.action("多选", systemImage: "checkmark.circle", enabled: !busy, id: id) { target in
                model.isSelecting = true
                model.selectedIDs = [target]
            })
        }
        if let bvid, !bvid.isEmpty {
            actions.append(menuRegistry.action("复制 \(bvid)", systemImage: "doc.on.doc", id: id) { _ in
                CopyBvidAction.copy(bvid, feedback: feedback)
            })
        }
        actions.append(menuRegistry.action("移出稍后再看", systemImage: AppSymbol.watchLaterRemove, destructive: true, enabled: !busy, id: id) { target in
            Task { await remove(ids: [target]) }
        })
        return UIMenu(children: actions)
    }

    private func remove(ids: Set<Int>) async {
        guard !refresh.isRefreshing else { return }
        let error = await model.remove(ids: ids) {
            await feedback.confirmRemoval(String(localized: "已移出稍后再看"))
        }
        if let error { feedback.show(error) }
    }
}
