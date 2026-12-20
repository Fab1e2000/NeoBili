import NeoBiliDomain
import SwiftUI
import UIKit
import MediaPlayer
import AVFAudio

/// 方向确认后锁定操作，使用增量位移，避免识别成功时突然跳变。
/// 参考 PiliPlus 3e6ac82 的 _onPanUpdate；控件仍位于此层上方。
struct PlayerVerticalGestureLayer: View {
    let isFullScreen: Bool
    var seekProgress: @MainActor () -> (position: Double, duration: Double) = { (0, 0) }
    var canSeek = true
    var canLongPress = false
    var leadingReturnEdgeWidth: CGFloat = 0
    var feedbackTopInset: CGFloat = 0
    var chapters: [VideoChapter] = []
    var onDoubleTap: () -> Void = {}
    var onLongPressChanged: (Bool) -> Void = { _ in }
    let onTap: () -> Void
    let onToggleFullScreen: () -> Void
    var onSeekChanged: (Double) -> Void = { _ in }
    var onSeekEnded: (Double) -> Void = { _ in }
    var onSeekCancelled: () -> Void = {}
    @AppStorage(PlayerGestureSettings.reverseKey) private var reversed = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var output = PlayerGestureOutput()
    @State private var zone: Zone?
    @State private var value: CGFloat = 0
    @State private var seek: PlayerSeekGestureState?
    @State private var isLongPressActive = false

    private enum Zone { case brightness, volume, fullscreen, seek }

    /// 左右两侧亮度与音量共用同一垂直调节行程，避免亮度比音量迟钝。
    static let verticalAdjustmentHeightFactor: CGFloat = 0.65
    static func adjustedVerticalValue(current: CGFloat, deltaY: CGFloat, viewportHeight: CGFloat) -> CGFloat {
        let travel = max(viewportHeight * verticalAdjustmentHeightFactor, 1)
        return min(max(current - deltaY / travel, 0), 1)
    }

    /// 中区上下滑进出全屏阈值：须明显越过 18pt 锁区阈值，杜绝轻微斜碰误触旋转。
    static func fullscreenSwipeThreshold(for viewportHeight: CGFloat) -> CGFloat {
        min(max(viewportHeight * 0.24, 48), 76)
    }

    var body: some View {
        GeometryReader { geometry in
            PlayerGestureInput(
                canLongPress: canLongPress,
                allowsHorizontalPan: canSeek,
                leadingReturnEdgeWidth: isFullScreen ? 0 : leadingReturnEdgeWidth,
                onTap: onTap,
                onDoubleTap: onDoubleTap,
                onLongPressChanged: { active in
                    if active {
                        isLongPressActive = true
                        onLongPressChanged(true)
                    } else {
                        endLongPress()
                    }
                },
                onDrag: { drag, ended in
                    update(drag, size: geometry.size)
                    if ended { finish(cancelled: false) }
                },
                onCancel: { finish(cancelled: true) }
            )
                .overlay(alignment: .top) {
                    feedback(in: geometry)
                }
                .background {
                    PlayerGestureOutputView(output: output)
                        .frame(width: 1, height: 1)
                        .clipped()
                        .opacity(0.001)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
        }
        .onChange(of: canLongPress) { _, enabled in if !enabled { endLongPress() } }
        .onChange(of: canSeek) { _, enabled in if !enabled { finish(cancelled: true) } }
        .onChange(of: isFullScreen) { finish(cancelled: true) }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { finish(cancelled: true) }
        }
        .onDisappear { finish(cancelled: true) }
    }

    @ViewBuilder
    private func feedback(in geometry: GeometryProxy) -> some View {
        // A gesture with no HUD must not ask SwiftUI to resolve the player's safe area.
        let placement = FeedbackPlacement(geometry: geometry, minimumTopInset: feedbackTopInset)
        if isLongPressActive {
            Label("2×", systemImage: "forward.fill")
                .font(.app(.callout)).monospacedDigit()
                .padding(12)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .modifier(placement)
        } else if let seek, zone == .seek {
            VStack(spacing: 6) {
                Label(seek.isCancelled ? "松开取消跳转" : (seek.delta >= 0 ? "快进" : "后退"),
                      systemImage: seek.isCancelled ? "xmark" : (seek.delta >= 0 ? "forward.fill" : "backward.fill"))
                Text("\(PlaybackTime.text(seek.target)) / \(PlaybackTime.text(seek.duration))")
                    .font(.app(.headline)).monospacedDigit()
                if let chapter = chapters.chapter(at: seek.target) {
                    Text(chapter.title).lineLimit(1).truncationMode(.tail)
                }
                Text(seek.isCancelled ? String(localized: "移回画面继续调整") : String(localized: "\(seek.delta >= 0 ? "+" : "−")\(Int(abs(seek.delta).rounded())) 秒 · 松开跳转"))
                    .font(.app(.caption))
                    .foregroundStyle(.secondary)
            }
            .font(.app(.subheadline))
            .padding(12)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .modifier(placement)
        } else if zone == .brightness || zone == .volume {
            Label("\(Int((value * 100).rounded()))%", systemImage: zone == .brightness ? "sun.max.fill" : "speaker.wave.2.fill")
                .font(.app(.callout)).monospacedDigit()
                .padding(12)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .modifier(placement)
        }
    }


    private struct FeedbackPlacement: ViewModifier {
        let geometry: GeometryProxy
        let minimumTopInset: CGFloat

        func body(content: Content) -> some View {
            content
                .environment(\.colorScheme, .dark)
                .padding(.top, max(minimumTopInset, geometry.safeAreaInsets.top)
                         + min(max(geometry.size.height * 0.06, 8), 24))
                .padding(.horizontal, 12)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func update(_ drag: PlayerGestureDrag, size: CGSize) {
        if zone == nil {
            let dx = abs(drag.translation.width)
            let dy = abs(drag.translation.height)
            guard max(dx, dy) >= 18 else { return }
            if dx > 2 * dy {
                guard canSeek else { return }
                let progress = seekProgress()
                guard let state = PlayerSeekGestureState(
                    position: progress.position, duration: progress.duration, width: size.width,
                    translation: drag.translation.width
                ) else { return }
                seek = state
                zone = .seek
                onSeekChanged(state.target)
            } else if dy > 2 * dx {
                let x = drag.startLocation.x / max(size.width, 1)
                zone = x < PlayerGestureSettings.defaultLeft ? .brightness : (x > PlayerGestureSettings.defaultRight ? .volume : .fullscreen)
                value = zone == .brightness ? output.brightness : output.volume
                if zone == .volume { output.beginVolumeGesture() }
            } else {
                return
            }
            output.direction = reversed ? -1 : 1
            output.beganFullscreen = isFullScreen
            output.fired = false
            output.lastTranslation = drag.translation
            output.lastVolumeUpdate = 0
            return
        }

        let dy = (drag.translation.height - output.lastTranslation.height) * output.direction
        output.lastTranslation = drag.translation
        switch zone {
        case .seek:
            seek?.update(translation: drag.translation.width, location: drag.location, height: size.height)
            if let seek { onSeekChanged(seek.target) }
        case .brightness:
            value = Self.adjustedVerticalValue(current: value, deltaY: dy, viewportHeight: size.height)
            output.setBrightness(value)
        case .volume:
            value = Self.adjustedVerticalValue(current: value, deltaY: dy, viewportHeight: size.height)
            let now = ProcessInfo.processInfo.systemUptime
            if now - output.lastVolumeUpdate >= 0.02 {
                output.setVolume(value)
                output.lastVolumeUpdate = now
            }
        case .fullscreen:
            let cumulativeDy = drag.translation.height * output.direction
            guard !output.fired, abs(cumulativeDy) >= Self.fullscreenSwipeThreshold(for: size.height) else { return }
            output.fired = true
            if output.beganFullscreen ? cumulativeDy > 0 : cumulativeDy < 0 {
                onToggleFullScreen()
            }
        case nil: break
        }
    }

    private func endLongPress() {
        guard isLongPressActive else { return }
        isLongPressActive = false
        onLongPressChanged(false)
    }

    private func finish(cancelled: Bool) {
        endLongPress()
        let completedZone = zone
        zone = nil
        output.fired = false
        if completedZone == .volume { output.setVolume(value) }
        output.endVolumeGesture()
        if completedZone == .seek, let seek {
            if cancelled || seek.isCancelled { onSeekCancelled() }
            else { onSeekEnded(seek.target) }
        }
        seek = nil
    }
}

/// The ordinary host supplies the scene for brightness. A volume view is only
/// in the window while a volume gesture owns the feedback; idle hardware keys
/// therefore use the system HUD.
@MainActor
final class PlayerGestureOutput {
    weak var view: UIView?
    private var volumeView: MPVolumeView?
    var lastTranslation: CGSize = .zero
    var direction: CGFloat = 1
    var fired = false
    var beganFullscreen = false
    var lastVolumeUpdate: TimeInterval = 0

    var brightness: CGFloat { view?.window?.windowScene?.screen.brightness ?? 0.5 }
    var volume: CGFloat { CGFloat(AVAudioSession.sharedInstance().outputVolume) }
    func setBrightness(_ value: CGFloat) { view?.window?.windowScene?.screen.brightness = value }

    func beginVolumeGesture() {
        guard volumeView == nil, let view, view.window != nil else { return }
        let control = MPVolumeView(frame: view.bounds)
        control.isUserInteractionEnabled = false
        control.accessibilityElementsHidden = true
        view.addSubview(control)
        volumeView = control
    }

    func setVolume(_ value: CGFloat) {
        guard let slider = volumeView?.subviews.compactMap({ $0 as? UISlider }).first else { return }
        slider.setValue(Float(value), animated: false)
        slider.sendActions(for: .valueChanged)
    }

    func endVolumeGesture() {
        volumeView?.removeFromSuperview()
        volumeView = nil
    }
}

struct PlayerGestureOutputView: UIViewRepresentable {
    let output: PlayerGestureOutput
    func makeCoordinator() -> PlayerGestureOutput { output }
    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        output.view = view
        return view
    }
    func updateUIView(_ view: UIView, context: Context) { output.view = view }
    static func dismantleUIView(_ view: UIView, coordinator: PlayerGestureOutput) {
        coordinator.endVolumeGesture()
        coordinator.view = nil
    }
}
