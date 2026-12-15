import Foundation

enum PlaybackWindowSettings {
    static let storageKey = "neobili.miniPlayerEnabled"
    /// 小窗播放（系统画中画）默认开启。
    static let defaultValue = true

    static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: storageKey) as? Bool ?? defaultValue
    }
}
