import Foundation
import Observation

/// 统一管理点播与直播播放器控制层的自动隐藏计时与菜单驻留锁，
/// 确保打开玻璃菜单时保持控件常显，点击空白处收起菜单或选择菜单项后恢复自动隐藏。
@MainActor
@Observable
final class PlayerControlsAutoHideController {
    let delay: Duration
    private(set) var keepsControlsForMenu = false
    @ObservationIgnored private var hideTask: Task<Void, Never>?

    init(delay: Duration = .seconds(3)) {
        self.delay = delay
    }

    var hasPendingAutoHide: Bool {
        hideTask != nil
    }

    func beginMenuInteraction(showControls: () -> Void) {
        hideTask?.cancel()
        hideTask = nil
        keepsControlsForMenu = true
        showControls()
    }

    func endMenuInteraction(canAutoHide: Bool, onHide: @escaping @MainActor () -> Void) {
        guard keepsControlsForMenu else { return }
        schedule(afterInteraction: true, canAutoHide: canAutoHide, onHide: onHide)
    }

    func clearMenuHold() {
        keepsControlsForMenu = false
        hideTask?.cancel()
        hideTask = nil
    }

    func pauseAutoHide() {
        hideTask?.cancel()
        hideTask = nil
    }

    func schedule(
        afterInteraction: Bool = true,
        canAutoHide: Bool,
        onHide: @escaping @MainActor () -> Void
    ) {
        hideTask?.cancel()
        hideTask = nil
        if afterInteraction {
            keepsControlsForMenu = false
        }
        guard !keepsControlsForMenu, canAutoHide else { return }
        let sleepDuration = delay
        hideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: sleepDuration)
            guard !Task.isCancelled else { return }
            self?.hideTask = nil
            onHide()
        }
    }

    func cancel() {
        hideTask?.cancel()
        hideTask = nil
        keepsControlsForMenu = false
    }
}
