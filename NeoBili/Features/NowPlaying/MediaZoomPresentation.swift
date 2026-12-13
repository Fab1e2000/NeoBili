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
    @Environment(\.hasExternalZoomSourceContainer) private var hasExternalZoomSourceContainer

    @ViewBuilder
    func body(content: Content) -> some View {
        let usesUIKitZoom = zoomSources != nil && namespace == videoTransitionNamespace
        if usesUIKitZoom, let zoomSources {
            if id.isEmpty {
                content
            } else if hasExternalZoomSourceContainer || id == NowPlayingStore.miniPlayerTransitionSourceID {
                // 首页已由外层 PersistentFeedHostingCell 提供 VideoZoomSourceContainerView；
                // 迷你播放条位于系统标签栏附件内部，通过锚点向上定位整个附件容器。
                content.background {
                    VideoZoomSourceAnchor(id: id, registry: zoomSources)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            } else {
                // 其他纯 SwiftUI 列表/网格页面没有单元格级别的 UIKit 容器：
                // 显式用独立 VideoZoomSourceContainerView 包裹整张卡片，让系统原生 `.zoom`
                // 动画直接以真实卡片画面（而非空白透明背景层）作为起止对象。
                VideoZoomSourceCardContainer(id: id, registry: zoomSources, content: content)
            }
        } else {
            // This helper also serves dynamic-detail transitions, whose callers use
            // String IDs. Preserve those identifiers instead of boxing them in Source.
            let source = store?.matchedTransitionSource(for: id) ?? .content(id)
            content.matchedTransitionSource(id: source.nativeID, in: namespace)
        }
    }
}

/// 为纯 SwiftUI 页面（搜索、动态、空间、资料库、直播、缓存等）的视频卡片提供独立 UIKit 缩放容器，
/// 语义与首页 `PersistentFeedHostingCell` 中的 `VideoZoomSourceContainerView` 完全一致。
private struct VideoZoomSourceCardContainer<Content: View>: UIViewRepresentable {
    let id: String
    let registry: VideoZoomSourceRegistry
    let content: Content

    func makeUIView(context: Context) -> WrapperView {
        let view = WrapperView(rootView: makeRootView(environment: context.environment))
        view.bind(id: id, registry: registry)
        return view
    }

    func updateUIView(_ uiView: WrapperView, context: Context) {
        uiView.updateContent(makeRootView(environment: context.environment))
        uiView.bind(id: id, registry: registry)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: WrapperView, context: Context) -> CGSize? {
        uiView.updateContent(makeRootView(environment: context.environment))
        let width: CGFloat = if let proposedWidth = proposal.width, proposedWidth.isFinite {
            proposedWidth
        } else {
            .greatestFiniteMagnitude
        }
        let height: CGFloat = if let proposedHeight = proposal.height, proposedHeight.isFinite {
            proposedHeight
        } else {
            .greatestFiniteMagnitude
        }
        let fitted = uiView.hostController.sizeThatFits(in: CGSize(width: width, height: height))
        let resolvedWidth: CGFloat = if let proposedWidth = proposal.width, proposedWidth.isFinite {
            proposedWidth
        } else {
            fitted.width
        }
        let resolvedHeight: CGFloat = if let proposedHeight = proposal.height, proposedHeight.isFinite {
            proposedHeight
        } else {
            fitted.height
        }
        return CGSize(width: resolvedWidth, height: resolvedHeight)
    }

    static func dismantleUIView(_ uiView: WrapperView, coordinator: ()) {
        uiView.unbind()
    }

    private func makeRootView(environment: EnvironmentValues) -> AnyView {
        AnyView(
            content
                .modifier(VideoZoomCardEnvironmentBridge(source: environment))
        )
    }

    final class WrapperView: UIView {
        let zoomContainer = VideoZoomSourceContainerView()
        let hostController: UIHostingController<AnyView>
        private weak var registry: VideoZoomSourceRegistry?
        private var sourceID: String?

        init(rootView: AnyView) {
            hostController = UIHostingController(rootView: rootView)
            super.init(frame: .zero)
            backgroundColor = .clear
            zoomContainer.backgroundColor = .clear
            zoomContainer.homeSuperview = self
            zoomContainer.frame = bounds
            zoomContainer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(zoomContainer)

            hostController.safeAreaRegions = []
            hostController.view.backgroundColor = .clear
            hostController.view.frame = zoomContainer.bounds
            hostController.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            zoomContainer.addSubview(hostController.view)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        func updateContent(_ rootView: AnyView) {
            hostController.rootView = rootView
        }

        func bind(id: String, registry: VideoZoomSourceRegistry) {
            if let oldID = sourceID, oldID != id || self.registry !== registry {
                self.registry?.unregister(zoomContainer, for: oldID)
            }
            sourceID = id
            self.registry = registry
            zoomContainer.restoreGeometryIfAtHome()
            if !id.isEmpty {
                registry.register(zoomContainer, for: id)
            }
        }

        func unbind() {
            if let sourceID {
                registry?.unregister(zoomContainer, for: sourceID)
                self.sourceID = nil
            }
            registry = nil
            zoomContainer.restoreToHome(reattachIfNeeded: true)
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil, let sourceID, !sourceID.isEmpty {
                zoomContainer.restoreGeometryIfAtHome()
                registry?.register(zoomContainer, for: sourceID)
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            zoomContainer.restoreGeometryIfAtHome()
            if hostController.view.superview === zoomContainer, hostController.view.frame != zoomContainer.bounds {
                hostController.view.frame = zoomContainer.bounds
            }
        }
    }
}

private struct VideoZoomCardEnvironmentBridge: ViewModifier {
    let source: EnvironmentValues

    func body(content: Content) -> some View {
        content
            .environment(source[NowPlayingStore.self])
            .environment(source[AccountStore.self])
            .environment(source[ActionFeedback.self])
            .environment(\.applicationServices, source.applicationServices)
            .environment(\.applicationStores, source.applicationStores)
            .environment(\.imagePipeline, source.imagePipeline)
            .environment(\.appThemeColor, source.appThemeColor)
            .environment(\.videoTransitionNamespace, source.videoTransitionNamespace)
            .environment(\.videoZoomSources, source.videoZoomSources)
            .environment(\.hasExternalZoomSourceContainer, true)
            .environment(\.videoCardAnimationSource, source.videoCardAnimationSource)
            .environment(\.videoEntranceID, source.videoEntranceID)
            .environment(\.videoEntranceClocks, source.videoEntranceClocks)
            .environment(\.videoEntranceProvided, source.videoEntranceProvided)
            .environment(\.videoFiltering, source.videoFiltering)
            .environment(\.hidesPortraitVideos, source.hidesPortraitVideos)
            .environment(\.colorScheme, source.colorScheme)
            .environment(\.displayScale, source.displayScale)
            .environment(\.locale, source.locale)
            .environment(\.layoutDirection, source.layoutDirection)
            .appTextSize()
            .dynamicTypeSize(source.dynamicTypeSize)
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
