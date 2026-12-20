import Foundation
import NeoBiliDomain
import SwiftUI

extension NowPlayingStore {
    var isWaitingForPlayback: Bool { route != nil && !hasRequestedPlayback }

    var hasMedia: Bool { route != nil || livePlayer != nil }
    var activeSession: MPVPlayerSession? { livePlayer?.session ?? player?.session }
    var hasRenderedFirstFrame: Bool { livePlayer?.hasRenderedFirstFrame ?? player?.hasRenderedFirstFrame ?? false }
    var isPlaying: Bool { livePlayer?.isPlaying ?? player?.isPlaying ?? false }
    var isLoading: Bool { livePlayer?.isLoading ?? player?.isLoading ?? true }

    func togglePlayback() {
        if let livePlayer { livePlayer.togglePlayback() }
        else if let player { player.togglePlayPause() }
        else { requestPlayback() }
    }

    func requestPlayback() {
        guard route != nil, !hasRequestedPlayback else { return }
        hasRequestedPlayback = true
        startPlayerIfPossible()
    }

    func selectPart(cid: Int) {
        selectPart(cid: cid, preservesPendingStartTime: false)
    }

    func selectPart(cid: Int, preservesPendingStartTime: Bool) {
        guard activeCid != cid || (player != nil && player?.cid != cid) else { return }
        if !preservesPendingStartTime { pendingStartTime = nil }
        previousAspectRatio = nil
        selectedCid = cid
        startPlayerIfPossible()
    }

    private func resolvedCid(for target: VideoDetailRoute, in detail: VideoDetail?) -> Int? {
        if let cid = target.cid { return cid }
        if let part = target.initialPart,
           let matched = detail?.pages.first(where: { $0.page == part }) {
            return matched.cid
        }
        return nil
    }

    func applyInPlaceNavigation(from target: VideoDetailRoute) {
        if let part = target.initialPart {
            route?.initialPart = part
        }
        if let targetCid = resolvedCid(for: target, in: detailViewModel?.detail) {
            if targetCid != activeCid || (player != nil && player?.cid != targetCid) {
                pendingStartTime = target.initialStartTime
                selectPart(cid: targetCid, preservesPendingStartTime: true)
                return
            }
        } else if detailViewModel?.detail == nil, target.initialPart != nil {
            selectedCid = nil
            pendingStartTime = target.initialStartTime
            return
        }

        guard let seekTime = target.initialStartTime else { return }
        if let player, player.cid == activeCid {
            if player.hasRenderedFirstFrame, !player.isLoading {
                let clamped = player.duration.isFinite && player.duration > 0
                    ? min(max(0, seekTime), max(0, player.duration - 1))
                    : max(0, seekTime)
                Task { [weak self, weak player] in
                    guard let self, let player, self.player === player else { return }
                    await player.seek(to: clamped)
                }
            } else {
                player.applyPendingStartTime(seekTime)
                pendingStartTime = nil
            }
        } else {
            pendingStartTime = seekTime
        }
    }

    // MARK: - 内部

    func start(_ newRoute: VideoDetailRoute, forceAutoPlay: Bool = false, preservesMiniPlayer: Bool = false) {
        let replacesVideo = isExpanded && route != nil && !awaitsPageEntrance
        let oldRatio = inlineAspectRatio ?? InlineVideoLayout.defaultAspectRatio
        let keepsMiniPlayer = preservesMiniPlayer && !isExpanded && (isMiniPlayerPresented || isCastingActive)
        releaseOffline()
        cancelLoads()
        player?.stop()
        player = nil
        if keepsMiniPlayer {
            setPlaybackPresentationPhase(.miniPlayer)
        } else if !isExpanded {
            setPlaybackPresentationPhase(.idle)
        }

        let cached = preparationCache.cachedDetail(for: newRoute.bvid)
        var newRoute = newRoute
        if newRoute.dimension?.isValid != true {
            newRoute.dimension = dependencies.cachedDimension(newRoute.bvid, newRoute.cid)
                ?? newRoute.dimension(for: newRoute.cid, detail: cached)
                ?? preparationCache.cachedDimension(for: newRoute)
        }
        route = newRoute
        visitedBvids.insert(newRoute.bvid)
        hasRequestedPlayback = forceAutoPlay || DetailPlaybackSettings.isAutoPlayEnabled(in: defaults)
        selectedCid = newRoute.cid ?? resolvedCid(for: newRoute, in: cached)
        pendingStartTime = newRoute.initialStartTime
        if !replacesVideo {
            section = .description
        }
        isDescriptionExpanded = false
        descriptionScroll = VideoDescriptionScrollState()
        resetCommentScroll()
        commentsViewModel = newRoute.aid.flatMap { aid in
            guard aid > 0 else { return nil }
            return CommentsViewModel(oid: aid, type: 1, services: dependencies.services)
        }

        let viewModel = detailModelFactory(newRoute, cached)
        detailViewModel = viewModel
        entranceAspectRatio = awaitsPageEntrance ? (trustedAspectRatio ?? InlineVideoLayout.defaultAspectRatio) : nil
        setReplacementState(replacesVideo)
        previousAspectRatio = replacesVideo && trustedAspectRatio == nil ? oldRatio : nil
        if previousAspectRatio != nil {
            aspectRatioTimeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                self?.previousAspectRatio = nil
            }
        }

        loadDetail(viewModel)
        loadTasks = [
            Task { await viewModel.loadRelated() },
            Task { await viewModel.loadEntryExtras() }
        ]
        loadFirstComments()

        startPlayerIfPossible()
        if keepsMiniPlayer {
            pipCoordinator?.syncState()
        }
    }

    func retryDetail() {
        guard let viewModel = detailViewModel, viewModel.detail == nil,
              detailLoadTask == nil else { return }
        loadDetail(viewModel)
    }

    func loadDetail(_ viewModel: VideoDetailViewModel) {
        detailLoadTask = Task(priority: .userInitiated) { [weak self] in
            let commentRevision = self?.commentsViewModel?.mutationRevision
            await viewModel.load()
            guard !Task.isCancelled, let self, self.detailViewModel === viewModel else { return }
            defer {
                if self.detailViewModel === viewModel { self.detailLoadTask = nil }
            }
            guard let detail = viewModel.detail else {
                if viewModel.errorMessage != nil { self.previousAspectRatio = nil }
                return
            }
            if self.selectedCid == nil, let route = self.route,
               let targetCid = self.resolvedCid(for: route, in: detail) {
                self.selectedCid = targetCid
            }
            self.startPlayerIfPossible()
            self.refreshSystemMediaMetadata()
            self.buildCommentsIfNeeded(since: commentRevision)
            await viewModel.loadExtras()
        }
    }

    func startPlayerIfPossible() {
        guard offline == nil else { return }
        if isVideoPageDismissalInProgress,
           !PlaybackWindowSettings.isEnabled(in: defaults),
           !isCastingActive {
            return
        }
        guard hasRequestedPlayback, let route, let cid = activeCid else { return }
        if let player, player.bvid == route.bvid, player.cid == cid {
            player.suppressesLocalPlaybackForCasting = isCastingActive
            player.updateWatchAid(route.aid ?? detailViewModel?.detail?.aid ?? 0)
            return
        }

        playerLoadTask?.cancel()
        playerLoadTask = nil
        player?.stop()
        let startTime = pendingStartTime
        pendingStartTime = nil
        let newPlayer = PlayerViewModel(
            bvid: route.bvid,
            cid: cid,
            aid: route.aid ?? detailViewModel?.detail?.aid ?? 0, playbackEntry: route.playbackEntry,
            initialStartTime: startTime,
            configuration: playbackConfiguration, danmakuLoader: dependencies.loadDanmaku, dependencies: dependencies
        )
        newPlayer.suppressesLocalPlaybackForCasting = isCastingActive
        newPlayer.onPlaybackEnded = { [weak self, weak newPlayer] in
            guard let self, let newPlayer else { return }
            self.handlePlaybackEnded(for: newPlayer)
        }
        newPlayer.session.surfacePresentation = isMiniPlayerPresented && !isVideoPageDismissalInProgress ? .mini : .page
        newPlayer.session.surfaceOwnership.onPageHostMounted = { [weak self] in
            self?.pipCoordinator?.syncState()
        }
        player = newPlayer
        pipCoordinator?.syncState()
        refreshSystemMediaMetadata()
        playerLoadTask = Task(priority: .userInitiated) {
            guard !Task.isCancelled else { return }
            await newPlayer.load()
        }
        scheduleBackgroundCastHandoffIfNeeded(for: newPlayer)
    }

    func refreshSystemMediaMetadata() {
        guard let route, let player else { return }
        let detail = detailViewModel?.detail
        var title = detail?.title ?? route.title ?? String(localized: "Bilibili 视频")
        if let detail,
           detail.pages.count > 1,
           let part = detail.pages.first(where: { $0.cid == player.cid })?.part,
           !part.isEmpty {
            title += " · \(part)"
        }
        player.updateSystemMediaMetadata(
            title: title,
            artist: detail?.owner.name ?? route.artist ?? "",
            artworkURL: detail?.secureCoverURL ?? route.secureCoverURL
        )
    }

    func buildCommentsIfNeeded(since commentRevision: Int?) {
        guard let detail = detailViewModel?.detail, detail.aid > 0 else { return }
        if let commentsViewModel, commentsViewModel.oid == detail.aid {
            commentsViewModel.updateVideoContext(uploaderID: detail.owner.mid, initialCount: detail.stat.reply,
                                                 since: commentRevision ?? commentsViewModel.mutationRevision)
        } else {
            commentsViewModel = CommentsViewModel(oid: detail.aid, type: 1, uploaderID: detail.owner.mid,
                                                 initialCount: detail.stat.reply, services: dependencies.services)
            loadFirstComments()
        }
    }

    func loadFirstComments() {
        commentLoadTask?.cancel()
        guard let commentsViewModel else { return }
        commentLoadTask = Task(priority: .utility) {
            guard !Task.isCancelled else { return }
            await commentsViewModel.loadInitial()
        }
    }

    func cancelLoads() {
        aspectRatioTimeout?.cancel()
        aspectRatioTimeout = nil
        previousAspectRatio = nil
        setReplacementState(false)
        commentLoadTask?.cancel()
        commentLoadTask = nil
        detailLoadTask?.cancel()
        detailLoadTask = nil
        playerLoadTask?.cancel()
        playerLoadTask = nil
        for task in loadTasks {
            task.cancel()
        }
        loadTasks.removeAll()
    }

}
