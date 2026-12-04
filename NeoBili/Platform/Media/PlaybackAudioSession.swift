import NeoBiliDomain
import AVFAudio
import Foundation

/// Audio focus belongs to audible playback, never application launch or a silent preview.
@MainActor
final class PlaybackAudioSession {
    typealias Completion = @MainActor @Sendable (Bool) -> Void

    @MainActor struct Endpoint {
        /// Returns when category configuration and the activation request have been submitted.
        /// iOS 27 can report the activation result later.
        var activate: (@escaping Completion) -> Task<Void, Never>?
        var deactivate: (@escaping Completion) -> Void

        static var live: Self {
            if RuntimePolicy.isRegression {
                return Self(activate: { $0(true); return nil }, deactivate: { $0(true) })
            }
            return background { active, finish in
                let session = AVAudioSession.sharedInstance()
                do {
                    if active { try session.setCategory(.playback, mode: .moviePlayback) }
                    if #available(iOS 27.0, *) {
                        if active {
                            session.activate(options: []) { success, _ in finish(success) }
                        } else {
                            session.deactivate(options: [.notifyOthersOnDeactivation]) { success, _ in finish(success) }
                        }
                    } else {
                        try session.setActive(active, options: active ? [] : [.notifyOthersOnDeactivation])
                        finish(true)
                    }
                } catch { finish(false) }
            }
        }

        /// The owner state machine permits only one outstanding system transition.
        static func background(
            change: @escaping @Sendable (Bool, @escaping @Sendable (Bool) -> Void) -> Void
        ) -> Self {
            func submit(active: Bool, complete: @escaping Completion) -> Task<Void, Never> {
                Task.detached(priority: .userInitiated) {
                    change(active) { success in Task { @MainActor in complete(success) } }
                }
            }
            return Self(activate: { submit(active: true, complete: $0) },
                        deactivate: { _ = submit(active: false, complete: $0) })
        }
    }

    private enum State { case inactive, activating, active, deactivating }
    private var state: State = .inactive
    private var preparation: Task<Void, Never>?
    private var deactivationWaiters: [CheckedContinuation<Void, Never>] = []
    private var owners: Set<UUID> = []
    private var deactivationRetries = 0
    private let endpoint: Endpoint

    init(endpoint: Endpoint) { self.endpoint = endpoint }

    @discardableResult
    func acquire(_ owner: UUID) -> Task<Void, Never>? {
        owners.insert(owner)
        reconcile()
        guard case .deactivating = state else { return preparation }
        // The current call cannot submit the replacement activation until the system
        // confirms the preceding release. A resumed owner waits for that preparation too.
        return Task {
            while case .deactivating = state, owners.contains(owner) {
                await withCheckedContinuation { deactivationWaiters.append($0) }
            }
            if owners.contains(owner), let preparation { await preparation.value }
        }
    }

    func release(_ owner: UUID) {
        owners.remove(owner)
        // A later confirmed stop may retry a previously failed release, even if EOF
        // already removed this owner. Each release has at most one immediate retry.
        if case .deactivating = state {} else { deactivationRetries = 1 }
        reconcile()
    }

    private func reconcile() {
        switch state {
        case .inactive where !owners.isEmpty:
            state = .activating
            preparation = endpoint.activate { [weak self] success in
                guard let self else { return }
                preparation = nil
                state = success ? .active : .inactive
                // A failed activation is retried by the next playback/first-frame request,
                // not recursively. A late successful activation must respect a prior pause.
                if success { reconcile() }
            }
        case .active where owners.isEmpty:
            state = .deactivating
            endpoint.deactivate { [weak self] success in
                guard let self else { return }
                state = success ? .inactive : .active
                let waiters = deactivationWaiters
                deactivationWaiters.removeAll()
                defer { for waiter in waiters { waiter.resume() } }
                if success { reconcile() }
                else if owners.isEmpty, deactivationRetries > 0 {
                    deactivationRetries -= 1
                    reconcile()
                }
            }
        default: break
        }
    }
}
