import NeoBiliDomain
import SwiftUI
import UIKit

/// Isolate 60-120Hz scrub position updates so dragging the timeline never
/// invalidates PlayerControlsOverlay or rebuilds Liquid Glass chrome.
@MainActor @Observable
private final class PlayerScrubProgressBox {
    var time: Double = 0
}

/// 原生按钮、菜单与滑杆组成媒体控制层；手势区域与稳定的视频渲染层分别管理。
struct PlayerControlsOverlay: View {
    @Environment(\.applicationServices) private var services
    @Environment(NowPlayingStore.self) private var nowPlaying: NowPlayingStore?
    @Environment(AccountStore.self) private var account
    @Environment(ActionFeedback.self) private var feedback
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.playbackModePreferences) private var modePreferences
    let viewModel: PlayerViewModel
    @Binding var controlsVisible: Bool
    let isFullScreen: Bool
    let onToggleFullScreen: () -> Void
    /// 全屏控件里的「发弹幕」。
    var onSendDanmaku: (() -> Void)? = nil
    var onToggleCompact: (() -> Void)? = nil
    var isCompact = false
    var controlsSafeAreaInsets = EdgeInsets()
    var onDismiss: (() -> Void)? = nil
    var videoTitle = ""
    var videoSubtitle = ""
    var shareURL: URL?
    var onCache: (() -> Void)? = nil
    var onCast: (() -> Void)? = nil
    var hasEpisodes = false
    var leadingReturnEdgeWidth: CGFloat = 0

    @State private var isScrubbing = false
    @State private var scrubBox = PlayerScrubProgressBox()
    @State private var isGestureSeeking = false
    @State private var seekTask: Task<Void, Never>?
    @State private var autoHide = PlayerControlsAutoHideController()
    @State private var isAddingWatchLater = false
    @AppStorage(DanmakuSettings.videoEnabledKey) private var danmakuEnabled = DanmakuSettings.defaultValue

    private var isWaiting: Bool { !viewModel.hasRenderedFirstFrame || viewModel.isLoading || viewModel.isBuffering }
    private var showsControls: Bool { controlsVisible || viewModel.errorMessage != nil }
    private var canControlPlayback: Bool { viewModel.hasRenderedFirstFrame && viewModel.errorMessage == nil && !viewModel.isLoading }
    // Defer observable reads to the timeline, storyboard warmup and seek start.
    // Reading currentTime here in the overlay body would invalidate all menus at 10Hz.
    private var progressSource: PlayerProgressSource {
        let scrubbing = isScrubbing
        let box = scrubBox
        return PlayerProgressSource(previewStore: viewModel.isOffline ? nil : viewModel.storyboardStore) {
            .init(position: scrubbing ? box.time : viewModel.currentTime,
                  duration: viewModel.duration, buffered: viewModel.bufferedTime,
                  previewVideo: viewModel.isOffline ? nil : VideoPreviewID(bvid: viewModel.bvid, cid: viewModel.cid),
                  chapters: viewModel.chapters)
        }
    }

    var body: some View {
        ZStack {
            if viewModel.errorMessage == nil {
                PlayerProgressGestureLayer(
                    progressSource: progressSource, isFullScreen: isFullScreen, chapters: viewModel.chapters,
                    canSeek: canControlPlayback,
                    canLongPress: canControlPlayback && viewModel.isPlaying,
                    leadingReturnEdgeWidth: leadingReturnEdgeWidth,
                    feedbackTopInset: controlsSafeAreaInsets.top,
                    onDoubleTap: togglePlayback,
                    onLongPressChanged: { active in
                        if active { viewModel.beginTemporaryDoubleSpeed() }
                        else { viewModel.endTemporaryDoubleSpeed() }
                    },
                    onTap: toggleControls, onToggleFullScreen: onToggleFullScreen,
                    onSeekChanged: { time in
                        guard canControlPlayback else { return }
                        isGestureSeeking = true
                        scrub(to: time)
                    },
                    onSeekEnded: { time in
                        isGestureSeeking = false
                        endScrub(at: time)
                    }, onSeekCancelled: {
                        isGestureSeeking = false
                        cancelScrub()
                    }
                )
                .id(ObjectIdentifier(viewModel))
            }
            if isWaiting, !showsControls {
                ProgressView().tint(.white)
                    .allowsHitTesting(false)
                    .accessibilityLabel("视频正在加载")
            }
            if showsControls {
                PlayerGlassChrome(
                    title: videoTitle, subtitle: videoSubtitle, shareURL: shareURL,
                    videoQualityControl: videoQualityControl, hiResControl: hiResControl,
                    playbackModeControl: playbackModeControl,
                    progressSource: progressSource,
                    isPlaying: viewModel.isPlaying, canControlPlayback: canControlPlayback, isWaiting: isWaiting,
                    isFullScreen: isFullScreen, isCompact: isCompact,
                    hasError: viewModel.errorMessage != nil, safeAreaInsets: controlsSafeAreaInsets,
                    isDanmakuEnabled: danmakuEnabled, showsDanmakuToggle: true,
                    onToggleDanmaku: { danmakuEnabled.toggle() },
                    onBack: { if isFullScreen { onToggleFullScreen() } else { onDismiss?() } },
                    onTogglePlayback: togglePlayback,
                    onToggleFullScreen: { onToggleFullScreen(); scheduleAutoHide() },
                    onSendDanmaku: onSendDanmaku,
                    onToggleCompact: compactAction,
                    onScrub: scrub(to:), onScrubEnd: endScrub(at:),
                    onMenuInteraction: keepControlsForMenu,
                    onMenuDismiss: endMenuInteraction,
                    menuElements: { playbackMenuElements() }
                )
                .opacity(isGestureSeeking ? 0 : 1)
                .allowsHitTesting(!isGestureSeeking)
                .transition(.opacity)
            }
        }
        .task(id: showsControls && canControlPlayback) {
            guard showsControls, canControlPlayback, !viewModel.isOffline else { return }
            await viewModel.storyboardStore.load(VideoPreviewID(bvid: viewModel.bvid, cid: viewModel.cid))
            await viewModel.storyboardStore.prepare(at: viewModel.currentTime)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: showsControls)
        .onChange(of: isFullScreen) { scheduleAutoHide(afterInteraction: false) }
        .onChange(of: viewModel.isPlaying) { scheduleAutoHide(afterInteraction: false) }
        .onChange(of: voiceOverEnabled) { scheduleAutoHide(afterInteraction: false) }
        .onChange(of: nowPlaying?.isVideoPageInteractionInProgress) { _, interacting in
            if interacting == true {
                resetTransientScrubState()
            } else if interacting == false {
                scheduleAutoHide(afterInteraction: false)
            }
        }
        .onDisappear {
            resetTransientScrubState()
            autoHide.cancel()
        }
    }

    private func playbackMenuElements() -> [UIMenuElement] {
        var elements: [UIMenuElement] = []

        if let onCast {
            elements.append(UIAction(
                title: String(localized: "投屏"),
                image: UIImage(systemName: "tv.badge.wifi")
            ) { _ in
                onCast()
                scheduleAutoHide()
            })
        }

        let speedOptions = PlaybackSpeed.options.map { option in
            UIAction(
                title: PlaybackSpeed.title(option),
                state: option == viewModel.playbackRate ? .on : .off
            ) { _ in
                viewModel.selectPlaybackRate(option)
                scheduleAutoHide()
            }
        }
        elements.append(UIMenu(
            title: String(localized: "播放倍速"),
            subtitle: PlaybackSpeed.title(viewModel.playbackRate),
            image: UIImage(systemName: "speedometer"),
            children: speedOptions
        ))

        if !viewModel.isOffline {
            let isWatchLaterDisabled = isAddingWatchLater || viewModel.bvid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            elements.append(UIAction(
                title: isAddingWatchLater ? String(localized: "正在加入稍后再看…") : String(localized: "稍后再看"),
                image: UIImage(systemName: AppSymbol.watchLater),
                attributes: isWatchLaterDisabled ? .disabled : []
            ) { _ in addToWatchLater() })
            if let onCache {
                elements.append(UIAction(
                    title: String(localized: "缓存"),
                    image: UIImage(systemName: "arrow.down.circle")
                ) { _ in onCache() })
            }
        } else if let subtitles = viewModel.offline?.subtitles, !subtitles.isEmpty {
            var subtitleActions: [UIMenuElement] = [
                UIAction(
                    title: String(localized: "关闭字幕"),
                    state: viewModel.selectedSubtitleID == nil ? .on : .off
                ) { _ in viewModel.selectedSubtitleID = nil }
            ]
            subtitleActions.append(contentsOf: subtitles.map { track in
                UIAction(
                    title: track.title,
                    state: viewModel.selectedSubtitleID == track.id ? .on : .off
                ) { _ in viewModel.selectedSubtitleID = track.id }
            })
            elements.append(UIMenu(
                title: String(localized: "字幕"),
                image: UIImage(systemName: "captions.bubble"),
                children: subtitleActions
            ))
        }

        var sleepChildren: [UIMenuElement] = PlayerViewModel.sleepOptions.map { sleepMenuAction($0) }
        sleepChildren.append(sleepMenuAction(.afterVideoEnd))
        if viewModel.isSleepTimerActive {
            let cancelAction = UIAction(
                title: String(localized: "取消定时"),
                attributes: .destructive
            ) { _ in
                viewModel.cancelSleepTimer()
                scheduleAutoHide()
            }
            sleepChildren.append(UIMenu(title: "", options: .displayInline, children: [cancelAction]))
        }
        elements.append(UIMenu(
            title: String(localized: "定时休眠"),
            image: UIImage(systemName: "moon.zzz"),
            children: sleepChildren
        ))

        return elements
    }

    private var playbackModeControl: PlayerPlaybackModeControl {
        PlayerPlaybackModeControl(
            loopEnabled: modePreferences.loopEnabled,
            autoAdvanceEnabled: modePreferences.autoAdvanceEnabled,
            autoAdvanceTitle: PlaybackModeSettings.autoAdvanceTitle(hasEpisodes: hasEpisodes),
            onToggleLoop: {
                modePreferences.toggleLoop()
                scheduleAutoHide()
            },
            onSetAutoAdvance: { enabled in
                modePreferences.setAutoAdvanceEnabled(enabled)
                scheduleAutoHide()
            }
        )
    }

    private var videoQualityControl: PlayerQualityControl {
        PlayerQualityControl(
            title: viewModel.selectedVideoQuality.map(PlaybackQuality.videoTitle) ?? String(localized: "分辨率"),
            accessibilityLabel: String(localized: "分辨率"),
            options: viewModel.availableVideoQualities.map { .init(id: $0, title: viewModel.videoQualityTitle($0)) },
            selectedID: viewModel.selectedVideoQuality ?? 0,
            isEnabled: !viewModel.availableVideoQualities.isEmpty && canControlPlayback && !isScrubbing,
            onSelect: { changeQuality(video: $0) }
        )
    }

    private var hiResControl: PlayerHiResControl? {
        guard !viewModel.isOffline,
              viewModel.availableAudioQualities.contains(PlaybackQuality.hiResAudioQuality) else {
            return nil
        }
        let isActive = viewModel.selectedAudioQuality == PlaybackQuality.hiResAudioQuality
        let fallbackAudio = viewModel.availableAudioQualities.first(where: { $0 != PlaybackQuality.hiResAudioQuality })
        return PlayerHiResControl(
            isActive: isActive,
            isEnabled: canControlPlayback && !isScrubbing && (isActive ? fallbackAudio != nil : true),
            onToggle: {
                if isActive {
                    guard let fallbackAudio else { return }
                    PlaybackQuality.setHiResEnabled(false)
                    changeQuality(audio: fallbackAudio)
                } else {
                    PlaybackQuality.setHiResEnabled(true)
                    changeQuality(audio: PlaybackQuality.hiResAudioQuality)
                }
            }
        )
    }

    private func addToWatchLater() {
        guard !isAddingWatchLater else { return }
        scheduleAutoHide()
        guard account.isLoggedIn else {
            feedback.show(String(localized: "请先登录"))
            return
        }
        let bvid = viewModel.bvid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bvid.isEmpty else { return }
        // 锁保留在控制层，菜单关闭或控制层自动隐藏后再次打开也不会重复提交。
        isAddingWatchLater = true
        let session = account.sessionID
        Task {
            defer { isAddingWatchLater = false }
            guard account.isLoggedIn, account.sessionID == session else { return }
            do {
                try await services.library.addWatchLater(aid: nil, bvid: bvid)
                guard account.sessionID == session else { return }
                feedback.show(String(localized: "已加入稍后再看"))
            } catch {
                guard account.sessionID == session, !error.isCancellation else { return }
                feedback.show(error.localizedDescription)
            }
        }
    }

    private var canAutoHideControls: Bool {
        controlsVisible && viewModel.isPlaying && !isScrubbing
            && !voiceOverEnabled && !UIAccessibility.isVoiceOverRunning
    }

    private func keepControlsForMenu() {
        autoHide.beginMenuInteraction {
            controlsVisible = true
        }
    }

    private func endMenuInteraction() {
        autoHide.endMenuInteraction(canAutoHide: canAutoHideControls) {
            controlsVisible = false
        }
    }

    private var compactAction: (() -> Void)? {
        guard let onToggleCompact else { return nil }
        return { onToggleCompact(); scheduleAutoHide() }
    }

    private func togglePlayback() {
        viewModel.togglePlayPause()
        scheduleAutoHide()
    }

    private func changeQuality(video: Int? = nil, audio: Int? = nil) {
        guard canControlPlayback, !isScrubbing else { return }
        autoHide.pauseAutoHide()
        Task {
            if let message = await viewModel.selectQuality(video: video, audio: audio) { feedback.show(message) }
            scheduleAutoHide()
        }
    }

    private func sleepMenuAction(_ option: PlayerViewModel.SleepOption) -> UIAction {
        UIAction(
            title: title(for: option),
            state: viewModel.selectedSleepOption == option ? .on : .off
        ) { _ in
            viewModel.setSleepTimer(option)
            scheduleAutoHide()
        }
    }

    private func title(for option: PlayerViewModel.SleepOption) -> String {
        switch option {
        case .afterVideoEnd: return String(localized: "本视频播完")
        case .minutes(let minutes):
            return minutes >= 60 && minutes % 60 == 0 ? String(localized: "\(minutes / 60) 小时") : String(localized: "\(minutes) 分钟")
        }
    }

    private func scrub(to time: Double) {
        guard canControlPlayback else { return }
        autoHide.clearMenuHold()
        seekTask?.cancel()
        if !isScrubbing { isScrubbing = true }
        scrubBox.time = time
    }

    private func endScrub(at time: Double) {
        guard canControlPlayback else { return }
        if !isScrubbing { isScrubbing = true }
        scrubBox.time = time
        seekTask?.cancel()
        seekTask = Task {
            await viewModel.seek(to: time)
            guard !Task.isCancelled else { return }
            isScrubbing = false
            scheduleAutoHide()
        }
    }

    private func cancelScrub() {
        seekTask?.cancel()
        seekTask = nil
        isScrubbing = false
        scheduleAutoHide()
    }

    private func resetTransientScrubState() {
        seekTask?.cancel()
        seekTask = nil
        isGestureSeeking = false
        isScrubbing = false
    }

    private func toggleControls() {
        controlsVisible.toggle()
        scheduleAutoHide()
    }

    private func scheduleAutoHide(afterInteraction: Bool = true) {
        autoHide.schedule(afterInteraction: afterInteraction, canAutoHide: canAutoHideControls) {
            controlsVisible = false
        }
    }
}
