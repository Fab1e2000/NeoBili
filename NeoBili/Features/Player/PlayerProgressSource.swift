import NeoBiliDomain
import SwiftUI

struct PlayerProgressSnapshot {
    let position: Double
    let duration: Double
    let buffered: Double
    var previewVideo: VideoPreviewID? = nil
    var chapters: [VideoChapter] = []
}

/// Pass the read operation, not a periodically changing snapshot, through chrome.
/// SwiftUI observes the model only in the leaf body that invokes this closure.
struct PlayerProgressSource {
    var previewStore: VideoStoryboardStore? = nil
    let read: @MainActor () -> PlayerProgressSnapshot
}

struct PlayerProgressGestureLayer: View {
    let progressSource: PlayerProgressSource
    let isFullScreen: Bool
    var chapters: [VideoChapter] = []
    var canSeek = true
    var canLongPress = false
    var leadingReturnEdgeWidth: CGFloat = 0
    var feedbackTopInset: CGFloat = 0
    var onDoubleTap: () -> Void = {}
    var onLongPressChanged: (Bool) -> Void = { _ in }
    let onTap: () -> Void
    let onToggleFullScreen: () -> Void
    let onSeekChanged: (Double) -> Void
    let onSeekEnded: (Double) -> Void
    let onSeekCancelled: () -> Void

    var body: some View {
        PlayerVerticalGestureLayer(
            isFullScreen: isFullScreen, seekProgress: {
                let progress = progressSource.read()
                return (progress.position, progress.duration)
            }, canSeek: canSeek, canLongPress: canLongPress,
            leadingReturnEdgeWidth: leadingReturnEdgeWidth,
            feedbackTopInset: feedbackTopInset, chapters: chapters,
            onDoubleTap: { if canSeek { onDoubleTap() } }, onLongPressChanged: onLongPressChanged,
            onTap: onTap, onToggleFullScreen: onToggleFullScreen,
            onSeekChanged: onSeekChanged, onSeekEnded: onSeekEnded, onSeekCancelled: onSeekCancelled
        )
    }
}
