import SwiftUI

/// 保存手势消费的逻辑距离，原生列表据此同步滚动偏移。
@MainActor @Observable
final class VideoCollapseMotion {
    var distance: CGFloat = 0 {
        didSet {
            let compact = distance > 0
            if isCompact != compact { isCompact = compact }
        }
    }
    /// 仅在跨过 0 阈值时翻转，避免控件层在逐帧拖动时反复失效。
    private(set) var isCompact = false
    /// 仅在画面完全收进标题条的边界翻转，避免逐帧重建播放器与弹幕视图。
    private(set) var isVideoHidden = false
    /// 插值中的展开高度，仅在画幅变化过渡期间更新；普通滚动拖动保持不变。
    private(set) var expandedHeight: CGFloat?

    func updatePresentation(isVideoHidden hidden: Bool, expandedHeight height: CGFloat) {
        if isVideoHidden != hidden { isVideoHidden = hidden }
        if expandedHeight != height { expandedHeight = height }
    }

    @ObservationIgnored let topScrollEdge = VideoTopScrollEdgeCoordinator()
    @ObservationIgnored private var context: VideoScrollContext?
    @ObservationIgnored private var contextOwner: UUID?
    func scrollContext(store: NowPlayingStore, minimumHeight: CGFloat, reservation: CGFloat, enabled: Bool) -> VideoScrollContext {
        let owner = store.descriptionScroll.id
        if contextOwner == owner, let context { return context }
        let context = VideoScrollContext(minimumContentHeight: minimumHeight, reservation: reservation,
            distance: { [weak self] in self?.distance ?? 0 }, isActive: { [weak store] section in
                store?.descriptionScroll.id == owner && store?.section == section
            }, topEdge: topScrollEdge)
        topScrollEdge.setReadingOffset(0, animated: false)
        context.enabled = enabled
        contextOwner = owner
        self.context = context
        return context
    }

    /// 当前布局下的实际折叠距离。布局刚变化、上一份布局还没更新的那一帧，
    /// 沿用旧布局换算可见高度，避免异步元数据与首帧不同拍时跳高。
    func resolvedDistance(layout: InlineVideoCollapseLayout,
                          previousLayout: InlineVideoCollapseLayout,
                          phase: InlineVideoPlaybackPhase) -> CGFloat {
        layout == previousLayout
            ? layout.constrainedDistance(distance, for: phase)
            : layout.rebasedDistance(distance, from: previousLayout, for: phase)
    }
}

/// 播放器的可见区域和裁切跟随本帧的布局。
struct CollapsibleVideoSlot<Content: View>: View {
    let distance: CGFloat
    let layout: InlineVideoCollapseLayout
    let phase: InlineVideoPlaybackPhase
    let isFullScreen: Bool
    let size: CGSize
    let content: Content

    var body: some View {
        let height = isFullScreen ? size.height : layout.containerHeight(for: distance)
        let progress = isFullScreen ? 0 : layout.visualProgress(for: distance, phase: phase)
        content
            .frame(width: size.width, height: height)
            .allowsHitTesting(progress == 0)
            .accessibilityHidden(progress > 0)
            .clipped()
            .contentShape(Rectangle())
    }
}

/// 收起后的覆盖层：返回、继续播放与整块染色都由同一段距离驱动。
struct CollapseChromeSlot: View {
    let distance: CGFloat
    let layout: InlineVideoCollapseLayout
    let phase: InlineVideoPlaybackPhase
    let topInset: CGFloat
    let player: PlayerViewModel?
    let onBack: () -> Void
    let onExpand: () -> Void

    var body: some View {
        InlineVideoCollapseOverlay(
            progress: layout.visualProgress(for: distance, phase: phase),
            videoHeight: layout.containerHeight(for: distance),
            topInset: topInset,
            player: player,
            onBack: onBack,
            onExpand: onExpand
        )
    }
}

/// 内容区顶部圆角后方的主题色填充，随折叠进度渐显。
struct CollapsedThemeStrip: View {
    let distance: CGFloat
    let layout: InlineVideoCollapseLayout
    let phase: InlineVideoPlaybackPhase
    let color: Color
    let height: CGFloat

    var body: some View {
        color
            .opacity(layout.visualProgress(for: distance, phase: phase))
            .frame(height: height)
            .allowsHitTesting(false)
    }
}
