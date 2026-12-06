import NeoBiliData
import NeoBiliDomain
import Foundation

struct VideoPlaybackConfiguration: Sendable, Equatable {
    var quality: Int = 64
    var audioQuality: Int = 0
    var hardwareDecoding: Bool = true
    var initialBufferSeconds: Double = 3
    var maxBufferBytes: Int = 32 * 1024 * 1024
    var maxBackBufferBytes: Int = 8 * 1024 * 1024
    var networkTimeoutSeconds: Int = 10
    var referer: String = BiliHeaders.referer
    var silentPreview = false

    static let fastStart = VideoPlaybackConfiguration()

    static func live(roomID: Int) -> VideoPlaybackConfiguration {
        var configuration = VideoPlaybackConfiguration()
        configuration.referer = "https://live.bilibili.com/\(roomID)"
        configuration.initialBufferSeconds = 1
        // 与 PiliPlus initLiveBuffer 默认预算一致，直播只留前向缓存。
        configuration.maxBufferBytes = 8 * 1024 * 1024
        configuration.maxBackBufferBytes = 0
        return configuration
    }

    /// 系统设置里的「默认清晰度」。每次新建播放器都重新读取，改动即时生效，
    /// 不必重启应用；已打开的视频页保持原来的配置不受影响。
    /// 音质自动选取最高可用档位（遵循 Hi-Res 开关）。
    static var current: VideoPlaybackConfiguration {
        var configuration = VideoPlaybackConfiguration()
        configuration.quality = PlaybackQuality.defaultVideoQuality
        configuration.audioQuality = PlaybackQuality.preferredAudioQuality(
            hiResEnabled: PlaybackQuality.isHiResEnabled()
        )
        let stored = UserDefaults.standard.object(forKey: PlaybackQuality.videoStorageKey) as? Int
        if let stored, Self.validQualities.contains(stored) {
            configuration.quality = stored
        }
        return configuration
    }

    /// 设置页允许选择的清晰度集合，挡住随手写进 UserDefaults 的无效值。
    static let validQualities = Set(PlaybackQuality.videoOptions.map(\.id))
}

/// Maps our own configuration onto the mpv option strings `mpv_set_option_string`
/// expects. Kept as a pure function so the mapping is testable without touching
/// the real mpv handle or the Metal render surface.
enum MPVPlaybackOptions {
    private static let cacheDirectories: (shader: String, icc: String)? = {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        let shaderURL = caches.appendingPathComponent("mpv-shaders", isDirectory: true)
        let iccURL = caches.appendingPathComponent("mpv-icc", isDirectory: true)
        try? FileManager.default.createDirectory(at: shaderURL, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: iccURL, withIntermediateDirectories: true)
        return (shaderURL.path, iccURL.path)
    }()

    static func make(
        configuration: VideoPlaybackConfiguration,
        isSimulator: Bool,
        httpHeaderFields: String
    ) -> [(String, String)] {
        var options = [
            // 模拟器没有对应的 VideoToolbox 硬解通道，vo=gpu-next 在模拟器上
            // 也拿不到真正的 Metal/Vulkan 设备，交给 mpv 的软解兜底。
            ("hwdec", isSimulator ? "no" : (configuration.hardwareDecoding ? "videotoolbox" : "no")),
            ("hwdec-codecs", "all"),
            ("vo", "gpu-next"),
            ("gpu-api", "vulkan"),
            ("gpu-context", "moltenvk"),
            // 移动端高密屏关闭桌面级多通卷积缩放与抖动着色器，显著降低长时间播放的 GPU 负载与发热，
            // 避免触发系统降频或与下方列表的 120Hz 滚动争抢合成器资源。
            ("scale", "bilinear"),
            ("cscale", "bilinear"),
            ("dscale", "bilinear"),
            ("correct-downscaling", "no"),
            ("linear-downscaling", "no"),
            ("sigmoid-upscaling", "no"),
            ("dither-depth", "no"),
            ("deband", "no"),
            ("cache", "yes"),
            ("cache-secs", String(format: "%.1f", configuration.initialBufferSeconds)),
            // 磁盘缓存对着直播/一次性播放的点播视频没有意义，白白多一次写文件。
            ("cache-on-disk", "no"),
            ("demuxer-max-bytes", String(configuration.maxBufferBytes)),
            ("demuxer-max-back-bytes", String(configuration.maxBackBufferBytes)),
            ("network-timeout", String(configuration.networkTimeoutSeconds)),
            // DASH 视频、音频轨道各自独立编码时长，容易有几毫秒的偏差；以音轨为
            // 基准反而会让画面追着音频走，观感上比"音画都各让一步"更稳定。
            ("video-sync", "audio"),
            ("http-header-fields", httpHeaderFields),
            ("user-agent", BiliHeaders.userAgent)
        ]
        if let dirs = cacheDirectories {
            options.append(("gpu-shader-cache-dir", dirs.shader))
            options.append(("icc-cache-dir", dirs.icc))
        }
        // iOS AudioUnit 后端默认添加 mixWithOthers；与应用的非混音会话保持一致，
        // 避免打开音轨时覆盖 PlaybackAudioSession 的配置。
        return options + (configuration.silentPreview
            ? [("mute", "yes"), ("ao", "null")]
            : [("audio-exclusive", "yes")])
    }
}
