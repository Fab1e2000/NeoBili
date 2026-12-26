import NeoBiliDomain
import SwiftUI

/// 投屏进行中覆盖在播放器区域的控制层：支持播放/暂停、进度拖动（点播与离线缓存）、音量调节、画质/音质热切换、换设备与退出投屏。
struct CastPlaybackOverlay: View {
    let castSession: CastSessionModel
    let isFullScreen: Bool
    var safeAreaInsets = EdgeInsets()
    var videoQualityControl: PlayerQualityControl? = nil
    var hiResControl: PlayerHiResControl? = nil
    var hasEpisodes = false
    var supportsPlaybackMode = true
    let onBack: () -> Void
    let onSwitchDevice: () -> Void
    let onExitCast: () -> Void

    @Environment(\.playbackModePreferences) private var modePreferences
    @Environment(\.appThemeColor) private var accent
    @State private var scrubPosition: TimeInterval = 0

    private var supportsSeeking: Bool {
        castSession.activeMedia?.kind.supportsSeeking == true && castSession.duration > 0
    }

    private var statusText: String {
        if castSession.isSwitchingStream {
            return String(localized: "正在切换清晰度…")
        }
        switch castSession.phase {
        case .idle:
            return ""
        case .connecting:
            return String(localized: "正在连接投屏设备…")
        case .casting:
            switch castSession.transportState {
            case .playing: return String(localized: "正在投屏播放")
            case .paused: return String(localized: "投屏已暂停")
            case .transitioning: return String(localized: "设备缓冲中…")
            case .stopped: return String(localized: "投屏播放已停止")
            case .unknown: return String(localized: "已连接投屏设备")
            }
        case .error(let message):
            return message
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let isCompactHeight = !isFullScreen && geometry.size.height < 280
            let usesScreenEdges = isFullScreen && geometry.size.width > geometry.size.height
            let horizontalInset = usesScreenEdges
                ? max(16, max(safeAreaInsets.leading, safeAreaInsets.trailing) + 8)
                : safeAreaInsets.leading + AppLayout.standardPageInset
            let topInset = usesScreenEdges
                ? max(12, safeAreaInsets.top)
                : safeAreaInsets.top + 8
            let bottomInset = usesScreenEdges
                ? max(12, safeAreaInsets.bottom + 4)
                : safeAreaInsets.bottom + 8

            ZStack {
                LinearGradient(
                    colors: [Color.black.opacity(0.9), Color(white: 0.12).opacity(0.95)],
                    startPoint: .top,
                    endPoint: .bottom
                )

                VStack(spacing: isCompactHeight ? 6 : 12) {
                    GlassEffectContainer(spacing: 6) {
                        topBar(compact: isCompactHeight)
                    }

                    Spacer(minLength: 0)

                    deviceHeader(compact: isCompactHeight)

                    transportControls(compact: isCompactHeight)

                    if let controlError = castSession.controlError, !isErrorPhase {
                        Text(controlError)
                            .font(.app(.caption2))
                            .foregroundStyle(.red)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 0)

                    bottomBar(compact: isCompactHeight)
                }
                .padding(.horizontal, horizontalInset)
                .padding(.top, topInset)
                .padding(.bottom, bottomInset)
                .frame(width: geometry.size.width, height: geometry.size.height)
            }
            .clipped()
        }
        .environment(\.colorScheme, .dark)
        .accessibilityIdentifier("player.castOverlay")
    }

    @ViewBuilder
    private func topBar(compact: Bool) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                castBackButton

                if let hiResControl {
                    hiResButton(hiResControl, compact: compact)
                        .fixedSize(horizontal: true, vertical: false)
                }

                if let videoQualityControl {
                    qualityMenu(videoQualityControl, compact: compact, identifier: "cast.videoQuality")
                        .fixedSize(horizontal: true, vertical: false)
                }

                if supportsPlaybackMode {
                    playbackModeMenu(compact: compact)
                        .fixedSize(horizontal: true, vertical: false)
                }

                Spacer(minLength: 4)

                switchDeviceButton(compact: compact)
                    .fixedSize(horizontal: true, vertical: false)

                exitCastButton(compact: compact)
                    .fixedSize(horizontal: true, vertical: false)
            }

            HStack(spacing: 8) {
                castBackButton

                Spacer(minLength: 4)

                overflowOptionsMenu

                switchDeviceButton(compact: true)

                exitCastButton(compact: compact)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .frame(height: compact ? 36 : 44)
    }

    private var castBackButton: some View {
        Button(action: onBack) {
            PlayerGlassCircleLabel(
                symbol: "chevron.left",
                diameter: 32,
                symbolSize: 16,
                hitDiameter: 48
            )
        }
        .buttonStyle(.plain)
        .padding(.leading, -8)
        .padding(.vertical, -8)
        .accessibilityLabel(isFullScreen ? "退出全屏" : "返回")
    }

    @ViewBuilder
    private func switchDeviceButton(compact: Bool) -> some View {
        Button(action: onSwitchDevice) {
            if compact {
                PlayerGlassCircleLabel(
                    symbol: "tv.badge.wifi",
                    diameter: 32,
                    symbolSize: 14,
                    hitDiameter: 44
                )
                .padding(.vertical, -6)
            } else {
                Label("切换设备", systemImage: "tv.badge.wifi")
                    .font(.app(.caption, weight: .semibold))
                    .foregroundStyle(.white)
                    .castGlassCapsule(compact: false, horizontalPadding: 11)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("切换投屏设备")
    }

    private func exitCastButton(compact: Bool) -> some View {
        Button(action: onExitCast) {
            Text("退出投屏")
                .font(.app(.caption, weight: .semibold))
                .foregroundStyle(.white)
                .castGlassCapsule(compact: compact, horizontalPadding: compact ? 10 : 12, tint: .red)
        }
        .buttonStyle(.plain)
    }

    private var overflowOptionsMenu: some View {
        Menu {
            if let videoQualityControl, !videoQualityControl.options.isEmpty {
                Menu(videoQualityControl.accessibilityLabel) {
                    ForEach(videoQualityControl.options) { option in
                        Button {
                            videoQualityControl.onSelect(option.id)
                        } label: {
                            if option.id == videoQualityControl.selectedID {
                                Label(option.title, systemImage: "checkmark")
                            } else {
                                Text(option.title)
                            }
                        }
                    }
                }
                .disabled(!videoQualityControl.isEnabled || castSession.isSwitchingStream || castSession.phase == .connecting)
            }
            if let hiResControl {
                Button {
                    hiResControl.onToggle()
                } label: {
                    if hiResControl.isActive {
                        Label("Hi-Res 无损", systemImage: "checkmark")
                    } else {
                        Text("Hi-Res 无损")
                    }
                }
                .disabled(!hiResControl.isEnabled || castSession.isSwitchingStream || castSession.phase == .connecting)
            }
            if supportsPlaybackMode {
                let autoTitle = PlaybackModeSettings.autoAdvanceTitle(hasEpisodes: hasEpisodes)
                Menu("播放模式") {
                    Button {
                        modePreferences.toggleLoop()
                    } label: {
                        if modePreferences.loopEnabled {
                            Label("洗脑循环", systemImage: "checkmark")
                        } else {
                            Text("洗脑循环")
                        }
                    }
                    Divider()
                    Button {
                        modePreferences.setAutoAdvanceEnabled(true)
                    } label: {
                        if modePreferences.autoAdvanceEnabled {
                            Label(autoTitle, systemImage: "checkmark")
                        } else {
                            Text(autoTitle)
                        }
                    }
                    Button {
                        modePreferences.setAutoAdvanceEnabled(false)
                    } label: {
                        if !modePreferences.autoAdvanceEnabled {
                            Label("播完暂停", systemImage: "checkmark")
                        } else {
                            Text("播完暂停")
                        }
                    }
                }
            }
        } label: {
            PlayerGlassCircleLabel(
                symbol: "ellipsis",
                diameter: 32,
                symbolSize: 16,
                hitDiameter: 44
            )
            .padding(.vertical, -6)
        }
        .accessibilityLabel("更多投屏选项")
    }

    @ViewBuilder
    private func hiResButton(_ control: PlayerHiResControl, compact: Bool) -> some View {
        Button(action: control.onToggle) {
            Text(control.title)
                .font(.app(compact ? .caption2 : .caption, weight: .semibold))
                .foregroundStyle(control.isActive ? Color.white : Color.white.opacity(0.42))
                .castGlassCapsule(
                    compact: compact,
                    horizontalPadding: compact ? 8 : 10
                )
        }
        .buttonStyle(.plain)
        .disabled(!control.isEnabled || castSession.isSwitchingStream || castSession.phase == .connecting)
        .accessibilityLabel(control.isActive ? "关闭 Hi-Res 音质" : "开启 Hi-Res 音质")
        .accessibilityValue(control.isActive ? "已开启" : "已关闭")
        .accessibilityIdentifier("cast.audioQuality")
    }

    @ViewBuilder
    private func playbackModeMenu(compact: Bool) -> some View {
        let autoTitle = PlaybackModeSettings.autoAdvanceTitle(hasEpisodes: hasEpisodes)
        let currentTitle: String = modePreferences.loopEnabled
            ? String(localized: "洗脑循环")
            : (modePreferences.autoAdvanceEnabled ? autoTitle : String(localized: "播完暂停"))
        Menu {
            Button {
                modePreferences.toggleLoop()
            } label: {
                if modePreferences.loopEnabled {
                    Label("洗脑循环", systemImage: "checkmark")
                } else {
                    Text("洗脑循环")
                }
            }
            Divider()
            Button {
                modePreferences.setAutoAdvanceEnabled(true)
            } label: {
                if modePreferences.autoAdvanceEnabled {
                    Label(autoTitle, systemImage: "checkmark")
                } else {
                    Text(autoTitle)
                }
            }
            Button {
                modePreferences.setAutoAdvanceEnabled(false)
            } label: {
                if !modePreferences.autoAdvanceEnabled {
                    Label("播完暂停", systemImage: "checkmark")
                } else {
                    Text("播完暂停")
                }
            }
        } label: {
            Text(currentTitle)
                .font(.app(compact ? .caption2 : .caption, weight: .semibold))
                .foregroundStyle(.white)
                .castGlassCapsule(compact: compact, horizontalPadding: compact ? 8 : 10)
        }
        .accessibilityLabel("播放模式")
        .accessibilityValue(currentTitle)
        .accessibilityIdentifier("cast.mode")
    }

    @ViewBuilder
    private func qualityMenu(_ control: PlayerQualityControl, compact: Bool, identifier: String) -> some View {
        Menu {
            ForEach(control.options) { option in
                Button {
                    control.onSelect(option.id)
                } label: {
                    if option.id == control.selectedID {
                        Label(option.title, systemImage: "checkmark")
                    } else {
                        Text(option.title)
                    }
                }
            }
        } label: {
            Text(control.title)
                .font(.app(compact ? .caption2 : .caption, weight: .semibold))
                .foregroundStyle(.white.opacity(control.isEnabled ? 1 : 0.55))
                .castGlassCapsule(compact: compact, horizontalPadding: compact ? 8 : 10)
        }
        .disabled(!control.isEnabled || castSession.isSwitchingStream || castSession.phase == .connecting)
        .accessibilityLabel(control.accessibilityLabel)
        .accessibilityIdentifier(identifier)
    }

    @ViewBuilder
    private func deviceHeader(compact: Bool) -> some View {
        VStack(spacing: compact ? 3 : 6) {
            if !compact {
                Image(systemName: "tv.badge.wifi")
                    .font(.app(.title, weight: .semibold))
                    .foregroundStyle(.white)
            }
            HStack(spacing: 6) {
                if compact {
                    Image(systemName: "tv.badge.wifi")
                        .font(.app(.subheadline, weight: .semibold))
                        .foregroundStyle(.white)
                }
                Text(castSession.activeDevice?.name ?? String(localized: "投屏设备"))
                    .font(.app(compact ? .subheadline : .headline))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
            Text(statusText)
                .font(.app(compact ? .caption2 : .caption))
                .foregroundStyle(isErrorPhase ? Color.red : Color.white.opacity(0.74))
                .lineLimit(compact ? 1 : 2)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 8)
    }

    @ViewBuilder
    private func transportControls(compact: Bool) -> some View {
        let playDiameter: CGFloat = compact ? 44 : 52
        let volDiameter: CGFloat = compact ? 34 : 38
        HStack(spacing: compact ? 18 : 24) {
            if castSession.activeDevice?.renderingControlURL != nil {
                Button {
                    Task { await castSession.adjustVolume(by: -5) }
                } label: {
                    PlayerGlassCircleLabel(
                        symbol: "speaker.minus.fill",
                        diameter: volDiameter,
                        symbolSize: compact ? 14 : 16,
                        hitDiameter: 44
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("降低音量")
            }

            Button {
                Task {
                    if isErrorPhase {
                        _ = await castSession.retryCurrentMedia()
                    } else {
                        await castSession.togglePlayPause()
                    }
                }
            } label: {
                if castSession.phase == .connecting || castSession.isSwitchingStream {
                    ProgressView()
                        .tint(.white)
                        .frame(width: playDiameter, height: playDiameter)
                        .playerGlassSurface(in: Circle())
                } else if isErrorPhase {
                    PlayerGlassCircleLabel(
                        symbol: "arrow.clockwise",
                        diameter: playDiameter,
                        symbolSize: compact ? 20 : 24,
                        hitDiameter: max(44, playDiameter)
                    )
                } else {
                    PlayerGlassCircleLabel(
                        symbol: castSession.transportState.isPlaying ? "pause.fill" : "play.fill",
                        diameter: playDiameter,
                        symbolSize: compact ? 20 : 24,
                        hitDiameter: max(44, playDiameter)
                    )
                }
            }
            .buttonStyle(.plain)
            .disabled((castSession.phase != .casting && !isErrorPhase) || castSession.isSwitchingStream)
            .accessibilityLabel(isErrorPhase ? "重试投屏" : (castSession.transportState.isPlaying ? "暂停投屏" : "继续投屏"))

            if castSession.activeDevice?.renderingControlURL != nil {
                Button {
                    Task { await castSession.adjustVolume(by: 5) }
                } label: {
                    PlayerGlassCircleLabel(
                        symbol: "speaker.plus.fill",
                        diameter: volDiameter,
                        symbolSize: compact ? 14 : 16,
                        hitDiameter: 44
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("增大音量")
            }
        }
    }

    @ViewBuilder
    private func bottomBar(compact: Bool) -> some View {
        if supportsSeeking {
            HStack(spacing: 8) {
                Text(PlaybackTime.text(castSession.isScrubbing ? scrubPosition : castSession.currentTime))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                Slider(
                    value: Binding(
                        get: { castSession.isScrubbing ? scrubPosition : castSession.currentTime },
                        set: { scrubPosition = $0 }
                    ),
                    in: 0...max(1, castSession.duration),
                    onEditingChanged: { editing in
                        if editing {
                            scrubPosition = castSession.currentTime
                        }
                        castSession.isScrubbing = editing
                        if !editing {
                            let target = scrubPosition
                            Task { await castSession.seek(to: target) }
                        }
                    }
                )
                .controlSize(.mini)
                .tint(.white)

                Text(PlaybackTime.text(castSession.duration))
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .font(.app(.caption, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .playerGlassSurface(in: Capsule())
        } else if castSession.activeMedia?.kind == .live {
            HStack(spacing: 6) {
                Circle().fill(AppTheme.liveColor).frame(width: 6, height: 6)
                Text("直播投屏中")
                    .font(.app(.caption, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .playerGlassSurface(in: Capsule())
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var isErrorPhase: Bool {
        if case .error = castSession.phase { return true }
        return false
    }
}

private extension View {
    func castGlassCapsule(compact: Bool, horizontalPadding: CGFloat, tint: Color? = nil) -> some View {
        lineLimit(1)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, compact ? 5 : 6)
            .glassEffect(.clear.tint(tint).interactive(), in: Capsule())
            .frame(minHeight: compact ? 34 : 44)
            .contentShape(Rectangle())
    }
}
