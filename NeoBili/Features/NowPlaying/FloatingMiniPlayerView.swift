import NeoBiliDomain
import SwiftUI

/// 应用内悬浮视频小窗内容视图：
/// - 卡片定位、拖动、弹簧吸附、键盘避让与圆角投影全部由 `FloatingMiniPlayerWindowController` 原生驱动；
/// - 本视图只负责视频画面、默认纯净展示、单击呼出控件（暂停/播放、回到视频页、关闭）与双击切换尺寸。
struct FloatingMiniPlayerView: View {
    @Environment(\.appThemeColor) private var themeColor
    let store: NowPlayingStore
    let castSession: CastSessionModel
    let positionStore: FloatingMiniPlayerPositionStore
    let pipCoordinator: SystemPiPCoordinator
    var onVisibilityChange: (Bool, Bool) -> Void = { _, _ in }
    var onLayoutInputsChange: (Bool) -> Void = { _ in }
    var onRegisterDragBeganHandler: (@escaping () -> Void) -> Void = { _ in }

    @State private var controlsVisible = false
    @State private var controlsAutoHideTask: Task<Void, Never>?

    private static let controlsAutoHideDelay: Duration = .seconds(3)
    private static let postResumeAutoHideDelay: Duration = .milliseconds(1500)

    private var isCasting: Bool { castSession.isCastModeActive }
    /// 是否挂载浮窗容器；进入应用外系统画中画期间必须保持挂载（仅视觉隐藏），避免 `AVPlayerLayer` 脱离窗口导致系统画中画中断。
    private var isMounted: Bool { store.showsInAppMiniPlayer }
    private var isVisuallyActive: Bool { isMounted && !pipCoordinator.isPiPActive }

    private var displayAspectRatio: Double? {
        store.livePlayer?.displayAspectRatio
            ?? store.activeSession?.displayAspectRatio
            ?? store.inlineAspectRatio
    }

    private var title: String {
        if isCasting, let castTitle = castSession.activeMedia?.title, !castTitle.isEmpty {
            return castTitle
        }
        return store.livePlayer?.room.title
            ?? store.detailViewModel?.detail?.title
            ?? store.route?.title
            ?? String(localized: "视频加载中")
    }

    private var isLoadingForControls: Bool {
        if isCasting {
            if case .connecting = castSession.phase { return true }
            return false
        }
        return store.isLoading || (store.livePlayer?.isBuffering ?? store.player?.isBuffering ?? false)
    }

    private var isPlayingForControls: Bool {
        if isCasting {
            return castSession.transportState.isPlaying
        }
        return store.isPlaying
    }

    private struct LayoutToken: Equatable {
        let sizePreset: MiniPlayerSizePreset
        let aspectBucket: Int
        let isCasting: Bool
    }

    private var layoutToken: LayoutToken {
        let bucket = displayAspectRatio.map { Int(($0 * 100).rounded()) } ?? 0
        return LayoutToken(
            sizePreset: positionStore.sizePreset,
            aspectBucket: bucket,
            isCasting: isCasting
        )
    }

    var body: some View {
        ZStack {
            if isMounted {
                cardContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            onRegisterDragBeganHandler {
                guard controlsVisible else { return }
                controlsVisible = false
                cancelControlsAutoHide()
            }
            onVisibilityChange(isMounted, isVisuallyActive)
            onLayoutInputsChange(false)
        }
        .onDisappear {
            cancelControlsAutoHide()
        }
        .onChange(of: isMounted) { _, mounted in
            if !mounted {
                controlsVisible = false
                cancelControlsAutoHide()
            }
            onVisibilityChange(mounted, isVisuallyActive)
            if mounted {
                onLayoutInputsChange(false)
            }
        }
        .onChange(of: isVisuallyActive) { _, active in
            if !active {
                controlsVisible = false
                cancelControlsAutoHide()
            }
            onVisibilityChange(isMounted, active)
        }
        .onChange(of: layoutToken) { _, _ in
            onLayoutInputsChange(isVisuallyActive)
        }
        .onChange(of: isPlayingForControls) { _, playing in
            guard controlsVisible else { return }
            if playing {
                scheduleControlsAutoHide(after: Self.postResumeAutoHideDelay)
            } else {
                cancelControlsAutoHide()
            }
        }
    }

    @ViewBuilder
    private var cardContent: some View {
        ZStack {
            if isCasting {
                castingCardSurface
            } else if let session = store.activeSession {
                Color.black
                PlayerSurface(
                    session: session,
                    videoAspect: displayAspectRatio ?? InlineVideoLayout.defaultAspectRatio,
                    presentation: .mini,
                    isHostActive: { isMounted }
                )
                .allowsHitTesting(false)
            } else {
                Color.black
            }

            // 单击呼出/收起控件，双击切换小窗尺寸（控件按钮在上方独立响应，不产生双击延迟）。
            Color.clear
                .contentShape(Rectangle())
                .gesture(cardTapGesture)
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(controlsVisible ? "隐藏小窗控件：\(title)" : "显示小窗控件：\(title)")
                .accessibilityIdentifier("miniPlayer.surface")

            if controlsVisible {
                controlsOverlay
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: controlsVisible)
    }

    private var cardTapGesture: some Gesture {
        TapGesture(count: 2)
            .onEnded { handleDoubleTapResize() }
            .exclusively(before: TapGesture(count: 1).onEnded { handleSingleTapControls() })
    }

    private var controlsOverlay: some View {
        let isLarge = positionStore.sizePreset == .large
        let cornerButtonSide: CGFloat = isLarge ? 32 : 28
        let cornerIconSize: CGFloat = isLarge ? 13 : 11
        let playButtonSide: CGFloat = isLarge ? 46 : 38
        let playIconSize: CGFloat = isLarge ? 19 : 16

        return ZStack {
            Color.black.opacity(0.36)
                .allowsHitTesting(false)

            // 居中播放 / 暂停按钮
            Button(action: handleTogglePlayback) {
                Group {
                    if isLoadingForControls {
                        ProgressView().controlSize(.small).tint(.white)
                    } else {
                        Image(systemName: isPlayingForControls ? "pause.fill" : "play.fill")
                    }
                }
                .font(.system(size: playIconSize, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: playButtonSide, height: playButtonSide)
                .background(.black.opacity(0.45), in: Circle())
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isPlayingForControls ? "暂停" : "播放")
            .accessibilityIdentifier("miniPlayer.playPause")

            // 顶角：关闭（左上）与回到视频页（右上）；直播角标仅在控件呼出时显示于左下角
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 6) {
                    Button(action: handleClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: cornerIconSize, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: cornerButtonSide, height: cornerButtonSide)
                            .background(.black.opacity(0.45), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isCasting ? "关闭投屏小窗" : "关闭小窗")
                    .accessibilityIdentifier("miniPlayer.close")

                    Spacer(minLength: 4)

                    Button(action: handleExpand) {
                        Image(systemName: "pip.exit")
                            .font(.system(size: cornerIconSize, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: cornerButtonSide, height: cornerButtonSide)
                            .background(.black.opacity(0.45), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isCasting ? "回到投屏：\(title)" : "回到视频页：\(title)")
                    .accessibilityIdentifier("miniPlayer.expand")
                }
                .padding(.top, 8)
                .padding(.horizontal, 8)

                Spacer(minLength: 0)

                if store.livePlayer != nil && !isCasting {
                    HStack {
                        Text("LIVE")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(AppTheme.liveColor.opacity(0.92), in: Capsule())
                            .allowsHitTesting(false)
                        Spacer(minLength: 0)
                    }
                    .padding(.bottom, 8)
                    .padding(.horizontal, 8)
                }
            }
        }
    }

    private var castingCardSurface: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.12, green: 0.13, blue: 0.18),
                    Color(red: 0.06, green: 0.07, blue: 0.10)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            VStack(spacing: 5) {
                Image(systemName: "tv.badge.wifi")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(themeColor)
                if let name = castSession.activeDevice?.name, !name.isEmpty {
                    Text(name)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                }
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            }
            .padding(.top, 4)
            .allowsHitTesting(false)
        }
        .environment(\.colorScheme, .dark)
    }

    private func handleSingleTapControls() {
        let nextVisible = !controlsVisible
        controlsVisible = nextVisible
        if nextVisible {
            if isPlayingForControls && !isLoadingForControls {
                scheduleControlsAutoHide(after: Self.controlsAutoHideDelay)
            } else {
                cancelControlsAutoHide()
            }
        } else {
            cancelControlsAutoHide()
        }
    }

    private func handleDoubleTapResize() {
        AppHaptics.selection()
        positionStore.toggleSize()
        if controlsVisible && isPlayingForControls && !isLoadingForControls {
            scheduleControlsAutoHide(after: Self.controlsAutoHideDelay)
        }
    }

    private func handleExpand() {
        cancelControlsAutoHide()
        controlsVisible = false
        store.expandFromMiniPlayer()
    }

    private func handleTogglePlayback() {
        if isCasting {
            Task { await castSession.togglePlayPause() }
        } else {
            store.togglePlayback()
        }
    }

    private func handleClose() {
        cancelControlsAutoHide()
        controlsVisible = false
        if isCasting {
            store.dismissCastMiniPlayer()
        } else {
            store.close()
        }
    }

    private func scheduleControlsAutoHide(after delay: Duration) {
        cancelControlsAutoHide()
        controlsAutoHideTask = Task { @MainActor in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard !Task.isCancelled, controlsVisible, isPlayingForControls, !isLoadingForControls else {
                return
            }
            controlsVisible = false
            controlsAutoHideTask = nil
        }
    }

    private func cancelControlsAutoHide() {
        controlsAutoHideTask?.cancel()
        controlsAutoHideTask = nil
    }
}
