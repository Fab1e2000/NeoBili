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

/// 用原生 UIKit `UIScrollView` 驱动顶部 `.soft` `UIScrollEdgeEffect`，
/// 并以纯 `frame.origin.y` 抵消外层偏移（不对内层 SwiftUI 容器施加 UIKit `transform`），
/// 避免滚动后底部 36pt 发生裁切和命中坐标系偏移。
struct VideoScrollCanvas<Content: View>: UIViewControllerRepresentable {
    let height: CGFloat
    let topEdge: VideoTopScrollEdgeCoordinator
    let content: Content

    struct HostedRoot: View {
        let content: Content
        let environment: EnvironmentValues

        var body: some View {
            content.environment(\.self, environment)
        }
    }

    func makeUIViewController(context: Context) -> CanvasController {
        CanvasController(
            rootView: HostedRoot(content: content, environment: context.environment),
            contentHeight: height,
            topEdge: topEdge
        )
    }

    func updateUIViewController(_ controller: CanvasController, context: Context) {
        controller.update(
            rootView: HostedRoot(content: content, environment: context.environment),
            contentHeight: height,
            topEdge: topEdge
        )
    }

    static func dismantleUIViewController(_ controller: CanvasController, coordinator: ()) {
        controller.detach()
    }

    @MainActor
    final class CanvasController: UIViewController {
        private let scrollView = UIScrollView()
        private let host: UIHostingController<HostedRoot>
        private var contentHeight: CGFloat
        private var topEdge: VideoTopScrollEdgeCoordinator

        init(rootView: HostedRoot, contentHeight: CGFloat, topEdge: VideoTopScrollEdgeCoordinator) {
            self.host = UIHostingController(rootView: rootView)
            self.contentHeight = contentHeight
            self.topEdge = topEdge
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear

            scrollView.backgroundColor = .clear
            scrollView.isScrollEnabled = false
            scrollView.showsVerticalScrollIndicator = false
            scrollView.showsHorizontalScrollIndicator = false
            scrollView.contentInsetAdjustmentBehavior = .never
            scrollView.scrollsToTop = false
            scrollView.bounces = false
            scrollView.topEdgeEffect.style = .soft
            scrollView.topEdgeEffect.isHidden = false
            scrollView.bottomEdgeEffect.isHidden = true
            view.addSubview(scrollView)

            addChild(host)
            // 外层视频页已经自行计量底部设备安全区，这里只保留键盘安全区供评论输入栏顶起。
            host.safeAreaRegions = [.keyboard]
            host.view.backgroundColor = .clear
            scrollView.addSubview(host.view)
            host.didMove(toParent: self)

            bindTopEdge()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            let bounds = view.bounds
            if scrollView.frame != bounds {
                scrollView.frame = bounds
            }
            let targetContentSize = CGSize(width: bounds.width,
                                           height: bounds.height + VideoTopScrollEdgeCoordinator.travel)
            if scrollView.contentSize != targetContentSize {
                scrollView.contentSize = targetContentSize
            }
            layoutHostedContent()
        }

        func update(rootView: HostedRoot, contentHeight: CGFloat, topEdge: VideoTopScrollEdgeCoordinator) {
            host.rootView = rootView
            let heightChanged = abs(self.contentHeight - contentHeight) > 0.25
            self.contentHeight = contentHeight
            if self.topEdge !== topEdge {
                self.topEdge.detachOuterScrollView(scrollView)
                self.topEdge = topEdge
                bindTopEdge()
            }
            if heightChanged {
                layoutHostedContent()
            }
        }

        func detach() {
            topEdge.detachOuterScrollView(scrollView)
        }

        private func bindTopEdge() {
            topEdge.setOuterScrollView(scrollView) { [weak self] in
                self?.layoutHostedContent()
            }
        }

        private func layoutHostedContent() {
            let bounds = scrollView.bounds
            guard bounds.width > 0, bounds.height > 0 else { return }
            let resolvedHeight = max(0, contentHeight)
            let frame = CGRect(
                x: 0,
                y: bounds.height - resolvedHeight + scrollView.contentOffset.y,
                width: bounds.width,
                height: resolvedHeight
            )
            if host.view.frame != frame {
                host.view.frame = frame
            }
        }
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
    private var syncContentFrame: (() -> Void)?
    private weak var barContainer: UIView?
    private let interaction = UIScrollEdgeElementContainerInteraction()
    private var offsetObservation: NSKeyValueObservation?
    private var sizeObservation: NSKeyValueObservation?
    private var targetOffset: CGFloat = 0
    private var isApplying = false

    func setOuterScrollView(_ scrollView: UIScrollView?, onOffsetChange: (() -> Void)? = nil) {
        if outerScrollView === scrollView {
            syncContentFrame = onOffsetChange
            reapplyOffset(animated: false)
            return
        }
        disconnectOuter()
        outerScrollView = scrollView
        syncContentFrame = onOffsetChange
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

    func detachOuterScrollView(_ scrollView: UIScrollView) {
        guard outerScrollView === scrollView else { return }
        disconnectOuter()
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
        syncContentFrame?()
        syncContentFrame = nil
        outerScrollView = nil
    }

    private func handleOuterOffsetChange(_ view: UIScrollView) {
        guard !isApplying else { return }
        let maxOffset = max(0, view.contentSize.height - view.bounds.height)
        let desired = min(targetOffset, maxOffset)
        if abs(view.contentOffset.y - desired) > 0.5, maxOffset > 0 {
            reapplyOffset(animated: false)
        } else {
            syncContentFrame?()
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
            self.syncContentFrame?()
            self.isApplying = false
        }
        if animated {
            UIView.animate(withDuration: 0.18, delay: 0, options: [.beginFromCurrentState, .curveEaseInOut], animations: apply)
        } else {
            apply()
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
        let themeFillColor: Color
        let locale: Locale

        var body: some View {
            content
                .appFontStyle()
                .tint(themeColor)
                .environment(\.dynamicTypeSize, dynamicTypeSize)
                .environment(\.appThemeColor, themeColor)
                .environment(\.appThemeFillColor, themeFillColor)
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
             themeFillColor: environment.appThemeFillColor,
             locale: environment.locale)
    }
}
