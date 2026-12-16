import NeoBiliDomain
import SwiftUI

/// 应用内自绘可拖拽悬浮视频小窗：
/// - 点播/离线/直播直接复用同一 `AVPlayerLayer`（`presentation: .mini`），切入切出 0 卡顿；
/// - 投屏期间以同款深色卡片呈现，点「×」只关闭浮窗而不打断电视投屏；
/// - 单指自由拖动，松手磁性吸附到四个安全角落；点击画面直接原生 zoom 展开回视频页。
struct FloatingMiniPlayerView: View {
    let store: NowPlayingStore
    let castSession: CastSessionModel
    let positionStore: FloatingMiniPlayerPositionStore
    let pipCoordinator: SystemPiPCoordinator
    let onHitRectChange: (CGRect) -> Void
    var onVisibilityChange: (Bool, Bool) -> Void = { _, _ in }

    @State private var dragOffset: CGSize = .zero
    @State private var isDragging = false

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
                isCasting: isCasting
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
            .onAppear {
                onVisibilityChange(isMounted, isVisuallyActive)
                updateHitRect(isVisuallyActive ? activeRect : .zero)
            }
            .onChange(of: isMounted) { _, mounted in
                if !mounted {
                    dragOffset = .zero
                    isDragging = false
                }
                onVisibilityChange(mounted, isVisuallyActive)
                updateHitRect(isVisuallyActive ? activeRect : .zero)
            }
            .onChange(of: isVisuallyActive) { _, active in
                onVisibilityChange(isMounted, active)
                updateHitRect(active ? activeRect : .zero)
            }
            .onChange(of: activeRect) { _, rect in
                updateHitRect(isVisuallyActive ? rect : .zero)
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

            // 点击视频主体展开回播放页（底层全覆盖热区，右上/右下按钮在其上方优先响应）。
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    guard !isDragging else { return }
                    store.expandFromMiniPlayer()
                }
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(isCasting ? "回到投屏：\(title)" : "展开视频：\(title)")
                .accessibilityIdentifier("miniPlayer.expand")

            // 顶部微弱渐变保障右上角关闭图标在亮画面上依然清晰。
            LinearGradient(
                colors: [.black.opacity(0.38), .clear, .black.opacity(0.42)],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)

            // 顶部信息与关闭按钮
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 6) {
                    if store.livePlayer != nil && !isCasting {
                        Text("LIVE")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.pink.opacity(0.88), in: Capsule())
                            .allowsHitTesting(false)
                    }
                    Spacer(minLength: 4)
                    Button(action: handleClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 26, height: 26)
                            .background(.black.opacity(0.55), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isCasting ? "关闭投屏小窗" : "关闭小窗")
                    .accessibilityIdentifier("miniPlayer.close")
                }
                .padding(.top, 6)
                .padding(.horizontal, 6)

                Spacer(minLength: 0)

                // 右下角播放/暂停控制
                HStack(alignment: .bottom) {
                    Spacer(minLength: 0)
                    Button(action: handleTogglePlayback) {
                        Group {
                            if isCasting {
                                if case .connecting = castSession.phase {
                                    ProgressView().controlSize(.mini).tint(.white)
                                } else {
                                    Image(systemName: castSession.transportState.isPlaying ? "pause.fill" : "play.fill")
                                }
                            } else if store.isLoading || (store.livePlayer?.isBuffering ?? store.player?.isBuffering ?? false) {
                                ProgressView().controlSize(.mini).tint(.white)
                            } else {
                                Image(systemName: store.isPlaying ? "pause.fill" : "play.fill")
                            }
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(.black.opacity(0.55), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isPlayingForControls ? "暂停" : "播放")
                    .accessibilityIdentifier("miniPlayer.playPause")
                }
                .padding(.bottom, 6)
                .padding(.trailing, 6)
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

    private var isPlayingForControls: Bool {
        if isCasting {
            return castSession.transportState.isPlaying
        }
        return store.isPlaying
    }

    private func dragGesture(targetFrame: CGRect, safeBounds: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .onChanged { value in
                isDragging = true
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

    private func handleTogglePlayback() {
        if isCasting {
            Task { await castSession.togglePlayPause() }
        } else {
            store.togglePlayback()
        }
    }

    private func handleClose() {
        if isCasting {
            store.dismissCastMiniPlayer()
        } else {
            store.close()
        }
    }
}
