import SwiftUI
import UIKit

/// Preserve one hosting controller across card reuse while keeping
/// the exact same SwiftUI content, animation modifiers, and interaction handlers.
final class PersistentFeedHostingCell: UICollectionViewCell {
    private var host: UIHostingController<AnyView>?
    /// 隔离系统 zoom 变换的独立承载层，绝不把 `contentView` 直接交给转场。
    private var zoomContainer = VideoZoomSourceContainerView()
    private weak var zoomRegistry: VideoZoomSourceRegistry?
    private var zoomSourceID: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        installZoomContainer()
    }

    private func installZoomContainer() {
        zoomContainer.backgroundColor = .clear
        zoomContainer.homeSuperview = contentView
        zoomContainer.frame = contentView.bounds
        zoomContainer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        contentView.addSubview(zoomContainer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func bindZoomSource(id: String?, registry: VideoZoomSourceRegistry?) {
        if let oldID = zoomSourceID, oldID != id || zoomRegistry !== registry {
            zoomRegistry?.unregister(zoomContainer, for: oldID)
        }
        zoomSourceID = id
        zoomRegistry = registry
        zoomContainer.restoreGeometryIfAtHome()
        if let id, let registry {
            registry.register(zoomContainer, for: id)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        zoomContainer.restoreGeometryIfAtHome()
        if let host, host.view.superview === zoomContainer, host.view.frame != zoomContainer.bounds {
            host.view.frame = zoomContainer.bounds
        }
    }

    func restoreZoomContainerIfNeeded(reattachIfNeeded: Bool = false) {
        if zoomContainer.wasUsedAsZoomSource, zoomRegistry?.isTransitionActive != true {
            replaceZoomContainer()
        }
        guard zoomContainer.isDisplacedFromHome else { return }
        zoomContainer.restoreToHome(reattachIfNeeded: reattachIfNeeded)
    }

    // 系统可能继续定位旧转场源，即使它的模型层 frame 已经正常。
    // 只替换交给过 zoom 的外壳，保留卡片宿主，避免下一张卡跟着旧位置走。
    private func replaceZoomContainer() {
        let previous = zoomContainer
        previous.homeSuperview = nil
        zoomContainer = VideoZoomSourceContainerView()
        UIView.performWithoutAnimation {
            installZoomContainer()
            if let host {
                zoomContainer.addSubview(host.view)
                host.view.frame = zoomContainer.bounds
            }
            previous.removeFromSuperview()
        }
        if let zoomSourceID { zoomRegistry?.register(zoomContainer, for: zoomSourceID) }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        if let zoomSourceID {
            zoomRegistry?.unregister(zoomContainer, for: zoomSourceID)
            self.zoomSourceID = nil
        }
        zoomRegistry = nil
        if zoomContainer.wasUsedAsZoomSource {
            replaceZoomContainer()
        } else {
            zoomContainer.restoreToHome(reattachIfNeeded: true)
        }
    }

    func setContent(_ content: AnyView) {
        if let host {
            host.rootView = content
        } else {
            let host = UIHostingController(rootView: content)
            host.safeAreaRegions = []
            host.sizingOptions = []
            host.view.backgroundColor = .clear
            host.view.frame = zoomContainer.bounds
            host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            zoomContainer.addSubview(host.view)
            self.host = host
            attachHostIfVisible()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            if let host, host.parent != nil {
                host.willMove(toParent: nil)
                host.removeFromParent()
            }
        } else {
            attachHostIfVisible()
            zoomContainer.restoreGeometryIfAtHome()
        }
    }

    private func attachHostIfVisible() {
        guard window != nil, let host, host.parent == nil else { return }
        var responder: UIResponder? = next
        while let current = responder {
            if let parent = current as? UIViewController {
                parent.addChild(host)
                host.didMove(toParent: parent)
                return
            }
            responder = current.next
        }
    }

    override func preferredLayoutAttributesFitting(_ attributes: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
        // Video cells already have absolute geometry from HomeCardLayout.
        attributes
    }
}
