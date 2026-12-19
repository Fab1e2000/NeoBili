import NeoBiliDomain
import SwiftUI

/// 动态详情页。点文字/图文动态本身，或者点任意动态的评论按钮进来。
///
/// 上半是动态原文（作者、正文、图片或视频卡片），下半接评论区，
/// 和官方客户端的动态详情页一个结构。
struct DynamicDetailView: View {
    @Environment(\.appThemeColor) private var themeColor
    let entry: DynamicEntry
    /// 点赞状态直接读写所属列表的 DynamicFeedModel：详情页点完返回
    /// 列表、或在列表点完再进详情，两边看到的是同一份本地叠加状态。
    let feed: DynamicFeedModel
    private let services: ApplicationServices

    @Environment(\.dismiss) private var dismiss
    @Environment(NowPlayingStore.self) private var nowPlaying
    @Environment(AccountStore.self) private var account
    @Environment(ActionFeedback.self) private var feedback
    @Environment(\.videoTransitionNamespace) private var videoTransition
    @ScaledMetric(relativeTo: .footnote) private var actionRowHeight: CGFloat = 20

    @State private var comments: CommentsViewModel
    @State private var isLiking = false
    @State private var commentsPosition = ScrollPosition(edge: .top)

    init(entry: DynamicEntry, feed: DynamicFeedModel, services: ApplicationServices) {
        self.entry = entry
        self.feed = feed
        self.services = services
        _comments = State(
            initialValue: CommentsViewModel(oid: entry.commentOid, type: entry.commentType, uploaderID: entry.authorMid,
                                           initialCount: entry.commentCount, services: services)
        )
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    content
                    actionRow

                    Divider()

                    if entry.hasComments {
                        CommentsList(viewModel: comments)
                        if comments.comments.isEmpty {
                            CommentsPlaceholder(viewModel: comments)
                                .padding(.vertical, 40)
                        }
                    } else {
                        ContentUnavailableView("这条动态没有评论区", systemImage: "bubble.slash")
                            .padding(.vertical, 40)
                    }
                }
            }
            .scrollPosition($commentsPosition)
            .scrollDismissesKeyboard(.interactively)
            .refreshable { if entry.hasComments { await comments.refresh() } }
            .onChange(of: comments.scrollRevision) { proxy.scrollTo(CommentSortHeader.scrollID, anchor: .top) }
            .background(Color(uiColor: .systemBackground))
            .navigationTitle("动态")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                    }
                    .tint(.primary)
                    .accessibilityLabel("关闭动态")
                }
            }
            // 详情页整屏都留给内容，底部标签栏收起来。
            .toolbarVisibility(.hidden, for: .tabBar)
            .imageViewerHost()
            .leftEdgeTapDeadZone()
            .commentComposer(viewModel: comments, enabled: entry.hasComments)
            .commentLinkHost(fallback: .externalSafari)
            .commentAuthorHost()
            .environment(\.commentBottomInset, 0)
            .task {
                if entry.hasComments {
                    await comments.loadInitial()
                }
            }
            .onAppear {
                OrientationController.enterPortrait()
            }
        }
        .environment(\.applicationServices, services)
    }

    // MARK: - 动态原文

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                BiliImage(url: entry.secureAvatarURL)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 40, height: 40)
                    .clipShape(Circle())

                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.authorName)
                        .font(.app(.subheadline, weight: .medium))
                        .lineLimit(1)

                    if !entry.publishedText.isEmpty {
                        Text(entry.publishedText)
                            .font(.app(.caption))
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, CommentLayout.pageHorizontalInset)
            .padding(.top, 12)

            if !entry.text.isEmpty {
                CommentEmoteText(
                    message: entry.text,
                    emotes: entry.emotes,
                    links: entry.links,
                    font: .app(.body),
                    textStyle: .body
                )
                    // 详情页不再截断，长文也一次看完。
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, CommentLayout.pageHorizontalInset)
                    .padding(.top, 12)
            }

            if !entry.images.isEmpty {
                images
            }

            if let vote = entry.vote {
                DynamicVoteCard(vote: vote, dynamicID: entry.id)
                    .padding(.horizontal, CommentLayout.pageHorizontalInset)
                    .padding(.top, 12)
            }

            if let video = entry.video {
                videoCard(video)
            }
        }
    }

    private var images: some View {
        TappableImageGrid(dynamicImages: entry.images, cornerRadius: 6)
            .padding(.horizontal, CommentLayout.pageHorizontalInset)
            .padding(.top, 12)
    }

    private func videoCard(_ video: FollowedVideo) -> some View {
        let shape = RoundedRectangle(cornerRadius: DynamicCardLayout.imageCornerRadius, style: .continuous)
        return Button {
            nowPlaying.open(
                VideoDetailRoute(
                    bvid: video.bvid,
                    cover: video.cover,
                    title: video.title,
                    artist: video.authorName, aid: video.aid, playbackEntry: .dynamicDetail,
                    dimension: video.dimension,
                    replyCount: entry.commentType == 1 ? entry.commentCount : nil
                ),
                from: "dynamic-detail-\(entry.id)-\(video.bvid)"
            )
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                VideoCoverThumbnail(
                    url: video.secureCoverURL,
                    duration: video.durationText,
                    playText: video.playText,
                    cornerRadius: DynamicCardLayout.imageCornerRadius,
                    bottomCornerRadius: 0
                )

                Text(video.title)
                    .font(.app(.subheadline, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.top, 8)
                    .padding(.bottom, 10)
            }
            .background(Color(uiColor: .tertiarySystemGroupedBackground), in: shape)
            .overlay {
                shape.stroke(
                    Color(uiColor: .separator).opacity(VideoListCardLayout.borderOpacity),
                    lineWidth: VideoListCardLayout.borderWidth
                )
            }
        }
        .buttonStyle(CardPressStyle(cornerRadius: DynamicCardLayout.imageCornerRadius))
        .padding(.horizontal, CommentLayout.pageHorizontalInset)
        .padding(.top, 12)
        .contextMenu {
            CopyBvidMenuButton(bvid: video.bvid)
            WatchLaterMenuButton(aid: video.aid > 0 ? video.aid : nil, bvid: video.bvid)
        }
        .videoTransitionSource("dynamic-detail-\(entry.id)-\(video.bvid)", in: videoTransition)
    }

    // MARK: - 转发 / 评论 / 点赞

    private var actionRow: some View {
        HStack(spacing: 0) {
            counter(icon: "arrow.2.squarepath", text: countText(entry.forwardCount, zero: String(localized: "转发")))
                .frame(maxWidth: .infinity)

            counter(icon: "bubble.left", text: countText(comments.displayCount, zero: String(localized: "评论")))
                .frame(maxWidth: .infinity)

            Button(action: toggleLike) {
                counter(
                    customIcon: feed.isLiked(entry) ? .like : .likeOutline,
                    text: countText(feed.likeCount(entry), zero: String(localized: "点赞")),
                    isHighlighted: feed.isLiked(entry)
                )
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("dynamic.detail.like")
        }
        .padding(.top, 14)
        .padding(.bottom, 12)
    }

    private func counter(
        icon: String? = nil,
        customIcon: AppCustomIcon? = nil,
        text: String,
        isHighlighted: Bool = false
    ) -> some View {
        HStack(spacing: 4) {
            if let customIcon {
                AppCustomIconView(customIcon, matching: .footnote)
            } else if let icon {
                Image(systemName: icon)
            }
            Text(text)
                .lineLimit(1)
                .monospacedDigit()
        }
        .font(.app(.footnote, weight: isHighlighted ? .semibold : .regular))
        .foregroundStyle(isHighlighted ? AnyShapeStyle(themeColor) : AnyShapeStyle(.secondary))
        .frame(height: actionRowHeight)
    }

    private func countText(_ count: Int, zero: String) -> String {
        count > 0 ? count.biliCountText : zero
    }

    private func toggleLike() {
        guard account.isLoggedIn else {
            feedback.show(String(localized: "请先登录"))
            return
        }
        guard !isLiking else { return }

        isLiking = true
        Task { @MainActor in
            defer { isLiking = false }
            if let message = await feed.toggleLike(entry, isLoggedIn: account.isLoggedIn) {
                feedback.show(message)
            }
        }
    }
}
