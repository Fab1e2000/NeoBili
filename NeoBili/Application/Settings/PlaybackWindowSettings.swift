import Foundation

enum PlaybackWindowSettings {
    /// 应用内可拖拽悬浮小窗开关（复用既有键名，默认开启）。
    static let storageKey = "neobili.miniPlayerEnabled"
    static let defaultValue = true

    /// 切出应用时自动进入 iOS 系统画中画开关（默认开启）。
    static let autoBackgroundPiPKey = "neobili.autoBackgroundPiPEnabled"
    static let defaultAutoBackgroundPiP = true

    static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: storageKey) as? Bool ?? defaultValue
    }

    static func isAutoBackgroundPiPEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: autoBackgroundPiPKey) as? Bool ?? defaultAutoBackgroundPiP
    }
}
