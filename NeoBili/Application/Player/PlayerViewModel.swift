import AVFoundation
import NeoBiliDomain
import Foundation
import SwiftUI

typealias PlaybackURLLoader = @Sendable (String, Int) async throws -> PlayURLData
typealias QualityPlaybackURLLoader = @Sendable (String, Int, Int) async throws -> PlayURLData
typealias PlaybackSourceOpener = @MainActor (MPVPlayerSession, PlaybackSource, TimeInterval) async throws -> Void

@MainActor
@Observable
final class PlayerViewModel {
    @ObservationIgnored let dependencies: PlaybackDependencies
    let storyboardStore = VideoStoryboardStore()
    let bvid: String
    let cid: Int
    let offline: OfflinePlaybackDescriptor?
    var isOffline: Bool { offline != nil }
    private(set) var chapters: [VideoChapter]
    @ObservationIgnored private var chaptersTask: Task<Void, Never>?
    var selectedSubtitleID: String?
    var configuration: VideoPlaybackConfiguration
    var session: MPVPlayerSession
    /// 弹幕控制器与播放器同生命周期；开关打开时由界面触发创建。
    private(set) var danmaku: DanmakuController?

    var isLoading = true
    var errorMessage: String?
    var isPlaying = false
    /// 起播请求已发出但首个 `.playing(true)` 尚未回传前，首帧就绪不应被误判为“用户已暂停”。
    var isAwaitingPlaybackStart = true
    private(set) var playbackRate: Double = 1
    @ObservationIgnored var onPlaybackEnded: (@MainActor () -> Void)?

    /// 无线投屏激活期间压制本机音频与自动播放（不依赖视图是否挂载），防止退到小窗/后台自动切集时手机扬声器突然出声。
    var suppressesLocalPlaybackForCasting = false {
        didSet {
            if suppressesLocalPlaybackForCasting {
                enforceCastPlaybackSuppression()
            }
        }
    }

    private var rateBeforeLongPress: Double?

    func beginTemporaryDoubleSpeed() {
        guard isPlaying, hasRenderedFirstFrame, !isLoading, errorMessage == nil,
              !isStopped, rateBeforeLongPress == nil else { return }
        rateBeforeLongPress = playbackRate
        selectPlaybackRate(2)
    }

    func endTemporaryDoubleSpeed() {
        guard let rate = rateBeforeLongPress else { return }
        rateBeforeLongPress = nil
        selectPlaybackRate(rate)
    }

    func selectPlaybackRate(_ rate: Double) {
        guard !isStopped, PlaybackSpeed.options.contains(rate), playbackRate != rate else { return }
        reporting.setPlaybackRate(rate)
        playbackRate = rate
        session.setPlaybackRate(rate)
        dependencies.systemMedia.updateElapsed(currentTime, sessionID: systemMediaSessionID, force: true)
        dependencies.systemMedia.updatePlaybackState(isPlaying: isPlaying,
            sessionID: systemMediaSessionID, rate: rate)
    }

    var currentTime: Double = 0
    var duration: Double = 0
    /// 已缓冲到的位置，仅由进度条读取，暂停时也能刷新。
    var bufferedTime: Double = 0
    var hasRenderedFirstFrame = false
    var displayAspectRatio: Double?
    var decodedVideoWidth: Int?
    var decodedVideoHeight: Int?
    var selectedVideoWidth: Int?
    var selectedVideoHeight: Int?
    var hasDecodedAspectRatio = false

    var playbackPayload: PlayURLData? {
        didSet {
            availableVideoQualities = playbackPayload?.declaredVideoQualities ?? []
            availableAudioQualities = Array(Set(playbackPayload?.dash?.allAudio.filter { URL(string: $0.baseUrl) != nil }.map(\.id) ?? []))
                .sorted { PlaybackQuality.audioRank($0) > PlaybackQuality.audioRank($1) }
        }
    }
    var isSwitchingQuality = false

    private(set) var availableVideoQualities: [Int] = []
    private(set) var availableAudioQualities: [Int] = []

    var selectedVideoQuality: Int?
    var selectedAudioQuality: Int?
    var qualityRequestID = UUID()
    var qualityFetchTask: Task<PlayURLData, Error>?
    @ObservationIgnored var qualitySwitchTimeoutTask: Task<Void, Never>?
    let qualitySwitchTimeout: Duration
    var isFetchingQuality = false
    /// 换源期间保留最后一次播放/暂停意图，防止新内核默认播放覆盖用户暂停。
    var qualityPlaybackIntent: Bool?

    var isStopped = false
    var isFetchingSource = false
    var engineID = UUID()
    var sourceCandidates: [PlaybackSource] = []
    var candidateIndex = 0
    var recoveryTask: Task<Void, Never>?
    private var metadata: SystemMediaMetadata?
    var isBuffering = false
    let playbackURLLoader: PlaybackURLLoader
    @ObservationIgnored private let playbackRequestOwnerID: UUID
    @ObservationIgnored private let loginSessionID: UUID
    let qualityPlaybackURLLoader: QualityPlaybackURLLoader
    let sourceOpener: PlaybackSourceOpener
    @ObservationIgnored let reporting: PlaybackReportingCoordinator
    let progressStore: PlaybackProgressStore
    @ObservationIgnored private let realtimePositionProvider: (() -> TimeInterval?)?
    private(set) var isPlaybackCompleted = false

    // Publish the replay affordance only at EOF and when playback leaves EOF.
    // Updating the cursor on every mpv position event is internal bookkeeping.
    @ObservationIgnored var resumeState: PlaybackResumeState {
        didSet {
            if oldValue.isCompleted != resumeState.isCompleted {
                isPlaybackCompleted = resumeState.isCompleted
            }
        }
    }
    private var hasPreparedInitialSource = false
    private var explicitStartTime: TimeInterval?
    var lastSavedPosition: TimeInterval
    let systemMediaSessionID = UUID()

    // MARK: - 定时休眠

    typealias SleepOption = PlaybackSleepTimer.Option
    static let sleepOptions = PlaybackSleepTimer.options
    private let sleepTimer: PlaybackSleepTimer
    @ObservationIgnored private let danmakuLoader: @Sendable (Int) async throws -> [DanmakuItem]

    var sleepsAfterVideoEnd: Bool { selectedSleepOption == .afterVideoEnd }
    var selectedSleepOption: SleepOption? { sleepTimer.selectedOption }
    var isSleepTimerActive: Bool { selectedSleepOption != nil }

    func setSleepTimer(_ option: SleepOption) {
        sleepTimer.set(option) { [weak self] in self?.enterSleep() }
    }

    func cancelSleepTimer() { sleepTimer.cancel() }

    func enterSleep() {
        cancelSleepTimer()
        // 取流或重建内核期间也要留下暂停意图，阻止迟到的自动播放。
        pause()
    }

    init(telemetry: TelemetryService? = nil,
        bvid: String,
        cid: Int,
        offline: OfflinePlaybackDescriptor? = nil,
        aid: Int = 0, playbackEntry: PlaybackEntry = .other, playbackSession: String? = nil,
        initialStartTime: TimeInterval? = nil,
        configuration: VideoPlaybackConfiguration = .fastStart,
        playbackURLLoader: PlaybackURLLoader? = nil,
        qualityPlaybackURLLoader: QualityPlaybackURLLoader? = nil,
        watchProgressReporter: (@Sendable (String, Int, Double) async -> Void)? = nil,
        watchReportReporter: (@Sendable (PlaybackWatchReport) async -> Void)? = nil,
        progressStore: PlaybackProgressStore? = nil,
        watchProgressClock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        sleepWaiter: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
            try await Task.sleep(for: .seconds(seconds))
        },
        qualitySwitchTimeout: Duration = .seconds(12),
        realtimePositionProvider: (() -> TimeInterval?)? = nil,
        danmakuLoader: @escaping @Sendable (Int) async throws -> [DanmakuItem] = ApplicationServices.loadDanmaku,
        sourceOpener: @escaping PlaybackSourceOpener = { session, source, position in
            try await session.open(source: source, startTime: position)
        },
        dependencies: PlaybackDependencies = .live
    ) {
        self.dependencies = dependencies
        self.offline = offline
        self.chapters = offline?.entry.chapters ?? []
        selectedSubtitleID = offline?.subtitles.first(where: { $0.language.hasPrefix("zh") })?.id ?? offline?.subtitles.first?.id
        let telemetry = offline == nil ? (telemetry ?? dependencies.services.telemetry) : TelemetryService()
        let progressStore = progressStore ?? dependencies.progress
        let services = dependencies.services
        let watchPlaybackSession = playbackSession ?? UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        self.bvid = bvid
        self.cid = cid
        self.configuration = configuration
        self.qualitySwitchTimeout = qualitySwitchTimeout
        self.realtimePositionProvider = realtimePositionProvider
        let playbackRequestOwnerID = UUID()
        let loginSessionID = services.session.currentID()
        self.playbackRequestOwnerID = playbackRequestOwnerID
        self.loginSessionID = loginSessionID
        self.playbackURLLoader = playbackURLLoader ?? { bvid, cid in
            try await dependencies.preparation.playbackURL(bvid: bvid, cid: cid,
                ownerID: playbackRequestOwnerID, expectedSessionID: loginSessionID)
        }
        self.qualityPlaybackURLLoader = qualityPlaybackURLLoader ?? { bvid, cid, quality in
            try await services.video.playURL(bvid: bvid, cid: cid, quality: quality)
        }
        self.sourceOpener = sourceOpener
        self.sleepTimer = PlaybackSleepTimer(waiter: sleepWaiter)
        if let offline { self.danmakuLoader = { @Sendable _ in offline.danmaku } }
        else { self.danmakuLoader = danmakuLoader }
        let watchProgressSender: PlaybackWatchProgressSender?
        let watchReportSender: PlaybackWatchReportSender?
        // Bind before scheduling any async work: a delayed heartbeat must never
        // acquire credentials from a later login, including the same account.
        if offline != nil {
            watchProgressSender = nil
            watchReportSender = nil
        } else if let watchReportReporter {
            watchProgressSender = nil
            watchReportSender = PlaybackWatchReportSender(report: watchReportReporter)
        } else if let watchProgressReporter {
            watchReportSender = nil
            watchProgressSender = PlaybackWatchProgressSender { time in
                await watchProgressReporter(bvid, cid, time)
            }
        } else {
            watchProgressSender = nil
            watchReportSender = dependencies.watchReports.sender(loginSessionID: loginSessionID, bvid: bvid, cid: cid, serverReport: { report in
                if report.aid > 0 {
                    return try? await services.library.reportAppWatch(bvid: bvid, aid: report.aid, cid: cid, report: report,
                                                     expectedSessionID: loginSessionID)
                } else {
                    guard report.delivery != .start else { return nil }
                    try? await services.library.reportWatchProgress(bvid: bvid, cid: cid, playedTime: report.position,
                                                          expectedSessionID: loginSessionID)
                    return nil
                }
            })
        }
        self.reporting = PlaybackReportingCoordinator(telemetry: telemetry, cid: cid, loginSessionID: loginSessionID,
            playbackEntry: playbackEntry, playbackSession: watchPlaybackSession, aid: aid,
            clock: watchProgressClock, progressSender: watchProgressSender, reportSender: watchReportSender)
        self.progressStore = progressStore
        let explicitStart = initialStartTime.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        self.explicitStartTime = explicitStart
        let initialPosition = explicitStart ?? progressStore.resumePosition(bvid: bvid, cid: cid)
        self.currentTime = initialPosition
        self.resumeState = PlaybackResumeState(position: initialPosition)
        self.lastSavedPosition = initialPosition
        let session = MPVPlayerSession(configuration: configuration)
        self.session = session

        bindEvents()
    }

    isolated deinit {
        chaptersTask?.cancel()
        qualitySwitchTimeoutTask?.cancel()
        savePlaybackProgress()
        reporting.enqueueLegacyCheckpoint()
        reporting.finishWatchReport(context: reportingContext)
        dependencies.systemMedia.deactivate(sessionID: systemMediaSessionID)
        danmaku?.shutdown()
        sleepTimer.cancel()
        session.stop()
    }

    func applyPendingStartTime(_ seconds: TimeInterval) {
        guard !isStopped, seconds.isFinite, seconds >= 0 else { return }
        let clamped = duration > 0 ? min(max(0, seconds), max(0, duration - 1)) : max(0, seconds)
        explicitStartTime = clamped
        currentTime = clamped
        resumeState.prepareForOpen(at: clamped)
    }

    func updateSystemMediaMetadata(title: String, artist: String, artworkURL: URL?) {
        metadata = SystemMediaMetadata(identifier: bvid, title: title, artist: artist, artworkURL: artworkURL)
        dependencies.systemMedia.activate(
            sessionID: systemMediaSessionID,
            metadata: SystemMediaMetadata(
                identifier: bvid,
                title: title,
                artist: artist,
                artworkURL: artworkURL
            ),
            onPlay: { [weak self] in self?.play() },
            onPause: { [weak self] in self?.pause() },
            onToggle: { [weak self] in self?.togglePlayPause() },
            onSeek: { [weak self] position in
                Task { await self?.seek(to: position) }
            }
        )
        if duration.isFinite, duration > 0 {
            dependencies.systemMedia.updateDuration(duration, sessionID: systemMediaSessionID)
        }
        if currentTime.isFinite, currentTime > 0 {
            dependencies.systemMedia.updateElapsed(currentTime, sessionID: systemMediaSessionID, force: true)
        }
    }

    func load() async {
        guard !isStopped, !isFetchingSource, !Task.isCancelled else { return }
        loadChaptersIfNeeded()
        reporting.checkpointWatchProgress(context: reportingContext)
        reporting.interrupt(discontinuity: true)
        isFetchingSource = true
        defer { isFetchingSource = false }
        isLoading = true
        errorMessage = nil
        hasRenderedFirstFrame = false
        decodedVideoWidth = nil
        decodedVideoHeight = nil
        isBuffering = false

        do {
            if let offline {
                guard let first = offline.videoURLs.first else { throw OfflineCacheError.missingFile }
                let isDASH = offline.audioURL != nil || first.pathExtension.lowercased() == "m4s"
                var source = PlaybackSource(video: .init(primary: first, backups: []),
                    audio: offline.audioURL.map { .init(primary: $0, backups: []) },
                    duration: offline.entry.video.duration,
                    isDASH: isDASH)
                source.segments = offline.videoURLs
                sourceCandidates = [source]; candidateIndex = 0
                selectedVideoQuality = offline.entry.quality
                selectedAudioQuality = offline.entry.audioQuality
                selectedVideoWidth = offline.entry.width; selectedVideoHeight = offline.entry.height
                if let width = offline.entry.width, let height = offline.entry.height, height > 0 {
                    displayAspectRatio = Double(width) / Double(height)
                }
                duration = source.duration
                if !hasPreparedInitialSource {
                    currentTime = explicitStartTime ?? progressStore.resumePosition(bvid: bvid, cid: cid, duration: duration)
                    hasPreparedInitialSource = true
                }
                resumeState.prepareForOpen(at: currentTime)
                let targetSession = session
                let targetEngineID = engineID
                try await sourceOpener(targetSession, source, currentTime)
                guard !isStopped, engineID == targetEngineID else { return }
                if qualityPlaybackIntent == false || suppressesLocalPlaybackForCasting {
                    targetSession.pause()
                    isPlaying = false
                }
                return
            }
            let payload = try await playbackURLLoader(bvid, cid)
            try Task.checkCancellation()
            guard !isStopped else { return }
            playbackPayload = payload
            seedDisplayAspectRatio(from: payload)
            let selection = try PlaybackTrackSelection(payload: payload, configuration: configuration)
            let source = selection.source
            sourceCandidates = source.candidates
            candidateIndex = 0
            apply(selection)
            duration = source.duration
            if !hasPreparedInitialSource {
                if let explicitStartTime {
                    currentTime = duration > 0 ? min(max(0, explicitStartTime), max(0, duration - 1)) : max(0, explicitStartTime)
                } else if !resumeState.hasUpdatedPosition {
                    currentTime = progressStore.resumePosition(bvid: bvid, cid: cid, duration: duration)
                }
                hasPreparedInitialSource = true
            }
            resumeState.prepareForOpen(at: currentTime)
            let targetSession = session
            let targetEngineID = engineID
            try await openCandidateWithFallback(on: targetSession, startTime: currentTime)
            guard !isStopped, engineID == targetEngineID else { return }
            if qualityPlaybackIntent == false || suppressesLocalPlaybackForCasting {
                targetSession.pause()
                isPlaying = false
            }
        } catch {
            guard !isStopped else { return }
            isLoading = false
            if !error.isCancellation { showPlaybackError(error.localizedDescription) }
        }
    }

    private func loadChaptersIfNeeded() {
        guard !isOffline, chapters.isEmpty, chaptersTask == nil else { return }
        let services = dependencies.services
        let bvid = self.bvid, cid = self.cid, sessionID = loginSessionID
        chaptersTask = Task { [weak self] in
            let chapters = (try? await services.video.chapters(bvid: bvid, cid: cid, expectedSessionID: sessionID)) ?? []
            guard let self, !Task.isCancelled, !isStopped else { return }
            chaptersTask = nil
            guard services.session.currentID() == sessionID else { return }
            self.chapters = chapters
        }
    }

    /// 用户重试时刷新签名地址，并从最后的播放位置重新打开内核。
    func retry() async {
        guard !isStopped, !isFetchingSource, !isLoading else { return }
        savePlaybackProgress()
        cancelQualitySwitchState()
        isLoading = true
        recoveryTask?.cancel()
        recoveryTask = nil
        replaceSession()
        if !isOffline {
            await dependencies.preparation.invalidatePlaybackURL(bvid: bvid, cid: cid, expectedSessionID: loginSessionID)
        }
        guard !isStopped, !Task.isCancelled else { isLoading = false; return }
        if let metadata {
            updateSystemMediaMetadata(title: metadata.title, artist: metadata.artist, artworkURL: metadata.artworkURL)
        }
        await load()
    }

    func bindEvents() {
        let id = engineID
        session.onEvent = { [weak self] event in
            guard let self, self.engineID == id else { return }
            self.handle(event)
        }
    }

    func replaceSession() {
        reporting.checkpointWatchProgress(context: reportingContext)
        reporting.interrupt(discontinuity: true)
        let surfacePresentation = session.surfacePresentation
        let onPageHostMounted = session.surfaceOwnership.onPageHostMounted
        resumeState.prepareForOpen(at: currentTime)
        engineID = UUID()
        session.onEvent = nil
        session.stop()
        session = MPVPlayerSession(configuration: configuration)
        session.setPlaybackRate(playbackRate)
        session.surfacePresentation = surfacePresentation
        session.surfaceOwnership.onPageHostMounted = onPageHostMounted
        bindEvents()
        hasRenderedFirstFrame = false
        decodedVideoWidth = nil
        decodedVideoHeight = nil
        isPlaying = false
        isBuffering = false
        bufferedTime = currentTime
    }

    /// 终止当前播放会话，释放内核、观察器和网络任务。
    func stop(afterStopped: (@MainActor @Sendable () -> Void)? = nil) {
        endTemporaryDoubleSpeed()
        guard !isStopped else { session.stop(afterStopped: afterStopped); return }
        savePlaybackProgress()
        isStopped = true
        chaptersTask?.cancel()
        chaptersTask = nil
        chapters = []
        cancelQualitySwitchState()
        qualityPlaybackIntent = nil
        recoveryTask?.cancel()
        recoveryTask = nil
        cancelSleepTimer()
        disableDanmaku()
        if !isOffline { Task {
            await dependencies.preparation.cancelPlaybackURL(bvid: bvid, cid: cid,
                ownerID: playbackRequestOwnerID, sessionID: loginSessionID)
        } }
        reporting.enqueueLegacyCheckpoint()
        reporting.finishPlayerBehavior(context: reportingContext)
        reporting.finishWatchReport(context: reportingContext)
        reporting.interrupt()
        session.stop(afterStopped: afterStopped)
        dependencies.systemMedia.deactivate(sessionID: systemMediaSessionID)
        isPlaying = false
        isLoading = false
    }

    /// 弹幕开关打开时创建控制器并开始拉取弹幕；已创建就跳过。
    func ensureDanmaku() {
        guard danmaku == nil, !isStopped else { return }
        let controller = DanmakuController(bvid: bvid, cid: cid, loader: danmakuLoader)
        danmaku = controller
        controller.load()
        controller.setPaused(!isPlaying || isBuffering)
        controller.update(currentTime: currentTime)
    }

    func syncDanmakuPauseState() {
        danmaku?.setPaused(!isPlaying || isBuffering)
    }

    /// 弹幕关闭时释放加载任务与画面。
    func disableDanmaku() {
        danmaku?.shutdown()
        danmaku = nil
    }

    private func enforceCastPlaybackSuppression() {
        endTemporaryDoubleSpeed()
        savePlaybackProgress()
        danmaku?.setPaused(true)
        guard !isStopped else { return }
        if qualityPlaybackIntent != nil || !hasRenderedFirstFrame {
            qualityPlaybackIntent = false
        }
        session.pause()
        if isPlaying {
            reporting.setPaused(true)
            isPlaying = false
            reporting.checkpointWatchProgress(context: reportingContext)
            reporting.interrupt()
            dependencies.systemMedia.updatePlaybackState(
                isPlaying: false,
                sessionID: systemMediaSessionID,
                rate: playbackRate
            )
        }
    }

    /// 被另一个视频页盖住时调用。只停声音和画面，不释放播放项目。
    func pause() {
        endTemporaryDoubleSpeed()
        savePlaybackProgress()
        danmaku?.setPaused(true)
        guard !isStopped else { return }
        if qualityPlaybackIntent != nil || !hasRenderedFirstFrame { qualityPlaybackIntent = false }
        isAwaitingPlaybackStart = false
        session.pause()
        reporting.setPaused(true)
        isPlaying = false
        reporting.checkpointWatchProgress(context: reportingContext)
        reporting.interrupt()
        dependencies.systemMedia.updatePlaybackState(
            isPlaying: false,
            sessionID: systemMediaSessionID, rate: playbackRate
        )
    }

    func play() {
        guard !isStopped, errorMessage == nil, !suppressesLocalPlaybackForCasting else { return }
        if qualityPlaybackIntent != nil, !hasRenderedFirstFrame {
            qualityPlaybackIntent = true
            return
        }
        guard hasRenderedFirstFrame else { return }
        danmaku?.setPaused(false)
        if resumeState.isCompleted {
            reporting.resetWatchReport(context: reportingContext)
            reporting.interrupt(discontinuity: true)
            // EOF 会卸载文件，必须重新打开当前地址，单纯 seek/play 不会重播。
            resumeState.seek(to: 0)
            currentTime = 0
            danmaku?.seek(to: 0)
            savePlaybackProgress()
            isLoading = true
            hasRenderedFirstFrame = false
            isAwaitingPlaybackStart = true
            bufferedTime = 0
            recoveryTask?.cancel()
            let replaySession = session
            let replayEngineID = engineID
            recoveryTask = Task { [weak self] in
                guard let self, !isStopped, !Task.isCancelled, engineID == replayEngineID else { return }
                do {
                    if sourceCandidates.indices.contains(candidateIndex) {
                        try await openCandidateWithFallback(on: replaySession, startTime: 0)
                    } else {
                        await load()
                    }
                    guard !isStopped, !Task.isCancelled, engineID == replayEngineID else { return }
                    if !suppressesLocalPlaybackForCasting {
                        replaySession.play()
                        isPlaying = true
                        dependencies.systemMedia.updatePlaybackState(
                            isPlaying: true,
                            sessionID: systemMediaSessionID, rate: playbackRate
                        )
                    } else {
                        replaySession.pause()
                        isPlaying = false
                        dependencies.systemMedia.updatePlaybackState(
                            isPlaying: false,
                            sessionID: systemMediaSessionID, rate: 0
                        )
                    }
                } catch {
                    guard !isStopped, engineID == replayEngineID else { return }
                    if !error.isCancellation { showPlaybackError(error.localizedDescription) }
                }
            }
        } else {
            session.play()
            isPlaying = true
            dependencies.systemMedia.updatePlaybackState(
                isPlaying: true,
                sessionID: systemMediaSessionID, rate: playbackRate
            )
        }
    }

    func togglePlayPause() {
        guard !isStopped, errorMessage == nil, hasRenderedFirstFrame else { return }
        if isPlaying { pause() } else { play() }
    }

    /// 手指抬起后只调用一次，播放器负责精确到关键帧附近的跳转。
    func seek(to seconds: Double) async {
        guard !isStopped, seconds.isFinite else { return }
        let needsReopen = resumeState.isCompleted
        if needsReopen { reporting.resetWatchReport(context: reportingContext) }
        let wasPlaying = isPlaying && !suppressesLocalPlaybackForCasting
        let upperBound = duration > 0 ? duration : max(seconds, 0)
        let target = min(max(seconds, 0), upperBound)
        reporting.checkpointWatchProgress(context: reportingContext)
        reporting.interrupt(discontinuity: true)
        currentTime = target
        resumeState.seek(to: target)
        danmaku?.seek(to: target)
        savePlaybackProgress()
        dependencies.systemMedia.updateElapsed(
            target,
            sessionID: systemMediaSessionID,
            force: true
        )
        if needsReopen {
            // 播完后拖动也要重新加载文件；清除 completed 后再点播放已经无法
            // 判断文件曾被 EOF 卸载，因此在这次 seek 内完成重开并保持暂停。
            isLoading = true
            hasRenderedFirstFrame = false
            bufferedTime = target
            let reopenSession = session
            let reopenEngineID = engineID
            do {
                if sourceCandidates.indices.contains(candidateIndex) {
                    try await openCandidateWithFallback(on: reopenSession, startTime: target)
                } else {
                    await load()
                }
                guard !isStopped, !Task.isCancelled, engineID == reopenEngineID else { return }
                if wasPlaying && !suppressesLocalPlaybackForCasting {
                    reopenSession.play()
                } else {
                    reopenSession.pause()
                }
            } catch {
                guard !isStopped, engineID == reopenEngineID else { return }
                if !error.isCancellation { showPlaybackError(error.localizedDescription) }
            }
        } else {
            await session.seek(to: target)
        }
    }

    /// 暂停、退出、切后台前先同步一次解码器实时位置，防止刚恢复播放尚未等到周期性 `.position` 回调就秒暂停时丢失真实位置或被零值冲掉。
    private func flushRealtimePositionBeforeSave() {
        guard !isStopped,
              hasRenderedFirstFrame,
              !isLoading,
              (!isSwitchingQuality || isFetchingQuality),
              !resumeState.isCompleted else { return }
        let livePosition: TimeInterval?
        if let realtimePositionProvider {
            livePosition = realtimePositionProvider()
        } else if let item = session.avPlayer.currentItem, item.status == .readyToPlay {
            let cmTime = item.currentTime()
            if cmTime.isValid, !cmTime.isIndefinite, cmTime.seconds.isFinite, cmTime.seconds >= 0 {
                livePosition = cmTime.seconds
            } else {
                livePosition = nil
            }
        } else {
            livePosition = nil
        }
        if let livePosition, resumeState.accept(position: livePosition) {
            currentTime = livePosition
        }
    }

    /// 暂停、退出、切后台时同步落盘；尚未真正播放过的加载页不能覆盖旧记录。
    func savePlaybackProgress() {
        guard !isStopped else { return }
        flushRealtimePositionBeforeSave()
        if resumeState.isCompleted {
            progressStore.remove(bvid: bvid, cid: cid)
        } else if resumeState.hasUpdatedPosition {
            progressStore.save(bvid: bvid, cid: cid, position: resumeState.position, duration: duration)
            lastSavedPosition = resumeState.position
        }
    }

    func updateWatchAid(_ aid: Int) { reporting.updateWatchAid(aid, context: reportingContext) }

    var reportingContext: PlaybackReportingCoordinator.Context {
        .init(currentTime: currentTime, duration: duration, selectedVideoQuality: selectedVideoQuality,
              playbackRate: playbackRate, isPage: session.surfacePresentation == .page,
              isStopped: isStopped, hasRenderedFirstFrame: hasRenderedFirstFrame,
              isLoading: isLoading, isPlaying: isPlaying)
    }
}
