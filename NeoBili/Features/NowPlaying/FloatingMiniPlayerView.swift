import NeoBiliDomain
import SwiftUI

/// 应用内自绘可拖拽悬浮视频小窗：
/// - 点播/离线/直播直接复用同一 `AVPlayerLayer`（`presentation: .mini`），切入切出 0 卡顿；
/// - 默认纯净视频播放，无常驻按钮与暗角遮罩；
/// - 单击呼出/收起控件（暂停/播放、回到视频页、关闭），播放中自动淡出；
/// - 双击在标准与放大两档尺寸间平滑切换；单指自由拖动，松手磁性吸附到四个安全角落。
struct FloatingMiniPlayerView: View {
    let store: NowPlayingStore
    let castSession: CastSessionModel
    let positionStore: FloatingMiniPlayerPositionStore
    let pipCoordinator: SystemPiPCoordinator
    let onHitRectChange: (CGRect) -> Void
    var onVisibilityChange: (Bool, Bool) -> Void = { _, _ in }

    @State private var dragOffset: CGSize = .zero
    @State private var isDragging = false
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

    var body: some View {
        GeometryReader { geometry in
            let safeTop = geometry.safeAreaInsets.top
            let safeBottom = geometry.safeAreaInsets.bottom
            let fullSize = CGSize(
                width: geometry.size.width + geometry.safeAreaInsets.leading + geometry.safeAreaInsets.trailing,
                height: geometry.size.height + safeTop + safeBottom
            )
            let safeBounds = FloatingMiniPlayerLayout.safeBounds(
                in: fullSize,
                safeAreaTop: safeTop,
                safeAreaBottom: safeBottom
            )
            let targetFrame = FloatingMiniPlayerLayout.frame(
                for: positionStore.corner,
                in: fullSize,
                safeAreaTop: safeTop,
                safeAreaBottom: safeBottom,
                aspectRatio: displayAspectRatio,
                isCasting: isCasting,
                sizePreset: positionStore.sizePreset
            )
            let rawCenter = CGPoint(
                x: targetFrame.midX + dragOffset.width,
                y: targetFrame.midY + dragOffset.height
            )
            let activeCenter = isDragging
                ? FloatingMiniPlayerLayout.clampedCenter(rawCenter, cardSize: targetFrame.size, in: safeBounds)
                : CGPoint(x: targetFrame.midX, y: targetFrame.midY)
            let activeRect = CGRect(
                x: activeCenter.x - targetFrame.width / 2,
                y: activeCenter.y - targetFrame.height / 2,
                width: targetFrame.width,
                height: targetFrame.height
            )

            ZStack(alignment: .topLeading) {
                if isMounted {
                    cardContent
                        .frame(width: targetFrame.width, height: targetFrame.height)
                        .clipShape(RoundedRectangle(cornerRadius: FloatingMiniPlayerLayout.cornerRadius, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: FloatingMiniPlayerLayout.cornerRadius, style: .continuous)
                                .strokeBorder(.white.opacity(0.22), lineWidth: 0.5)
                                .allowsHitTesting(false)
                        }
                        .shadow(color: .black.opacity(0.32), radius: 14, x: 0, y: 6)
                        .scaleEffect(isDragging ? 1.03 : 1.0)
                        .position(activeCenter)
                        .gesture(dragGesture(targetFrame: targetFrame, safeBounds: safeBounds))
                }
            }
            .frame(width: fullSize.width, height: fullSize.height)
            .ignoresSafeArea()
            .animation(.spring(response: 0.34, dampingFraction: 0.82), value: positionStore.corner)
            .animation(.spring(response: 0.32, dampingFraction: 0.84), value: positionStore.sizePreset)
            .onAppear {
                onVisibilityChange(isMounted, isVisuallyActive)
                updateHitRect(isVisuallyActive ? activeRect : .zero)
            }
            .onDisappear {
                cancelControlsAutoHide()
            }
            .onChange(of: isMounted) { _, mounted in
                if !mounted {
                    dragOffset = .zero
                    isDragging = false
                    controlsVisible = false
                    cancelControlsAutoHide()
                }
                onVisibilityChange(mounted, isVisuallyActive)
                updateHitRect(isVisuallyActive ? activeRect : .zero)
            }
            .onChange(of: isVisuallyActive) { _, active in
                if !active {
                    controlsVisible = false
                    cancelControlsAutoHide()
                }
                onVisibilityChange(isMounted, active)
                updateHitRect(active ? activeRect : .zero)
            }
            .onChange(of: activeRect) { _, rect in
                updateHitRect(isVisuallyActive ? rect : .zero)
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
        .ignoresSafeArea()
    }

    private func updateHitRect(_ rect: CGRect) {
        positionStore.currentHitRect = rect
        onHitRectChange(rect)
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
            .onEnded {
                guard !isDragging else { return }
                handleDoubleTapResize()
            }
            .exclusively(before: TapGesture(count: 1).onEnded {
                guard !isDragging else { return }
                handleSingleTapControls()
            })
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
                            .background(.pink.opacity(0.88), in: Capsule())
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
                    .foregroundStyle(.tint)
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
    }

    private func dragGesture(targetFrame: CGRect, safeBounds: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .onChanged { value in
                if !isDragging {
                    isDragging = true
                    if controlsVisible {
                        controlsVisible = false
                        cancelControlsAutoHide()
                    }
                }
                dragOffset = value.translation
            }
            .onEnded { value in
                let predictedCenter = CGPoint(
                    x: targetFrame.midX + value.predictedEndTranslation.width,
                    y: targetFrame.midY + value.predictedEndTranslation.height
                )
                let snapped = FloatingMiniPlayerLayout.nearestCorner(to: predictedCenter, in: safeBounds)
                withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                    positionStore.corner = snapped
                    dragOffset = .zero
                    isDragging = false
                }
            }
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
        withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
            positionStore.toggleSize()
        }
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
