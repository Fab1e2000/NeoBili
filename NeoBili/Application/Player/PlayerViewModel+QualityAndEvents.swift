import Foundation
import NeoBiliDomain

extension PlayerViewModel {
    func videoQualityTitle(_ quality: Int) -> String {
        let title = PlaybackQuality.videoTitle(quality)
        guard playbackPayload?.hasVideoStream(quality: quality) != true,
              let format = playbackPayload?.supportFormats?.first(where: { $0.quality == quality }) else { return title }
        if format.needsVIP == true { return title + String(localized: "（需大会员）") }
        if format.needsLogin == true { return title + String(localized: "（需登录）") }
        return title
    }

    func cancelQualitySwitchState() {
        qualityRequestID = UUID()
        qualitySwitchTimeoutTask?.cancel()
        qualitySwitchTimeoutTask = nil
        qualityFetchTask?.cancel()
        qualityFetchTask = nil
        isFetchingQuality = false
        isSwitchingQuality = false
    }

    private func scheduleQualitySwitchTimeout(for requestID: UUID) {
        qualitySwitchTimeoutTask?.cancel()
        let timeout = qualitySwitchTimeout
        qualitySwitchTimeoutTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: timeout)
            } catch {
                return
            }
            guard !Task.isCancelled,
                  let self,
                  !self.isStopped,
                  self.qualityRequestID == requestID,
                  self.isSwitchingQuality else { return }
            self.qualitySwitchTimeoutTask = nil
            self.qualityFetchTask?.cancel()
            self.qualityFetchTask = nil
            self.isFetchingQuality = false
            self.isSwitchingQuality = false
            if !self.hasRenderedFirstFrame && self.errorMessage == nil {
                self.showPlaybackError(String(localized: "画质切换超时，请重试或切换其他清晰度"))
            }
        }
    }

    /// 已有轨道直接切换；服务端声明但未下发的画质按所选 qn 正常补取，不能把降级响应当成成功。
    func selectQuality(video: Int? = nil, audio: Int? = nil) async -> String? {
        guard !isStopped, !isLoading, !isFetchingSource, !isSwitchingQuality,
              let originalPayload = playbackPayload else { return nil }
        if let video, !availableVideoQualities.contains(video) { return String(localized: "当前视频不支持该分辨率") }
        if let audio, !availableAudioQualities.contains(audio) { return String(localized: "当前视频不支持该音质") }
        guard video.map({ $0 != selectedVideoQuality }) == true || audio.map({ $0 != selectedAudioQuality }) == true else { return nil }
        let requestID = UUID()
        let initialEngineID = engineID
        qualityRequestID = requestID
        isSwitchingQuality = true
        scheduleQualitySwitchTimeout(for: requestID)
        var didBeginOpening = false
        defer {
            if qualityRequestID == requestID {
                qualityFetchTask = nil
                isFetchingQuality = false
                if !didBeginOpening {
                    qualitySwitchTimeoutTask?.cancel()
                    qualitySwitchTimeoutTask = nil
                    isSwitchingQuality = false
                }
            }
        }
        var next = configuration
        if let video { next.quality = video }
        if let audio { next.audioQuality = audio }
        do {
            var payload = originalPayload
            if let video, !payload.hasVideoStream(quality: video) {
                isFetchingQuality = true
                let loader = qualityPlaybackURLLoader
                let bvid = self.bvid, cid = self.cid
                let task = Task { try await loader(bvid, cid, video) }
                qualityFetchTask = task
                payload = try await task.value
                try Task.checkCancellation()
                guard !isStopped, qualityRequestID == requestID, engineID == initialEngineID else { return nil }
                isFetchingQuality = false
                if !payload.hasVideoStream(quality: video) {
                    return PlaybackTrackSelection.unavailableQualityMessage(video, response: payload, previous: originalPayload)
                }
            }
            let selection = try PlaybackTrackSelection(payload: payload, configuration: next)
            let source = selection.source
            if let video, selection.videoQuality != video {
                return PlaybackTrackSelection.unavailableQualityMessage(video, response: payload, previous: originalPayload)
            }
            guard !isStopped, qualityRequestID == requestID, engineID == initialEngineID else { return nil }
            let position = currentTime
            let playing = isPlaying && !suppressesLocalPlaybackForCasting
            savePlaybackProgress()
            resumeState.prepareForOpen(at: position)
            configuration = next
            playbackPayload = payload.preservingDeclaredQualities(from: originalPayload)
            apply(selection)
            sourceCandidates = source.candidates
            candidateIndex = 0
            recoveryTask?.cancel()
            recoveryTask = nil
            qualityPlaybackIntent = playing
            isLoading = true
            didBeginOpening = true
            // 换独立内核，使旧轨道的 position/firstFrame/error 无法落到新画质。
            replaceSession()
            seedDisplayAspectRatio(from: payload)
            let openedSession = session
            let openedEngineID = engineID
            do {
                try await openCandidateWithFallback(on: openedSession, startTime: position)
                try Task.checkCancellation()
                guard !isStopped, qualityRequestID == requestID, engineID == openedEngineID else {
                    if qualityRequestID == requestID { cancelQualitySwitchState() }
                    return nil
                }
                let shouldPlay = (qualityPlaybackIntent ?? isPlaying) && !suppressesLocalPlaybackForCasting
                if shouldPlay { openedSession.play() } else { openedSession.pause() }
                isPlaying = shouldPlay
            } catch {
                guard !isStopped, qualityRequestID == requestID, engineID == openedEngineID else {
                    if qualityRequestID == requestID { cancelQualitySwitchState() }
                    return nil
                }
                if !error.isCancellation { showPlaybackError(error.localizedDescription) }
                else { showPlaybackError(String(localized: "画质切换已取消，请重试")) }
            }
            return nil
        } catch {
            guard !isStopped, qualityRequestID == requestID, engineID == initialEngineID else { return nil }
            return error.isCancellation ? nil : error.localizedDescription
        }
    }

    func apply(_ selection: PlaybackTrackSelection) {
        selectedVideoQuality = selection.videoQuality
        selectedVideoWidth = selection.video?.width
        selectedVideoHeight = selection.video?.height
        selectedAudioQuality = selection.audioQuality
    }

    func showPlaybackError(_ message: String) {
        reporting.checkpointWatchProgress(context: reportingContext)
        reporting.interrupt(discontinuity: true)
        cancelQualitySwitchState()
        qualityPlaybackIntent = nil
        errorMessage = message
        isPlaying = false
        isLoading = false
        isBuffering = false
        dependencies.systemMedia.deactivate(sessionID: systemMediaSessionID)
    }

    func recoverFromSourceFailure(_ message: String) {
        if isFetchingQuality {
            cancelQualitySwitchState()
        }
        savePlaybackProgress()
        guard candidateIndex + 1 < sourceCandidates.count else {
            showPlaybackError(message)
            return
        }
        candidateIndex += 1
        isLoading = true
        errorMessage = nil
        replaceSession()
        let recoverySession = session
        let recoveryEngineID = engineID
        recoveryTask = Task { [weak self] in
            guard let self, !isStopped, !Task.isCancelled, engineID == recoveryEngineID else { return }
            do {
                try await openCandidateWithFallback(on: recoverySession, startTime: currentTime)
                guard !isStopped, !Task.isCancelled, engineID == recoveryEngineID else { return }
                if suppressesLocalPlaybackForCasting {
                    recoverySession.pause()
                    isPlaying = false
                } else if let playing = qualityPlaybackIntent {
                    if playing { recoverySession.play() } else { recoverySession.pause() }
                    isPlaying = playing
                }
            } catch {
                guard !isStopped, !Task.isCancelled, engineID == recoveryEngineID else { return }
                if !error.isCancellation { showPlaybackError(error.localizedDescription) }
            }
        }
    }

    /// 依次尝试当前及剩余候选播放地址：当首个 CDN 节点在预读/起播阶段连接失败时自动切到备用节点。
    func openCandidateWithFallback(
        on targetSession: MPVPlayerSession,
        startTime: TimeInterval
    ) async throws {
        guard !sourceCandidates.isEmpty else { throw PlayerSessionError.invalidSource }
        var lastError: Error = PlayerSessionError.invalidSource
        var index = min(max(candidateIndex, 0), sourceCandidates.count - 1)
        while index < sourceCandidates.count {
            try Task.checkCancellation()
            guard !isStopped else { throw CancellationError() }
            candidateIndex = index
            do {
                try await sourceOpener(targetSession, sourceCandidates[index], startTime)
                return
            } catch {
                if error.isCancellation || Task.isCancelled || isStopped {
                    throw error
                }
                lastError = error
                index += 1
            }
        }
        throw lastError
    }

    func seedDisplayAspectRatio(from payload: PlayURLData) {
        guard !hasDecodedAspectRatio, let dash = payload.dash,
              let stream = PlaybackSourceBuilder.bestVideoStream(dash.video, preferredQuality: configuration.quality),
              let width = stream.width, let height = stream.height, width > 0, height > 0 else { return }
        displayAspectRatio = Double(width) / Double(height)
    }

    func handle(_ event: PlayerPlaybackEvent) {
        guard !isStopped, errorMessage == nil else { return }

        switch event {
        case .firstFrame:
            qualitySwitchTimeoutTask?.cancel()
            qualitySwitchTimeoutTask = nil
            isSwitchingQuality = false
            hasRenderedFirstFrame = true
            isLoading = false
            isBuffering = false
            if suppressesLocalPlaybackForCasting {
                session.pause()
                isPlaying = false
                isAwaitingPlaybackStart = false
                qualityPlaybackIntent = nil
            } else if let playing = qualityPlaybackIntent {
                if playing { session.play() } else { session.pause() }
                isPlaying = playing
                isAwaitingPlaybackStart = playing
                qualityPlaybackIntent = nil
            }
            syncDanmakuPauseState()
            if isPlaying { session.refreshAudioFocusIfNeeded() }
            dependencies.systemMedia.updateElapsed(currentTime, sessionID: systemMediaSessionID, force: true)
            if isPlaying {
                dependencies.systemMedia.updatePlaybackState(
                    isPlaying: true,
                    sessionID: systemMediaSessionID,
                    rate: playbackRate
                )
            }
            reporting.startPlayerBehaviorIfReady(context: reportingContext)
        case .playing(let playing):
            if suppressesLocalPlaybackForCasting, playing {
                session.pause()
                isPlaying = false
                syncDanmakuPauseState()
                return
            }
            reporting.recordPlayingTransition(playing, context: reportingContext)
            reporting.setPaused(!playing)
            if qualityPlaybackIntent == false, playing {
                session.pause()
                isPlaying = false
                syncDanmakuPauseState()
                return
            }
            isPlaying = playing
            if playing { isAwaitingPlaybackStart = false }
            syncDanmakuPauseState()
            reporting.startPlayerBehaviorIfReady(context: reportingContext)
            if !playing {
                endTemporaryDoubleSpeed()
                savePlaybackProgress()
                reporting.checkpointWatchProgress(context: reportingContext)
                reporting.interrupt()
            }
            dependencies.systemMedia.updateElapsed(currentTime, sessionID: systemMediaSessionID, force: true)
            dependencies.systemMedia.updatePlaybackState(
                isPlaying: playing,
                sessionID: systemMediaSessionID, rate: isBuffering ? 0 : playbackRate
            )
        case .buffering(let buffering):
            let changed = isBuffering != buffering
            isBuffering = buffering
            syncDanmakuPauseState()
            if buffering { reporting.interrupt() }
            if !hasRenderedFirstFrame { isLoading = true }
            if changed, isPlaying {
                dependencies.systemMedia.updateElapsed(currentTime, sessionID: systemMediaSessionID, force: true)
                dependencies.systemMedia.updatePlaybackState(
                    isPlaying: true,
                    sessionID: systemMediaSessionID,
                    rate: buffering ? 0 : playbackRate
                )
            }
        case .position(let position):
            guard hasRenderedFirstFrame, !isLoading, (!isSwitchingQuality || isFetchingQuality),
                  resumeState.accept(position: position) else { return }
            if isPlaying && !isBuffering { reporting.noteActivePosition() }
            currentTime = position
            reporting.startPlayerBehaviorIfReady(context: reportingContext)
            danmaku?.update(currentTime: position)
            if abs(position - lastSavedPosition) >= 15 { savePlaybackProgress() }
            let checkpoint = reporting.observe(
                position: position, isActive: isPlaying && !isBuffering,
                isMiniPlayer: session.surfacePresentation == .mini
            )
            reporting.startWatchReportIfReady(context: reportingContext)
            reporting.enqueueWatchReport(checkpoint, context: reportingContext)
            dependencies.systemMedia.updateElapsed(
                position,
                sessionID: systemMediaSessionID
            )
        case .seekCompleted(let position):
            guard hasRenderedFirstFrame, !isLoading, (!isSwitchingQuality || isFetchingQuality),
                  resumeState.confirm(position: position) else { return }
            currentTime = position
            reporting.interrupt()
            savePlaybackProgress()
            dependencies.systemMedia.updateElapsed(position, sessionID: systemMediaSessionID, force: true)
        case .duration(let duration):
            if duration.isFinite, duration > 0 {
                self.duration = duration
                dependencies.systemMedia.updateDuration(
                    duration,
                    sessionID: systemMediaSessionID
                )
            }
        case .buffered(let buffered):
            let next = max(currentTime + buffered, currentTime)
            if abs(next - bufferedTime) >= 0.25 { bufferedTime = next }
        case .displayAspectRatio(let ratio):
            if ratio.isFinite, ratio > 0 {
                displayAspectRatio = ratio
                hasDecodedAspectRatio = true
            }
        case .decodedVideoSize(let width, let height):
            if width > 0, height > 0 {
                decodedVideoWidth = width
                decodedVideoHeight = height
            }
        case .ended:
            guard hasRenderedFirstFrame, !isLoading, !isSwitchingQuality else { return }
            isPlaying = false
            isAwaitingPlaybackStart = false
            endTemporaryDoubleSpeed()
            isLoading = false
            danmaku?.setPaused(true)
            resumeState.complete()
            savePlaybackProgress()
            reporting.complete(duration: duration)
            reporting.finishPlayerBehavior(context: reportingContext)
            reporting.finishWatchReport(context: reportingContext)
            if sleepsAfterVideoEnd {
                enterSleep()
                dependencies.systemMedia.updatePlaybackState(
                    isPlaying: false,
                    sessionID: systemMediaSessionID, rate: playbackRate
                )
            } else {
                dependencies.systemMedia.updatePlaybackState(
                    isPlaying: false,
                    sessionID: systemMediaSessionID, rate: playbackRate
                )
                onPlaybackEnded?()
            }
        case .error(let message):
            recoverFromSourceFailure(message)
        }
    }
}
