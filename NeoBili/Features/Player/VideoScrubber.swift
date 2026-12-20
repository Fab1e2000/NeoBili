import NeoBiliDomain
import SwiftUI

/// 播放时间的统一写法（`分:秒`），进度条和时间文字共用，避免两处显示不一致。
enum PlaybackTime {
    static func text(_ seconds: Double, minimumMinuteDigits: Int = 1) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return "0:00" }
        let total = Int(seconds)
        let minutes = total / 60
        let secs = total % 60
        var minText = String(minutes)
        if minimumMinuteDigits > minText.count {
            minText = String(repeating: "0", count: minimumMinuteDigits - minText.count) + minText
        }
        return secs < 10 ? "\(minText):0\(secs)" : "\(minText):\(secs)"
    }
}

/// iOS 26 原生无常驻滑块的媒体进度条：显示与触摸始终由同一个 SwiftUI Slider 管理。
/// 拖动时显示系统滑块，结束后恢复细轨道；仅结束拖动／辅助功能调节时实际 seek。
struct VideoScrubber: View {
    let position: Double
    let buffered: Double
    let duration: Double
    let onScrub: (Double) -> Void
    let onScrubEnd: (Double) -> Void
    var previewVideo: VideoPreviewID? = nil
    var chapters: [VideoChapter] = []
    let onEditingChanged: (Bool) -> Void
    @Environment(NowPlayingStore.self) private var nowPlaying: NowPlayingStore?
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var isEditing = false
    @State private var draft: Double = 0

    private var total: Double { duration.isFinite && duration > 0 ? duration : 1 }
    private func clamped(_ value: Double) -> Double { value.isFinite ? min(max(value, 0), total) : 0 }
    static func bufferedFraction(buffered: Double, duration: Double) -> CGFloat {
        guard buffered.isFinite, buffered > 0, duration.isFinite, duration > 0 else { return 0 }
        return CGFloat(min(max(buffered / duration, 0), 1))
    }

    var body: some View {
        Slider(value: Binding(
            get: { isEditing ? draft : clamped(position) },
            set: { value in
                draft = clamped(value)
                onScrub(draft)
                // VoiceOver/键盘可能只修改值，不进入手指拖动会话。
                if !isEditing { onScrubEnd(draft) }
            }
        ), in: 0...total, onEditingChanged: { editing in
            guard editing != isEditing else { return }
            if editing {
                draft = clamped(position)
            }
            isEditing = editing
            if !editing { onScrubEnd(draft) }
            onEditingChanged(editing)
        })
        .sliderThumbVisibility(isEditing ? .visible : .hidden)
        .controlSize(.small)
        .tint(.white)
        .frame(height: 48)
        .background {
            let fraction = Self.bufferedFraction(buffered: buffered, duration: duration)
            if fraction > 0 {
                ScrubberBufferedTrack(
                    fraction: fraction,
                    isEditing: isEditing,
                    layoutDirection: layoutDirection
                )
                .equatable()
            }
        }
        .overlay {
            if !chapters.isEmpty, duration.isFinite, duration > 0 {
                let currentPosition = isEditing ? draft : clamped(position)
                let visibleChapters = chapters.filter { $0.from > 0 && $0.from < duration }
                ScrubberChapterMarkers(
                    chapters: visibleChapters,
                    playedFlags: visibleChapters.map { $0.from <= currentPosition },
                    duration: duration,
                    isEditing: isEditing,
                    layoutDirection: layoutDirection
                )
                .equatable()
            }
        }
        .anchorPreference(key: VideoScrubPreviewPreference.self, value: .bounds) { anchor in
            guard isEditing, previewVideo != nil || !chapters.isEmpty else { return nil }
            return VideoScrubPreviewPosition(bounds: anchor, video: previewVideo, seconds: draft, duration: total)
        }
        .contentShape(Rectangle())
        .onChange(of: nowPlaying?.isVideoPageInteractionInProgress) { _, interacting in
            if interacting == true, isEditing {
                isEditing = false
                onEditingChanged(false)
            }
        }
        .onDisappear {
            if isEditing {
                isEditing = false
                onEditingChanged(false)
            }
        }
        .accessibilityLabel("播放进度")
        .accessibilityIdentifier("player.scrubber")
        .accessibilityValue(String(localized: "\(PlaybackTime.text(isEditing ? draft : position))，共 \(PlaybackTime.text(duration))"))
    }
}

private struct ScrubberChapterMarkers: View, Equatable {
    let chapters: [VideoChapter]
    let playedFlags: [Bool]
    let duration: Double
    let isEditing: Bool
    let layoutDirection: LayoutDirection

    var body: some View {
        Canvas { context, size in
            let inset: CGFloat = isEditing ? 9 : 3
            let trackWidth = max(0, size.width - inset * 2)
            for (index, chapter) in chapters.enumerated() {
                let offset = trackWidth * (chapter.from / duration)
                let x = layoutDirection == .rightToLeft ? size.width - inset - offset : inset + offset
                let marker = CGRect(x: x - 0.75, y: size.height / 2 - 2.5, width: 1.5, height: 5)
                let isPlayed = index < playedFlags.count && playedFlags[index]
                if isPlayed {
                    context.fill(Path(roundedRect: marker, cornerRadius: 0.75), with: .color(.black.opacity(0.62)))
                } else {
                    let halo = marker.insetBy(dx: -0.5, dy: -0.5)
                    context.fill(Path(roundedRect: halo, cornerRadius: 1.0), with: .color(.black.opacity(0.38)))
                    context.fill(Path(roundedRect: marker, cornerRadius: 0.75), with: .color(.white.opacity(0.90)))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct ScrubberBufferedTrack: View, Equatable {
    let fraction: CGFloat
    let isEditing: Bool
    let layoutDirection: LayoutDirection

    var body: some View {
        Canvas { context, size in
            let inset: CGFloat = isEditing ? 9 : 3
            let trackWidth = max(0, size.width - inset * 2)
            let filledWidth = trackWidth * min(max(fraction, 0), 1)
            guard filledWidth > 0.5 else { return }
            let trackHeight: CGFloat = isEditing ? 5.5 : 3.5
            let x = layoutDirection == .rightToLeft ? size.width - inset - filledWidth : inset
            let rect = CGRect(x: x, y: (size.height - trackHeight) / 2, width: filledWidth, height: trackHeight)
            context.fill(Path(roundedRect: rect, cornerRadius: trackHeight / 2), with: .color(.white.opacity(0.28)))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
