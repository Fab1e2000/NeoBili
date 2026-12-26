import NeoBiliDomain
import SwiftUI
import UIKit

struct VideoLayoutChange: Equatable {
    let owner: UUID?
    let ratio: Double?
}

/// 隔离逐帧折叠距离的观察边界：滚动拖动仅失效本壳层，不重建 VideoPage、
/// 播放器子树、分段栏、简介组件或评论列表。
struct VideoCollapseShell<Video: View, DetailError: View, SectionBar: View, Pages: View>: View {
    let collapseMotion: VideoCollapseMotion
    let target: InlineVideoCollapseLayout
    let previousLayout: InlineVideoCollapseLayout
    let standardHeight: CGFloat
    let allowsCompact: Bool
    let allowsLoadingCompact: Bool
    let phase: InlineVideoPlaybackPhase
    let holdsLayout: Bool
    let resets: Bool
    let change: VideoLayoutChange
    let owner: UUID
    let layoutAnimation: Animation?
    let isFullScreen: Bool
    let geometrySize: CGSize
    let safeAreaInsets: EdgeInsets
    let store: NowPlayingStore
    let selectedSection: VideoPageSection
    let awaitsPageEntrance: Bool
    let player: PlayerViewModel?
    let themeFillColor: Color
    let contentCornerRadius: CGFloat
    let showsSectionBar: Bool
    let sectionBarHeight: CGFloat
    let detailErrorHeight: CGFloat
    let hasDetailError: Bool
    let canInteractWithVideoCollapse: Bool
    let spacePathEmpty: Bool
    let transitioningFullscreen: Bool
    let contentFade: Animation?
    let onExpand: () -> Void
    let video: Video
    let detailError: DetailError
    let sectionBar: SectionBar
    let pages: Pages

    private var targetDistance: CGFloat {
        guard !isFullScreen, !resets else { return 0 }
        if holdsLayout { return collapseMotion.distance }
        return collapseMotion.resolvedDistance(layout: target, previousLayout: previousLayout, phase: phase)
    }

    var body: some View {
        InlineVideoHeightTransition(height: target.expandedHeight, distance: targetDistance) { height, offset in
            let layout = InlineVideoCollapseLayout(expandedHeight: height, standardHeight: standardHeight,
                                                   allowsCompact: allowsCompact,
                                                   allowsLoadingCompact: allowsLoadingCompact)
            let hidden = !isFullScreen && layout.hidesVideo(for: offset)
            VStack(spacing: 0) {
                CollapsibleVideoSlot(
                    distance: offset,
                    layout: layout,
                    phase: phase,
                    isFullScreen: isFullScreen,
                    size: geometrySize,
                    content: video
                )
                .background {
                    VideoZoomRegionAnchor(
                        isBlocked: !spacePathEmpty || isFullScreen,
                        leadingReturnWidth: isFullScreen ? 0 : VideoZoomDismissPolicy.defaultLeadingReturnWidth
                    )
                        .allowsHitTesting(false)
                }

                if !isFullScreen {
                    // 悬浮玻璃胶囊固定在播放器下方，列表内容真正从下方滑过并由顶部柔化边缘自然过渡。
                    detailError
                    let effectiveBarHeight = showsSectionBar ? sectionBarHeight : 0
                    let canvasHeight = max(0, geometrySize.height + safeAreaInsets.bottom
                                           - layout.minimumHeight
                                           - (hasDetailError ? detailErrorHeight : 0))
                    ZStack(alignment: .top) {
                        ZStack {
                            if awaitsPageEntrance && selectedSection == .description {
                                // 系统 zoom 期间保持干净留白，动画停稳后再挂载滚动画布并整体淡入。
                                Color.clear
                                    .transition(.opacity)
                            } else {
                                VideoSectionCanvas(
                                    owner: owner,
                                    height: canvasHeight,
                                    minimumHeight: max(0, canvasHeight - effectiveBarHeight
                                                       - (layout.expandedHeight - layout.minimumHeight)
                                                       + layout.maximumDistance(for: phase)),
                                    // 原生列表持有逻辑折叠距离，顶部预留同时计入悬浮顶栏高度与本帧可见画幅。
                                    reservation: layout.containerHeight(for: offset) - layout.minimumHeight
                                        + effectiveBarHeight + collapseMotion.distance,
                                    selectedSection: selectedSection,
                                    enabled: canInteractWithVideoCollapse,
                                    store: store,
                                    motion: collapseMotion
                                ) {
                                    pages.environment(\.commentBottomInset, safeAreaInsets.bottom)
                                }
                                .transition(.opacity)
                            }
                        }
                        .animation(contentFade, value: awaitsPageEntrance)

                        if showsSectionBar {
                            NativeVideoSectionBar(content: sectionBar, edge: collapseMotion.topScrollEdge)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(uiColor: .systemBackground))
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: contentCornerRadius,
                                                      topTrailingRadius: contentCornerRadius, style: .continuous))
                    .background(alignment: .top) {
                        CollapsedThemeStrip(distance: offset, layout: layout, phase: phase,
                                            color: themeFillColor, height: contentCornerRadius)
                    }
                    // 简介和相关视频、评论区与视频画面盖同一条左缘死区，
                    // 防止边缘误触点开相关视频。
                    .leftEdgeTapDeadZone()
                    .opacity(transitioningFullscreen ? 0 : 1)
                    .transition(.opacity)
                }
            }
            // 内容真正延伸到下边缘；输入栏用实测安全区抬高，不留整条不透明底栏。
            .frame(width: geometrySize.width,
                   height: geometrySize.height + (isFullScreen ? 0 : safeAreaInsets.bottom),
                   alignment: .top)
            .overlay(alignment: .top) {
                if !isFullScreen {
                    CollapseChromeSlot(distance: offset, layout: layout, phase: phase,
                                       topInset: safeAreaInsets.top,
                                       player: player, onBack: store.goBack, onExpand: onExpand)
                }
            }
            .onChange(of: hidden, initial: true) { _, isHidden in
                collapseMotion.updatePresentation(isVideoHidden: isHidden, expandedHeight: height)
            }
            .onChange(of: height, initial: true) { _, currentHeight in
                collapseMotion.updatePresentation(isVideoHidden: hidden, expandedHeight: currentHeight)
            }
            .transaction(value: change) { $0.animation = nil }
            .transaction(value: owner) { $0.animation = nil }
        }
        .transaction(value: change) { transaction in
            if !transaction.disablesAnimations { transaction.animation = layoutAnimation }
        }
    }
}

/// 播放器与原生滚动列表共用插值后的高度，使顶部预留也跟随每一帧。
private struct InlineVideoHeightTransition<Content: View>: View, Animatable {
    nonisolated var height: CGFloat
    nonisolated var distance: CGFloat
    @ViewBuilder var content: (CGFloat, CGFloat) -> Content

    nonisolated var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(height, distance) }
        set {
            height = newValue.first
            distance = newValue.second
        }
    }

    var body: some View {
        content(height, distance)
            .transaction(value: animatableData) { $0.animation = nil }
    }
}

/// 详情尚未就绪时的留白页：首秒保持纯粹空白，超时后柔和淡入居中系统转圈。
struct VideoDescriptionLoadingBlank: View {
    let ownerID: UUID
    let hasError: Bool
    let consume: (CGFloat) -> CGFloat
    let canConsume: (CGFloat) -> Bool
    let contentFade: Animation?
    @Environment(\.videoScrollContext) private var geometry
    @State private var showsSpinner = false

    private struct SpinnerTaskKey: Equatable {
        let ownerID: UUID
        let hasError: Bool
    }

    var body: some View {
        ScrollView {
            Color.clear
                .frame(maxWidth: .infinity, minHeight: geometry?.minimumContentHeight ?? 0, alignment: .top)
                .background {
                    PausedVideoCollapseScroll(consume: consume, canConsume: canConsume, section: .description)
                        .allowsHitTesting(false)
                }
                .padding(.top, geometry?.reservation ?? 0)
        }
        .scrollBounceBehavior(.always, axes: .vertical)
        .overlay {
            if showsSpinner, !hasError {
                GeometryReader { proxy in
                    let hiddenTop = max(0, (geometry?.reservation ?? 0) - (geometry?.distance() ?? 0))
                    ProgressView()
                        .frame(width: proxy.size.width, height: max(0, proxy.size.height - hiddenTop))
                        .offset(y: hiddenTop)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .task(id: SpinnerTaskKey(ownerID: ownerID, hasError: hasError)) {
            showsSpinner = false
            guard !hasError else { return }
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, !hasError else { return }
            withAnimation(contentFade) { showsSpinner = true }
        }
    }
}

/// Keep the native paging targets in place. The first horizontal reveal mounts
/// the comment collection, which then retains its selection and reading position.
struct VisibleCommentsPage<Content: View>: View {
    let selected: Bool
    let entranceComplete: Bool
    @ViewBuilder var content: () -> Content
    @State private var hasBeenVisible = false

    var body: some View {
        ZStack {
            Color.clear
            if entranceComplete && (selected || hasBeenVisible) {
                content()
            }
        }
        .onScrollVisibilityChange(threshold: 0.01) { visible in
            if visible { hasBeenVisible = true }
        }
    }
}

private struct VideoSectionCanvas<Content: View>: View {
    let height: CGFloat
    let minimumHeight: CGFloat
    let reservation: CGFloat
    let selectedSection: VideoPageSection
    let enabled: Bool
    let topEdge: VideoTopScrollEdgeCoordinator
    let content: Content
    private let context: VideoScrollContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(owner: UUID, height: CGFloat, minimumHeight: CGFloat, reservation: CGFloat,
         selectedSection: VideoPageSection, enabled: Bool,
         store: NowPlayingStore, motion: VideoCollapseMotion, @ViewBuilder content: () -> Content) {
        self.height = height
        self.minimumHeight = minimumHeight
        self.reservation = reservation
        self.selectedSection = selectedSection
        self.enabled = enabled
        self.topEdge = motion.topScrollEdge
        self.content = content()
        context = motion.scrollContext(owner: owner, store: store, minimumHeight: minimumHeight, reservation: reservation, enabled: enabled)
    }

    var body: some View {
        VideoScrollCanvas(height: height, topEdge: topEdge,
                          content: content.environment(\.videoScrollContext, context))
            .onChange(of: enabled, initial: true) { _, value in context.enabled = value }
            .onChange(of: minimumHeight, initial: true) { _, value in context.minimumContentHeight = value }
            .onChange(of: reservation, initial: true) { _, value in context.reservation = value }
            .onChange(of: selectedSection) { _, section in
                context.synchronizeTopEdge(for: section, animated: !reduceMotion)
            }
    }
}

struct VideoSectionPager<Description: View, Comments: View>: View {
    @Binding var selection: VideoPageSection
    let showsComments: Bool
    let description: Description
    let comments: Comments

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                description.frame(maxHeight: .infinity).containerRelativeFrame(.horizontal)
                    .id(VideoPageSection.description)
                if showsComments {
                    comments.frame(maxHeight: .infinity).containerRelativeFrame(.horizontal)
                        .id(VideoPageSection.comments)
                }
            }
            .scrollTargetLayout()
        }
        .defaultScrollAnchor(showsComments && selection == .comments ? .trailing : .leading, for: .initialOffset)
        .scrollPosition(id: Binding(get: { selection }, set: {
            if let section = $0, section != selection { selection = section }
        }))
        .scrollTargetBehavior(.paging)
        .scrollIndicators(.hidden, axes: .horizontal)
    }
}

/// Isolate control overlay visibility from VideoPage.body so tapping to show/hide
/// player controls never rebuilds the description or comment collection views.
@MainActor @Observable
final class VideoControlsVisibilityBox {
    var isVisible = false
}

struct VideoPlaceholderControlsTapLayer: View {
    let visibility: VideoControlsVisibilityBox
    let isWaitingForPlayback: Bool

    var body: some View {
        Color.clear.contentShape(Rectangle())
            .onTapGesture { visibility.isVisible.toggle() }
        if !visibility.isVisible && !isWaitingForPlayback {
            ProgressView().tint(.white).allowsHitTesting(false)
        }
    }
}

struct VideoPlaceholderChromeOverlay: View {
    @Environment(\.applicationServices) private var services
    @Environment(AccountStore.self) private var account
    @Environment(ActionFeedback.self) private var feedback
    let visibility: VideoControlsVisibilityBox
    let isWaitingForPlayback: Bool
    let hasError: Bool
    let title: String
    let subtitle: String
    let isFullScreen: Bool
    let isCompact: Bool
    let safeAreaInsets: EdgeInsets
    let bvid: String?
    let onBack: () -> Void
    let onTogglePlayback: () -> Void
    let onToggleFullScreen: () -> Void
    let onToggleCompact: (() -> Void)?

    var body: some View {
        if visibility.isVisible || isWaitingForPlayback || hasError {
            PlayerGlassChrome(
                title: title,
                subtitle: subtitle,
                videoQualityControl: PlayerQualityControl(title: String(localized: "分辨率"),
                                                          accessibilityLabel: String(localized: "分辨率"),
                                                          options: [], selectedID: 0, isEnabled: false,
                                                          onSelect: { _ in }),
                canControlPlayback: isWaitingForPlayback && !hasError,
                isWaiting: !isWaitingForPlayback && !hasError,
                isFullScreen: isFullScreen, isCompact: isCompact,
                hasError: hasError,
                safeAreaInsets: safeAreaInsets,
                onBack: onBack,
                onTogglePlayback: onTogglePlayback,
                onToggleFullScreen: onToggleFullScreen, onToggleCompact: onToggleCompact,
                menuElements: {
                    guard let bvid else { return [] }
                    return [
                        UIAction(
                            title: String(localized: "稍后再看"),
                            image: UIImage(systemName: AppSymbol.watchLater)
                        ) { _ in
                            WatchLaterAction.add(aid: nil, bvid: bvid, services: services, account: account, feedback: feedback)
                        }
                    ]
                }
            )
        }
    }
}
