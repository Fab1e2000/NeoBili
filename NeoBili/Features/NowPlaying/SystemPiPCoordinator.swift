import AVFoundation
import AVKit
import CoreMedia
import Foundation
import NeoBiliDomain
import Observation
import SwiftUI
import UIKit

/// 全局唯一的系统画中画（PiP）协调器：
/// 1. 点播、离线缓存与直播直接通过 `AVPictureInPictureController(playerLayer:)` 绑定当前会话的原生 `AVPlayerLayer`，
///    页内播放与系统画中画共用同一个硬件渲染图层，进出画中画与切出/回到 App 全程 0 卡顿、0 闪退；
/// 2. 应用内收起播放页时，将 `AVPlayerLayer` 宿主视图平滑停泊在根 `UIWindow` 底层，避免被导航栈卸载导致小窗中断；
/// 3. DLNA 投屏期间使用独立的 `AVSampleBufferDisplayLayer` 占位小窗外壳，切出 App 自动收起、点「×」不打断电视播放。
@MainActor
@Observable
final class SystemPiPCoordinator: NSObject {
    private(set) var isPiPActive = false
    private(set) var activeMode: PiPMode?

    @ObservationIgnored private weak var hostWindow: UIWindow?
    @ObservationIgnored private var parkingContainer: UIView?

    // 媒体画中画（直连原生 AVPlayerLayer）
    @ObservationIgnored private var mediaPiPController: AVPictureInPictureController?
    @ObservationIgnored private var mediaPossibleObservation: NSKeyValueObservation?
    @ObservationIgnored private weak var boundMediaSession: MPVPlayerSession?
    @ObservationIgnored private var boundMediaSessionID: ObjectIdentifier?

    // DLNA 投屏占位画中画（复用 AVSampleBufferDisplayLayer）
    @ObservationIgnored private var castHostView: CastPiPHostView?
    @ObservationIgnored private var castPiPController: AVPictureInPictureController?
    @ObservationIgnored private var castPossibleObservation: NSKeyValueObservation?
    @ObservationIgnored private var castTimebase: CMTimebase?

    @ObservationIgnored private weak var store: NowPlayingStore?
    @ObservationIgnored private weak var castSession: CastSessionModel?

    @ObservationIgnored private var pendingStartMode: PiPMode?
    @ObservationIgnored private var pendingStartTimeout: Task<Void, Never>?
    @ObservationIgnored private var wasRestoreRequested = false
    @ObservationIgnored private var programmaticStopInFlight = false
    @ObservationIgnored private var isScreenLocked = false
    @ObservationIgnored private var castPlaceholderDismissedByUser = false
    @ObservationIgnored private let castAudioOwner = UUID()
    @ObservationIgnored private var holdsCastAudioFocus = false

    override init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(
            self, selector: #selector(handleProtectedDataWillBecomeUnavailable),
            name: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil
        )
        center.addObserver(
            self, selector: #selector(handleProtectedDataDidBecomeAvailable),
            name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil
        )
        center.addObserver(
            self, selector: #selector(handleWillResignActive),
            name: UIApplication.willResignActiveNotification, object: nil
        )
        center.addObserver(
            self, selector: #selector(handleDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification, object: nil
        )
    }

    isolated deinit {
        NotificationCenter.default.removeObserver(self)
        mediaPossibleObservation?.invalidate()
        castPossibleObservation?.invalidate()
        pendingStartTimeout?.cancel()
        castHostView?.removeFromSuperview()
        parkingContainer?.removeFromSuperview()
    }

    func bind(store: NowPlayingStore, castSession: CastSessionModel?) {
        self.store = store
        self.castSession = castSession
        syncState()
    }

    func attach(to window: UIWindow) {
        hostWindow = window
        ensureParkingContainer(in: window)
        ensureCastPiPHost(in: window)
        syncState()
    }

    /// 每次播放状态、会话切换、展开状态、开关或投屏状态变化时同步原生画中画状态。
    func syncState() {
        guard let store else { return }
        if let window = hostWindow ?? activeKeyWindow() {
            hostWindow = window
            ensureParkingContainer(in: window)
            ensureCastPiPHost(in: window)
        }

        let miniEnabled = PlaybackWindowSettings.isEnabled(in: store.settingsDefaults)
        let isCasting = castSession?.isCastModeActive == true

        if !isCasting {
            castPlaceholderDismissedByUser = false
        }

        // 绑定或切换原生 AVPlayerLayer 的画中画控制器。
        bindMediaPiPIfNeeded(for: store.activeSession)

        // 切出应用自动画中画（仅在播放页、播放中、开启总开关且未投屏时允许）。
        let autoBackground = PiPPolicy.allowsAutomaticBackgroundPiP(
            miniPlayerEnabled: miniEnabled,
            hasMedia: store.hasMedia,
            isExpanded: store.isExpanded,
            isPlaying: store.isPlaying,
            isCasting: isCasting
        )
        mediaPiPController?.canStartPictureInPictureAutomaticallyFromInline = autoBackground
        mediaPiPController?.requiresLinearPlayback = (store.livePlayer != nil)

        if activeMode == .castingPlaceholder {
            if !isCasting {
                stopProgrammatically()
            } else {
                renderCastingPlaceholderFrame()
                syncCastTimebaseAndPlaybackState()
            }
        }
    }

    /// 应用内提交退出播放页时立刻调用，按统一策略启动系统画中画（幂等）。
    func startInAppPiPIfNeeded() {
        guard let store else { return }
        if let window = hostWindow ?? activeKeyWindow() {
            hostWindow = window
            ensureParkingContainer(in: window)
            ensureCastPiPHost(in: window)
        }
        let isCasting = castSession?.isCastModeActive == true
        let isActivelyPlaying = store.isPlaying || store.dismissalPlaybackPhase == .playing
        guard let mode = PiPPolicy.inAppDismissMode(
            miniPlayerEnabled: PlaybackWindowSettings.isEnabled(in: store.settingsDefaults),
            hasMedia: store.hasMedia,
            isPlaying: isActivelyPlaying,
            isLive: store.livePlayer != nil,
            isCasting: isCasting
        ) else { return }
        if mode == .castingPlaceholder {
            castPlaceholderDismissedByUser = false
        }
        startPiP(mode: mode)
    }

    /// 播放页完全退场后调用：确保处于小窗的 `AVPlayerLayer` 停泊在根窗口底层而不被释放。
    func ensureMediaParkedIfNeeded() {
        guard let store, !store.isExpanded, isPiPActive || pendingStartMode == .video || pendingStartMode == .live,
              let session = store.activeSession else { return }
        parkSessionView(session)
    }

    /// 主动停止当前画中画（打开新视频、展开同一视频、取消退出手势、关闭总开关、投屏切出 App 等场景）。
    func stopProgrammatically(resumingForegroundPage: Bool = false) {
        pendingStartMode = nil
        pendingStartTimeout?.cancel()
        pendingStartTimeout = nil
        releaseCastAudioFocusIfNeeded()

        if resumingForegroundPage, let session = boundMediaSession {
            session.surfacePresentation = .page
            session.setPiPActive(false)
        }

        if let media = mediaPiPController, media.isPictureInPictureActive {
            programmaticStopInFlight = true
            media.stopPictureInPicture()
            return
        }
        if let cast = castPiPController, cast.isPictureInPictureActive {
            programmaticStopInFlight = true
            cast.stopPictureInPicture()
            return
        }

        isPiPActive = false
        activeMode = nil
        programmaticStopInFlight = false
        boundMediaSession?.setPiPActive(false)
        store?.pipDidBecomeInactive()
    }

    // MARK: - 原生 AVPlayerLayer 绑定与窗口停泊

    private func bindMediaPiPIfNeeded(for session: MPVPlayerSession?) {
        let newID = session.map(ObjectIdentifier.init)
        guard newID != boundMediaSessionID else { return }

        let wasMediaPiPActive = isPiPActive && (activeMode == .video || activeMode == .live)
        if let old = boundMediaSession, old !== session {
            old.setPiPActive(false)
            if mediaPiPController?.isPictureInPictureActive == true {
                programmaticStopInFlight = true
                mediaPiPController?.stopPictureInPicture()
            }
        }

        mediaPossibleObservation?.invalidate()
        mediaPossibleObservation = nil
        mediaPiPController = nil
        boundMediaSession = session
        boundMediaSessionID = newID

        guard let session,
              !RuntimePolicy.isRegression,
              AVPictureInPictureController.isPictureInPictureSupported() else { return }

        let controller = AVPictureInPictureController(playerLayer: session.playerLayer)
        controller?.delegate = self
        mediaPiPController = controller

        mediaPossibleObservation = controller?.observe(\.isPictureInPicturePossible, options: [.new]) { [weak self] _, change in
            let possible = change.newValue == true
            Task { @MainActor [weak self] in
                guard let self, possible else { return }
                self.startPendingPiPIfPossible()
            }
        }

        // 若在小窗状态自动切集（如播完切下一个分 P），新会话自动接力小窗。
        if wasMediaPiPActive, let store, !store.isExpanded {
            parkSessionView(session)
            startPiP(mode: store.livePlayer != nil ? .live : .video)
        }
    }

    private func ensureParkingContainer(in window: UIWindow) {
        let container = parkingContainer ?? {
            let v = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 180))
            v.isUserInteractionEnabled = false
            v.isAccessibilityElement = false
            v.accessibilityElementsHidden = true
            v.backgroundColor = .clear
            return v
        }()
        parkingContainer = container
        if container.superview !== window {
            container.removeFromSuperview()
            window.insertSubview(container, at: 0)
        }
        let width = max(window.bounds.width, 160)
        let height = max(90, (width * 9.0 / 16.0).rounded())
        let targetFrame = CGRect(x: 0, y: window.safeAreaInsets.top, width: width, height: height)
        if container.frame != targetFrame {
            container.frame = targetFrame
        }
    }

    private func parkSessionView(_ session: MPVPlayerSession) {
        guard let window = hostWindow ?? activeKeyWindow() else { return }
        ensureParkingContainer(in: window)
        guard let container = parkingContainer else { return }

        let vc = session.viewController
        guard vc.view.superview !== container else { return }
        if vc.parent != nil {
            vc.willMove(toParent: nil)
            vc.view.removeFromSuperview()
            vc.removeFromParent()
        } else {
            vc.view.removeFromSuperview()
        }
        vc.view.translatesAutoresizingMaskIntoConstraints = true
        vc.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        vc.view.frame = container.bounds
        container.addSubview(vc.view)
    }

    // MARK: - DLNA 投屏占位小窗宿主

    private func ensureCastPiPHost(in window: UIWindow) {
        let host = castHostView ?? CastPiPHostView()
        castHostView = host
        if host.superview !== window {
            host.removeFromSuperview()
            window.insertSubview(host, at: 0)
        }
        let width = max(window.bounds.width, 160)
        let height = max(90, (width * 9.0 / 16.0).rounded())
        let targetFrame = CGRect(x: 0, y: window.safeAreaInsets.top, width: width, height: height)
        if host.frame != targetFrame {
            host.frame = targetFrame
        }

        if castPiPController == nil,
           !RuntimePolicy.isRegression,
           AVPictureInPictureController.isPictureInPictureSupported() {
            let layer = host.sampleBufferDisplayLayer
            layer.videoGravity = .resizeAspect
            installCastTimebase(on: layer)
            let source = AVPictureInPictureController.ContentSource(
                sampleBufferDisplayLayer: layer,
                playbackDelegate: self
            )
            let controller = AVPictureInPictureController(contentSource: source)
            controller.delegate = self
            controller.canStartPictureInPictureAutomaticallyFromInline = false
            controller.requiresLinearPlayback = true
            castPiPController = controller

            castPossibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.new]) { [weak self] _, change in
                let possible = change.newValue == true
                Task { @MainActor [weak self] in
                    guard let self, possible else { return }
                    self.startPendingPiPIfPossible()
                }
            }
        }
    }

    // MARK: - 启动与调度

    private func startPiP(mode: PiPMode) {
        if (isPiPActive || pendingStartMode == mode), activeMode == mode {
            if mode == .castingPlaceholder {
                renderCastingPlaceholderFrame()
                syncCastTimebaseAndPlaybackState()
            }
            return
        }
        activeMode = mode
        pendingStartMode = mode
        programmaticStopInFlight = false
        wasRestoreRequested = false

        switch mode {
        case .video, .live:
            releaseCastAudioFocusIfNeeded()
            if let session = store?.activeSession {
                bindMediaPiPIfNeeded(for: session)
                session.setPiPActive(true)
            }
            mediaPiPController?.requiresLinearPlayback = (mode == .live)
        case .castingPlaceholder:
            acquireCastAudioFocusIfNeeded()
            castPiPController?.requiresLinearPlayback = true
            renderCastingPlaceholderFrame()
            syncCastTimebaseAndPlaybackState()
        }

        startPendingPiPIfPossible()
    }

    private func startPendingPiPIfPossible() {
        guard let mode = pendingStartMode else { return }
        let controller: AVPictureInPictureController? = (mode == .castingPlaceholder)
            ? castPiPController
            : mediaPiPController
        guard let controller else { return }

        if controller.isPictureInPictureActive {
            pendingStartMode = nil
            pendingStartTimeout?.cancel()
            pendingStartTimeout = nil
            isPiPActive = true
            return
        }
        guard controller.isPictureInPicturePossible else {
            schedulePendingStartTimeout(for: mode)
            return
        }
        pendingStartMode = nil
        pendingStartTimeout?.cancel()
        pendingStartTimeout = nil
        controller.startPictureInPicture()
    }

    private func schedulePendingStartTimeout(for mode: PiPMode) {
        guard pendingStartTimeout == nil else { return }
        pendingStartTimeout = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled, let self, self.pendingStartMode == mode else { return }
            self.pendingStartTimeout = nil
            let controller = (mode == .castingPlaceholder) ? self.castPiPController : self.mediaPiPController
            if controller?.isPictureInPicturePossible == true {
                self.pendingStartMode = nil
                controller?.startPictureInPicture()
            } else {
                self.pendingStartMode = nil
                if mode == .castingPlaceholder {
                    self.releaseCastAudioFocusIfNeeded()
                }
            }
        }
    }

    private func renderCastingPlaceholderFrame() {
        guard let castSession, let layer = castHostView?.sampleBufferDisplayLayer else { return }
        let title = castSession.activeMedia?.title
            ?? store?.livePlayer?.room.title
            ?? store?.detailViewModel?.detail?.title
            ?? store?.route?.title
            ?? String(localized: "投屏播放中")
        let isPlaying = castSession.transportState.isPlaying
        let isConnecting = castSession.phase == .connecting
        guard let sample = PiPSampleBufferBuilder.makeCastingPlaceholderSampleBuffer(
            title: title,
            deviceName: castSession.activeDevice?.name,
            isPlaying: isPlaying,
            isConnecting: isConnecting
        ) else { return }
        let renderer = layer.sampleBufferRenderer
        if renderer.status == .failed {
            renderer.flush()
        }
        renderer.enqueue(sample)
    }

    private func installCastTimebase(on layer: AVSampleBufferDisplayLayer) {
        var created: CMTimebase?
        if CMTimebaseCreateWithSourceClock(
            allocator: kCFAllocatorDefault,
            sourceClock: CMClockGetHostTimeClock(),
            timebaseOut: &created
        ) == noErr, let created {
            CMTimebaseSetTime(created, time: .zero)
            CMTimebaseSetRate(created, rate: 0)
            layer.controlTimebase = created
            castTimebase = created
        }
    }

    private func syncCastTimebaseAndPlaybackState() {
        if let castTimebase {
            let isPlaying = castSession?.transportState.isPlaying == true
            CMTimebaseSetRate(castTimebase, rate: isPlaying ? 1 : 0)
        }
        castPiPController?.invalidatePlaybackState()
    }

    private func activeKeyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
            ?? UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first
    }

    private func acquireCastAudioFocusIfNeeded() {
        guard !holdsCastAudioFocus else { return }
        holdsCastAudioFocus = true
        PlaybackAudioSession.shared.acquire(castAudioOwner)
    }

    private func releaseCastAudioFocusIfNeeded() {
        guard holdsCastAudioFocus else { return }
        holdsCastAudioFocus = false
        PlaybackAudioSession.shared.release(castAudioOwner)
    }

    // MARK: - 系统生命周期通知

    @objc private func handleProtectedDataWillBecomeUnavailable() {
        isScreenLocked = true
    }

    @objc private func handleProtectedDataDidBecomeAvailable() {
        isScreenLocked = false
    }

    @objc private func handleWillResignActive() {
        if PiPPolicy.shouldDismissOnAppBackground(activeMode: activeMode) {
            stopProgrammatically()
        }
    }

    @objc private func handleDidBecomeActive() {
        isScreenLocked = false
        guard let store else { return }
        if isPiPActive, activeMode == .video || activeMode == .live, store.isExpanded {
            // 在视频/直播页直接切出应用自动进入画中画后，若点击 App 图标回到该页，自动无缝接回页内画面。
            stopProgrammatically(resumingForegroundPage: true)
            return
        }
        if castSession?.isCastModeActive == true,
           !store.isExpanded,
           !castPlaceholderDismissedByUser,
           !isPiPActive {
            startPiP(mode: .castingPlaceholder)
        } else {
            syncState()
        }
    }
}

// MARK: - AVPictureInPictureControllerDelegate

extension SystemPiPCoordinator: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerWillStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        let controllerID = ObjectIdentifier(pictureInPictureController)
        MainActor.assumeIsolated {
            guard let store else { return }
            wasRestoreRequested = false
            programmaticStopInFlight = false
            isPiPActive = true

            if let cast = castPiPController, ObjectIdentifier(cast) == controllerID {
                activeMode = .castingPlaceholder
            } else {
                let mode: PiPMode = store.livePlayer != nil ? .live : .video
                activeMode = mode
                store.activeSession?.setPiPActive(true)
            }
            store.pipDidBecomeActive()
        }
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        let controllerID = ObjectIdentifier(pictureInPictureController)
        MainActor.assumeIsolated {
            guard let store else { return }
            // 应用内退场时，等系统完成画中画浮起后把 AVPlayerLayer 视图停泊到根窗口，避免页面销毁导致图层脱离窗口。
            if let media = mediaPiPController,
               ObjectIdentifier(media) == controllerID,
               !store.isExpanded,
               let session = store.activeSession {
                parkSessionView(session)
            }
        }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: any Error
    ) {
        MainActor.assumeIsolated {
            isPiPActive = false
            activeMode = nil
            pendingStartMode = nil
            boundMediaSession?.setPiPActive(false)
            releaseCastAudioFocusIfNeeded()
            store?.pipDidBecomeInactive()
        }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        nonisolated(unsafe) let finish = completionHandler
        MainActor.assumeIsolated {
            wasRestoreRequested = true
            releaseCastAudioFocusIfNeeded()
            if let store, store.hasMedia {
                store.expandFromPiP()
            }
            finish(true)
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        let controllerID = ObjectIdentifier(pictureInPictureController)
        MainActor.assumeIsolated {
            // 忽略旧控制器的迟到停止回调。
            let matchesMedia = mediaPiPController.map(ObjectIdentifier.init) == controllerID
            let matchesCast = castPiPController.map(ObjectIdentifier.init) == controllerID
            guard matchesMedia || matchesCast else { return }

            let stoppedMode = activeMode
            let action = PiPPolicy.closeAction(
                activeMode: stoppedMode,
                wasRestoreRequested: wasRestoreRequested,
                wasProgrammaticStop: programmaticStopInFlight,
                isScreenLocked: isScreenLocked
            )
            isPiPActive = false
            activeMode = nil
            wasRestoreRequested = false
            programmaticStopInFlight = false
            boundMediaSession?.setPiPActive(false)
            releaseCastAudioFocusIfNeeded()

            switch action {
            case .none:
                store?.pipDidBecomeInactive()
            case .closeMediaSession:
                store?.close()
            case .dismissCastingPlaceholderOnly:
                castPlaceholderDismissedByUser = true
                store?.pipDidBecomeInactive()
            }
        }
    }
}

// MARK: - AVPictureInPictureSampleBufferPlaybackDelegate（仅用于 DLNA 投屏占位小窗）

extension SystemPiPCoordinator: AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        setPlaying playing: Bool
    ) {
        Task { @MainActor [weak self] in
            guard let self, let castSession = self.castSession else { return }
            if playing != castSession.transportState.isPlaying {
                await castSession.togglePlayPause()
            }
            self.renderCastingPlaceholderFrame()
            self.syncCastTimebaseAndPlaybackState()
        }
    }

    nonisolated func pictureInPictureControllerTimeRangeForPlayback(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: .positiveInfinity)
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> Bool {
        MainActor.assumeIsolated {
            castSession?.transportState.isPlaying != true
        }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        didTransitionToRenderSize newRenderSize: CMVideoDimensions
    ) {}

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        skipByInterval skipInterval: CMTime,
        completion completionHandler: @escaping () -> Void
    ) {
        completionHandler()
    }
}

/// 专用于 DLNA 投屏占位小窗的 `AVSampleBufferDisplayLayer` 宿主视图。
private final class CastPiPHostView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }

    var sampleBufferDisplayLayer: AVSampleBufferDisplayLayer {
        layer as! AVSampleBufferDisplayLayer
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        backgroundColor = .black
        alpha = 1
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

/// 轻量窗口锚点：仅负责拿到当前主 `UIWindow` 并通知协调器建立停泊容器与投屏占位宿主。
struct SystemPiPHostView: UIViewRepresentable {
    let coordinator: SystemPiPCoordinator

    func makeUIView(context: Context) -> WindowProbeView {
        let view = WindowProbeView()
        view.onWindow = { [weak coordinator] window in
            coordinator?.attach(to: window)
        }
        return view
    }

    func updateUIView(_ uiView: WindowProbeView, context: Context) {
        uiView.onWindow = { [weak coordinator] window in
            coordinator?.attach(to: window)
        }
        if let window = uiView.window {
            coordinator.attach(to: window)
        }
    }

    final class WindowProbeView: UIView {
        var onWindow: ((UIWindow) -> Void)?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
            backgroundColor = .clear
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let window { onWindow?(window) }
        }
    }
}
