import Foundation

enum PlayerSurfacePresentation: Equatable { case page, mini }

/// 统一仲裁前后台与系统画中画期间的视频输出归属：
/// - 处于系统画中画时由 `vo=libmpv` 软件渲染输出给 `AVSampleBufferDisplayLayer`，关闭前台 Metal 渲染；
/// - 处于后台且未开启画中画时关闭视频解码，仅保持后台纯音频播放。
struct PlayerVideoOutputState {
    var presentation: PlayerSurfacePresentation = .page
    var isBackgrounded = false
    var isPiPActive = false
    /// 前台 Metal 画面仅在播放页可见、前台且未进入系统画中画时开启。
    var isMetalVideoEnabled: Bool { presentation == .page && !isBackgrounded && !isPiPActive }
    var isEnabled: Bool { isMetalVideoEnabled || isPiPActive }
}

@MainActor
protocol PlayerSurfaceOwnershipObserver: AnyObject {
    func playerSurfaceOwnershipDidChange()
}

/// UIKit surfaces may remain mounted at the same size while a video is replaced
/// or its page is dismissed. Ownership changes must actively wake those hosts;
/// another SwiftUI update or layout pass is not guaranteed to happen.
@MainActor
final class PlayerSurfaceOwnership {
    private struct WeakObserver {
        weak var value: (any PlayerSurfaceOwnershipObserver)?
    }

    var presentation: PlayerSurfacePresentation = .page {
        didSet {
            guard presentation != oldValue else { return }
            observers.removeAll { $0.value == nil }
            for observer in observers.compactMap(\.value) {
                observer.playerSurfaceOwnershipDidChange()
            }
        }
    }

    private var observers: [WeakObserver] = []
    /// 当 `.page` 或 `.mini` 宿主完成入窗布局时通知外部（供系统画中画在图层入窗后立即绑定）。
    var onPageHostMounted: (() -> Void)?

    func notifyHostMounted() {
        onPageHostMounted?()
    }

    func addObserver(_ observer: any PlayerSurfaceOwnershipObserver) {
        observers.removeAll { $0.value == nil }
        guard !observers.contains(where: { $0.value === observer }) else { return }
        observers.append(WeakObserver(value: observer))
        observer.playerSurfaceOwnershipDidChange()
    }

    func removeObserver(_ observer: any PlayerSurfaceOwnershipObserver) {
        observers.removeAll { $0.value == nil || $0.value === observer }
    }
}
