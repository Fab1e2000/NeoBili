import NeoBiliDomain
import SwiftUI

extension VideoPage {
    enum SheetContent {
        case download(VideoDetailRoute)
        case season(UgcSeason)
        case offlineParts([OfflineCacheEntry])
        case parts(VideoPartsPickerContent)
        case favoriteFolders(ownerMid: Int, videoAid: Int)
    }

    /// 视频页上弹出的面板：合集、分 P、发弹幕、收藏夹。单独拆出来以减轻主体的类型推断负担。
    func withSheets<Content: View>(_ content: Content) -> some View {
        content
            .modifier(DanmakuComposerPresentation(
                isPresented: $isShowingDanmakuComposer,
                isFullScreenInputPresented: $isShowingFullScreenDanmakuInput,
                isFullScreen: isFullScreen,
                draft: $danmakuDraft, mode: $danmakuMode,
                send: sendDanmaku,
                onDismiss: {
                    if resumesAfterDanmaku { store.player?.play() }
                    resumesAfterDanmaku = false
                }
            ))
            .sheet(item: $sheet) { item in
                sheetView(item.content).appTextSize()
            }
    }

    @ViewBuilder
    private func sheetView(_ content: SheetContent) -> some View {
        switch content {
        case .download(let route):
            OfflineDownloadSheet(bvid: route.bvid, cid: route.cid)
        case .season(let season):
            UgcSeasonPlaybackSheet(season: season)
        case .offlineParts(let entries):
            OfflinePartsPlaybackSheet(entries: entries, cache: offlineCache)
        case .parts(let picker):
            VideoPartsPlaybackSheet(parts: picker.parts, coverURL: picker.coverURL)
        case .favoriteFolders(let mid, let aid):
            FavoriteFolderSheet(ownerMid: mid, videoAid: aid) { add, remove, willBeFavorited in
                Task {
                    guard viewModel?.detail?.aid == aid else { return }
                    await viewModel?.updateFavorites(
                        add: add,
                        remove: remove,
                        willBeFavorited: willBeFavorited,
                        isLoggedIn: account.isLoggedIn
                    )
                }
            }
        }
    }

    /// 简介和评论使用原生横向 ScrollView 分页，与选项栏共享选中状态。
    /// 容器不预留页码指示器区域，纵向滚动仍由各自列表持有。
    var sectionPages: some View {
        let selection = Binding(get: { pageSection }, set: { if isActiveLayer { store.section = $0 } })
        return VideoSectionPager(selection: selection, showsComments: pageOffline == nil,
            description: descriptionSection.environment(\.commentTimeJump, commentTimeJump),
            comments: VisibleCommentsPage(selected: pageSection == .comments,
                                          entranceComplete: !pageAwaitsEntrance) {
                commentsSection
            })
    }

    var contentFade: Animation? { reduceMotion ? nil : .easeInOut(duration: VideoPageAnimation.contentDuration) }

    private var commentsSection: some View {
        let model = pageCommentsModel
        let modelIdentity = model.map(ObjectIdentifier.init)
        let scrollBox = pageCommentScrollBox
        return ZStack {
            if let model {
                CommentsView(viewModel: model,
                             initialOffset: scrollBox.offset,
                             onOffsetChanged: { [box = scrollBox] in box.offset = $0 },
                             collapseConsume: consumeVideoScroll, canCollapse: canConsumeVideoScroll)
                    .environment(\.commentTimeJump, commentTimeJump)
                    .id(ObjectIdentifier(model))
                    .transition(.opacity)
            } else {
                VideoCommentsLoadingView(consume: consumeVideoScroll, canConsume: canConsumeVideoScroll)
                    .transition(.opacity)
            }
        }
        .animation(contentFade, value: modelIdentity)
    }

    private var isDescriptionReady: Bool {
        if pageOffline != nil { return true }
        return viewModel?.detail != nil && viewModel?.isPresentationReady == true
    }

    @ViewBuilder private var descriptionSection: some View {
        let ready = !pageAwaitsEntrance && isDescriptionReady
        ZStack {
            if ready {
                loadedDescriptionSection
                    .transition(.opacity)
            } else {
                VideoDescriptionLoadingBlank(
                    ownerID: pageDescriptionScroll.id,
                    hasError: pageOffline == nil && viewModel?.errorMessage != nil,
                    consume: consumeVideoScroll,
                    canConsume: canConsumeVideoScroll,
                    contentFade: contentFade
                )
                .transition(.opacity)
            }
        }
        .animation(contentFade, value: ready)
    }

    private var loadedDescriptionSection: some View {
        VideoDescriptionContent(store: store, viewModel: viewModel,
                                scrollState: pageDescriptionScroll,
                                components: pageOffline.map(offlineInfoComponents)
                                    ?? viewModel?.detail.map(infoComponents)
                                    ?? [],
                                showsRelated: pageOffline == nil,
                                onOpenOwner: { owner in
                                    guard owner.mid > 0 else { return }
                                    pushSpace(FollowedUp(mid: owner.mid, uname: owner.name,
                                                         face: owner.face, hasUpdate: false))
                                },
                                consume: consumeVideoScroll, canConsume: canConsumeVideoScroll)
    }

    private func offlineInfoComponents(_ descriptor: OfflinePlaybackDescriptor) -> [VideoDescriptionComponent] {
        let entries = offlineCache.entries(in: descriptor.entry.video.groupID)
        return OfflineDescriptionComponents.make(descriptor, entries: entries, contentInset: Self.contentInset,
            descriptionExpanded: Binding(get: { pageIsDescriptionExpanded }, set: { if isActiveLayer { store.isDescriptionExpanded = $0 } }),
            onShowParts: { sheet = .init(content: .offlineParts(entries)) })
    }

    private func showsFollowButton(for ownerMid: Int) -> Bool {
        guard ownerMid > 0 else { return true }
        return !(account.isLoggedIn && account.accountID == ownerMid)
    }

    private func detailFollowPhase(for ownerMid: Int) -> FollowButtonPhase {
        if !account.isLoggedIn { return .notFollowing }
        if let known = viewModel?.displayedFollowState ?? stores.relations.knownValue(for: ownerMid) {
            return known ? .following : .notFollowing
        }
        if viewModel?.relationLoadFailed == true { return .retry }
        return .pending
    }

    private func infoComponents(_ detail: VideoDetail) -> [VideoDescriptionComponent] {
        VideoDescriptionComponents(viewModel: viewModel, contentInset: Self.contentInset,
            descriptionExpanded: Binding(get: { pageIsDescriptionExpanded }, set: { if isActiveLayer { store.isDescriptionExpanded = $0 } }),
            currentEpisodeIndex: currentEpisodeIndex, currentPartIndex: currentPartIndex,
            followPhase: detailFollowPhase(for: detail.owner.mid),
            showsFollowButton: showsFollowButton(for: detail.owner.mid),
            isFollowBusy: viewModel?.isTogglingFollow == true,
            onFollow: {
                Task { await viewModel?.setFollow(true, isLoggedIn: account.isLoggedIn, currentAccountID: account.accountID) }
            },
            onUnfollow: {
                Task { await viewModel?.setFollow(false, isLoggedIn: account.isLoggedIn, currentAccountID: account.accountID) }
            },
            onRetryFollow: {
                Task { await viewModel?.retryRelation() }
            },
            onOpenSpace: {
                pushSpace(FollowedUp(mid: detail.owner.mid, uname: detail.owner.name,
                    face: detail.owner.face, hasUpdate: false))
            },
            onOpenTag: { tag in
                openTagSearch(tag.tagName)
            },
            onShowSeason: {
                guard let season = detail.ugcSeason else { return }
                sheet = .init(content: .season(season))
            }, onShowParts: {
                guard detail.pages.count > 1 else { return }
                sheet = .init(content: .parts(.init(parts: detail.pages, coverURL: pageRoute?.secureCoverURL)))
            },
            onCopyBvid: { _ in
                feedback.show(String(localized: "已复制 BV 号"))
            },
            actionBar: actionBar).make(detail)
    }

    private func actionBar(_ detail: VideoDetail) -> some View {
        let relation = viewModel?.relation

        return VideoActionBar(
            likeCount: viewModel?.likeCount ?? detail.stat.like,
            coinCount: viewModel?.coinCount ?? detail.stat.coin,
            favoriteCount: viewModel?.favoriteCount ?? detail.stat.favorite,
            shareCount: detail.stat.share,
            isLiked: viewModel?.displayedIsLiked ?? (relation?.isLiked ?? false),
            isDisliked: relation?.isDisliked ?? false,
            isCoined: relation?.isCoined ?? false,
            isFavorited: relation?.isFavorited ?? false,
            shareURL: URL(string: "https://www.bilibili.com/video/\(detail.bvid)"),
            onLike: { Task { await viewModel?.toggleLike(isLoggedIn: account.isLoggedIn) } },
            onTriple: { Task { await viewModel?.tripleAction(isLoggedIn: account.isLoggedIn) } },
            onDislike: { Task { await viewModel?.toggleDislike(isLoggedIn: account.isLoggedIn) } },
            onCoin: { Task { await viewModel?.addCoin(isLoggedIn: account.isLoggedIn) } },
            onFavorite: {
                if relation?.isFavorited == true {
                    Task { await viewModel?.unfavoriteEverywhere(isLoggedIn: account.isLoggedIn) }
                } else {
                    presentFavoriteFolders()
                }
            },
            onPickFavoriteFolder: presentFavoriteFolders,
            onCache: showCacheSelection
        )
    }

    func showCacheSelection() {
        guard var route = store.route else { return }
        route.cid = store.activeCid
        sheet = .init(content: .download(route))
    }

    var onlineShareURL: URL? {
        guard pageOffline == nil, let route = pageRoute else { return nil }
        return URL(string: "https://www.bilibili.com/video/\(route.bvid)")
    }

    var onlineCacheAction: (() -> Void)? {
        guard pageOffline == nil else { return nil }
        return showCacheSelection
    }

    /// 详情加载好之后即可启用「发弹幕」；加载期间按钮常驻在位但变淡禁用。
    var sendDanmakuAction: (() -> Void)? {
        guard isActiveLayer, pageOffline == nil, viewModel?.detail != nil else { return nil }
        return openDanmakuComposer
    }

    /// 与 PiliPlus 一致：打开发弹幕面板时暂停，弹幕出现在暂停的那一刻，关掉面板后继续播放。
    private func openDanmakuComposer() {
        guard account.isLoggedIn else {
            viewModel?.actionMessage = String(localized: "请先登录")
            return
        }
        resumesAfterDanmaku = store.player?.isPlaying == true
        store.player?.pause()
        if isFullScreen {
            isShowingFullScreenDanmakuInput = true
        } else {
            isShowingDanmakuComposer = true
        }
    }

    private func sendDanmaku(_ text: String, mode: DanmakuMode) async throws {
        guard let detail = viewModel?.detail else { return }
        let player = store.player
        try await viewModel?.sendDanmaku(text, cid: store.activeCid ?? detail.cid,
                                        progress: player?.currentTime ?? 0, mode: mode.rawValue)
        player?.danmaku?.appendSent(text: text, mode: mode)
        feedback.show(String(localized: "弹幕已发送"))
    }

    /// 收藏夹选择弹窗要用当前账号的 mid 去查收藏夹，未登录或资料未就绪时提示而非弹出空白页。
    private func presentFavoriteFolders() {
        guard account.isLoggedIn else {
            viewModel?.actionMessage = String(localized: "请先登录")
            return
        }
        guard let mid = account.profile?.mid ?? account.accountID,
              let aid = viewModel?.detail?.aid else {
            feedback.show(String(localized: "账号信息暂未加载"))
            return
        }
        sheet = .init(content: .favoriteFolders(ownerMid: mid, videoAid: aid))
    }

    /// 当前这一集在合集里排第几，用于折叠行右侧的「12/41」。
    private func currentEpisodeIndex(in season: UgcSeason) -> Int? {
        guard let bvid = pageRoute?.bvid else { return nil }
        var offset = 0
        for section in season.sections ?? [] {
            let episodes = section.episodes ?? []
            if let index = episodes.firstIndex(where: { $0.bvid == bvid }) {
                return offset + index + 1
            }
            offset += episodes.count
        }
        return nil
    }

    /// 当前播放的分P排第几（从 1 开始），用于折叠行右侧的「P3/12」。
    private func currentPartIndex(in detail: VideoDetail) -> Int? {
        let cid = pageActiveCid ?? detail.cid
        guard let index = detail.pages.firstIndex(where: { $0.cid == cid }) else { return nil }
        return index + 1
    }
}
