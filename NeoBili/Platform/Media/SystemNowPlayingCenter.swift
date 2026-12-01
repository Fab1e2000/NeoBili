import NeoBiliDomain
import AVFAudio
import MediaPlayer
import UIKit

/// 把 mpv 的播放状态桥接到锁屏、控制中心、耳机和车载系统。
///
/// `MPNowPlayingInfoCenter` 和 `MPRemoteCommandCenter` 都是进程级单例，因此这里
/// 用 sessionID 拒绝旧播放器迟到的事件，防止切换视频时旧页面清掉新媒体卡片。
@MainActor
final class SystemNowPlayingCenter: SystemMediaControlling {
    private let output: SystemMediaOutput
    private let notifications: NotificationCenter
    private let artworkLoader: @Sendable (URL) async throws -> UIImage
    private var removeCommandHandlers: (() -> Void)?
    private var interruptionObserver: NSObjectProtocol?
    private var applicationObservers: [NSObjectProtocol] = []
    private let idleTimer: PlaybackIdleTimer
    private var activeSessionID: UUID?
    private var metadata: SystemMediaMetadata?
    private var duration: TimeInterval = 0
    private var elapsed: TimeInterval = 0
    private var playbackRate: Float = 0
    private var lastPublishedSecond = -1
    private var artwork: MPMediaItemArtwork?
    private var artworkTask: Task<Void, Never>?

    private var playHandler: (() -> Void)?
    private var pauseHandler: (() -> Void)?
    private var toggleHandler: (() -> Void)?
    private var seekHandler: ((TimeInterval) -> Void)?

    init(output: SystemMediaOutput, notifications: NotificationCenter,
         interruptionObject: AnyObject?, idleTimer: PlaybackIdleTimer,
         artworkLoader: @escaping @Sendable (URL) async throws -> UIImage) {
        self.output = output
        self.notifications = notifications
        self.idleTimer = idleTimer
        self.artworkLoader = artworkLoader
        setCommandsEnabled(false)
        for (name, active) in [(UIApplication.didBecomeActiveNotification, true),
                               (UIApplication.willResignActiveNotification, false)] {
            applicationObservers.append(notifications.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.idleTimer.setApplicationActive(active) }
            })
        }
        interruptionObserver = notifications.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: interruptionObject,
            queue: .main
        ) { [weak self] notification in
            guard let rawValue = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: rawValue) == .began else { return }
            // mpv uses CoreAudio directly, so the system cannot pause its timeline for us.
            // Keep playback paused after the interruption; only an explicit play resumes it.
            MainActor.assumeIsolated { self?.pauseHandler?() }
        }

        removeCommandHandlers = output.installHandlers(
            { [weak self] in self?.playHandler?() },
            { [weak self] in self?.pauseHandler?() },
            { [weak self] in self?.toggleHandler?() },
            { [weak self] in self?.seekHandler?($0) })
    }

    deinit {
        MainActor.assumeIsolated {
            artworkTask?.cancel()
            removeCommandHandlers?()
            if let interruptionObserver { notifications.removeObserver(interruptionObserver) }
            applicationObservers.forEach(notifications.removeObserver)
        }
    }

    func activate(
        sessionID: UUID,
        metadata newMetadata: SystemMediaMetadata,
        onPlay: @escaping () -> Void,
        onPause: @escaping () -> Void,
        onToggle: @escaping () -> Void,
        onSeek: @escaping (TimeInterval) -> Void
    ) {
        let wasInactive = activeSessionID == nil
        let isNewSession = activeSessionID != sessionID
        let previousMetadata = metadata
        activeSessionID = sessionID
        metadata = newMetadata
        playHandler = onPlay
        pauseHandler = onPause
        toggleHandler = onToggle
        seekHandler = onSeek

        // Replace controls even when the entry and detail describe identical media.
        guard isNewSession || previousMetadata != newMetadata else { return }
        if isNewSession {
            duration = 0
            elapsed = 0
            playbackRate = 0
            lastPublishedSecond = -1
            output.setPlaybackState(.paused)
            idleTimer.update(isPlaying: false)
        }
        if wasInactive {
            setCommandsEnabled(true)
            output.receiveRemoteEvents(true)
        }
        if previousMetadata?.isLiveStream != newMetadata.isLiveStream {
            output.setSeekEnabled(!newMetadata.isLiveStream)
        }

        if isNewSession || previousMetadata?.artworkURL != newMetadata.artworkURL {
            artwork = nil
            loadArtwork(from: newMetadata.artworkURL, sessionID: sessionID)
        }
        publish()
    }

    func updateDuration(_ value: TimeInterval, sessionID: UUID) {
        guard activeSessionID == sessionID, value.isFinite, value > 0 else { return }
        duration = value
        publish()
    }

    func updateElapsed(_ value: TimeInterval, sessionID: UUID, force: Bool = false) {
        guard activeSessionID == sessionID, value.isFinite else { return }
        elapsed = max(value, 0)
        let second = Int(elapsed.rounded(.down))
        guard force || second != lastPublishedSecond else { return }
        // 播放中锁屏会按 playbackRate 自己外推已播时间，无需每秒一次
        // nowPlayingInfo IPC（一次同步 XPC，偶尔几十毫秒）。这里只记下
        // 最新进度，暂停/seek/切歌（state 或 force 路径）时才真正发布。
        if force || playbackRate == 0 {
            lastPublishedSecond = second
            publish()
        }
    }

    func updatePlaybackState(isPlaying: Bool, sessionID: UUID, rate: Double = 1) {
        guard activeSessionID == sessionID else { return }
        playbackRate = isPlaying ? Float(rate) : 0
        idleTimer.update(isPlaying: isPlaying)
        output.setPlaybackState(isPlaying ? .playing : .paused)
        publish()
    }

    func deactivate(sessionID: UUID) {
        guard activeSessionID == sessionID else { return }
        idleTimer.update(isPlaying: false)
        artworkTask?.cancel()
        artworkTask = nil
        activeSessionID = nil
        metadata = nil
        artwork = nil
        playHandler = nil
        pauseHandler = nil
        toggleHandler = nil
        seekHandler = nil
        setCommandsEnabled(false)
        output.receiveRemoteEvents(false)
        output.setPlaybackState(.stopped)
        output.setInfo(nil)
    }

    static func makeInfo(
        metadata: SystemMediaMetadata,
        duration: TimeInterval,
        elapsed: TimeInterval,
        playbackRate: Float
    ) -> [String: Any] {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: metadata.title,
            MPNowPlayingInfoPropertyExternalContentIdentifier: metadata.identifier,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: max(elapsed, 0),
            MPNowPlayingInfoPropertyPlaybackRate: playbackRate,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0
        ]
        if !metadata.artist.isEmpty {
            info[MPMediaItemPropertyArtist] = metadata.artist
        }
        if metadata.isLiveStream {
            info[MPNowPlayingInfoPropertyIsLiveStream] = true
            info.removeValue(forKey: MPNowPlayingInfoPropertyElapsedPlaybackTime)
        } else if duration.isFinite, duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        return info
    }

    private func publish() {
        guard let metadata else { return }
        var info = Self.makeInfo(
            metadata: metadata,
            duration: duration,
            elapsed: elapsed,
            playbackRate: playbackRate
        )
        if let artwork {
            info[MPMediaItemPropertyArtwork] = artwork
        }
        output.setInfo(info)
    }

    private func setCommandsEnabled(_ enabled: Bool) {
        output.setCommandsEnabled(enabled)
    }

    private func loadArtwork(from url: URL?, sessionID: UUID) {
        artworkTask?.cancel()
        guard let url else {
            artworkTask = nil
            return
        }
        let artworkLoader = self.artworkLoader
        artworkTask = Task { [weak self] in
            guard let image = try? await artworkLoader(url),
                  !Task.isCancelled, let self, self.activeSessionID == sessionID,
                  self.metadata?.artworkURL == url else { return }
            let loadedArtwork = Self.makeArtwork(image)
            self.artwork = loadedArtwork
            self.publish()
        }
    }

    /// 封面回调可从系统后台队列调用；在 nonisolated 上下文创建，避免继承 MainActor 隔离。
    private nonisolated static func makeArtwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
}
