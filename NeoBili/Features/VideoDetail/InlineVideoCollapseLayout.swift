import Foundation
import CoreGraphics

/// 内联播放器随消费的滚动距离连续缩小；比 1:1 更窄的竖屏在加载与播放阶段均可缩至标准 16:9 画幅，
/// 其余高于 16:9 的视频在加载与等待起播期间固定展开、开始播放后可缩至标准画幅，
/// 暂停后才允许继续收至控制条并逐渐染色。
struct InlineVideoCollapseLayout: Equatable {
    let expandedHeight: CGFloat
    let compactHeight: CGFloat
    let minimumHeight: CGFloat
    let allowsLoadingCompact: Bool

    var compactTravel: CGFloat { expandedHeight - compactHeight }

    init(
        expandedHeight: CGFloat,
        standardHeight: CGFloat,
        allowsCompact: Bool,
        allowsLoadingCompact: Bool = false
    ) {
        let expanded = expandedHeight.isFinite && expandedHeight > 0 ? expandedHeight : 0
        let minimum = min(56, expanded)
        let standard = standardHeight.isFinite && standardHeight > 0
            ? max(minimum, standardHeight)
            : expanded

        self.expandedHeight = expanded
        self.minimumHeight = minimum
        self.compactHeight = allowsCompact ? min(expanded, standard) : expanded
        self.allowsLoadingCompact = allowsCompact && allowsLoadingCompact
    }

    func maximumDistance(for phase: InlineVideoPlaybackPhase) -> CGFloat {
        switch phase {
        case .loading: allowsLoadingCompact ? compactTravel : 0
        case .playing: compactTravel
        case .paused: expandedHeight - minimumHeight
        }
    }

    func constrainedDistance(_ distance: CGFloat, for phase: InlineVideoPlaybackPhase) -> CGFloat {
        min(clampedDistance(distance), maximumDistance(for: phase))
    }

    /// Normal portrait resizing survives playback toggles. Only resuming from
    /// the compact-to-strip stage expands back to the full player.
    func distanceAfterPlaybackChange(_ distance: CGFloat, to phase: InlineVideoPlaybackPhase) -> CGFloat {
        if phase == .playing, clampedDistance(distance) > compactTravel { return 0 }
        return constrainedDistance(distance, for: phase)
    }

    /// 元数据或窗口尺寸变化时保留可见高度；已经缩至标准尺寸则继续停在新的标准尺寸。
    func rebasedDistance(_ distance: CGFloat, from previous: Self, for phase: InlineVideoPlaybackPhase) -> CGFloat {
        guard distance > 0, previous.expandedHeight > 0 else { return 0 }
        if previous.compactTravel > 0, abs(distance - previous.compactTravel) <= 0.5 {
            return compactTravel
        }
        let visibleHeight = previous.containerHeight(for: distance)
        return constrainedDistance(expandedHeight - visibleHeight, for: phase)
    }

    func containerHeight(for distance: CGFloat) -> CGFloat {
        expandedHeight - clampedDistance(distance)
    }

    /// A single scroll-derived value for the whole header's tint and compact
    /// controls. Do not animate it on a separate clock or also fade the video:
    /// one tint overlay already reveals the final solid control strip at 1.
    func visualProgress(for distance: CGFloat, phase: InlineVideoPlaybackPhase) -> Double {
        guard phase == .paused else { return 0 }
        let tintTravel = compactHeight - minimumHeight
        guard tintTravel > 0 else { return 0 }
        let tintDistance = max(0, clampedDistance(distance) - compactTravel)
        return Double(min(tintDistance / tintTravel, 1))
    }

    func hidesVideo(for distance: CGFloat) -> Bool {
        // Intermediate frames remain visible. Taps expand only after entering
        // the tinted collapse below compactHeight, before this visibility cutoff.
        visualProgress(for: distance, phase: .paused) == 1
    }

    private func clampedDistance(_ distance: CGFloat) -> CGFloat {
        guard !distance.isNaN else { return 0 }
        return min(max(0, distance), expandedHeight - minimumHeight)
    }
}
