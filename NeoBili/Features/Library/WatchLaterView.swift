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

    var isTabRoot = false
    @State private var model = WatchLaterModel()
    @State private var refresh = ListRefreshController()
    @State private var menuRegistry = ResolvedMenuRegistry<Int>()
    @State private var filterMemo = FilteredVideosMemo<WatchLaterItem>()
    @State private var confirmsBatchRemoval = false

    private var items: [WatchLaterItem] { model.items }
    private var isLoading: Bool { model.isLoading }
    private var errorMessage: String? { model.errorMessage }

    private var visibleItems: [WatchLaterItem] {
        filterMemo.videos(items, revision: model.contentRevision,
                          hidesPortraitVideos: hidesPortraitVideos, filtering: filtering)
    }

    var body: some View {
        let visibleItems = visibleItems
        let paginationIDs = Set(visibleItems.suffix(5).map(\.id))
        Group {
            if visibleItems.isEmpty, items.hasPendingVideoDimensions(hidesPortraitVideos, filtering: filtering) {
                LoadingTaskAnchor()
            } else if let errorMessage, items.isEmpty {
                ContentUnavailableView {
                    Label("稍后再看加载失败", systemImage: AppSymbol.loadFailure)
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("重试") { Task { await model.load(refresh: true) } }
                        .secondaryActionGlassStyle()
                }
            } else if !isLoading, visibleItems.isEmpty, !model.hasMore, errorMessage == nil {
                ContentUnavailableView(
                    items.isEmpty ? "稍后再看是空的" : "没有可显示的视频",
                    systemImage: items.isEmpty ? AppSymbol.watchLater : AppSymbol.filteredEmpty
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visibleItems) { item in
                            row(item, loadsNextPage: paginationIDs.contains(item.id))
                                .removalFillTransition()
                        }
                        if model.hasMore || model.errorMessage != nil {
                            paginationFooter
                        }
                    }
                    .background {
                        ResolvedMenuInstaller(registry: menuRegistry, menu: rowMenu)
                    }
                    // 删除看源列表的身份：过滤只改可见行，不触发补位。翻页是末尾追加，同样不动画。
                    .removalFill(ids: items.map(\.id), enabled: animatesExit, scope: .removalAndInlineRestore)
                    // 与推荐页一致：松手后旧卡片淡出，新内容到了再换入。
                    .opacity(animatesExit ? refresh.contentOpacity : 1)
                    .allowsHitTesting(refresh.contentOpacity == 1)
                    .background {
                        ListPullRefresh(enabled: !refresh.isRefreshing && !isLoading && !model.isRemoving,
                                        onRefresh: startRefresh)
                    }
                }
                .scrollEdgeEffectHidden(!model.isSelecting, for: .bottom)
                .scrollBounceBehavior(.always, axes: .vertical)
                .accessibilityAction(named: "刷新稍后再看", startRefresh)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemGroupedBackground))
        // 左缘一小条是触控死区：点击不生效，避免滑动返回时误触卡片。
        .leftEdgeTapDeadZone()
        .navigationTitle("稍后再看")
        .overlay {
            if isLoading, items.isEmpty { LoadingTaskAnchor() }
        }
        .task(id: account.sessionID) {
            if account.isLoggedIn {
                await model.loadInitial()
            } else {
                model.reset()
            }
        }
        .listEntrance(ids: visibleItems.map { "wl:\($0.id)" }, generation: model.entranceGeneration, source: .watchLater)
        .onDisappear { refresh.reset(discard: model.discardStagedRefresh) }
        .onChange(of: account.sessionID) { refresh.reset(discard: model.discardStagedRefresh) }
        .resolvePortraitVideos(items, batchID: model.entranceGeneration, providesEntrance: false)
        .videoCardAnimationSource(.watchLater)
        .toolbar {
            if !visibleItems.isEmpty || model.isSelecting {
                ToolbarItem(placement: .topBarTrailing) {
                    LibrarySelectionToolbarButton(
                        isSelecting: model.isSelecting,
                        isDisabled: items.isEmpty || model.isRemoving || isLoading || refresh.isRefreshing,
                        identifier: "watchlater.select"
                    ) {
                        model.isSelecting.toggle()
                        model.selectedIDs = []
                    }
                }
            }
        }

        .safeAreaBar(edge: .bottom) {
            if model.isSelecting {
                let selectableIDs = Set(visibleItems.map(\.id))
                LibrarySelectionBar(
                    count: model.selectedIDs.count,
                    totalCount: selectableIDs.count,
                    isBusy: model.isRemoving || isLoading || refresh.isRefreshing,
                    toggleAll: {
                        AppHaptics.selection()
                        if selectableIDs.isSubset(of: model.selectedIDs), !selectableIDs.isEmpty {
                            model.selectedIDs.subtract(selectableIDs)
                        } else {
                            model.selectedIDs.formUnion(selectableIDs)
                        }
                    },
                    done: endSelection
                ) {
                    confirmsBatchRemoval = true
                }
            }
        }
        .alert("移出所选视频？", isPresented: $confirmsBatchRemoval) {
            Button("取消", role: .cancel) {}
            Button("移出 \(model.selectedIDs.count) 项", role: .destructive) {
                Task { await remove(ids: model.selectedIDs) }
            }
        } message: {
            Text("将从稍后再看移出已选的 \(model.selectedIDs.count) 个视频。")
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

    private func endSelection() {
        model.isSelecting = false
        model.selectedIDs = []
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

    private var paginationFooter: some View {
        Group {
            if let error = model.errorMessage {
                InlineLoadFailure(title: model.failedRefresh ? "稍后再看未能刷新" : "无法加载更多稍后再看视频",
                                  message: error) {
                    Task { await model.load() }
                }
            } else if model.isLoading || (model.hasMore && !model.isSelecting) {
                LoadingTaskAnchor()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .task(id: model.contentRevision) {
                        if !model.isSelecting, model.errorMessage == nil {
                            await model.load()
                        }
                    }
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
