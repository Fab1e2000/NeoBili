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
    @Environment(\.videoTransitionNamespace) private var videoTransitionNamespace

    @ViewBuilder
    func body(content: Content) -> some View {
        let usesUIKitZoom = zoomSources != nil && namespace == videoTransitionNamespace
        let anchored = content.background {
            if let zoomSources {
                VideoZoomSourceAnchor(id: id, registry: zoomSources)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        if usesUIKitZoom {
            // 视频页/直播间已完全改由外层 UIKit UINavigationController 原生 `.zoom` 驱动，
            // 不再额外包裹 SwiftUI `.matchedTransitionSource`，避免在来源视图内多出未使用的
            // PortalGroupMarkerView / MatchedTransitionSourceMarkingView 与系统 zoom 叠加冲突。
            anchored
        } else {
            // This helper also serves dynamic-detail transitions, whose callers use
            // String IDs. Preserve those identifiers instead of boxing them in Source.
            let source = store?.matchedTransitionSource(for: id) ?? .content(id)
            anchored.matchedTransitionSource(id: source.nativeID, in: namespace)
        }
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
            guard let target = anchor.resolvedSourceView() else { return }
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

        /// 沿父视图链向上优先查找独立缩放隔离容器（`VideoZoomSourceContainerView`），
        /// 否则选取同尺寸的真实渲染宿主视图（例如底部迷你播放条或独立列表项容器），
        /// 绝不越级选中 `UICollectionViewCell.contentView` / `UITableViewCell.contentView`。
        func resolvedSourceView() -> UIView? {
            if let container = enclosingZoomContainer() {
                return container
            }
            guard bounds.width > 0.5, bounds.height > 0.5 else { return nil }
            var best: UIView = self
            var candidate = superview
            var depth = 0
            while let view = candidate, depth < 12 {
                if let container = view as? VideoZoomSourceContainerView {
                    return container
                }
                if view is UIScrollView || view is UICollectionViewCell || view is UITableViewCell || view is UIWindow {
                    break
                }
                if let cell = view.superview as? UICollectionViewCell, view === cell.contentView {
                    break
                }
                if let cell = view.superview as? UITableViewCell, view === cell.contentView {
                    break
                }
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

        private func enclosingZoomContainer() -> VideoZoomSourceContainerView? {
            var candidate = superview
            var depth = 0
            while let view = candidate, depth < 16 {
                if let container = view as? VideoZoomSourceContainerView {
                    return container
                }
                if view is UIScrollView || view is UICollectionViewCell || view is UITableViewCell || view is UIWindow {
                    return nil
                }
                candidate = view.superview
                depth += 1
            }
            return nil
        }
    }
}
