import NeoBiliDomain
import Foundation
import Observation
import SwiftUI

extension EnvironmentValues {
    @Entry var castSession: CastSessionModel? = nil
}

@MainActor
@Observable
final class CastSessionModel {
    enum Phase: Equatable {
        case idle
        case connecting
        case casting
        case error(String)
    }

    struct HandoffTarget: Identifiable {
        let id: UUID
        let device: CastDevice
        let mediaID: String
        fileprivate let sessionToken: UUID
    }

    enum LocalResume: Equatable {
        case onDemand(TimeInterval?)
        case live
    }

    private let service: CastService
    private let pollInterval: Duration
    private let recentDefaults: UserDefaults?
    private static let recentDevicesKey = "neobili.cast.recent-devices"
    private static let maxRecentDevices = 5

    private(set) var devices: [CastDevice] = []
    private(set) var recentDevices: [CastDevice] = []
    private(set) var isDiscovering = false
    private(set) var discoveryError: String?

    private(set) var activeDevice: CastDevice?
    private(set) var activeMedia: CastMediaRequest?
    private(set) var phase: Phase = .idle
    private(set) var transportState: CastTransportState = .unknown
    private(set) var currentTime: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    private(set) var volume: Int?
    private(set) var controlError: String?
    private(set) var isSwitchingStream = false

    var isScrubbing = false
    @ObservationIgnored var onPlaybackEnded: (@MainActor (String) -> Void)?
    @ObservationIgnored var onCastStateChanged: (@MainActor () -> Void)?
    private var baseTimeOffset: TimeInterval = 0
    @ObservationIgnored private var discoverTask: Task<Void, Never>?
    @ObservationIgnored private var discoveryRequestID: UUID?
    private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var transportChange: Task<Void, Error>?
    @ObservationIgnored private var transportDevice: CastDevice?
    private var sessionToken = UUID()
    @ObservationIgnored private var handoffIntent: UUID?
    private var endedNotifiedToken: UUID?

    init(service: CastService = CastService(),
         pollInterval: Duration = .seconds(1),
         recentDefaults: UserDefaults? = .standard) {
        self.service = service
        self.pollInterval = pollInterval
        self.recentDefaults = recentDefaults
        self.recentDevices = Self.loadRecentDevices(from: recentDefaults)
    }

    func removeRecentDevice(_ device: CastDevice) {
        recentDevices.removeAll { $0.id == device.id }
        saveRecentDevices()
    }

    var isActive: Bool {
        activeDevice != nil && activeMedia != nil && phase != .idle
    }

    /// 投屏模式是否开启：开启后离开播放页不会断开连接，点播新视频、离线缓存或直播时自动切换到当前投屏设备。
    var isCastModeActive: Bool {
        activeDevice != nil && phase != .idle
    }

    func isCasting(mediaID: String) -> Bool {
        activeMedia?.id == mediaID && phase != .idle
    }

    func handoffTarget(for mediaID: String) -> HandoffTarget? {
        guard let activeDevice, isCastModeActive, !isCasting(mediaID: mediaID) else { return nil }
        return selectedTarget(for: mediaID, device: activeDevice)
    }

    func selectedTarget(for mediaID: String, device: CastDevice) -> HandoffTarget {
        let id = UUID()
        handoffIntent = id
        return HandoffTarget(id: id, device: device, mediaID: mediaID, sessionToken: sessionToken)
    }

    @discardableResult
    func startHandoff(to target: HandoffTarget, media: CastMediaRequest) async -> Bool {
        guard !Task.isCancelled,
              handoffIntent == target.id,
              sessionToken == target.sessionToken,
              media.id == target.mediaID else { return false }
        return await startCasting(device: target.device, media: media)
    }

    @discardableResult
    func discover(timeout: TimeInterval = 3.0) -> Task<Void, Never> {
        discoverTask?.cancel()
        let request = UUID()
        discoveryRequestID = request
        isDiscovering = true
        discoveryError = nil
        let task = Task { [weak self, service] in
            defer {
                if let self, self.discoveryRequestID == request {
                    self.discoveryRequestID = nil
                    self.discoverTask = nil
                    self.isDiscovering = false
                }
            }
            do {
                let found = try await service.discoverDevices(timeout: timeout)
                guard !Task.isCancelled, let self, self.discoveryRequestID == request else { return }
                // 保留之前手动添加的设备，并与最新发现结果去重合并。
                var merged = found
                var seen = Set(found.map(\.id))
                for existing in self.devices where seen.insert(existing.id).inserted {
                    if existing.id == self.activeDevice?.id {
                        merged.insert(existing, at: 0)
                    }
                }
                self.devices = merged
            } catch {
                guard !Task.isCancelled, let self, self.discoveryRequestID == request else { return }
                self.discoveryError = error.localizedDescription
            }
        }
        discoverTask = task
        return task
    }

    func addManualDevice(address: String) async throws -> CastDevice {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = trimmed.contains("://") ? trimmed : "http://\(trimmed)"
        guard let url = URL(string: normalized),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              url.host?.isEmpty == false else {
            throw CastError.invalidDeviceAddress
        }
        let device = try await service.inspectDevice(location: url)
        if !devices.contains(where: { $0.id == device.id }) {
            devices.insert(device, at: 0)
        }
        rememberRecentDevice(device)
        discoveryError = nil
        return device
    }

    @discardableResult
    func startCasting(device: CastDevice, media: CastMediaRequest) async -> Bool {
        pollTask?.cancel()
        let token = UUID()
        sessionToken = token

        let previousMedia = activeMedia
        let previousBaseOffset = baseTimeOffset
        let previousTime = currentTime
        let previousDuration = duration
        let isInSessionMediaSwitch = phase == .casting
            && activeDevice?.id == device.id
            && previousMedia != nil
            && previousMedia?.id != media.id

        activeDevice = device
        controlError = nil
        isScrubbing = false

        if isInSessionMediaSwitch {
            // 投屏中切换分P/剧集/新视频时，等新流真正成功下发到电视后再替换 activeMedia，
            // 避免切换失败时悬浮小窗标题已被改成未成功投送的新视频而与电视实际播放内容脱节。
            isSwitchingStream = true
        } else {
            activeMedia = media
            phase = .connecting
            transportState = .transitioning
            baseTimeOffset = media.source.usesServerSideTimeSeek ? media.startPosition : 0
            currentTime = media.startPosition
            duration = media.duration
            volume = nil
            isSwitchingStream = false
        }
        onCastStateChanged?()

        do {
            try await startMedia(media, on: device, token: token)
            guard sessionToken == token else { return false }
            rememberRecentDevice(device)
            activeMedia = media
            baseTimeOffset = media.source.usesServerSideTimeSeek ? media.startPosition : 0
            currentTime = media.startPosition
            duration = media.duration
            phase = .casting
            transportState = .playing
            isSwitchingStream = false
            onCastStateChanged?()
            startPolling(token: token, device: device, media: media)
            if device.renderingControlURL != nil {
                let initialVolume = try? await service.volume(device: device)
                guard sessionToken == token else { return false }
                if volume == nil { volume = initialVolume }
            }
            return true
        } catch {
            guard sessionToken == token else { return false }
            let message = error.localizedDescription
            controlError = message
            isSwitchingStream = false
            if isInSessionMediaSwitch, let previousMedia {
                activeMedia = previousMedia
                baseTimeOffset = previousBaseOffset
                currentTime = previousTime
                duration = previousDuration
                phase = .casting
                onCastStateChanged?()
                startPolling(token: token, device: device, media: previousMedia)
            } else {
                phase = .error(message)
                transportState = .stopped
                onCastStateChanged?()
            }
            return false
        }
    }

    /// 投屏期间热更新媒体源（如切换点播画质或直播清晰度）：保持当前投屏会话与进度上下文，失败不退出投屏模式。
    @discardableResult
    func hotUpdateMedia(_ media: CastMediaRequest) async -> Bool {
        guard let device = activeDevice, isCasting(mediaID: media.id) else { return false }
        pollTask?.cancel()
        let token = UUID()
        sessionToken = token
        isSwitchingStream = true
        isScrubbing = false
        controlError = nil

        do {
            try await startMedia(media, on: device, token: token)
            guard sessionToken == token else { return false }
            activeMedia = media
            baseTimeOffset = media.source.usesServerSideTimeSeek ? media.startPosition : 0
            if media.duration > 0 { duration = media.duration }
            if media.source.usesServerSideTimeSeek { currentTime = media.startPosition }
            phase = .casting
            transportState = .playing
            isSwitchingStream = false
            startPolling(token: token, device: device, media: media)
            return true
        } catch {
            guard sessionToken == token else { return false }
            isSwitchingStream = false
            controlError = error.localizedDescription
            if let existing = activeMedia, phase == .casting {
                startPolling(token: token, device: device, media: existing)
            }
            return false
        }
    }

    func togglePlayPause() async {
        guard let device = activeDevice, phase == .casting else { return }
        await controlTransport { token in
            let shouldPause = self.transportState.isPlaying
            if shouldPause {
                try await self.service.pause(device: device)
            } else {
                try await self.service.play(device: device)
            }
            guard self.sessionToken == token else { return }
            self.transportState = shouldPause ? .paused : .playing
        }
    }

    func seek(to seconds: TimeInterval) async {
        guard let device = activeDevice,
              let media = activeMedia,
              media.kind.supportsSeeking,
              seconds.isFinite,
              phase == .casting else { return }
        let clamped = max(0, duration > 0 ? min(seconds, duration) : seconds)
        currentTime = clamped
        if media.source.usesServerSideTimeSeek {
            _ = await hotUpdateMedia(media.withStartPosition(clamped))
            return
        }
        await controlTransport { _ in
            try await self.service.seek(device: device, to: clamped)
        }
    }

    func adjustVolume(by delta: Int) async {
        guard let device = activeDevice, device.renderingControlURL != nil else { return }
        await controlTransport { token in
            let current: Int
            if let existing = self.volume {
                current = existing
            } else {
                current = (try? await self.service.volume(device: device)) ?? 50
            }
            guard self.sessionToken == token else { return }
            let target = max(0, min(100, current + delta))
            try await self.service.setVolume(device: device, to: target)
            guard self.sessionToken == token else { return }
            self.volume = target
        }
    }

    private func controlTransport(_ operation: @escaping @MainActor (UUID) async throws -> Void) async {
        let token = sessionToken
        controlError = nil
        do {
            try await changeTransport {
                guard self.sessionToken == token else { return }
                try await operation(token)
            }
        } catch {
            guard sessionToken == token else { return }
            controlError = error.localizedDescription
        }
    }

    @discardableResult
    func stopCasting() async -> TimeInterval {
        let resumeTime = currentTime
        _ = await endCasting()
        return resumeTime
    }

    func exitCasting(for mediaID: String) async -> LocalResume? {
        guard let activeMedia, isCasting(mediaID: mediaID) else { return nil }
        let resume: LocalResume = activeMedia.kind.supportsSeeking
            ? .onDemand(phase == .casting ? currentTime : nil)
            : .live
        return await endCasting() ? resume : nil
    }

    private func endCasting() async -> Bool {
        guard activeDevice != nil else { return false }
        let token = UUID()
        sessionToken = token
        pollTask?.cancel()
        pollTask = nil
        activeDevice = nil
        activeMedia = nil
        phase = .idle
        transportState = .stopped
        currentTime = 0
        duration = 0
        volume = nil
        controlError = nil
        isSwitchingStream = false
        isScrubbing = false
        onCastStateChanged?()

        try? await changeTransport {
            if let device = self.transportDevice {
                try? await self.service.stop(device: device)
                self.transportDevice = nil
            }
            await self.service.stopServer()
        }
        return sessionToken == token
    }

    private func startMedia(_ media: CastMediaRequest, on device: CastDevice, token: UUID) async throws {
        try await changeTransport {
            guard self.sessionToken == token else { throw CancellationError() }
            if let previousDevice = self.transportDevice, previousDevice.id != device.id {
                try? await self.service.stop(device: previousDevice)
                self.transportDevice = nil
                guard self.sessionToken == token else { throw CancellationError() }
            }
            self.transportDevice = device
            try await self.service.startCasting(device: device, media: media)
        }
    }

    // 在主 actor 上按会话请求的顺序排队。拆除必须等前一次起播结束，后续起播也要等清理完成。
    private func changeTransport(_ operation: @escaping @MainActor () async throws -> Void) async throws {
        let previous = transportChange
        let task = Task {
            _ = await previous?.result
            try await operation()
        }
        transportChange = task
        try await task.value
    }

    private func rememberRecentDevice(_ device: CastDevice) {
        recentDevices.removeAll { $0.id == device.id || $0.location == device.location }
        recentDevices.insert(device, at: 0)
        if recentDevices.count > Self.maxRecentDevices {
            recentDevices = Array(recentDevices.prefix(Self.maxRecentDevices))
        }
        saveRecentDevices()
    }

    private func saveRecentDevices() {
        guard let recentDefaults, let data = try? JSONEncoder().encode(recentDevices) else { return }
        recentDefaults.set(data, forKey: Self.recentDevicesKey)
    }

    private static func loadRecentDevices(from defaults: UserDefaults?) -> [CastDevice] {
        guard let defaults,
              let data = defaults.data(forKey: recentDevicesKey),
              let decoded = try? JSONDecoder().decode([CastDevice].self, from: data) else {
            return []
        }
        return decoded
    }

    @discardableResult
    func replayCurrentMedia() async -> Bool {
        guard let device = activeDevice, let media = activeMedia else { return false }
        let restarted = CastMediaRequest(
            id: media.id,
            title: media.title,
            subtitle: media.subtitle,
            kind: media.kind,
            startPosition: 0,
            duration: media.duration,
            source: media.source
        )
        return await startCasting(device: device, media: restarted)
    }

    @discardableResult
    func retryCurrentMedia() async -> Bool {
        guard let device = activeDevice, let media = activeMedia else { return false }
        let resumeAt = media.kind.supportsSeeking ? max(0, currentTime) : 0
        return await startCasting(device: device, media: media.withStartPosition(resumeAt))
    }

    private func startPolling(token: UUID, device: CastDevice, media: CastMediaRequest) {
        pollTask?.cancel()
        pollTask = Task { [weak self, service, pollInterval] in
            var sawPlaying = false
            var consecutiveFailures = 0
            var awaitingFreshPosition = media.source.usesServerSideTimeSeek
            var freshPositionPolls = 0
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: pollInterval)
                } catch {
                    break
                }
                guard !Task.isCancelled, let self, self.sessionToken == token else { break }

                do {
                    let state = try await service.transportState(device: device)
                    guard self.sessionToken == token else { break }
                    if !media.kind.supportsSeeking {
                        consecutiveFailures = 0
                    }
                    self.transportState = state
                    if state == .playing {
                        sawPlaying = true
                    } else if state == .stopped,
                              media.kind.supportsSeeking,
                              !self.isSwitchingStream,
                              self.endedNotifiedToken != token {
                        let reachedEnd = self.duration > 0
                            ? (self.currentTime >= max(0, self.duration - 5.0) && (sawPlaying || self.currentTime >= self.duration - 2.5))
                            : sawPlaying
                        if reachedEnd {
                            self.endedNotifiedToken = token
                            self.onPlaybackEnded?(media.id)
                            break
                        }
                    }
                } catch {
                    if error.isCancellation { break }
                    guard self.sessionToken == token else { break }
                    consecutiveFailures += 1
                    if consecutiveFailures >= 3 {
                        self.markPollingDisconnected()
                        break
                    }
                    continue
                }
                if media.kind.supportsSeeking {
                    do {
                        let info = try await service.positionInfo(device: device)
                        guard self.sessionToken == token else { break }
                        consecutiveFailures = 0
                        if !media.source.usesServerSideTimeSeek, info.duration > 0 {
                            self.duration = info.duration
                        }
                        if !self.isScrubbing, let position = info.position {
                            if awaitingFreshPosition {
                                freshPositionPolls += 1
                                if position <= 5.0 || freshPositionPolls >= 5 {
                                    awaitingFreshPosition = false
                                } else {
                                    continue
                                }
                            }
                            let resolved = media.source.usesServerSideTimeSeek
                                ? (self.baseTimeOffset + position)
                                : position
                            guard resolved.isFinite else { continue }
                            self.currentTime = self.duration > 0 ? min(resolved, self.duration) : resolved
                        }
                    } catch {
                        if error.isCancellation { break }
                        guard self.sessionToken == token else { break }
                        consecutiveFailures += 1
                        if consecutiveFailures >= 3 {
                            self.markPollingDisconnected()
                            break
                        }
                    }
                }
            }
        }
    }

    private func markPollingDisconnected() {
        let message = String(localized: "与投屏设备连接已断开，请重试")
        phase = .error(message)
        controlError = message
        transportState = .stopped
        isScrubbing = false
        onCastStateChanged?()
    }
}

extension PlayerViewModel {
    var castMediaID: String { "\(isOffline ? "offline" : "video"):\(bvid):\(cid)" }

    func resumeAfterCasting(in castSession: CastSessionModel) async {
        guard case .onDemand(let position)? = await castSession.exitCasting(for: castMediaID) else { return }
        suppressesLocalPlaybackForCasting = castSession.isCastModeActive
        if let position { await seek(to: position) }
        if !castSession.isCastModeActive { play() }
    }
}

extension LivePlayerModel {
    var castMediaID: String { "live:\(danmakuRoomID)" }

    func resumeAfterCasting(in castSession: CastSessionModel) async {
        guard await castSession.exitCasting(for: castMediaID) == .live else { return }
        suppressesLocalPlaybackForCasting = castSession.isCastModeActive
        if !castSession.isCastModeActive { play() }
    }
}
