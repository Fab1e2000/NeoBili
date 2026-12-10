import NeoBiliDomain
import SwiftUI
import UIKit

/// SwiftUI onAppear runs before the incoming zoom. UIKit's completed appearance
/// lets us retain the entry card for that animation, then select the mini window
/// for all subsequent system-driven dismissals, including interactive ones.
struct VideoPagePresentationObserver: UIViewControllerRepresentable {
    var layoutActivity: VideoPageLayoutActivity? = nil
    let onDidAppear: () -> Void
    var onInteractionBegan: () -> Void = {}
    var onInteractionEnded: (Bool) -> Void = { _ in }

    func makeUIViewController(context: Context) -> ObserverController {
        let controller = ObserverController()
        layoutActivity?.controller = controller
        controller.onDidAppear = onDidAppear
        controller.onInteractionBegan = onInteractionBegan
        controller.onInteractionEnded = onInteractionEnded
        return controller
    }

    func updateUIViewController(_ controller: ObserverController, context: Context) {
        controller.onDidAppear = onDidAppear
        controller.onInteractionBegan = onInteractionBegan
        controller.onInteractionEnded = onInteractionEnded
    }

    final class ObserverController: UIViewController {
        fileprivate private(set) var isResizing = false

        override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
            super.viewWillTransition(to: size, with: coordinator)
            isResizing = true
            coordinator.animate(alongsideTransition: nil) { [weak self] _ in self?.isResizing = false }
        }

        var onDidAppear: (() -> Void)?
        private var appearanceGeneration = 0
        var onInteractionBegan: (() -> Void)?
        var onInteractionEnded: ((Bool) -> Void)?

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            appearanceGeneration += 1
            guard let coordinator = transitionCoordinator, coordinator.isInteractive else { return }
            var owner: UIViewController? = self
            while let current = owner, !current.isBeingDismissed { owner = current.parent }
            guard owner != nil else { return }
            onInteractionBegan?()
            coordinator.animate(alongsideTransition: nil) { [weak self] context in
                self?.onInteractionEnded?(context.isCancelled)
            }
        }

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
            view.isAccessibilityElement = false
            view.backgroundColor = .clear
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            appearanceGeneration += 1
            let generation = appearanceGeneration
            // A child can appear before its presentation host finishes zooming.
            // Only retarget after the enclosing UIKit transition completes.
            if let coordinator = transitionCoordinator,
               coordinator.animate(alongsideTransition: nil, completion: { [weak self] context in
                   guard !context.isCancelled else { return }
                   self?.completeAppearance(generation: generation)
               }) {
                return
            }
            completeAppearance(generation: generation)
        }

        private func completeAppearance(generation: Int) {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.appearanceGeneration == generation,
                      self.viewIfLoaded?.window != nil else { return }
                self.onDidAppear?()

            }
        }
    }
}

/// 仅在画幅或换片目标变化时检查，滚动过程无需逐帧发布手势状态。
@MainActor
final class VideoPageLayoutActivity {
    fileprivate weak var controller: VideoPagePresentationObserver.ObserverController?
    weak var hostController: UIViewController?
    var isHostResizing: () -> Bool = { false }

    var permitsAnimation: Bool {
        if let hostController {
            guard !isHostResizing(), hostController.transitionCoordinator == nil,
                  let page = hostController.viewIfLoaded, page.window != nil else { return false }
            return !containsActiveScroll(page)
        }
        guard let controller, !controller.isResizing, controller.transitionCoordinator == nil,
              let page = controller.parent?.viewIfLoaded, page.window != nil else { return false }
        return !containsActiveScroll(page)
    }

    private func containsActiveScroll(_ view: UIView) -> Bool {
        if let scroll = view as? UIScrollView, scroll.isDragging || scroll.isDecelerating { return true }
        return view.subviews.contains { containsActiveScroll($0) }
    }
}
