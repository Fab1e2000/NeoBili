import NeoBiliDomain
import SwiftUI
import UIKit

struct LiveRoomView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.applicationServices) private var services
    @Environment(\.applicationStores) private var stores
    @Environment(AccountStore.self) private var account
    @Environment(ActionFeedback.self) private var feedback
    @Environment(\.castSession) private var castSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    private var keepsPlaybackOnDismiss = false
    private var onReturn: (() -> Void)?
    @State private var player: LivePlayerModel
    @State private var following = LiveRoomFollowModel()
    @State private var isIntroductionExpanded = false
    @State private var detailsHeaderHeight: CGFloat = 160
    @State private var isFullScreen = false
    @State private var orientationOwner = UUID()
    @State private var controlsVisible = false
    @State private var controlsSafeAreaInsets = EdgeInsets()
    @State private var requestedQuality: Int?
    @State private var autoHide = PlayerControlsAutoHideController()
    @State private var isCastPickerPresented = false
    @State private var isShareSheetPresented = false
    @State private var manualCastTarget: CastSessionModel.HandoffTarget?
    @State private var castSelectedQuality: Int?
    @State private var danmaku = LiveDanmakuModel()
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(DanmakuSettings.liveEnabledKey) private var liveDanmakuEnabled = DanmakuSettings.defaultValue

    init(room: LiveRoom) { _player = State(initialValue: LivePlayerModel(room: room)) }
    init(player: LivePlayerModel, keepsPlaybackOnDismiss: Bool = false,
         onReturn: (() -> Void)? = nil) {
        _player = State(initialValue: player)
        self.keepsPlaybackOnDismiss = keepsPlaybackOnDismiss
        self.onReturn = onReturn
    }

    private var followContext: LiveRoomFollowModel.Context {
        .init(mid: player.room.uid, sessionID: account.sessionID,
              isLoggedIn: account.isLoggedIn, accountID: account.accountID)
    }

    private var danmakuContext: LiveDanmakuModel.ConnectionContext {
        .init(roomID: player.danmakuRoomID, hasRenderedFirstFrame: player.hasRenderedFirstFrame,
              scenePhase: scenePhase)
    }

    private var shareURL: URL { URL(string: "https://live.bilibili.com/\(player.room.roomID)")! }
    private var castMediaID: String { player.castMediaID }
    private var isCastingCurrentLive: Bool { castSession?.isCasting(mediaID: castMediaID) == true }
    private var canControlPlayback: Bool {
        player.hasRenderedFirstFrame && player.errorMessage == nil && !player.isOffline
    }

    private var showsControls: Bool {
        controlsVisible || player.errorMessage != nil || player.isOffline
    }

    var body: some View {
        GeometryReader { geometry in
            let screenSize = CGSize(width: geometry.size.width,
                                    height: geometry.size.height + geometry.safeAreaInsets.top + geometry.safeAreaInsets.bottom)
            let ratio = player.errorMessage != nil || player.isOffline ? nil : player.displayAspectRatio
            let playerHeight = isFullScreen ? geometry.size.height : InlineVideoLayout.height(for: screenSize, aspectRatio: ratio)
            VStack(spacing: 0) {
                videoSurface
                    .frame(width: geometry.size.width, height: playerHeight)
                    .clipped()
                    .background {
                        VideoZoomRegionAnchor(
                            isBlocked: isFullScreen,
                            leadingReturnWidth: isFullScreen ? 0 : VideoZoomDismissPolicy.defaultLeadingReturnWidth
                        )
                            .allowsHitTesting(false)
                    }
                if !isFullScreen {
                    roomDetails(bottomInset: geometry.safeAreaInsets.bottom)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .leftEdgeTapDeadZone()
                }
            }
            .frame(width: geometry.size.width,
                   height: geometry.size.height + (isFullScreen ? 0 : geometry.safeAreaInsets.bottom),
                   alignment: .top)
        }
        .background(Color.black.ignoresSafeArea())
        .ignoresSafeArea(isFullScreen ? .all : [], edges: .all)
        .statusBarHidden(isFullScreen)
        .background { PlayerSafeAreaReader { controlsSafeAreaInsets = $0 }.allowsHitTesting(false) }
        .onAppear {
            following.bindRelationStore(stores.relations)
            if !keepsPlaybackOnDismiss { player.requestLoad(quality: requestedQuality) }
        }
        .task(id: followContext) {
            following.bindRelationStore(stores.relations)
            await following.load(followContext)
        }
        // 真实房间号在播放地址返回后才更新；跟着它（重）连弹幕服务器。
        // 列表常驻；飘幕开关只影响画面上的那层。
        .onChange(of: danmakuContext, initial: true) { previous, current in
            danmaku.updateConnection(from: previous, to: current)
        }
        .actionFeedbackOverlay()
        .onChange(of: player.isPlaying) { _, playing in
            scheduleHide(afterInteraction: false)
            if playing, isCastingCurrentLive || castSession?.isCastModeActive == true {
                player.pause()
            }
        }
        .task(id: "\(castMediaID)-\(manualCastTarget?.id.uuidString ?? "")") {
            guard let target = manualCastTarget else { return }
            if target.mediaID == castMediaID { await startCasting(to: target) }
            if manualCastTarget?.id == target.id { manualCastTarget = nil }
        }
        // 投屏模式下进入新的直播间，待直播流就绪后自动切换到当前投屏设备。
        .task(id: "\(castMediaID)-\(player.preferredCastCandidate()?.id ?? "")-\(castSession?.activeDevice?.id ?? "")") {
            guard let target = castSession?.handoffTarget(for: castMediaID),
                  player.preferredCastCandidate() != nil else { return }
            player.pause()
            await startCasting(to: target)
        }
        .onChange(of: voiceOverEnabled) { scheduleHide(afterInteraction: false) }
        .onChange(of: player.displayAspectRatio) { if isFullScreen { applyFullScreenOrientation() } }
        .onDisappear {
            autoHide.cancel()
            if !keepsPlaybackOnDismiss {
                player.stop()
            }
            danmaku.stop()
            OrientationController.endPlaybackOrientation(owner: orientationOwner)
        }
        .sheet(isPresented: $isCastPickerPresented) {
            if let castSession {
                CastDevicePickerSheet(
                    castSession: castSession,
                    mediaTitle: player.room.title,
                    onSelectDevice: { manualCastTarget = castSession.selectedTarget(for: castMediaID, device: $0) }
                )
                .appTextSize()
            }
        }
        .sheet(isPresented: $isShareSheetPresented) {
            LiveRoomShareSheet(url: shareURL)
                .appTextSize()
        }
    }

    private var videoSurface: some View {
        ZStack {
            Color.black
            PlayerSurface(session: player.session)
                .allowsHitTesting(false)
            if !player.hasRenderedFirstFrame, let cover = player.room.coverURL {
                BiliImage(url: cover).aspectRatio(contentMode: .fit)
            }
            // 全屏时弹幕直接铺在画面上；非全屏改用播放器下方的独立容器。
            if isFullScreen, liveDanmakuEnabled {
                LiveDanmakuFlowView(model: danmaku)
                    .padding(.top, isFullScreen ? controlsSafeAreaInsets.top : 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            if !isCastingCurrentLive {
                PlayerVerticalGestureLayer(
                    isFullScreen: isFullScreen, canSeek: false, canLongPress: false,
                    leadingReturnEdgeWidth: isFullScreen ? 0 : VideoZoomDismissPolicy.defaultLeadingReturnWidth,
                    feedbackTopInset: isFullScreen ? controlsSafeAreaInsets.top : 0,
                    onDoubleTap: {
                        guard canControlPlayback else { return }
                        togglePlayback()
                    },
                    onTap: {
                        controlsVisible.toggle()
                        scheduleHide()
                    },
                    onToggleFullScreen: toggleFullScreen
                )
            }
            if isFullScreen, liveDanmakuEnabled, let superChat = danmaku.superChats.first {
                SuperChatBanner(item: superChat) { danmaku.hideSuperChat(superChat.id) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(.leading, 25)
                    .padding(.bottom, 64)
                    .allowsHitTesting(!showsControls)
            }
            if (player.isLoading || player.isBuffering), !showsControls {
                ProgressView().tint(.white).allowsHitTesting(false)
            }
            if player.isOffline || player.errorMessage != nil {
                VStack(spacing: 8) {
                    Label(player.isRoundPlay ? "主播轮播中" : player.isOffline ? "主播暂未开播" : "直播连接中断",
                          systemImage: player.isRoundPlay ? "play.tv" : player.isOffline ? "moon.zzz" : AppSymbol.networkFailure)
                        .font(.app(.headline))
                    Button("重新连接", systemImage: "arrow.clockwise", action: reconnect)
                        .modifier(PlayerClearGlassButtonStyle())
                        .controlSize(.regular)
                }
                .foregroundStyle(.white)
                .environment(\.colorScheme, .dark)
            }
            if isCastingCurrentLive, let castSession {
                CastPlaybackOverlay(
                    castSession: castSession,
                    isFullScreen: isFullScreen,
                    safeAreaInsets: isFullScreen ? controlsSafeAreaInsets : EdgeInsets(),
                    videoQualityControl: castQualityControl,
                    supportsPlaybackMode: false,
                    onBack: { if isFullScreen { toggleFullScreen() } else { if let onReturn { onReturn() } else { dismiss() } } },
                    onSwitchDevice: { isCastPickerPresented = true },
                    onExitCast: exitCasting
                )
            } else if showsControls {
                PlayerGlassChrome(
                    title: player.room.title, subtitle: player.room.username, shareURL: shareURL,
                    videoQualityControl: qualityControl,
                    isPlaying: player.isPlaying,
                    canControlPlayback: canControlPlayback,
                    isWaiting: player.isLoading || player.isBuffering,
                    isLive: true, isFullScreen: isFullScreen,
                    hasError: player.errorMessage != nil || player.isOffline,
                    safeAreaInsets: isFullScreen ? controlsSafeAreaInsets : EdgeInsets(),
                    isDanmakuEnabled: liveDanmakuEnabled, showsDanmakuToggle: true,
                    onToggleDanmaku: { liveDanmakuEnabled.toggle() },
                    onBack: { if isFullScreen { toggleFullScreen() } else { if let onReturn { onReturn() } else { dismiss() } } },
                    onTogglePlayback: togglePlayback,
                    onToggleFullScreen: toggleFullScreen,
                    onMenuInteraction: { autoHide.beginMenuInteraction { controlsVisible = true } },
                    onMenuDismiss: { autoHide.endMenuInteraction(canAutoHide: canAutoHideControls) { controlsVisible = false } },
                    menuElements: {
                        let isCastDisabled = player.isOffline || player.preferredCastCandidate() == nil
                        return [
                            UIAction(
                                title: String(localized: "投屏"),
                                image: UIImage(systemName: "tv.badge.wifi"),
                                attributes: isCastDisabled ? .disabled : []
                            ) { _ in
                                isCastPickerPresented = true
                                scheduleHide()
                            },
                            UIAction(
                                title: String(localized: "重新连接"),
                                image: UIImage(systemName: "arrow.clockwise")
                            ) { _ in reconnect() },
                            UIAction(
                                title: String(localized: "分享直播间"),
                                image: AppCustomIcon.uiImage(.shareOutline)
                            ) { _ in
                                isShareSheetPresented = true
                                scheduleHide()
                            }
                        ]
                    }
                )
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: showsControls)
        .accessibilityIdentifier("live.player")
    }

    private var qualityControl: PlayerQualityControl {
        PlayerQualityControl(
            title: player.qualities.first { $0.id == player.selectedQuality }?.name ?? String(localized: "清晰度"),
            accessibilityLabel: String(localized: "清晰度"),
            options: player.qualities.map { .init(id: $0.id, title: $0.name) },
            selectedID: player.selectedQuality,
            isEnabled: !player.qualities.isEmpty && !player.isLoading && !player.isOffline,
            onSelect: { requestedQuality = $0; reconnect() }
        )
    }

    private func roomDetails(bottomInset: CGFloat) -> some View {
        GeometryReader { geometry in
            let bottomPadding = max(8, bottomInset)
            // 用剩余高度承载弹幕；长简介或小屏幕仍可滚动，并保留可用的弹幕视口。
            let panelHeight = max(200, geometry.size.height - detailsHeaderHeight - 14 - 14 - bottomPadding)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 14) {
                        LiveRoomOwnerRow(
                            room: player.room,
                            card: following.card,
                            isFollowing: following.displayedIsFollowing,
                            isLoading: following.isLoading,
                            isToggling: following.isToggling,
                            isOwnAccount: followContext.isOwnAccount,
                            onFollow: { setLiveFollow(true) },
                            onUnfollow: { setLiveFollow(false) },
                            onRetry: retryLiveFollow
                        )
                        LiveRoomIntroductionCard(room: player.room, isOffline: player.isOffline,
                                                 isRoundPlay: player.isRoundPlay,
                                                 hasConnectionError: player.errorMessage != nil,
                                                 isExpanded: $isIntroductionExpanded)
                        if let error = player.errorMessage {
                            Label(error, systemImage: AppSymbol.networkFailure)
                                .font(.app(.callout))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                        detailsHeaderHeight = $0
                    }
                    LiveDanmakuPanel(model: danmaku)
                        .frame(height: panelHeight)
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, bottomPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .scrollEdgeEffectHidden(true, for: .bottom)
        }
        .background(Color(uiColor: .systemBackground))
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: AppLayout.largeCornerRadius, topTrailingRadius: AppLayout.largeCornerRadius, style: .continuous))
        .background {
            UnevenRoundedRectangle(topLeadingRadius: AppLayout.largeCornerRadius, topTrailingRadius: AppLayout.largeCornerRadius, style: .continuous)
                .fill(Color(uiColor: .systemBackground))
                .ignoresSafeArea(edges: .bottom)
        }
    }

    private func setLiveFollow(_ targetFollow: Bool) {
        let context = followContext
        Task {
            guard context.isLoggedIn else { feedback.show(String(localized: "请先登录")); return }
            if let message = await following.setFollow(targetFollow, context) {
                feedback.show(message)
            }
        }
    }

    private func retryLiveFollow() {
        let context = followContext
        Task {
            await following.load(context, force: true)
            if let message = following.errorMessage { feedback.show(message) }
        }
    }

    private func reconnect() {
        autoHide.clearMenuHold()
        controlsVisible = true
        player.requestLoad(quality: requestedQuality)
    }

    private func togglePlayback() {
        player.togglePlayback()
        scheduleHide()
    }

    private func toggleFullScreen() {
        isFullScreen.toggle()
        if isFullScreen { applyFullScreenOrientation() }
        else { OrientationController.endPlaybackOrientation(owner: orientationOwner) }
        controlsVisible = true
        scheduleHide()
    }

    private func applyFullScreenOrientation() {
        let orientation = VideoFullscreenOrientation.preferred(for: player.displayAspectRatio)
        OrientationController.setPlaybackOrientation(
            orientation == .portrait ? .portrait : .landscape, owner: orientationOwner)
    }

    private var canAutoHideControls: Bool {
        controlsVisible && player.isPlaying && !voiceOverEnabled && !UIAccessibility.isVoiceOverRunning
    }

    private func scheduleHide(afterInteraction: Bool = true) {
        autoHide.schedule(afterInteraction: afterInteraction, canAutoHide: canAutoHideControls) {
            controlsVisible = false
        }
    }

    private var castQualityControl: PlayerQualityControl? {
        guard !player.qualities.isEmpty else { return nil }
        let selected = castSelectedQuality ?? player.selectedQuality
        let title = player.qualities.first { $0.id == selected }?.name ?? LiveQuality.defaultName(for: selected)
        return PlayerQualityControl(
            title: title,
            accessibilityLabel: String(localized: "直播投屏清晰度"),
            options: player.qualities.map { .init(id: $0.id, title: $0.name) },
            selectedID: selected,
            isEnabled: !player.qualities.isEmpty && !player.isOffline,
            onSelect: { switchCastLiveQuality(to: $0) }
        )
    }

    private func switchCastLiveQuality(to targetQuality: Int) {
        guard let castSession,
              castSession.isCastModeActive,
              !castSession.isSwitchingStream,
              targetQuality != (castSelectedQuality ?? player.selectedQuality) else { return }

        let roomID = player.danmakuRoomID
        let mediaID = castMediaID
        let title = player.room.title
        let subtitle = player.room.username

        Task {
            do {
                let playback = try await services.streaming.playback(roomID: roomID, quality: targetQuality)
                guard let candidate = playback.candidates.first(where: { $0.isHLS }) ?? playback.candidates.first else {
                    throw CastError.mediaUnavailable(String(localized: "该清晰度暂不可用"))
                }
                let request = candidate.castRequest(
                    mediaID: mediaID, title: title, subtitle: subtitle, roomID: roomID
                )
                let updated = await castSession.hotUpdateMedia(request)
                if updated {
                    castSelectedQuality = candidate.quality
                    let name = player.qualities.first { $0.id == candidate.quality }?.name
                        ?? LiveQuality.defaultName(for: candidate.quality)
                    feedback.show(String(localized: "已切换至 \(name)"))
                } else if let err = castSession.controlError {
                    feedback.show(err)
                }
            } catch {
                if !error.isCancellation {
                    feedback.show(error.localizedDescription)
                }
            }
        }
    }

    private func startCasting(to target: CastSessionModel.HandoffTarget) async {
        guard let castSession, target.mediaID == castMediaID, !Task.isCancelled else { return }
        let device = target.device
        guard let candidate = player.preferredCastCandidate() else {
            feedback.show(String(localized: "当前直播地址暂不可投屏"))
            return
        }
        let request = candidate.castRequest(
            mediaID: castMediaID, title: player.room.title, subtitle: player.room.username, roomID: player.danmakuRoomID
        )
        let started = await castSession.startHandoff(to: target, media: request)
        guard !Task.isCancelled else { return }
        if started {
            castSelectedQuality = candidate.quality
            player.pause()
            feedback.show(String(localized: "已投屏到 \(device.name)"))
        } else if castSession.isCasting(mediaID: target.mediaID),
                  castSession.activeDevice?.id == device.id,
                  case .error(let message) = castSession.phase {
            feedback.show(message)
        }
    }

    private func exitCasting() {
        guard let castSession else { return }
        Task { await player.resumeAfterCasting(in: castSession) }
    }

}

/// 直播画面上的按钮和播放器控件同时出现，跟着用透明变体，不和控件混用两种玻璃。
/// 带参数的玻璃按钮样式从 iOS 26.1 起才有，26.0 仍用默认样式。
private struct PlayerClearGlassButtonStyle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content.buttonStyle(.glass(.clear))
        } else {
            content.buttonStyle(.glass)
        }
    }
}

private struct LiveRoomShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
