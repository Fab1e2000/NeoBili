import AVFoundation
import AVKit
import Foundation
import NeoBiliDomain
import Observation
import UIKit

/// 专职管理「应用外 iOS 原生系统画中画（PiP）」的轻量协调器：
/// - 应用内完全交给自绘悬浮小窗，不再在应用内强行拉起系统画中画；
/// - 无论用户当前停留在视频/直播页还是应用内悬浮小窗，只要开启「切出应用自动画中画」且正在播放（非投屏），
///   直接切出 App 即由系统无缝接管同一个 `AVPlayerLayer` 弹出画中画（0 卡顿）；
/// - 切回 App 自动平滑收回原画面（视频页回视频页，浮窗回浮窗）；在画中画点恢复则直接展开视频页；点「×」停止播放；锁屏保持听声。
@MainActor
@Observable
final class SystemPiPCoordinator: NSObject {
    private(set) var isPiPActive = false

    @ObservationIgnored private var pipController: AVPictureInPictureController?
    @ObservationIgnored private weak var boundSession: MPVPlayerSession?
    @ObservationIgnored private var boundSessionID: ObjectIdentifier?

    @ObservationIgnored private weak var store: NowPlayingStore?
    @ObservationIgnored private weak var castSession: CastSessionModel?

    @ObservationIgnored private var wasRestoreRequested = false
    @ObservationIgnored private var programmaticStopInFlight = false
    @ObservationIgnored private var isScreenLocked = false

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
            self, selector: #selector(handleDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification, object: nil
        )
    }

    isolated deinit {
        NotificationCenter.default.removeObserver(self)
        pipController?.delegate = nil
    }

    func bind(store: NowPlayingStore, castSession: CastSessionModel?) {
        self.store = store
        self.castSession = castSession
        syncState()
    }

    /// 每次播放状态、会话切换、展开/浮窗态、设置或投屏状态变化时同步系统自动画中画能力。
    func syncState() {
        guard let store else { return }
        bindMediaPiPIfNeeded(for: store.activeSession)

        let autoBackgroundEnabled = PlaybackWindowSettings.isAutoBackgroundPiPEnabled(in: store.settingsDefaults)
        let isCasting = castSession?.isCastModeActive == true
        let isVisibleInApp = store.isExpanded || store.showsInAppMiniPlayer
        let allowsAutoPiP = PiPPolicy.allowsAutomaticBackgroundPiP(
            autoBackgroundPiPEnabled: autoBackgroundEnabled,
            hasMedia: store.hasMedia,
            isPlaying: store.isPlaying,
            isCasting: isCasting,
            isVisibleInApp: isVisibleInApp
        )
        pipController?.canStartPictureInPictureAutomaticallyFromInline = allowsAutoPiP
        pipController?.requiresLinearPlayback = (store.livePlayer != nil)
    }

    /// 主动停止当前应用外画中画（回前台自动接回、会话关闭或切源时调用）。
    func stopProgrammatically() {
        if let controller = pipController, controller.isPictureInPictureActive {
            programmaticStopInFlight = true
            controller.stopPictureInPicture()
            return
        }
        isPiPActive = false
        programmaticStopInFlight = false
        boundSession?.setPiPActive(false)
    }

    private func bindMediaPiPIfNeeded(for session: MPVPlayerSession?) {
        let newID = session.map(ObjectIdentifier.init)
        if newID == boundSessionID {
            if let session, pipController == nil, session.viewController.view.window != nil {
                createPiPController(for: session)
            }
            return
        }

        if let old = boundSession, old !== session {
            old.setPiPActive(false)
            if let oldController = pipController, oldController.isPictureInPictureActive {
                oldController.delegate = nil
                programmaticStopInFlight = false
            }
        }

        pipController?.delegate = nil
        pipController = nil
        boundSession = session
        boundSessionID = newID
        isPiPActive = false

        guard let session, session.viewController.view.window != nil else { return }
        createPiPController(for: session)
    }

    private func createPiPController(for session: MPVPlayerSession) {
        guard !RuntimePolicy.isRegression,
              AVPictureInPictureController.isPictureInPictureSupported() else { return }
        let controller = AVPictureInPictureController(playerLayer: session.playerLayer)
        controller?.delegate = self
        pipController = controller
    }

    // MARK: - 系统生命周期通知

    @objc private func handleProtectedDataWillBecomeUnavailable() {
        isScreenLocked = true
    }

    @objc private func handleProtectedDataDidBecomeAvailable() {
        isScreenLocked = false
    }

    @objc private func handleDidBecomeActive() {
        isScreenLocked = false
        // 从其他 App 回到 NeoBili 时，如果应用外画中画仍在运行，自动平滑收回当前页面或应用内浮窗。
        if isPiPActive {
            stopProgrammatically()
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
            guard pipController.map(ObjectIdentifier.init) == controllerID else { return }
            wasRestoreRequested = false
            programmaticStopInFlight = false
            isPiPActive = true
            store?.activeSession?.setPiPActive(true)
        }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: any Error
    ) {
        let controllerID = ObjectIdentifier(pictureInPictureController)
        MainActor.assumeIsolated {
            guard pipController.map(ObjectIdentifier.init) == controllerID else { return }
            isPiPActive = false
            boundSession?.setPiPActive(false)
        }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        let controllerID = ObjectIdentifier(pictureInPictureController)
        nonisolated(unsafe) let finish = completionHandler
        MainActor.assumeIsolated {
            guard pipController.map(ObjectIdentifier.init) == controllerID else {
                finish(true)
                return
            }
            wasRestoreRequested = true
            if let store, store.hasMedia, !store.isExpanded {
                store.expandFromMiniPlayer()
            }
            finish(true)
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        let controllerID = ObjectIdentifier(pictureInPictureController)
        MainActor.assumeIsolated {
            guard pipController.map(ObjectIdentifier.init) == controllerID else { return }
            // 锁屏瞬间 Data Protection 通知存在约 10 秒延迟（无密码设备甚至不发），但锁屏拆除 PiP 时
            // 配置了 continuesIfPossible 的 AVPlayer 仍保持播放；而用户点画中画「×」会先由系统暂停 AVPlayer。
            let effectivelyLocked = isScreenLocked || !UIApplication.shared.isProtectedDataAvailable
            let isPlaybackStillActive = boundSession.map { session in
                let avPlayer = session.avPlayer
                return avPlayer.rate > 0
                    || avPlayer.timeControlStatus == .playing
                    || avPlayer.timeControlStatus == .waitingToPlayAtSpecifiedRate
            } ?? false
            let action = PiPPolicy.systemPiPCloseAction(
                wasRestoreRequested: wasRestoreRequested,
                wasProgrammaticStop: programmaticStopInFlight,
                isScreenLocked: effectivelyLocked,
                isPlaybackStillActive: isPlaybackStillActive
            )
            isPiPActive = false
            wasRestoreRequested = false
            programmaticStopInFlight = false
            boundSession?.setPiPActive(false)

            switch action {
            case .none:
                syncState()
            case .closeMediaSession:
                store?.close()
            }
        }
    }
}
