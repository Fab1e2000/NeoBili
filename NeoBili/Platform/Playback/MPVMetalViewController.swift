import AVFoundation
import CoreMedia
import Foundation
import NeoBiliDomain
import UIKit

/// 基于苹果原生 `AVPlayer` + `AVPlayerLayer` 的统一渲染控制器：
/// 页内播放与系统画中画（`AVPictureInPictureController(playerLayer:)`）共用同一个 `AVPlayerLayer`，
/// 切入/切出小窗及切出/回到 App 全程不重建解码器、不切换渲染引擎，实现 0 卡顿、0 闪退。
@MainActor
final class MPVMetalViewController: UIViewController {
    private final class PlayerLayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }

        var playerLayer: AVPlayerLayer {
            layer as! AVPlayerLayer
        }
    }

    private(set) var videoOutput = PlayerVideoOutputState()
    let player = AVPlayer()
    private let playerLayerView = PlayerLayerView()
    var playerLayer: AVPlayerLayer { playerLayerView.playerLayer }

    private let configuration: VideoPlaybackConfiguration
    private var isStopped = false
    private var displayAspectRatio: Double?
    private var renderAspect: Double?
    private var playbackRate: Double = 1
    private var hasReportedFirstFrame = false
    private var pendingStartTime: TimeInterval = 0
    private var didApplyPendingStartTime = false
    private var isApplyingPendingStartTime = false
    private var pendingInitialSeekConfirmation: TimeInterval?
    private var wantsPlaying = true
    private var proxyToken: String?
    private var activeSource: PlaybackSource?
    private var didRetryLocalProxy = false
    private var openGeneration = 0
    private var seekGeneration = 0
    private var deferredTransitionPosition: TimeInterval?
    private var isAwaitingTransitionCompletion = false
    private(set) var bufferedAheadSeconds: TimeInterval = 0

    private var timeObserver: Any?
    private var statusObservation: NSKeyValueObservation?
    private var durationObservation: NSKeyValueObservation?
    private var sizeObservation: NSKeyValueObservation?
    private var loadedRangesObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var readyForDisplayObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var failedEndObserver: NSObjectProtocol?

    var currentDisplayAspectRatio: Double? { displayAspectRatio ?? renderAspect }
    var onEvent: ((PlayerPlaybackEvent) -> Void)?

    init(configuration: VideoPlaybackConfiguration, devicePreparation: MPVMetalDevice.Preparation = MPVMetalDevice.preparation) {
        _ = devicePreparation
        self.configuration = configuration
        super.init(nibName: nil, bundle: nil)

        player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        player.automaticallyWaitsToMinimizeStalling = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        if configuration.silentPreview {
            player.isMuted = true
        }
        playerLayer.videoGravity = .resizeAspect
        playerLayer.player = player
        playerLayerView.backgroundColor = .black
        playerLayerView.clipsToBounds = true

        installPlayerObservers()
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleDidEnterBackground),
            name: UIApplication.didEnterBackgroundNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleWillEnterForeground),
            name: UIApplication.willEnterForegroundNotification, object: nil
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    isolated deinit {
        NotificationCenter.default.removeObserver(self)
        cleanupObservers()
        if let token = proxyToken {
            Task { await LocalPlaybackProxyServer.shared.revoke(token: token) }
        }
    }

    override func loadView() {
        view = playerLayerView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        videoOutput.isBackgrounded = UIApplication.shared.applicationState == .background
        reconcileLayerAttachment()
    }

    func prepareForPlayback(whileCurrent isCurrent: @escaping () -> Bool) async {
        guard !isStopped, isCurrent() else { return }
        loadViewIfNeeded()
    }

    func setRenderGeometry(aspect: Double?) {
        if displayAspectRatio == nil {
            renderAspect = aspect
        }
    }

    func open(source: PlaybackSource, startTime: TimeInterval = 0) async throws {
        activeSource = source
        didRetryLocalProxy = false
        try await openInternal(source: source, startTime: startTime)
    }

    private func openInternal(source: PlaybackSource, startTime: TimeInterval) async throws {
        guard !RuntimePolicy.isRegression, !isStopped else { return }
        openGeneration += 1
        seekGeneration += 1
        let generation = openGeneration

        cleanupItemObservers()
        revokeCurrentProxyToken()
        hasReportedFirstFrame = false
        displayAspectRatio = nil
        pendingStartTime = max(startTime, 0)
        didApplyPendingStartTime = pendingStartTime <= 0.05
        isApplyingPendingStartTime = false
        pendingInitialSeekConfirmation = nil
        deferredTransitionPosition = nil
        bufferedAheadSeconds = 0

        if source.duration > 0 {
            onEvent?(.duration(source.duration))
        }

        let item: AVPlayerItem
        if source.segments.count > 1 {
            item = try await makeMultiSegmentItem(urls: source.segments)
        } else if source.video.primary.isFileURL,
                  source.audio == nil,
                  !source.isDASH,
                  source.video.primary.pathExtension.lowercased() != "m4s" {
            item = AVPlayerItem(url: source.video.primary)
        } else {
            let published = try await LocalPlaybackProxyServer.shared.publish(
                source: source,
                referer: configuration.referer,
                startPosition: pendingStartTime
            )
            guard !isStopped, openGeneration == generation, !Task.isCancelled else {
                await LocalPlaybackProxyServer.shared.revoke(token: published.token)
                throw CancellationError()
            }
            proxyToken = published.token
            item = AVPlayerItem(url: published.url)
        }

        guard !isStopped, openGeneration == generation, !Task.isCancelled else {
            revokeCurrentProxyToken()
            throw CancellationError()
        }

        item.preferredForwardBufferDuration = max(configuration.initialBufferSeconds, 2.0)
        installItemObservers(for: item, generation: generation)
        reconcileLayerAttachment()
        player.replaceCurrentItem(with: item)
        player.defaultRate = Float(playbackRate)

        guard !isStopped, openGeneration == generation else { return }
        if !didApplyPendingStartTime, pendingStartTime > 0.05 {
            // 等待 AVPlayerItem 进入 readyToPlay 后再定位，避免在 status == .unknown 时
            // 对 HLS 列表提前 seek 失败并跳过兜底，也避免开头闪播 0 秒音画。
            player.pause()
            if item.status == .readyToPlay {
                applyInitialStartTime(pendingStartTime, generation: generation)
            }
        } else if wantsPlaying {
            player.playImmediately(atRate: Float(playbackRate))
        } else {
            player.pause()
        }
    }

    func setPlaybackRate(_ rate: Double) {
        playbackRate = rate
        player.defaultRate = Float(rate)
        if wantsPlaying, player.timeControlStatus == .playing || player.rate > 0 {
            player.rate = Float(rate)
        }
    }

    func play() {
        guard !isStopped else { return }
        wantsPlaying = true
        player.defaultRate = Float(playbackRate)
        // 带非零起播点的流尚未完成初始定位前，先保留播放意图，待定位完成后立刻起播。
        guard didApplyPendingStartTime || pendingStartTime <= 0.05 else { return }
        player.playImmediately(atRate: Float(playbackRate))
    }

    func pause() {
        wantsPlaying = false
        player.pause()
    }

    func pauseAsync(afterPaused: (@MainActor @Sendable () -> Void)? = nil) {
        wantsPlaying = false
        player.pause()
        afterPaused?()
    }

    func seek(to seconds: TimeInterval) {
        guard !isStopped else { return }
        let clamped = max(seconds, 0)
        pendingStartTime = clamped
        deferredTransitionPosition = nil
        let generation = openGeneration
        guard player.currentItem?.status == .readyToPlay else {
            didApplyPendingStartTime = clamped <= 0.05
            isApplyingPendingStartTime = false
            return
        }
        didApplyPendingStartTime = true
        isApplyingPendingStartTime = false
        seekGeneration += 1
        let currentSeek = seekGeneration
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor [weak self] in
                guard let self,
                      Self.shouldAcceptSeekCompletion(
                          finished: finished,
                          isStopped: self.isStopped,
                          currentOpenGeneration: self.openGeneration,
                          callbackOpenGeneration: generation,
                          currentSeekGeneration: self.seekGeneration,
                          callbackSeekGeneration: currentSeek
                      ) else { return }
                let actual = self.currentPlaybackSeconds ?? clamped
                self.onEvent?(.position(actual))
                self.onEvent?(.seekCompleted(actual))
            }
        }
    }

    private func applyInitialStartTime(_ startTime: TimeInterval, generation: Int) {
        guard !isStopped, openGeneration == generation,
              !didApplyPendingStartTime, !isApplyingPendingStartTime else { return }
        let clamped = max(startTime, 0)
        isApplyingPendingStartTime = true
        seekGeneration += 1
        let currentSeek = seekGeneration
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor [weak self] in
                guard let self,
                      !self.isStopped,
                      self.openGeneration == generation,
                      self.seekGeneration == currentSeek else { return }
                self.isApplyingPendingStartTime = false
                self.didApplyPendingStartTime = true
                let actual = self.currentPlaybackSeconds ?? clamped
                self.pendingInitialSeekConfirmation = actual
                if self.wantsPlaying {
                    self.player.playImmediately(atRate: Float(self.playbackRate))
                }
                self.reportFirstFrameIfReady()
                if self.hasReportedFirstFrame, let confirmed = self.pendingInitialSeekConfirmation {
                    self.pendingInitialSeekConfirmation = nil
                    self.onEvent?(.position(confirmed))
                    self.onEvent?(.seekCompleted(confirmed))
                }
            }
        }
    }

    static func shouldAcceptSeekCompletion(
        finished: Bool,
        isStopped: Bool,
        currentOpenGeneration: Int,
        callbackOpenGeneration: Int,
        currentSeekGeneration: Int,
        callbackSeekGeneration: Int
    ) -> Bool {
        finished && !isStopped
            && currentOpenGeneration == callbackOpenGeneration
            && currentSeekGeneration == callbackSeekGeneration
    }

    func stop(afterStopped: (@MainActor @Sendable () -> Void)? = nil) {
        if !isStopped {
            isStopped = true
            wantsPlaying = false
            openGeneration += 1
            seekGeneration += 1
            isApplyingPendingStartTime = false
            deferredTransitionPosition = nil
            bufferedAheadSeconds = 0
            player.pause()
            cleanupObservers()
            player.replaceCurrentItem(with: nil)
            playerLayer.player = nil
            revokeCurrentProxyToken()
        }
        afterStopped?()
    }

    func setVideoPresentation(_ presentation: PlayerSurfacePresentation) {
        videoOutput.presentation = presentation
        reconcileLayerAttachment()
    }

    func setPiPActive(_ active: Bool) {
        videoOutput.isPiPActive = active
        reconcileLayerAttachment()
    }

    @objc private func handleDidEnterBackground() {
        videoOutput.isBackgrounded = true
        reconcileLayerAttachment()
    }

    @objc private func handleWillEnterForeground() {
        videoOutput.isBackgrounded = false
        reconcileLayerAttachment()
    }

    /// 锁屏或关闭小窗后切到后台时，按苹果官方建议临时断开 `playerLayer.player`，
    /// 保证后台纯音频稳定播放不被系统暂停；处于系统画中画或前台时始终保持绑定。
    private func reconcileLayerAttachment() {
        guard !isStopped else { return }
        if videoOutput.isBackgrounded && !videoOutput.isPiPActive {
            if playerLayer.player != nil {
                playerLayer.player = nil
            }
        } else {
            if playerLayer.player !== player {
                playerLayer.player = player
            }
        }
    }

    // MARK: - 观察器与媒体构建

    private var currentPlaybackSeconds: TimeInterval? {
        let time = player.currentTime()
        guard time.isValid, !time.isIndefinite else { return nil }
        let seconds = time.seconds
        return seconds.isFinite ? max(seconds, 0) : nil
    }

    private func installPlayerObservers() {
        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isStopped else { return }
                // 回到主线程时，起播或暂停请求可能已经改变了状态。
                switch self.player.timeControlStatus {
                case .playing:
                    self.onEvent?(.buffering(false))
                    self.onEvent?(.playing(true))
                    if let pos = self.currentPlaybackSeconds {
                        self.onEvent?(.position(pos))
                    }
                    self.reportFirstFrameIfReady()
                case .waitingToPlayAtSpecifiedRate:
                    self.onEvent?(.buffering(true))
                case .paused:
                    self.onEvent?(.buffering(false))
                    self.onEvent?(.playing(false))
                @unknown default:
                    break
                }
            }
        }

        readyForDisplayObservation = playerLayer.observe(\.isReadyForDisplay, options: [.new]) { [weak self] layer, _ in
            let ready = layer.isReadyForDisplay
            Task { @MainActor [weak self] in
                guard let self, !self.isStopped, ready else { return }
                self.reportFirstFrameIfReady()
            }
        }

        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.1, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, !self.isStopped, time.isValid, !time.isIndefinite else { return }
                let seconds = time.seconds
                guard seconds.isFinite else { return }
                let current = max(seconds, 0)
                self.emitOrDeferPositionDuringTransition(current)
                self.reportBufferedAhead(from: current)
            }
        }
    }

    private func installItemObservers(for item: AVPlayerItem, generation: Int) {
        let itemURL = (item.asset as? AVURLAsset)?.url
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            let status = item.status
            let itemError = item.error
            Task { @MainActor [weak self] in
                guard let self, !self.isStopped, self.openGeneration == generation else { return }
                switch status {
                case .readyToPlay:
                    self.didRetryLocalProxy = false
                    self.reportDurationIfValid(item.duration)
                    self.reportPresentationSizeIfValid(item.presentationSize)
                    if !self.didApplyPendingStartTime, self.pendingStartTime > 0.05 {
                        self.applyInitialStartTime(self.pendingStartTime, generation: generation)
                    } else {
                        self.reportFirstFrameIfReady()
                    }
                case .failed:
                    if self.recoverFromLoopbackProxyFailureIfPossible(error: itemError, itemURL: itemURL, generation: generation) {
                        return
                    }
                    self.onEvent?(.error(itemError?.localizedDescription ?? String(localized: "播放失败")))
                case .unknown:
                    break
                @unknown default:
                    break
                }
            }
        }

        durationObservation = item.observe(\.duration, options: [.new]) { [weak self] item, _ in
            let duration = item.duration
            Task { @MainActor [weak self] in
                guard let self, !self.isStopped, self.openGeneration == generation else { return }
                self.reportDurationIfValid(duration)
            }
        }

        sizeObservation = item.observe(\.presentationSize, options: [.new]) { [weak self] item, _ in
            let size = item.presentationSize
            Task { @MainActor [weak self] in
                guard let self, !self.isStopped, self.openGeneration == generation else { return }
                self.reportPresentationSizeIfValid(size)
            }
        }

        loadedRangesObservation = item.observe(\.loadedTimeRanges, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isStopped, self.openGeneration == generation else { return }
                if let current = self.currentPlaybackSeconds {
                    self.reportBufferedAhead(from: current)
                }
            }
        }

        let center = NotificationCenter.default
        endObserver = center.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isStopped, self.openGeneration == generation else { return }
                self.wantsPlaying = false
                self.onEvent?(.ended)
            }
        }

        failedEndObserver = center.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] notification in
            let itemError = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            let message = itemError?.localizedDescription
            MainActor.assumeIsolated {
                guard let self, !self.isStopped, self.openGeneration == generation else { return }
                if self.recoverFromLoopbackProxyFailureIfPossible(error: itemError, itemURL: itemURL, generation: generation) {
                    return
                }
                self.onEvent?(.error(message ?? String(localized: "播放中断")))
            }
        }
    }

    static func shouldResumeAtFirstFrame(
        wantsPlaying: Bool, status: AVPlayer.TimeControlStatus
    ) -> Bool {
        wantsPlaying && status == .paused
    }

    private func reportFirstFrameIfReady() {
        guard !hasReportedFirstFrame else { return }
        guard didApplyPendingStartTime || pendingStartTime <= 0.05 else { return }
        let itemReady = player.currentItem?.status == .readyToPlay
        guard playerLayer.isReadyForDisplay || (itemReady && player.timeControlStatus == .playing) else { return }
        hasReportedFirstFrame = true
        onEvent?(.firstFrame)
        // 图层能显示首帧时，打开媒体时发出的播放请求可能已经失效。
        // 等上层应用暂停意图后只补一次，避免干扰缓冲和后续手动暂停。
        if Self.shouldResumeAtFirstFrame(wantsPlaying: wantsPlaying, status: player.timeControlStatus) {
            player.play()
        }
        if let confirmed = pendingInitialSeekConfirmation {
            pendingInitialSeekConfirmation = nil
            onEvent?(.position(confirmed))
            onEvent?(.seekCompleted(confirmed))
        }
        if player.timeControlStatus == .playing {
            onEvent?(.playing(true))
        }
    }

    private func reportDurationIfValid(_ duration: CMTime) {
        guard duration.isValid, !duration.isIndefinite else { return }
        let seconds = duration.seconds
        guard seconds.isFinite, seconds > 0 else { return }
        onEvent?(.duration(seconds))
    }

    private func reportPresentationSizeIfValid(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let width = Int(size.width.rounded())
        let height = Int(size.height.rounded())
        onEvent?(.decodedVideoSize(width: width, height: height))
        let aspect = Double(size.width / size.height)
        if aspect.isFinite, aspect > 0 {
            displayAspectRatio = aspect
            onEvent?(.displayAspectRatio(aspect))
        }
    }

    private func emitOrDeferPositionDuringTransition(_ position: TimeInterval) {
        if let coordinator = transitionCoordinator {
            deferredTransitionPosition = position
            guard !isAwaitingTransitionCompletion else { return }
            isAwaitingTransitionCompletion = true
            let generation = openGeneration
            let registered = coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isAwaitingTransitionCompletion = false
                    guard !self.isStopped, self.openGeneration == generation,
                          let latest = self.deferredTransitionPosition else {
                        self.deferredTransitionPosition = nil
                        return
                    }
                    self.deferredTransitionPosition = nil
                    self.onEvent?(.position(latest))
                }
            }
            if !registered {
                isAwaitingTransitionCompletion = false
                deferredTransitionPosition = nil
                onEvent?(.position(position))
            }
            return
        }
        deferredTransitionPosition = nil
        onEvent?(.position(position))
    }

    private func reportBufferedAhead(from currentSeconds: TimeInterval) {
        guard let ranges = player.currentItem?.loadedTimeRanges, !ranges.isEmpty else { return }
        var maxEnd = currentSeconds
        for value in ranges {
            let range = value.timeRangeValue
            let start = range.start.seconds
            let end = CMTimeAdd(range.start, range.duration).seconds
            if start.isFinite, end.isFinite, start <= currentSeconds + 1.5, end > maxEnd {
                maxEnd = end
            }
        }
        let ahead = max(maxEnd - currentSeconds, 0)
        bufferedAheadSeconds = ahead
        onEvent?(.buffered(ahead))
    }

    private func makeMultiSegmentItem(urls: [URL]) async throws -> AVPlayerItem {
        let composition = AVMutableComposition()
        let compVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        let compAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        var cursor = CMTime.zero

        for url in urls {
            let asset = AVURLAsset(url: url)
            let duration = try await asset.load(.duration)
            let range = CMTimeRange(start: .zero, duration: duration)
            if let vTrack = try await asset.loadTracks(withMediaType: .video).first, let compVideo {
                try compVideo.insertTimeRange(range, of: vTrack, at: cursor)
                if cursor == .zero {
                    compVideo.preferredTransform = try await vTrack.load(.preferredTransform)
                }
            }
            if let aTrack = try await asset.loadTracks(withMediaType: .audio).first, let compAudio {
                try compAudio.insertTimeRange(range, of: aTrack, at: cursor)
            }
            cursor = CMTimeAdd(cursor, duration)
        }
        return AVPlayerItem(asset: composition)
    }

    private func cleanupItemObservers() {
        statusObservation?.invalidate()
        statusObservation = nil
        durationObservation?.invalidate()
        durationObservation = nil
        sizeObservation?.invalidate()
        sizeObservation = nil
        loadedRangesObservation?.invalidate()
        loadedRangesObservation = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        if let failedEndObserver {
            NotificationCenter.default.removeObserver(failedEndObserver)
            self.failedEndObserver = nil
        }
    }

    private func cleanupObservers() {
        cleanupItemObservers()
        timeControlObservation?.invalidate()
        timeControlObservation = nil
        readyForDisplayObservation?.invalidate()
        readyForDisplayObservation = nil
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
    }

    private func recoverFromLoopbackProxyFailureIfPossible(
        error: Error?,
        itemURL: URL?,
        generation: Int
    ) -> Bool {
        guard !didRetryLocalProxy,
              let source = activeSource,
              let itemURL,
              itemURL.host == "127.0.0.1",
              Self.isLoopbackConnectionError(error) else {
            return false
        }
        didRetryLocalProxy = true
        let failedPort = itemURL.port.flatMap(UInt16.init)
        let resumeAt = currentPlaybackSeconds ?? pendingStartTime
        Task { @MainActor [weak self] in
            guard let self, !self.isStopped, self.openGeneration == generation else { return }
            await LocalPlaybackProxyServer.shared.resetListener(ifPortMatches: failedPort)
            guard !self.isStopped, self.openGeneration == generation else { return }
            do {
                try await self.openInternal(source: source, startTime: resumeAt)
            } catch {
                guard !self.isStopped, !error.isCancellation else { return }
                self.onEvent?(.error(error.localizedDescription))
            }
        }
        return true
    }

    static func isLoopbackConnectionError(_ error: Error?) -> Bool {
        var current: NSError? = error as NSError?
        var depth = 0
        while let nsError = current, depth < 6 {
            if nsError.domain == NSURLErrorDomain {
                let code = URLError.Code(rawValue: nsError.code)
                if code == .cannotConnectToHost || code == .networkConnectionLost || code == .timedOut {
                    return true
                }
            }
            if nsError.domain == NSPOSIXErrorDomain,
               nsError.code == Int(ECONNREFUSED) || nsError.code == Int(ECONNRESET) {
                return true
            }
            current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return false
    }

    private func revokeCurrentProxyToken() {
        guard let token = proxyToken else { return }
        proxyToken = nil
        Task { await LocalPlaybackProxyServer.shared.revoke(token: token) }
    }
}
