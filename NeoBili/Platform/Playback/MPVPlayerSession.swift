import AVFoundation
import Foundation
import NeoBiliDomain
import UIKit

@MainActor
final class MPVPlayerSession {
    let viewController: MPVMetalViewController
    var playerLayer: AVPlayerLayer { viewController.playerLayer }
    var avPlayer: AVPlayer { viewController.player }

    /// 先切换渲染归属，再切换界面，旧页面的延迟布局不能抢回小窗画面。
    let surfaceOwnership = PlayerSurfaceOwnership()
    var surfacePresentation: PlayerSurfacePresentation {
        get { surfaceOwnership.presentation }
        set {
            surfaceOwnership.presentation = newValue
            viewController.setVideoPresentation(newValue)
        }
    }

    var onEvent: ((PlayerPlaybackEvent) -> Void)? {
        didSet {
            guard onEvent != nil else { viewController.onEvent = nil; return }
            viewController.onEvent = { [weak self] event in
                guard let self else { return }
                switch event {
                case .playing(let playing):
                    if playing { refreshAudioFocusIfNeeded() }
                    else { audioSession.release(audioOwner) }
                case .ended, .error:
                    releaseAudioFocus()
                default: break
                }
                onEvent?(event)
            }
        }
    }

    private(set) var playbackRate: Double = 1
    private var isStopped = false
    private let activatesAudio: Bool
    private let audioSession: PlaybackAudioSession
    private let audioOwner = UUID()
    private var requestsAudio = false
    private var openingID: UUID?
    private var pendingSeek: TimeInterval?
    private var pendingPlaybackIntent: Bool?
    private var playTask: Task<Void, Never>?

    init(configuration: VideoPlaybackConfiguration, audioSession: PlaybackAudioSession = .shared,
         devicePreparation: MPVMetalDevice.Preparation = MPVMetalDevice.preparation) {
        activatesAudio = !configuration.silentPreview
        self.audioSession = audioSession
        viewController = MPVMetalViewController(configuration: configuration, devicePreparation: devicePreparation)
    }

    isolated deinit {
        let audioSession = audioSession, owner = audioOwner
        viewController.stop { audioSession.release(owner) }
    }

    func open(source: PlaybackSource, startTime: TimeInterval = 0) async throws {
        guard !isStopped else { return }
        try Task.checkCancellation()
        let id = UUID()
        openingID = id
        pendingSeek = nil
        pendingPlaybackIntent = nil
        playTask?.cancel()
        let preparation = requestAudioFocus()
        await viewController.prepareForPlayback { [weak self] in self?.openingID == id }
        if let preparation { await preparation.value }
        guard !isStopped, openingID == id else { throw CancellationError() }
        if Task.isCancelled {
            releaseAudioFocus()
            throw CancellationError()
        }
        try await viewController.open(source: source, startTime: pendingSeek ?? startTime)
        guard !isStopped, openingID == id else { return }
        openingID = nil
        viewController.setPlaybackRate(playbackRate)
        if let pendingPlaybackIntent {
            if pendingPlaybackIntent { viewController.play() } else { viewController.pause() }
        }
    }

    func setPlaybackRate(_ rate: Double) {
        guard !isStopped, PlaybackSpeed.options.contains(rate) else { return }
        playbackRate = rate
        viewController.setPlaybackRate(rate)
    }

    func play() {
        guard !isStopped else { return }
        let preparation = requestAudioFocus()
        if openingID != nil {
            pendingPlaybackIntent = true
            return
        }
        playTask?.cancel()
        guard let preparation else { viewController.play(); return }
        playTask = Task { [weak self] in
            await preparation.value
            guard !Task.isCancelled, let self, !isStopped, requestsAudio else { return }
            viewController.play()
        }
    }

    func pause() {
        if openingID != nil { pendingPlaybackIntent = false }
        playTask?.cancel()
        viewController.pause()
        releaseAudioFocus()
    }

    func pauseAsync() {
        guard !isStopped else { return }
        if openingID != nil { pendingPlaybackIntent = false }
        playTask?.cancel()
        requestsAudio = false
        viewController.pauseAsync { [weak self] in
            guard let self, !requestsAudio else { return }
            audioSession.release(audioOwner)
        }
    }

    func seek(to seconds: TimeInterval) async {
        if openingID != nil { pendingSeek = max(seconds, 0) }
        else { viewController.seek(to: max(seconds, 0)) }
    }

    func stop(afterStopped: (@MainActor @Sendable () -> Void)? = nil) {
        guard !isStopped else { viewController.stop(afterStopped: afterStopped); return }
        isStopped = true
        openingID = nil
        playTask?.cancel()
        requestsAudio = false
        let audioSession = audioSession, owner = audioOwner
        viewController.stop { audioSession.release(owner); afterStopped?() }
    }

    var displayAspectRatio: Double? { viewController.currentDisplayAspectRatio }

    func setPiPActive(_ active: Bool) {
        guard !isStopped else { return }
        viewController.setPiPActive(active)
    }

    func refreshAudioFocusIfNeeded() {
        if requestsAudio, !isStopped { audioSession.acquire(audioOwner) }
    }

    private func requestAudioFocus() -> Task<Void, Never>? {
        guard activatesAudio else { return nil }
        requestsAudio = true
        return audioSession.acquire(audioOwner)
    }

    private func releaseAudioFocus() {
        requestsAudio = false
        audioSession.release(audioOwner)
    }
}
