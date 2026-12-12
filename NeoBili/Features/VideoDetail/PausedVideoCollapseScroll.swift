import NeoBiliDomain
import SwiftUI
import UIKit

/// Shared geometry only. Each native list retains its own scroll position and clock.
@Observable final class VideoScrollContext {
    var minimumContentHeight: CGFloat
    var reservation: CGFloat
    var enabled = true
    let distance: @MainActor () -> CGFloat
    let isSelected: @MainActor (VideoPageSection) -> Bool
    @ObservationIgnored private var readingOffsets: [VideoPageSection: CGFloat] = [:]
    @ObservationIgnored private weak var topEdge: VideoTopScrollEdgeCoordinator?

    init(minimumContentHeight: CGFloat, reservation: CGFloat, distance: @escaping @MainActor () -> CGFloat,
         isActive: @escaping @MainActor (VideoPageSection) -> Bool,
         topEdge: VideoTopScrollEdgeCoordinator? = nil) {
        self.minimumContentHeight = minimumContentHeight
        self.reservation = reservation
        self.distance = distance
        self.isSelected = isActive
        self.topEdge = topEdge
    }

    @MainActor func isActive(_ page: VideoPageSection) -> Bool { enabled && isSelected(page) }

    @MainActor var indicatorTopInset: CGFloat { max(0, reservation - distance()) }

    @MainActor func updateReadingOffset(_ offset: CGFloat, for page: VideoPageSection) {
        let clamped = max(0, offset)
        readingOffsets[page] = clamped
        if isSelected(page) {
            topEdge?.setReadingOffset(clamped, animated: false)
        }
    }

    @MainActor func synchronizeTopEdge(for page: VideoPageSection, animated: Bool) {
        let offset = readingOffsets[page] ?? 0
        topEdge?.setReadingOffset(offset, animated: animated)
    }
}

extension EnvironmentValues {
    @Entry var videoScrollContext: VideoScrollContext?
}

struct PausedVideoCollapseScroll: UIViewRepresentable {
    let consume: (CGFloat) -> CGFloat
    let canConsume: (CGFloat) -> Bool
    var section: VideoPageSection = .comments
    @Environment(\.videoScrollContext) private var geometry

    func makeUIView(context: Context) -> Observer { Observer() }
    func updateUIView(_ view: Observer, context: Context) {
        view.consume = consume
        view.canConsume = canConsume
        view.configure(geometry, page: section, ownsInsets: false)
        view.attach()
        DispatchQueue.main.async { [weak view] in view?.attach() }
    }
    static func dismantleUIView(_ view: Observer, coordinator: ()) { view.detach() }

    /// Like a smooth pager, the selected UIScrollView owns drag and deceleration.
    /// Reading its offset never locks it or creates another animation clock.
    final class Observer: UIView {
        var consume: ((CGFloat) -> CGFloat)?
        var canConsume: ((CGFloat) -> Bool)?
        private weak var scroll: UIScrollView?
        private weak var horizontalPager: UIScrollView?
        private var geometry: VideoScrollContext?
        private var page = VideoPageSection.comments
        private var ownsInsets = false
        private var originalInsets = UIEdgeInsets.zero
        private var originalIndicatorTop: CGFloat = 0
        private var appliedInsets = UIEdgeInsets.zero
        private var offsetObservation: NSKeyValueObservation?
        private var insetObservation: NSKeyValueObservation?
        private var indicatorObservation: NSKeyValueObservation?
        private var sizeObservation: NSKeyValueObservation?
        private var correcting = false
        private var representedDistance: CGFloat = 0
        private var lastOffset: CGFloat = 0
        private(set) var readingOffset: CGFloat = 0

        func configure(_ geometry: VideoScrollContext?, page: VideoPageSection, ownsInsets: Bool) {
            guard self.geometry !== geometry || self.page != page || self.ownsInsets != ownsInsets else { return }
            setNeedsUpdateProperties()
            self.geometry = geometry; self.page = page; self.ownsInsets = ownsInsets
            synchronize()
        }
        override func didMoveToWindow() { super.didMoveToWindow(); attach() }
        override func didMoveToSuperview() { super.didMoveToSuperview(); attach() }
        // UIKit tracks observable reads in updateProperties. Reconcile external
        // playback changes and page switches without updating either list's data.
        override func updateProperties() {
            super.updateProperties()
            synchronize()
        }
        override func layoutSubviews() { super.layoutSubviews(); attach() }

        func attach() {
            var ancestor = superview
            while let view = ancestor {
                if let target = view as? UIScrollView {
                    guard scroll !== target else { return }
                    detach()
                    scroll = target; originalInsets = target.contentInset
                    horizontalPager = findHorizontalPager(above: target)
                    originalIndicatorTop = target.verticalScrollIndicatorInsets.top
                    readingOffset = max(0, target.contentOffset.y + target.adjustedContentInset.top)
                    lastOffset = target.contentOffset.y + target.adjustedContentInset.top
                    synchronize()
                    offsetObservation = target.observe(\.contentOffset, options: [.new]) { [weak self] target, _ in
                        MainActor.assumeIsolated { self?.moved(target) }
                    }
                    insetObservation = target.observe(\.contentInset, options: [.old, .new]) { [weak self] target, change in
                        MainActor.assumeIsolated {
                            guard let self, !self.correcting else { return }
                            if self.ownsInsets {
                                var native = target.contentInset
                                if native.top == self.appliedInsets.top { native.top = self.originalInsets.top }
                                if native.bottom == self.appliedInsets.bottom { native.bottom = self.originalInsets.bottom }
                                self.originalInsets = native
                            }
                            self.synchronize()
                        }
                    }
                    indicatorObservation = target.observe(\.verticalScrollIndicatorInsets, options: [.new]) { [weak self] _, _ in
                        MainActor.assumeIsolated {
                            guard let self, !self.correcting else { return }
                            self.synchronizeIndicator()
                        }
                    }
                    sizeObservation = target.observe(\.contentSize, options: [.new]) { [weak self] _, _ in
                        MainActor.assumeIsolated {
                            guard let self, self.ownsInsets, !self.correcting else { return }
                            self.synchronize()
                        }
                    }
                    return
                }
                ancestor = view.superview
            }
        }

        private func synchronize() {
            guard let scroll, let geometry else { return }
            correcting = true
            if ownsInsets {
                var inset = originalInsets; inset.top += geometry.reservation
                inset.bottom += max(0, geometry.minimumContentHeight - scroll.contentSize.height - originalInsets.bottom)
                appliedInsets = inset
                if scroll.contentInset != inset { scroll.contentInset = inset }
            }
            synchronizeIndicator()
            if geometry.isActive(page) {
                let nextDistance = geometry.distance()
                let target = readingOffset + nextDistance - scroll.adjustedContentInset.top
                let normalized = scroll.contentOffset.y + scroll.adjustedContentInset.top
                let isTopBounce = (scroll.isDragging || scroll.isDecelerating || scroll.refreshControl?.isRefreshing == true)
                    && normalized < nextDistance && readingOffset == 0
                    && nextDistance == representedDistance
                // Identical offset writes also cancel UIScrollView deceleration.
                if !isTopBounce, abs(target - scroll.contentOffset.y) > 0.5 {
                    scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: target), animated: false)
                }
                representedDistance = nextDistance
            }
            lastOffset = scroll.contentOffset.y + scroll.adjustedContentInset.top
            readingOffset = max(0, lastOffset - representedDistance)
            geometry.updateReadingOffset(readingOffset, for: page)
            correcting = false
        }

        private func moved(_ target: UIScrollView) {
            guard !correcting, let geometry else { return }
            let offset = target.contentOffset.y + target.adjustedContentInset.top
            let delta = offset - lastOffset
            lastOffset = offset
            let previousDistance = representedDistance
            let userDriven = target.isDragging || target.isDecelerating
            if geometry.isActive(page), userDriven, !horizontalPagerIsMoving() {
                let distance = geometry.distance()
                let requested = delta > 0 ? min(delta, max(0, offset - distance)) : min(0, offset - distance)
                if abs(requested) > 0.001, canConsume?(requested) == true {
                    _ = consume?(requested)
                }
                representedDistance = geometry.distance()
            }
            readingOffset = max(0, offset - representedDistance)
            geometry.updateReadingOffset(readingOffset, for: page)
            if representedDistance != previousDistance {
                correcting = true
                synchronizeIndicator()
                correcting = false
            }
        }

        /// The fixed canvas extends behind the player. Keep the thumb in its
        /// visible viewport, including when SwiftUI refreshes native insets.
        private func synchronizeIndicator() {
            // updateProperties tracks this read. Only the selected page follows
            // the player's per-frame distance; selection resynchronizes the other.
            guard let scroll, let geometry, geometry.isSelected(page) else { return }
            let top = originalIndicatorTop + geometry.indicatorTopInset
            if scroll.verticalScrollIndicatorInsets.top != top {
                scroll.verticalScrollIndicatorInsets.top = top
            }
        }

        private func findHorizontalPager(above scrollView: UIScrollView) -> UIScrollView? {
            var parent = scrollView.superview
            while let view = parent {
                if let pager = view as? UIScrollView, pager.contentSize.width > pager.bounds.width + 1 {
                    return pager
                }
                parent = view.superview
            }
            return nil
        }

        private func horizontalPagerIsMoving() -> Bool {
            if let pager = horizontalPager {
                return pager.isDragging || pager.isDecelerating
            }
            guard let scroll else { return false }
            if let pager = findHorizontalPager(above: scroll) {
                horizontalPager = pager
                return pager.isDragging || pager.isDecelerating
            }
            return false
        }

        func logicalOffset(for target: UIScrollView) -> CGFloat {
            correcting ? readingOffset : max(0, target.contentOffset.y + target.adjustedContentInset.top - representedDistance)
        }

        func detach() {
            offsetObservation?.invalidate(); insetObservation?.invalidate(); sizeObservation?.invalidate()
            offsetObservation = nil; insetObservation = nil; sizeObservation = nil
            indicatorObservation?.invalidate(); indicatorObservation = nil
            if let scroll {
                if ownsInsets { scroll.contentInset = originalInsets }
                if geometry != nil {
                    scroll.verticalScrollIndicatorInsets.top = originalIndicatorTop
                }
            }
            scroll = nil; horizontalPager = nil; representedDistance = 0
        }
    }
}

/// A native clipping viewport with no user scrolling of its own. Its content
/// occupies exactly one viewport; the taller page canvas overflows upwards.
/// A tiny programmatic travel drives UIKit's native `.soft` `topEdgeEffect`
/// directly behind the floating section bar while keeping inner pages stationary.
struct VideoScrollCanvas<Content: View>: View {
    let height: CGFloat
    let topEdge: VideoTopScrollEdgeCoordinator
    let content: Content

    var body: some View {
        ScrollView(.vertical) {
            VStack(spacing: 0) {
                Color.clear
                    .containerRelativeFrame([.horizontal, .vertical])
                    .overlay(alignment: .bottom) {
                        content.frame(height: height)
                    }
                    .contentShape(.interaction, Rectangle())
                Color.clear.frame(height: VideoTopScrollEdgeCoordinator.travel)
            }
            .background(VideoOuterScrollProbe(edge: topEdge))
        }
        .scrollDisabled(true)
        .scrollIndicators(.hidden)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .scrollEdgeEffectHidden(true, for: .bottom)
        .contentMargins(0, for: .scrollContent)
    }
}

/// 用外层裁切 `UIScrollView` 驱动原生 `.soft` 顶部渐进模糊，同时以等量位移抵消
/// 内部分页容器的位置，使内容纹丝不动且通过 `UIScrollEdgeElementContainerInteraction`
/// 贴合悬浮玻璃选项栏的真实形状（与底部评论输入栏同源实现）。
@MainActor
final class VideoTopScrollEdgeCoordinator {
    /// 足以让系统 `.soft` `UIScrollEdgeEffect` 完全展开的逻辑滚动行程。
    static let travel: CGFloat = 36

    private weak var outerScrollView: UIScrollView?
    private weak var compensatedView: UIView?
    private weak var barContainer: UIView?
    private let interaction = UIScrollEdgeElementContainerInteraction()
    private var offsetObservation: NSKeyValueObservation?
    private var sizeObservation: NSKeyValueObservation?
    private var targetOffset: CGFloat = 0
    private var isApplying = false

    func setOuterScrollView(_ scrollView: UIScrollView?) {
        guard outerScrollView !== scrollView else {
            reapplyOffset(animated: false)
            return
        }
        disconnectOuter()
        outerScrollView = scrollView
        guard let scrollView else { return }
        scrollView.scrollsToTop = false
        scrollView.bounces = false
        scrollView.topEdgeEffect.style = .soft
        scrollView.topEdgeEffect.isHidden = false
        scrollView.bottomEdgeEffect.isHidden = true
        offsetObservation = scrollView.observe(\.contentOffset, options: [.new]) { [weak self] view, _ in
            MainActor.assumeIsolated {
                self?.handleOuterOffsetChange(view)
            }
        }
        sizeObservation = scrollView.observe(\.contentSize, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.reapplyOffset(animated: false)
            }
        }
        connectInteraction()
        reapplyOffset(animated: false)
    }

    func setCompensatedView(_ view: UIView?) {
        guard compensatedView !== view else {
            syncCompensatedTransform()
            return
        }
        compensatedView?.transform = .identity
        compensatedView = view
        syncCompensatedTransform()
    }

    func setBarContainer(_ view: UIView?) {
        guard barContainer !== view else { return }
        interaction.view?.removeInteraction(interaction)
        barContainer = view
        connectInteraction()
    }

    func setReadingOffset(_ readingOffset: CGFloat, animated: Bool) {
        let clamped = readingOffset.isFinite ? min(Self.travel, max(0, readingOffset)) : 0
        guard abs(targetOffset - clamped) > 0.25 else { return }
        targetOffset = clamped
        reapplyOffset(animated: animated)
    }

    private func connectInteraction() {
        interaction.view?.removeInteraction(interaction)
        guard let outerScrollView, let barContainer else {
            interaction.scrollView = nil
            return
        }
        interaction.scrollView = outerScrollView
        interaction.edge = .top
        barContainer.addInteraction(interaction)
    }

    private func disconnectOuter() {
        offsetObservation?.invalidate()
        sizeObservation?.invalidate()
        offsetObservation = nil
        sizeObservation = nil
        interaction.view?.removeInteraction(interaction)
        interaction.scrollView = nil
        if let outerScrollView, outerScrollView.contentOffset.y != 0 {
            outerScrollView.contentOffset = CGPoint(x: outerScrollView.contentOffset.x, y: 0)
        }
        compensatedView?.transform = .identity
        outerScrollView = nil
    }

    private func handleOuterOffsetChange(_ view: UIScrollView) {
        guard !isApplying else { return }
        let maxOffset = max(0, view.contentSize.height - view.bounds.height)
        let desired = min(targetOffset, maxOffset)
        if abs(view.contentOffset.y - desired) > 0.5, maxOffset > 0 {
            reapplyOffset(animated: false)
        } else {
            syncCompensatedTransform()
        }
    }

    private func reapplyOffset(animated: Bool) {
        guard let outerScrollView else { return }
        let maxOffset = max(0, outerScrollView.contentSize.height - outerScrollView.bounds.height)
        let desired = min(targetOffset, maxOffset)
        let apply = {
            self.isApplying = true
            if abs(outerScrollView.contentOffset.y - desired) > 0.25 {
                outerScrollView.contentOffset = CGPoint(x: outerScrollView.contentOffset.x, y: desired)
            }
            self.syncCompensatedTransform()
            self.isApplying = false
        }
        if animated {
            UIView.animate(withDuration: 0.18, delay: 0, options: [.beginFromCurrentState, .curveEaseInOut], animations: apply)
        } else {
            apply()
        }
    }

    private func syncCompensatedTransform() {
        guard let compensatedView else { return }
        let actualY = outerScrollView?.contentOffset.y ?? 0
        let target = abs(actualY) > 0.01 ? CGAffineTransform(translationX: 0, y: actualY) : .identity
        if compensatedView.transform != target {
            compensatedView.transform = target
        }
    }
}

private struct VideoOuterScrollProbe: UIViewRepresentable {
    let edge: VideoTopScrollEdgeCoordinator

    func makeUIView(context: Context) -> ProbeView { ProbeView(edge: edge) }
    func updateUIView(_ view: ProbeView, context: Context) { view.update(edge: edge) }
    static func dismantleUIView(_ view: ProbeView, coordinator: ()) { view.detach() }

    final class ProbeView: UIView {
        private var edge: VideoTopScrollEdgeCoordinator
        private weak var attached: UIScrollView?

        init(edge: VideoTopScrollEdgeCoordinator) {
            self.edge = edge
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            backgroundColor = .clear
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        func update(edge: VideoTopScrollEdgeCoordinator) {
            if self.edge !== edge {
                detach()
                self.edge = edge
            }
            attachIfNeeded()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { detach() } else { attachIfNeeded() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            attachIfNeeded()
        }

        private func attachIfNeeded() {
            guard window != nil else { return }
            var cursor = superview
            while let current = cursor {
                if let scroll = current as? UIScrollView {
                    if attached !== scroll {
                        attached = scroll
                        edge.setOuterScrollView(scroll)
                    }
                    return
                }
                cursor = current.superview
            }
        }

        func detach() {
            if attached != nil {
                edge.setOuterScrollView(nil)
                attached = nil
            }
        }
    }
}

/// 绑定水平分页容器视图，使其在原生顶边模糊驱动外层滚动偏移时保持屏幕坐标不动。
struct VideoSectionPagerProbe: UIViewRepresentable {
    let edge: VideoTopScrollEdgeCoordinator

    func makeUIView(context: Context) -> ProbeView { ProbeView(edge: edge) }
    func updateUIView(_ view: ProbeView, context: Context) { view.update(edge: edge) }
    static func dismantleUIView(_ view: ProbeView, coordinator: ()) { view.detach() }

    final class ProbeView: UIView {
        private var edge: VideoTopScrollEdgeCoordinator
        private weak var attached: UIScrollView?

        init(edge: VideoTopScrollEdgeCoordinator) {
            self.edge = edge
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            backgroundColor = .clear
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        func update(edge: VideoTopScrollEdgeCoordinator) {
            if self.edge !== edge {
                detach()
                self.edge = edge
            }
            attachIfNeeded()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { detach() } else { attachIfNeeded() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            attachIfNeeded()
        }

        private func attachIfNeeded() {
            guard window != nil else { return }
            var cursor = superview
            while let current = cursor {
                if let scroll = current as? UIScrollView {
                    if attached !== scroll {
                        attached = scroll
                        edge.setCompensatedView(scroll)
                    }
                    return
                }
                cursor = current.superview
            }
        }

        func detach() {
            if attached != nil {
                edge.setCompensatedView(nil)
                attached = nil
            }
        }
    }
}

/// 以独立 UIKit 宿主承载悬浮玻璃选项栏，以便直接挂载 `UIScrollEdgeElementContainerInteraction`，
/// 让系统按胶囊真实轮廓塑造顶部渐进模糊边缘（与底部 `NativeCommentInputBar` 对称）。
struct NativeVideoSectionBar<Content: View>: UIViewControllerRepresentable {
    let content: Content
    let edge: VideoTopScrollEdgeCoordinator

    struct Root: View {
        let content: Content
        let dynamicTypeSize: DynamicTypeSize
        let themeColor: Color
        let locale: Locale

        var body: some View {
            content
                .appFontStyle()
                .tint(themeColor)
                .environment(\.dynamicTypeSize, dynamicTypeSize)
                .environment(\.appThemeColor, themeColor)
                .environment(\.locale, locale)
        }
    }

    func makeUIViewController(context: Context) -> UIHostingController<Root> {
        let host = UIHostingController(rootView: makeRoot(environment: context.environment))
        host.safeAreaRegions = []
        host.sizingOptions = .intrinsicContentSize
        host.view.backgroundColor = .clear
        edge.setBarContainer(host.view)
        return host
    }

    func updateUIViewController(_ host: UIHostingController<Root>, context: Context) {
        host.rootView = makeRoot(environment: context.environment)
        edge.setBarContainer(host.view)
    }

    static func dismantleUIViewController(_ host: UIHostingController<Root>, coordinator: ()) {
        host.view.interactions
            .filter { $0 is UIScrollEdgeElementContainerInteraction }
            .forEach { host.view.removeInteraction($0) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiViewController host: UIHostingController<Root>, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        return host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
    }

    private func makeRoot(environment: EnvironmentValues) -> Root {
        Root(content: content,
             dynamicTypeSize: environment.dynamicTypeSize,
             themeColor: environment.appThemeColor,
             locale: environment.locale)
    }
}
