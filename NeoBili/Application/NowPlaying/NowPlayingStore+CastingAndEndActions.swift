import Foundation
import NeoBiliDomain

extension NowPlayingStore {
    // MARK: - 无线投屏音频仲裁与后台自动切集接力

    func bindCastSession() {
        guard let castSession else {
            syncCastPlaybackArbitration()
            return
        }
        castSession.onPlaybackEnded = { [weak self, weak castSession] mediaID in
            guard let self, let castSession else { return }
            self.handleCastPlaybackEnded(mediaID: mediaID, castSession: castSession)
        }
        castSession.onCastStateChanged = { [weak self] in
            self?.syncCastPlaybackArbitration()
        }
        syncCastPlaybackArbitration()
    }

    func syncCastPlaybackArbitration() {
        let casting = isCastingActive
        player?.suppressesLocalPlaybackForCasting = casting
        livePlayer?.suppressesLocalPlaybackForCasting = casting
    }

    func exitCasting(in castSession: CastSessionModel) async {
        backgroundCastHandoffTask?.cancel()
        backgroundCastHandoffTask = nil
        if let player, castSession.isCasting(mediaID: player.castMediaID) {
            await player.resumeAfterCasting(in: castSession)
        } else if let livePlayer, castSession.isCasting(mediaID: livePlayer.castMediaID) {
            await livePlayer.resumeAfterCasting(in: castSession)
        } else if castSession.isCastModeActive {
            await castSession.stopCasting()
        }
        syncCastPlaybackArbitration()
    }

    /// 当视频页已收起（`InlineVideoPlayer` 未挂载）而无线投屏处于激活态时，
    /// 自动切分P、自动连播下一集或离线自动切集由 Store 直接接力投送到电视，同时保持手机静音暂停。
    func scheduleBackgroundCastHandoffIfNeeded(for targetPlayer: PlayerViewModel) {
        backgroundCastHandoffTask?.cancel()
        backgroundCastHandoffTask = nil
        guard !isExpanded,
              let castSession,
              castSession.isCastModeActive,
              let target = castSession.handoffTarget(for: targetPlayer.castMediaID) else {
            return
        }
        targetPlayer.suppressesLocalPlaybackForCasting = true
        let mediaID = targetPlayer.castMediaID
        let bvid = targetPlayer.bvid
        let cid = targetPlayer.cid
        let startPosition = targetPlayer.currentTime
        let fallbackDuration = targetPlayer.duration
        let offline = targetPlayer.offline
        let desiredVideo = targetPlayer.configuration.quality
        let desiredAudio = PlaybackQuality.preferredAudioQuality(hiResEnabled: PlaybackQuality.isHiResEnabled())
        let services = dependencies.services

        backgroundCastHandoffTask = Task { @MainActor [weak self, weak castSession, weak targetPlayer] in
            guard let self, let castSession, let targetPlayer,
                  self.player === targetPlayer, !Task.isCancelled else { return }
            let resolvedTitle = self.resolvedCastTitle(for: targetPlayer)
            let resolvedSubtitle = self.resolvedCastSubtitle(for: targetPlayer)
            do {
                let request: CastMediaRequest
                if let offline {
                    guard let videoURL = offline.videoURLs.first else {
                        throw CastError.mediaUnavailable(String(localized: "离线缓存文件不可用"))
                    }
                    let source: CastMediaSource = if let audioURL = offline.audioURL {
                        .localDualTrack(videoURL: videoURL, audioURL: audioURL)
                    } else {
                        .localFile(url: videoURL, mimeType: "video/mp4")
                    }
                    request = CastMediaRequest(
                        id: mediaID,
                        title: resolvedTitle,
                        subtitle: resolvedSubtitle,
                        kind: .offlineVideo,
                        startPosition: startPosition,
                        duration: fallbackDuration > 0 ? fallbackDuration : offline.entry.video.duration,
                        source: source
                    )
                } else {
                    let payload = try await services.video.playURL(bvid: bvid, cid: cid, quality: desiredVideo)
                    guard !Task.isCancelled, self.player === targetPlayer else { return }
                    request = try Self.buildOnlineCastRequest(
                        payload: payload,
                        mediaID: mediaID,
                        title: resolvedTitle,
                        subtitle: resolvedSubtitle,
                        startPosition: startPosition,
                        fallbackDuration: fallbackDuration,
                        desiredVideoQuality: desiredVideo,
                        desiredAudioQuality: desiredAudio
                    )
                }
                _ = await castSession.startHandoff(to: target, media: request)
            } catch {
                // 保持本机静音压制与已有投屏会话标题一致，不切回手机扬声器外放。
            }
        }
    }

    private func resolvedCastTitle(for targetPlayer: PlayerViewModel) -> String {
        if let offline = targetPlayer.offline {
            let title = offline.entry.video.displayTitle
            return title.isEmpty ? targetPlayer.bvid : title
        }
        let base = detailViewModel?.detail?.title ?? route?.title ?? targetPlayer.bvid
        return base.isEmpty ? targetPlayer.bvid : base
    }

    private func resolvedCastSubtitle(for targetPlayer: PlayerViewModel) -> String {
        if let offline = targetPlayer.offline {
            return offline.entry.video.author
        }
        if let detail = detailViewModel?.detail,
           detail.pages.count > 1,
           let part = detail.pages.first(where: { $0.cid == targetPlayer.cid })?.part,
           !part.isEmpty {
            return part
        }
        return detailViewModel?.detail?.owner.name ?? route?.artist ?? ""
    }

    private static func buildOnlineCastRequest(
        payload: PlayURLData,
        mediaID: String,
        title: String,
        subtitle: String,
        startPosition: TimeInterval,
        fallbackDuration: TimeInterval,
        desiredVideoQuality: Int,
        desiredAudioQuality: Int
    ) throws -> CastMediaRequest {
        let headers = [
            "Referer": "https://www.bilibili.com",
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
        ]
        if let dash = payload.dash, !dash.video.isEmpty {
            let validVideos = dash.video.filter { URL.biliSecure($0.baseUrl) != nil }
            if let pickedVideo = pickCastDashVideo(from: validVideos, preferredQuality: desiredVideoQuality),
               let videoURL = URL.biliSecure(pickedVideo.baseUrl) {
                let validAudios = dash.allAudio.filter { URL.biliSecure($0.baseUrl) != nil }
                let pickedAudio = validAudios.first(where: { $0.id == desiredAudioQuality })
                    ?? validAudios.max { PlaybackQuality.audioRank($0.id) < PlaybackQuality.audioRank($1.id) }
                let audioURL = pickedAudio.flatMap { URL.biliSecure($0.baseUrl) }
                let totalDuration = dash.duration > 0 ? Double(dash.duration) : fallbackDuration
                return CastMediaRequest(
                    id: mediaID,
                    title: title,
                    subtitle: subtitle,
                    kind: .video,
                    startPosition: startPosition,
                    duration: totalDuration,
                    source: .remoteDualTrack(videoURL: videoURL, audioURL: audioURL, headers: headers)
                )
            }
        }
        guard let rawURL = payload.durl?.first?.url,
              let mediaURL = URL.biliSecure(rawURL) else {
            throw CastError.mediaUnavailable(String(localized: "未获取到可投屏的视频地址"))
        }
        let durlDuration = payload.durl.map { Double($0.reduce(0) { $0 + ($1.length ?? 0) }) / 1_000 } ?? fallbackDuration
        return CastMediaRequest(
            id: mediaID,
            title: title,
            subtitle: subtitle,
            kind: .video,
            startPosition: startPosition,
            duration: durlDuration > 0 ? durlDuration : fallbackDuration,
            source: .remoteHTTP(url: mediaURL, headers: headers, mimeType: "video/mp4")
        )
    }

    private static func pickCastDashVideo(from streams: [DashStream], preferredQuality: Int) -> DashStream? {
        guard !streams.isEmpty else { return nil }
        let matching = streams.filter { $0.id == preferredQuality }
        let pool: [DashStream] = if !matching.isEmpty {
            matching
        } else {
            streams.filter { $0.id == (streams.map(\.id).max() ?? preferredQuality) }
        }
        func codecRank(_ stream: DashStream) -> Int {
            let codecs = stream.codecs.lowercased()
            if codecs.contains("avc") { return 3 }
            if codecs.contains("hev") || codecs.contains("hvc") { return 2 }
            if codecs.contains("av01") { return 1 }
            return 0
        }
        return pool.sorted { lhs, rhs in
            let lRank = codecRank(lhs), rRank = codecRank(rhs)
            if lRank != rRank { return lRank > rRank }
            return lhs.bandwidth > rhs.bandwidth
        }.first
    }

    // MARK: - 离线缓存播放与统一进度命名空间

    var offlineProgressStore: PlaybackProgressStore {
        dependencies.offlineProgress ?? fallbackOfflineProgressStore
    }

    func openOffline(_ id: String, service: OfflineCacheService, from sourceID: String,
                     preservesMiniPlayer: Bool = false) async throws {
        // 申请播放租约可能失败，成功切换时再由 closeActiveMedia 取消原退场兜底。
        let request = UUID()
        offlineOpenRequest = request
        if offline?.entry.id == id {
            if !preservesMiniPlayer {
                requestPageExpansion(from: sourceID, reusingActiveMiniPlayer: true, waitsForEntrance: false)
            }
            return
        }
        let descriptor = try await service.playback(id)
        guard offlineOpenRequest == request, !Task.isCancelled else {
            await service.releasePlayback(descriptor.leaseID)
            return
        }
        let keepsMiniPlayer = preservesMiniPlayer && !isExpanded && (isMiniPlayerPresented || isCastingActive)
        closeActiveMedia(cancellingOfflineOpen: false)
        offline = descriptor
        offlineService = service
        section = .description
        isDescriptionExpanded = false
        descriptionScroll = VideoDescriptionScrollState()
        let video = descriptor.entry.video
        route = VideoDetailRoute(bvid: video.bvid, cid: video.cid, cover: descriptor.coverURL?.absoluteString,
                                 title: video.displayTitle, artist: video.author, aid: video.aid)
        selectedCid = video.cid
        hasRequestedPlayback = true
        let model = PlayerViewModel(
            bvid: video.bvid,
            cid: video.cid,
            offline: descriptor,
            configuration: playbackConfiguration,
            progressStore: offlineProgressStore,
            dependencies: dependencies
        )
        model.suppressesLocalPlaybackForCasting = isCastingActive
        model.onPlaybackEnded = { [weak self, weak model] in
            guard let self, let model else { return }
            self.handlePlaybackEnded(for: model)
        }
        model.session.surfacePresentation = keepsMiniPlayer ? .mini : .page
        model.session.surfaceOwnership.onPageHostMounted = { [weak self] in
            self?.pipCoordinator?.syncState()
        }
        player = model
        if keepsMiniPlayer {
            setPresentationPhaseToMiniPlayer()
        }
        pipCoordinator?.syncState()
        model.updateSystemMediaMetadata(title: video.displayTitle, artist: video.author, artworkURL: descriptor.coverURL)
        playerLoadTask = Task { await model.load() }
        if !keepsMiniPlayer {
            requestPageExpansion(from: sourceID, reusingActiveMiniPlayer: false, waitsForEntrance: false)
        } else {
            scheduleBackgroundCastHandoffIfNeeded(for: model)
        }
    }

    func releaseOffline(cancellingPendingOpen: Bool = true) {
        if cancellingPendingOpen { offlineOpenRequest = UUID() }
        if let offline, let offlineService {
            if let player {
                player.stop { Task { await offlineService.releasePlayback(offline.leaseID) } }
            } else {
                Task { await offlineService.releasePlayback(offline.leaseID) }
            }
        }
        offline = nil
        offlineService = nil
    }

    func removeOfflineProgress(for entry: OfflineCacheEntry) {
        offlineProgressStore.remove(bvid: entry.video.bvid, cid: entry.video.cid)
    }

    // MARK: - 播放模式与播完切换

    /// 当前视频是否存在分 P / 合集（或离线多 P），用于区分「自动切集」与「自动连播」。
    var hasCurrentEpisodes: Bool {
        if let offline {
            return offlineGroupEntryIDsProvider(offline.entry.video.groupID).count > 1
        }
        let partsCount = detailViewModel?.detail?.pages.count ?? 0
        if partsCount > 1 { return true }
        return detailViewModel?.detail?.ugcSeason?.episodes.isEmpty == false
    }

    func handlePlaybackEnded(for endedPlayer: PlayerViewModel) {
        guard player === endedPlayer else { return }
        let action = resolveEndAction(sleepsAfterVideoEnd: endedPlayer.sleepsAfterVideoEnd, player: endedPlayer)
        applyEndAction(action, onLoop: { endedPlayer.play() })
    }

    func handleCastPlaybackEnded(mediaID: String, castSession: CastSessionModel) {
        guard let player else { return }
        guard player.castMediaID == mediaID else { return }
        let action = resolveEndAction(sleepsAfterVideoEnd: player.sleepsAfterVideoEnd, player: player)
        applyEndAction(action, onSleep: { player.cancelSleepTimer() },
                       onLoop: { Task { await castSession.replayCurrentMedia() } })
    }

    private func applyEndAction(
        _ action: PlaybackModeSettings.EndAction, onSleep: () -> Void = {}, onLoop: () -> Void
    ) {
        let keepsMiniPlayer = !isExpanded && (isMiniPlayerPresented || isCastingActive)
        switch action {
        case .sleep:
            onSleep()
        case .pause:
            break
        case .loop:
            onLoop()
        case .nextPart(let cid):
            hasRequestedPlayback = true
            selectPart(cid: cid)
        case .nextSeasonEpisode(let episode):
            openEpisode(episode, forceAutoPlay: true, preservesMiniPlayer: keepsMiniPlayer, isAutomatic: true)
        case .nextOfflineEntry(let id):
            switchOfflineEntry(to: id, preservesMiniPlayer: keepsMiniPlayer)
        case .nextRelated(let video):
            openRelated(video, forceAutoPlay: true, preservesMiniPlayer: keepsMiniPlayer, isAutomatic: true)
        }
    }

    private func resolveEndAction(sleepsAfterVideoEnd: Bool, player: PlayerViewModel) -> PlaybackModeSettings.EndAction {
        let offlineIDs = offline.map { offlineGroupEntryIDsProvider($0.entry.video.groupID) } ?? []
        return PlaybackModeSettings.resolveEndAction(
            sleepsAfterVideoEnd: sleepsAfterVideoEnd,
            loopEnabled: PlaybackModeSettings.isLoopEnabled(in: defaults),
            autoAdvanceEnabled: PlaybackModeSettings.isAutoAdvanceEnabled(in: defaults),
            isOffline: player.isOffline,
            currentBvid: player.bvid,
            currentCid: player.cid,
            parts: detailViewModel?.detail?.pages ?? [],
            season: detailViewModel?.detail?.ugcSeason,
            related: detailViewModel?.related ?? [],
            visitedBvids: visitedBvids,
            offlineEntryIDs: offlineIDs,
            currentOfflineEntryID: offline?.entry.id
        )
    }

    private func switchOfflineEntry(to id: String, preservesMiniPlayer: Bool = false) {
        guard let service = offlineService else { return }
        let sourceID = presentationState.entrySourceID
        Task { @MainActor [weak self] in
            guard let self else { return }
            try? await self.openOffline(id, service: service, from: sourceID, preservesMiniPlayer: preservesMiniPlayer)
        }
    }
}
