import NeoBiliDomain
import SwiftUI

struct HomeView: View {
    let isSelected: Bool
    @Environment(NowPlayingStore.self) private var nowPlaying
    @Environment(AccountStore.self) private var account
    @Environment(ActionFeedback.self) private var feedback
    @Environment(\.tabContentOpacity) private var tabContentOpacity
    @Environment(\.hidesPortraitVideos) private var hidesPortraitVideos
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    @State private var viewModel: HomeViewModel
    @State private var feedController = HomeFeedScrollController()
    /// 列表要避让的上下距离（状态栏 + 固定标题栏、标签栏），量好交给 UIKit 列表。
    @State private var safeInsets = EdgeInsets()
    @State private var shortcutTask: Task<Void, Never>?
    /// 刷新的三段式可视化统一由控制器负责：松手启动淡出，网络请求并行进行，
    /// 新内容等淡出结束后再落位。请求任务由控制器自己持有，列表内容变化不会取消它。
    @State private var refresh = ListRefreshController()
    /// 每次刷新加一，驱动每一行重新播落位动画。
    @State private var landingGeneration = 0
    @State private var refreshFailure: String?

    init(isSelected: Bool = true, filtering: VideoFilterDependencies = .live, viewModel: HomeViewModel? = nil) {
        self.isSelected = isSelected
        _viewModel = State(initialValue: viewModel ?? HomeViewModel(source: RecommendationSourcePreference.launched,
                                                                  filtering: filtering))
    }

    private var animatesExit: Bool {
        !reduceMotion && VideoCardAnimationSource.recommendation.supportedPhases.contains(.exit)
    }

    var body: some View {
        #if DEBUG
        let _ = SearchLatencyProbe.body("HomeView")
        #endif
        NavigationStack {
            feed
                .rootPageChrome(title: String(localized: "推荐"))
                .background(Color(uiColor: .systemGroupedBackground))
        }
            .task { await viewModel.loadInitial() }
            // 登录/退出/拿到 App 凭据后服务端会切到个性化/通用推流，
            // 这里保留旧内容、后台换成新批次，跟 PiliPlus 的行为一致。
            .onChange(of: HomeFeedAccount(accountID: account.accountID,
                                          hasAppCredential: account.hasAppCredential)) { _, current in
                refreshFailure = nil
                Task { await viewModel.refreshIfAccountChanged(to: current) }
            }
            .onAppear {
                // Returning to this tab always restores the app's portrait lock.
                OrientationController.enterPortrait()
            }
            .onTabReselected(.home, perform: scrollToTopOrRefresh)
            .sheet(item: $viewModel.sheet) { sheet in
                switch sheet {
                case .dynamic(let id):
                    RecommendedDynamicSheet(id: id)
                case .space(let up):
                    RecommendedSpaceSheet(up: up)
                }
            }
            // The official blacklist and local recommendation filter have separate removal paths.
            .alert("拉黑 UP 主", isPresented: Binding(get: { viewModel.pendingBlock != nil },
                                                   set: { if !$0 { viewModel.pendingBlock = nil } }),
                   presenting: viewModel.pendingBlock) { owner in
                Button("拉黑", role: .destructive) {
                    Task {
                        if let message = await viewModel.block(owner) { feedback.show(message) }
                    }
                }
                Button("点错了", role: .cancel) {}
            } message: { owner in
                Text("确定拉黑 \(owner.name)（\(String(owner.mid))）？")
            }
            .resolvePortraitVideos(viewModel.videos, batchID: landingGeneration) {
                await viewModel.loadReplacementPage()
                return viewModel.videos
            }
            .environment(\.videoFiltering, viewModel.filtering)
            .videoCardAnimationSource(.recommendation)
            .onChange(of: animatesExit) { _, enabled in
                // A settings change must also restore an already fading feed while
                // its request remains in flight.
                if !enabled { refresh.restoreContent() }
            }
    }

    private var feed: some View {
        ZStack {
            HomeFeedCollection(
                rows: viewModel.feedRows(hidingKnownPortraitVideos: hidesPortraitVideos),
                viewModel: viewModel,
                hidesPortraitVideos: hidesPortraitVideos,
                isRefreshing: refresh.isRefreshing,
                isInteractionEnabled: !(refresh.isRefreshing && refresh.contentOpacity < 1),
                exposureEnabled: isSelected && scenePhase == .active && !nowPlaying.isExpanded
                    && !nowPlaying.isServiceSheetPresented && viewModel.sheet == nil
                    && !refresh.isRefreshing && refresh.contentOpacity > 0.99 && tabContentOpacity > 0.99,
                inlinePlaybackEnabled: isSelected && scenePhase == .active && !nowPlaying.hasMedia
                    && viewModel.sheet == nil && !refresh.isRefreshing && refresh.contentOpacity > 0.99 && tabContentOpacity > 0.99,
                refreshDistance: HomeRefreshSettings.defaultDistance,
                controller: feedController,
                onRefresh: { startRefresh() },
                onOpenLastSeen: { startRefresh(scrollToTop: true) },
                safeInsets: safeInsets,
                contentOpacity: tabContentOpacity,
                // 补位时长与其他列表一致，减弱动态效果时直接移除。
                removalAnimationDuration: animatesExit ? RemovalFill.duration : nil
            )
            .opacity(animatesExit ? refresh.contentOpacity : 1)
            // 内容从状态栏、标题栏和标签栏下面滑过；被忽略的这段安全区量出来补进列表边距。
            .ignoresSafeArea()
            .onGeometryChange(for: EdgeInsets.self, of: \.safeAreaInsets) { safeInsets = $0 }

            // 加载、出错、全被过滤这些状态单独观察，isLoading 翻转时不重算整个列表。
            HomeFeedStatusOverlay(viewModel: viewModel, hidesPortraitVideos: hidesPortraitVideos,
                                  contentOpacity: tabContentOpacity) {
                startRefresh()
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let refreshFailure, !refresh.isRefreshing, !viewModel.videos.isEmpty {
                InlineLoadFailure(title: "推荐未能刷新", message: refreshFailure) {
                    startRefresh()
                }
                .background(.bar)
            }
        }
        // 左缘一小条是触控死区：点击不生效，避免滑动返回时误触卡片。
        .leftEdgeTapDeadZone()
    }

    /// 重复点「推荐」标签：不在顶部时回到顶部，已在顶部时刷新。
    private func scrollToTopOrRefresh() {
        guard !nowPlaying.isExpanded, !nowPlaying.isServiceSheetPresented,
              shortcutTask == nil, !refresh.isRefreshing else { return }
        if feedController.isAwayFromTop {
            feedController.scrollToTop(animated: true)
            // 回顶动画结束前忽略重复点击，避免误触发刷新。
            shortcutTask = Task {
                try? await Task.sleep(for: .milliseconds(300))
                shortcutTask = nil
            }
        } else {
            startRefresh()
        }
    }

    private func startRefresh(scrollToTop: Bool = false) {
        guard !refresh.isRefreshing, !viewModel.isLoading else { return }
        refreshFailure = nil
        let session = account.sessionID
        refresh.start(
            hasContent: !viewModel.videos.isEmpty,
            animatesExit: animatesExit,
            source: .recommendation,
            fetch: {
                // Keep existing content until the request is ready, including when
                // animation settings change in the middle of the request.
                await viewModel.refresh(staged: true, userInitiated: true)
                guard !Task.isCancelled, account.sessionID == session else { return false }
                refreshFailure = viewModel.videos.isEmpty ? nil : viewModel.errorMessage
                return viewModel.errorMessage == nil
            },
            commit: {
                // Commit data and restore opacity in one transaction. The individual
                // rows own their entry clocks; refreshing never waits for those clocks.
                if scrollToTop { feedController.scrollToTop(animated: false) }
                viewModel.commitStagedRefresh()
                landingGeneration += 1
            },
            discard: { viewModel.discardStagedRefresh() }
        )
    }
}

/// 首次加载、加载失败、全部被过滤时盖在列表上的状态。
private struct HomeFeedStatusOverlay: View {
    let viewModel: HomeViewModel
    let hidesPortraitVideos: Bool
    let contentOpacity: Double
    let onRefresh: () -> Void

    var body: some View {
        if viewModel.isLoading, viewModel.videos.isEmpty {
            HomeFeedSkeleton(leadingLargeCard: RecommendationSourcePreference.launched != .web)
                .opacity(contentOpacity)
        } else if let message = viewModel.errorMessage, viewModel.videos.isEmpty {
            ContentUnavailableView {
                Label("推荐加载失败", systemImage: "wifi.slash")
            } description: {
                Text(message)
            } actions: {
                Button("重试", action: onRefresh)
            }
        } else if !viewModel.videos.isEmpty,
                  !viewModel.hasVisibleVideos(hidingKnownPortraitVideos: hidesPortraitVideos) {
            if viewModel.videos.hasPendingVideoDimensions(hidesPortraitVideos, filtering: viewModel.filtering) {
                LoadingTaskAnchor()
            } else {
                ContentUnavailableView {
                    Label("没有可显示的视频", systemImage: "rectangle.slash")
                } actions: {
                    Button("刷新推荐", action: onRefresh)
                }
            }
        }
    }
}

struct HomeFeedSkeleton: View {
    let leadingLargeCard: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let coverSize = HomeCardLayout.coverSize(for: width)
            let rowStride = HomeCardLayout.cardHeight(for: width, dynamicTypeSize: dynamicTypeSize) + HomeCardLayout.rowSpacing
            let leadingRowHeight = leadingLargeCard
                ? HomeCardLayout.largeCardHeight(for: width, dynamicTypeSize: dynamicTypeSize) + HomeCardLayout.rowSpacing : 0
            let remainingHeight = max(0, geometry.size.height - HomeCardLayout.verticalInset - leadingRowHeight)
            let rowCount = Int(ceil(remainingHeight / rowStride))

            VStack(spacing: HomeCardLayout.rowSpacing) {
                if leadingLargeCard {
                    HomeFeedSkeletonCard(coverSize: HomeCardLayout.largeCoverSize(for: width), isLarge: true)
                }
                ForEach(0..<rowCount, id: \.self) { _ in
                    HStack(spacing: HomeCardLayout.columnSpacing) {
                        HomeFeedSkeletonCard(coverSize: coverSize)
                        HomeFeedSkeletonCard(coverSize: coverSize)
                    }
                }
            }
            .padding(.top, HomeCardLayout.verticalInset)
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
            .clipped()
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在加载推荐")
    }
}

private struct HomeFeedSkeletonCard: View {
    let coverSize: CGSize
    var isLarge = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let fill = Color(uiColor: .tertiarySystemFill)
        let detailsWidth = max(0, coverSize.width - 2 * HomeCardLayout.detailsHorizontalPadding)
        let fontSize = PreparedTitle.fontSize(for: dynamicTypeSize)
        let titleMetrics = PreparedTitle.metrics(fontSize: fontSize)
        let lineHeight = isLarge
            ? min(ceil(AppFont.uiFont(ofSize: fontSize, weight: .semibold).lineHeight), 28)
            : min(titleMetrics?.boxHeight ?? 40, 48) / 2
        let avatarSize = HomeCardLayout.avatarSize

        VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(fill)
                .frame(width: coverSize.width, height: coverSize.height)

            VStack(alignment: .leading, spacing: 7) {
                VStack(alignment: .leading, spacing: 0) {
                    Capsule().fill(fill)
                        .frame(width: detailsWidth * (isLarge ? 0.72 : 0.92), height: 8)
                        .frame(height: lineHeight)
                    if !isLarge {
                        Capsule().fill(fill)
                            .frame(width: detailsWidth * 0.62, height: 8)
                            .frame(height: lineHeight)
                    }
                }

                HStack(spacing: 4) {
                    Circle().fill(fill)
                        .frame(width: avatarSize.width, height: avatarSize.height)
                    Capsule().fill(fill)
                        .frame(width: max(0, detailsWidth - avatarSize.width - 4) * 0.42, height: 6)
                }
            }
            .padding(.leading, HomeCardLayout.detailsHorizontalPadding)
            .padding(.top, 8)
            .frame(width: coverSize.width,
                   height: isLarge ? HomeCardLayout.largeDetailsHeight(for: dynamicTypeSize)
                                   : HomeCardLayout.detailsHeight(for: dynamicTypeSize),
                   alignment: .topLeading)
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: HomeCardLayout.cardCornerRadius))
    }
}

enum HomeCardLayout {
    static let horizontalInset: CGFloat = 8
    static let columnSpacing: CGFloat = 8
    static let rowSpacing: CGFloat = 10
    static let verticalInset: CGFloat = 10
    /// 推荐封面保持 4:3。
    static let coverAspectRatio: CGFloat = 4.0 / 3.0
    static let cardCornerRadius: CGFloat = 7
    static let coverCornerRadius = cardCornerRadius
    /// 标题和 UP 主所在白色区域在默认字号下的高度。
    private static let baseDetailsHeight: CGFloat = 81
    private static let baseLargeDetailsHeight: CGFloat = 60
    static let avatarSize = CGSize(width: 16, height: 16)
    static let detailsHorizontalPadding: CGFloat = 8

    /// 文字区高度随动态字号缩放。`.xxxLarge` 时两行标题 + UP 主行需要 90pt 以上，
    /// 写死 81pt 会让底部头像和 UP 主名贴边或被裁切。
    static func detailsHeight(for dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        scaled(baseDetailsHeight, for: dynamicTypeSize)
    }

    static func largeDetailsHeight(for dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        max(baseLargeDetailsHeight, scaled(baseLargeDetailsHeight, for: dynamicTypeSize))
    }

    private static func scaled(_ base: CGFloat, for dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        return ceil(UIFontMetrics(forTextStyle: .subheadline).scaledValue(for: base, compatibleWith: traits))
    }

    static func titleWidth(for pageWidth: CGFloat) -> CGFloat {
        max(0, columnWidth(for: pageWidth) - detailsHorizontalPadding * 2)
    }

    static func columnWidth(for pageWidth: CGFloat) -> CGFloat {
        max(0, pageWidth - horizontalInset * 2 - columnSpacing) / 2
    }

    /// 封面的显示尺寸，列表预取按这个尺寸提前解码。
    static func coverSize(for pageWidth: CGFloat) -> CGSize {
        let width = columnWidth(for: pageWidth)
        return CGSize(width: width, height: width / coverAspectRatio)
    }

    /// 先根据屏幕宽度算出单列宽度，再加上 4:3 封面高度和文字区高度。
    static func cardHeight(for pageWidth: CGFloat, dynamicTypeSize: DynamicTypeSize = .large) -> CGFloat {
        coverSize(for: pageWidth).height + detailsHeight(for: dynamicTypeSize)
    }

    /// 「上次看到这里」分隔条的确定高度：一行（或折行后几行）文字加上下各 12pt 内边距。
    /// 高度由列表布局直接给定，不让格子自己量：自适应高度会在格子进出屏幕、进出安全区时
    /// 重新测量，内容尺寸随之变化，UIKit 为了稳住画面又去改滚动偏移，下面的内容就会被挪动。
    static func lastSeenHeight(for pageWidth: CGFloat, dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        let font = AppFont.preferred(.subheadline, traits: traits)
        let iconFont = AppFont.preferred(.subheadline, weight: .medium, traits: traits)
        let icon = UIImage(systemName: "arrow.clockwise", withConfiguration: UIImage.SymbolConfiguration(font: iconFont))
        let iconSize = icon?.size ?? CGSize(width: iconFont.pointSize, height: iconFont.lineHeight)
        let available = max(1, pageWidth - horizontalInset * 2 - ceil(iconSize.width) - 8)
        let text = String(localized: "上次看到这里 · 点击刷新") as NSString
        let textHeight = ceil(text.boundingRect(with: CGSize(width: available, height: .greatestFiniteMagnitude),
                                                options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                attributes: [.font: font], context: nil).height)
        return max(textHeight, ceil(iconSize.height)) + 24
    }

    static let largeCoverAspectRatio: CGFloat = 16 / 9
    static func largeCoverSize(for pageWidth: CGFloat) -> CGSize {
        let width = max(0, pageWidth - horizontalInset * 2)
        return CGSize(width: width, height: width / largeCoverAspectRatio)
    }

    static func largeCardHeight(for pageWidth: CGFloat, dynamicTypeSize: DynamicTypeSize = .large) -> CGFloat {
        largeCoverSize(for: pageWidth).height + largeDetailsHeight(for: dynamicTypeSize)
    }
}

/// 分隔本次刷新和上一次内容的扁平提示条，横跨两列。
struct LastSeenCard: View {
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.clockwise")
                .font(.app(.subheadline, weight: .medium))

            Text("上次看到这里 · 点击刷新")
                .font(.app(.subheadline))
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(.secondary)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: HomeCardLayout.cardCornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: HomeCardLayout.cardCornerRadius, style: .continuous)
                .stroke(Color(uiColor: .separator).opacity(0.18), lineWidth: 0.5)
        }
        .contentShape(RoundedRectangle(cornerRadius: HomeCardLayout.cardCornerRadius, style: .continuous))
        .accessibilityLabel("上次看到这里，点击刷新")
    }
}

struct HomeVideoCard: View {
    let video: VideoSummary
    /// 标题可用的宽度，用来取后台预排好的标题图（见 `PreparedTitle`）。
    let titleWidth: CGFloat
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VideoCoverThumbnail(
                url: video.secureCoverURL,
                duration: video.formattedDuration,
                playCount: video.stat.view,
                aspectRatio: HomeCardLayout.coverAspectRatio,
                cornerRadius: HomeCardLayout.coverCornerRadius,
                // 封面下缘紧贴着文字区，那两个角再圆就会割出一道缺口。
                bottomCornerRadius: 0
            )

            VStack(alignment: .leading, spacing: 7) {
                PreparedCardTitle(title: video.title, width: titleWidth)

                HStack(spacing: 4) {
                    BiliImage(url: video.secureAvatarURL, targetSize: HomeCardLayout.avatarSize)
                        .aspectRatio(contentMode: .fill)
                        .frame(width: HomeCardLayout.avatarSize.width, height: HomeCardLayout.avatarSize.height)
                        .clipShape(Circle())

                    Text(video.owner.name)
                        .font(.app(.caption2))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, HomeCardLayout.detailsHorizontalPadding)
            .padding(.top, 8)
            .padding(.bottom, 10)
            .frame(height: HomeCardLayout.detailsHeight(for: dynamicTypeSize), alignment: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // 白底直接画成圆角矩形，不裁剪整张卡：裁剪会让封面、文字、头像一起走
        // 离屏渲染。封面上面两个角由封面自己的圆角负责。
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: HomeCardLayout.cardCornerRadius, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: HomeCardLayout.cardCornerRadius, style: .continuous)
                .stroke(Color(uiColor: .separator).opacity(0.18), lineWidth: 0.5)
        }
        .contentShape(RoundedRectangle(cornerRadius: HomeCardLayout.cardCornerRadius, style: .continuous))
    }
}

#Preview {
    HomeView()
        .environment(NowPlayingStore())
        .environment(AccountStore())
        .environment(ActionFeedback())
}

#Preview("推荐卡片") {
    let video = VideoSummary(
        bvid: "BV1Preview", aid: 1, cid: 1,
        title: "示例视频标题，两行时会在这里换行，放不下的部分以省略号结尾",
        pic: "", desc: "", duration: 334, pubdate: 0,
        owner: VideoOwner(mid: 1, name: "示例 UP 主", face: ""),
        stat: VideoStat(view: 82_000, danmaku: 0, like: 0, favorite: 0, coin: 0, share: 0, reply: 0)
    )
    let width: CGFloat = 186
    VStack(spacing: HomeCardLayout.rowSpacing) {
        HStack(alignment: .top, spacing: HomeCardLayout.columnSpacing) {
            // 左：SwiftUI 版；右：列表实际使用的 UIKit 版。
            HomeVideoCard(video: video, titleWidth: width - HomeCardLayout.detailsHorizontalPadding * 2)
                .frame(width: width, height: width / HomeCardLayout.coverAspectRatio + HomeCardLayout.detailsHeight(for: .large))
            NativeHomeVideoCard(video: video, titleWidth: width - HomeCardLayout.detailsHorizontalPadding * 2)
                .frame(width: width)
        }
        LastSeenCard()
            .frame(width: width * 2 + HomeCardLayout.columnSpacing)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color(uiColor: .systemGroupedBackground))
}
