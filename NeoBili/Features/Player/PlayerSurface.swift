import NeoBiliDomain
import SwiftUI
import UIKit

/// 承载视频像素的渲染层，播放控制仍由 SwiftUI 自己绘制。
/// session 是 PlayerViewModel 持有的稳定对象，横竖屏切换时复用同一个
/// UIViewController，不会因 SwiftUI 重新布局而重建播放内核。
struct PlayerSurface: UIViewControllerRepresentable {
    let session: MPVPlayerSession
    var videoAspect: Double?
    var presentation: PlayerSurfacePresentation = .page
    var isHostActive: () -> Bool = { true }

    func makeUIViewController(context: Context) -> PlayerSurfaceContainerController {
        applyRenderSize()
        let container = PlayerSurfaceContainerController(content: session.viewController, canPresent: { false })
        container.configure(content: session.viewController, ownership: session.surfaceOwnership,
                            presentation: presentation, isHostActive: isHostActive)
        return container
    }

    func updateUIViewController(_ uiViewController: PlayerSurfaceContainerController, context: Context) {
        // session 换了（切分P、切相关视频）时把新的渲染控制器接过来。
        // 播放命令仍旧全部由 session 发出。
        applyRenderSize()
        uiViewController.configure(content: session.viewController, ownership: session.surfaceOwnership,
                                   presentation: presentation, isHostActive: isHostActive)
    }

    private func applyRenderSize() {
        guard presentation == session.surfacePresentation, isHostActive() else { return }
        session.viewController.setRenderGeometry(aspect: videoAspect)
    }

    static func dismantleUIViewController(_ controller: PlayerSurfaceContainerController, coordinator: ()) {
        controller.stopObservingOwnership()
    }
}

/// SwiftUI 管理外层容器，session 管理渲染控制器；视图重建时仅拆装容器。
@MainActor
final class PlayerSurfaceContainerController: UIViewController, PlayerSurfaceOwnershipObserver {
    private weak var content: UIViewController?
    private weak var ownership: PlayerSurfaceOwnership?
    var canPresent: () -> Bool

    init(content: UIViewController, canPresent: @escaping () -> Bool = { true }) {
        self.canPresent = canPresent
        super.init(nibName: nil, bundle: nil)
        self.content = content
    }

    deinit {
        // 容器被销毁时，渲染控制器如果还挂在它下面，就等于离开了视图层级。
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Changing videos reuses this container. Unregister the old session before
    /// accepting the new one so delayed old-session notifications cannot reclaim
    /// or detach the replacement video's rendering controller.
    func configure(content: UIViewController, ownership: PlayerSurfaceOwnership,
                   presentation: PlayerSurfacePresentation,
                   isHostActive: @escaping () -> Bool = { true }) {
        if self.ownership !== ownership { stopObservingOwnership() }
        canPresent = { [weak ownership] in
            ownership?.presentation == presentation && isHostActive()
        }
        adopt(content)
        self.ownership = ownership
        ownership.addObserver(self)
    }

    func stopObservingOwnership() {
        ownership?.removeObserver(self)
        ownership = nil
        canPresent = { false }
    }

    func playerSurfaceOwnershipDidChange() {
        guard isViewLoaded else { return }
        reclaimContentIfNeeded()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.clipsToBounds = true
        if let content { attach(content) }
    }

    /// 仅可见且符合当前呈现归属的容器参与认领；已有合格宿主持有渲染层时保持其所有权。
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reclaimContentIfNeeded()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        reclaimContentIfNeeded()
        notifyPageHostIfReady()
    }

    private func notifyPageHostIfReady() {
        guard let content,
              content.parent === self,
              view.window != nil,
              view.bounds.width > 1,
              view.bounds.height > 1 else { return }
        ownership?.notifyHostMounted()
    }

    private func reclaimContentIfNeeded() {
        guard let content, content.parent !== self else { return }
        attach(content)
    }

    /// 幂等：已经装着这个控制器就什么都不做，否则先从旧的父级上摘干净再接过来。
    func adopt(_ newContent: UIViewController) {
        guard content !== newContent || newContent.parent !== self else {
            content = newContent
            return
        }
        if let content, content !== newContent, content.parent === self {
            content.willMove(toParent: nil)
            content.view.removeFromSuperview()
            content.removeFromParent()
        }
        content = newContent
        guard isViewLoaded else { return }
        attach(newContent)
    }

    private func attach(_ content: UIViewController) {
        guard canPresent(), content.parent !== self else { return }

        // SwiftUI may briefly mount two eligible hosts for the same session.
        // Keep the visible, still-eligible owner stable: stealing on every layout
        // causes each host to invalidate the other and traps the main run loop.
        // An explicit page/mini transition or dismantle makes the old host
        // ineligible, so those legitimate handoffs remain immediate.
        if let holder = content.parent, holder.viewIfLoaded?.window != nil {
            if let playerHolder = holder as? PlayerSurfaceContainerController {
                if playerHolder.canPresent() { return }
            } else if viewIfLoaded?.window == nil {
                return
            }
        }

        if content.parent != nil {
            content.willMove(toParent: nil)
            content.view.removeFromSuperview()
            content.removeFromParent()
        }
        addChild(content)
        content.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content.view)
        NSLayoutConstraint.activate([
            content.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            content.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            content.view.topAnchor.constraint(equalTo: view.topAnchor),
            content.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        content.didMove(toParent: self)
        view.layoutIfNeeded()
        notifyPageHostIfReady()
    }
}
