import NeoBiliDomain
import SwiftUI
import UIKit

extension View {
    /// Source.player stays on the bottom accessory when mini playback is enabled.
    /// With mini playback disabled, the selected card supplies both transitions.
    /// 同时向当前宿主的 `VideoZoomSourceRegistry` 登记真实锚点视图，供 UIKit 原生导航缩放转场定位。
    @ViewBuilder
    func videoTransitionSource(_ id: String, in namespace: Namespace.ID?) -> some View {
        if let namespace {
            modifier(MediaTransitionSourceModifier(id: id, namespace: namespace))
        } else {
            self
        }
    }
}

private struct MediaTransitionSourceModifier: ViewModifier {
    let id: String
    let namespace: Namespace.ID
    @Environment(NowPlayingStore.self) private var store: NowPlayingStore?
    @Environment(\.videoZoomSources) private var zoomSources

    func body(content: Content) -> some View {
        let source = store?.matchedTransitionSource(for: id) ?? .content(id)
        // This helper also serves dynamic-detail transitions, whose callers use
        // String IDs. Preserve those identifiers instead of boxing them in Source.
        return content
            .background {
                if let zoomSources {
                    VideoZoomSourceAnchor(id: id, registry: zoomSources)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .matchedTransitionSource(id: source.nativeID, in: namespace)
    }
}

private struct VideoZoomSourceAnchor: UIViewRepresentable {
    let id: String
    let registry: VideoZoomSourceRegistry

    @MainActor
    final class Coordinator {
        var id: String
        var registry: VideoZoomSourceRegistry
        weak var registeredView: UIView?
        init(id: String, registry: VideoZoomSourceRegistry) {
            self.id = id
            self.registry = registry
        }

        func register(from anchor: AnchorView) {
            let target = anchor.resolvedSourceView()
            if let old = registeredView, old !== target {
                registry.unregister(old, for: id)
            }
            registeredView = target
            registry.register(target, for: id)
        }

        func unregister() {
            if let registeredView {
                registry.unregister(registeredView, for: id)
                self.registeredView = nil
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(id: id, registry: registry) }

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.onGeometryReady = { [weak coordinator = context.coordinator, weak view] in
            guard let coordinator, let view else { return }
            coordinator.register(from: view)
        }
        return view
    }

    func updateUIView(_ view: AnchorView, context: Context) {
        if context.coordinator.id != id || context.coordinator.registry !== registry {
            context.coordinator.unregister()
            context.coordinator.id = id
            context.coordinator.registry = registry
        }
        view.onGeometryReady = { [weak coordinator = context.coordinator, weak view] in
            guard let coordinator, let view else { return }
            coordinator.register(from: view)
        }
        context.coordinator.register(from: view)
    }

    static func dismantleUIView(_ view: AnchorView, coordinator: Coordinator) {
        view.onGeometryReady = nil
        coordinator.unregister()
    }

    final class AnchorView: UIView {
        var onGeometryReady: (() -> Void)?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
            backgroundColor = .clear
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { onGeometryReady?() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if window != nil, bounds.width > 0.5, bounds.height > 0.5 {
                onGeometryReady?()
            }
        }

        /// 沿父视图链向上找到同尺寸的真实渲染宿主视图（例如卡片容器或底部玻璃条容器），
        /// 让 UIKit zoom 转场直接对真实画面像素做原地变形衔接，而不是缩放空透明框。
        func resolvedSourceView() -> UIView {
            guard bounds.width > 0.5, bounds.height > 0.5 else { return self }
            var best: UIView = self
            var candidate = superview
            var depth = 0
            while let view = candidate, depth < 6 {
                if view is UIScrollView || view is UICollectionViewCell || view is UITableViewCell || view is UIWindow { break }
                let widthDelta = abs(view.bounds.width - bounds.width)
                let heightDelta = abs(view.bounds.height - bounds.height)
                if widthDelta <= 4, heightDelta <= 4 {
                    best = view
                } else if view.bounds.width > bounds.width + 24 || view.bounds.height > bounds.height + 24 {
                    break
                }
                candidate = view.superview
                depth += 1
            }
            return best
        }
    }
}
