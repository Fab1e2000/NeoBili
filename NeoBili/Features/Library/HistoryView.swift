import NeoBiliDomain
import SwiftUI

/// 观看历史按游标分页；转场源挂在每张卡片的 Button 上。
struct HistoryView: View {
    @Environment(\.applicationServices) private var services
    @Environment(AccountStore.self) private var account
    @Environment(\.videoPreparation) private var preparation
    @Environment(NowPlayingStore.self) private var nowPlaying
    @Environment(ActionFeedback.self) private var feedback
    @Environment(\.videoTransitionNamespace) private var videoTransition
    @Environment(\.videoFiltering) private var filtering
    @Environment(\.hidesPortraitVideos) private var hidesPortraitVideos
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var model = HistoryListModel(firstCursor: (0, 0))
    @State private var refresh = ListRefreshController()
    @State private var filterMemo = FilteredVideosMemo<HistoryItem>()
    @State private var menuRegistry = ResolvedMenuRegistry<String>()

    private var visibleItems: [HistoryItem] {
        filterMemo.videos(model.items, revision: model.contentRevision,
                          hidesPortraitVideos: hidesPortraitVideos, filtering: filtering)
    }

    var body: some View {
        let visibleItems = visibleItems
        let busy = model.isRemovingBatch || model.isLoading || model.isLoadingMore || refresh.isRefreshing
        SelectableVideoList(
            allItemIDs: model.items.map(\.id),
            visibleItems: visibleItems,
            hasPendingDimensions: model.items.hasPendingVideoDimensions(hidesPortraitVideos, filtering: filtering),
            isInitialLoading: model.isLoading,
            errorMessage: model.errorMessage,
            hasMore: model.hasMore,
            isLoadingMore: model.isLoadingMore,
            contentRevision: model.contentRevision,
            entranceGeneration: model.entranceGeneration,
            entrancePrefix: "history",
            animationSource: .history,
            refresh: refresh,
            canRefresh: canRefresh,
            refreshAccessibilityTitle: "刷新历史记录",
            emptyTitle: "还没有观看记录",
            emptySymbol: AppSymbol.history,
            filteredEmptySymbol: AppSymbol.filteredEmpty,
            initialFailureTitle: "历史加载失败",
            paginationFailureTitle: "无法加载更多历史记录",
            menuRegistry: menuRegistry,
            rowMenu: rowMenu,
            isSelecting: $model.isSelecting,
            selectedIDs: $model.selectedIDs,
            isSelectionDisabled: busy,
            isSelectionBusy: busy,
            selectButtonIdentifier: "history.select",
            removeBarTitle: "删除所选",
            confirmAlertTitle: "删除所选历史记录？",
            confirmActionTitle: { "删除 \($0) 项" },
            confirmAlertMessage: { Text("将从历史记录中移除已选的 \($0) 个视频。") },
            onRetryInitial: { Task { await model.reload(services: services) } },
            onRetryPagination: { Task { await model.loadNextPage(services: services, refreshing: refresh.isRefreshing) } },
            onAutoPaginate: { await model.loadMoreIfNeeded(services: services, refreshing: refresh.isRefreshing) },
            onStartRefresh: startRefresh,
            onConfirmBatchRemoval: { _ in
                Task { await model.removeSelected(services: services, account: account, feedback: feedback, refreshing: refresh.isRefreshing) }
            },
            rowContent: row
        )
        .navigationTitle("历史记录")
        .task {
            if account.isLoggedIn { await model.loadIfNeeded(services: services) }
        }
        .onDisappear { refresh.reset(discard: model.discardStagedPage) }
        .resolvePortraitVideos(model.items, batchID: model.entranceGeneration, providesEntrance: false) {
            guard model.hasMore, model.errorMessage == nil else { return model.items }
            await model.loadNextPage(services: services, refreshing: refresh.isRefreshing)
            return model.items
        }
        .onChange(of: account.sessionID) { _, _ in
            model.reset()
            refresh.reset(discard: model.discardStagedPage)
            if account.isLoggedIn {
                Task { await model.reload(services: services) }
            }
        }
    }

    private func row(_ item: HistoryItem, loadsNextPage: Bool) -> some View {
        let summary = item.asVideoSummary

        return LibraryVideoCardButton(
            id: item.id, registry: menuRegistry,
            isSelecting: model.isSelecting, isSelected: model.selectedIDs.contains(item.id)
        ) {
            if model.isSelecting {
                guard !model.isRemovingBatch else { return }
                AppHaptics.selection()
                if model.selectedIDs.contains(item.id) { model.selectedIDs.remove(item.id) }
                else { model.selectedIDs.insert(item.id) }
                return
            }
            guard let summary else { return }
            // 历史自带 cid，可直接并行取详情和播放地址；缺 cid 的条目传 nil 让详情页补。
            nowPlaying.open(
                VideoDetailRoute(video: summary, playbackEntry: .history),
                from: "history-\(summary.bvid)"
            )
        } label: {
            VideoListCard(
                coverURL: summary?.secureCoverURL,
                title: item.displayTitle,
                author: item.authorName ?? "",
                playCount: -1,
                durationText: summary?.formattedDuration ?? ""
            )
            .videoEntranceIdentity("history:\(item.id)")
        }
        .videoTransitionSource(summary.map { "history-\($0.bvid)" } ?? "", in: videoTransition)
        .padding(.horizontal, VideoListCardLayout.pageHorizontalInset)
        .padding(.vertical, VideoListCardLayout.cardVerticalSpacing)
        .task {
            if loadsNextPage { await model.loadMoreIfNeeded(services: services, refreshing: refresh.isRefreshing) }
            if !model.isSelecting, let summary {
                await preparation.prefetchWhenSettled(
                    bvid: summary.bvid,
                    cid: summary.cid > 0 ? summary.cid : nil
                )
            }
        }
    }

    private func rowMenu(for id: String) -> UIMenu {
        let busy = model.isRemovingBatch || model.isLoading || model.isLoadingMore || model.removals.hasPending || refresh.isRefreshing
        let current = model.items.first(where: { $0.id == id })
        let bvid = current?.asVideoSummary?.bvid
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
        actions.append(menuRegistry.action("稍后再看", systemImage: AppSymbol.watchLater, id: id) { target in
            guard let item = model.items.first(where: { $0.id == target }) else { return }
            WatchLaterAction.add(aid: item.asVideoSummary?.aid, bvid: item.asVideoSummary?.bvid,
                                 services: services, account: account, feedback: feedback)
        })
        actions.append(menuRegistry.action("删除这条历史", systemImage: "trash", destructive: true, enabled: !busy, id: id) { target in
            guard let item = model.items.first(where: { $0.id == target }) else { return }
            Task { await model.delete(item, services: services, account: account, feedback: feedback, refreshing: refresh.isRefreshing) }
        })
        return UIMenu(children: actions)
    }

    private var animatesExit: Bool { !reduceMotion && VideoCardAnimationSource.history.supportedPhases.contains(.exit) }

    private var canRefresh: Bool {
        !refresh.isRefreshing && !model.isLoading && !model.isLoadingMore && !model.removals.hasPending && !model.isRemovingBatch
    }

    /// 手动下拉刷新：旧卡片淡出的同时取第一页，两者都结束后一次换入。
    private func startRefresh() {
        guard canRefresh else { return }
        refresh.start(hasContent: !model.items.isEmpty, animatesExit: animatesExit, source: .history,
                      fetch: { await model.stageReload(services: services, feedback: feedback) },
                      commit: { model.commitStagedPage() },
                      discard: model.discardStagedPage)
    }

}
