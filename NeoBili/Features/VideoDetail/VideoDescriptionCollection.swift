import NeoBiliDomain
import SwiftUI
import UIKit

/// One vertical scroll surface: self-sizing introduction followed by recycled,
/// font-sized related cards. No nested expanding list or per-scroll SwiftUI state.
struct VideoDescriptionComponent {
    let id: String
    let revision: [AnyHashable]
    let content: AnyView
    var introduction: VideoIntroductionCard? = nil
    var bottomSpacing: CGFloat = 0
    init<Content: View>(_ id: String, revision: [AnyHashable], bottomSpacing: CGFloat = 0,
                        @ViewBuilder content: () -> Content) {
        self.id = id
        self.revision = revision
        self.content = AnyView(content())
        self.bottomSpacing = bottomSpacing
    }
    @MainActor init(introduction: VideoIntroductionCard, bottomSpacing: CGFloat = 10) {
        id = "introduction"
        revision = [introduction.title, introduction.bvid, introduction.desc, introduction.metadata, introduction.isExpanded]
        content = AnyView(EmptyView())
        self.introduction = introduction
        self.bottomSpacing = bottomSpacing
    }

}

struct VideoDescriptionCollection: UIViewRepresentable {
    let videos: [VideoSummary]
    let components: [VideoDescriptionComponent]
    var footers: [VideoDescriptionComponent] = []
    let scrollState: VideoDescriptionScrollState
    let onSelect: (VideoSummary) -> Void
    var onOpenOwner: ((VideoOwner) -> Void)? = nil
    var loadsEmptyPage = false
    var manualPageRequest = 0
    var onReachEnd: @MainActor (Bool) async -> Void = { _ in }
    let consume: (CGFloat) -> CGFloat
    let canConsume: (CGFloat) -> Bool
    @Environment(AccountStore.self) private var account: AccountStore?
    @Environment(ActionFeedback.self) private var feedback: ActionFeedback?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UICollectionView {
        let layout = UICollectionViewCompositionalLayout { [weak coordinator = context.coordinator] section, _ in
            let rowHeight = NativeRelatedVideoCard.cardHeight(typeSize: coordinator?.typeSize ?? .large)
                + 2 * NativeRelatedVideoCard.verticalInset
            let height: NSCollectionLayoutDimension = section == 1 ? .absolute(rowHeight) : .estimated(100)
            let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: height))
            if section == 1 {
                // 留白归列表所有，按在两行之间不会落到相邻视频的按钮上。
                let inset = NativeRelatedVideoCard.verticalInset
                item.contentInsets = .init(top: inset, leading: 0, bottom: inset, trailing: 0)
            }
            let group = NSCollectionLayoutGroup.vertical(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: height), subitems: [item])
            let result = NSCollectionLayoutSection(group: group)
            if section == 1 {
                let horizontal = max(0, 16 - NativeRelatedVideoCard.contentPadding)
                result.contentInsets = .init(top: 0, leading: horizontal, bottom: 16, trailing: horizontal)
            }
            return result
        }
        let view = UICollectionView(frame: .zero, collectionViewLayout: layout)
        view.backgroundColor = .systemBackground
        view.alwaysBounceVertical = true
        view.showsHorizontalScrollIndicator = false
        view.automaticallyAdjustsScrollIndicatorInsets = false
        view.selfSizingInvalidation = .enabledIncludingConstraints
        view.topEdgeEffect.isHidden = true
        view.bottomEdgeEffect.isHidden = true
        view.register(IntroductionCollectionCell.self, forCellWithReuseIdentifier: "introduction")
        view.register(DescriptionComponentCell.self, forCellWithReuseIdentifier: "header")
        view.register(RelatedVideoCollectionCell.self, forCellWithReuseIdentifier: "video")
        view.dataSource = context.coordinator
        view.delegate = context.coordinator
        view.prefetchDataSource = context.coordinator
        view.addSubview(context.coordinator.collapse)
        context.coordinator.collapse.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UICollectionView, context: Context) {
        let c = context.coordinator
        let imagePipelineChanged = c.environment.imagePipeline.cache !== context.environment.imagePipeline.cache
        c.environment = context.environment
        c.account = account
        c.feedback = feedback
        view.verticalScrollIndicatorInsets.bottom = context.environment.commentBottomInset
        c.onSelect = onSelect
        c.onOpenOwner = onOpenOwner
        c.onReachEnd = onReachEnd
        c.collapse.consume = consume
        c.collapse.canConsume = canConsume
        let stateChanged = c.scrollState !== scrollState
        if stateChanged { c.cancelPagination() }
        c.scrollState = scrollState
        let typeSizeChanged = c.typeSize != context.environment.dynamicTypeSize
        let environmentChanged = typeSizeChanged
            || !Self.themesMatch(c.theme, context.environment.appThemeColor)
            || c.colorScheme != context.environment.colorScheme
        let changes = RelatedRowChanges(previous: c.videos, next: videos,
                                        reload: environmentChanged || imagePipelineChanged)
        if changes.reload { c.cancelPrefetches() }
        else {
            for path in changes.updated { c.cancelPrefetch(for: videos[path.item].bvid) }
        }
        let wasSelected = c.selected
        c.selected = context.environment.videoScrollContext?.isSelected(.description) ?? true
        if wasSelected && !c.selected {
            c.cancelPrefetches()
            c.preparations.values.forEach { $0.cancel() }
            c.preparations.removeAll()
        }
        let footersChanged = environmentChanged || !Self.componentsMatch(c.footers, footers, checkRevision: true)
        let previous = c.components
        let section0Diff = Self.section0Changes(from: previous, to: components)
        let publish = {
            c.typeSize = context.environment.dynamicTypeSize
            c.theme = context.environment.appThemeColor
            c.colorScheme = context.environment.colorScheme
            c.videos = videos
            c.components = components
            c.footers = footers
            if typeSizeChanged { view.collectionViewLayout.invalidateLayout() }
        }
        if !c.initialized || stateChanged {
            let isSwitchingVideo = c.initialized && stateChanged
            c.initialized = true
            let savedOffset = scrollState.offset
            if isSwitchingVideo, !context.environment.accessibilityReduceMotion {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = VideoPageAnimation.contentDuration
                view.layer.add(fade, forKey: "videoContentTransition")
            }
            publish()
            view.reloadData()
            view.layoutIfNeeded()
            view.setContentOffset(CGPoint(x: 0, y: savedOffset - view.adjustedContentInset.top), animated: false)
        } else {
            var reloaded = IndexSet()
            if changes.reload { reloaded.insert(1) }
            if footersChanged { reloaded.insert(2) }
            if section0Diff.reload { reloaded.insert(0) }
            if !reloaded.isEmpty || !section0Diff.inserted.isEmpty || !section0Diff.deleted.isEmpty
                || !changes.updated.isEmpty || !changes.inserted.isEmpty {
                let isPureSection0Insertion = reloaded.isEmpty
                    && section0Diff.deleted.isEmpty
                    && !section0Diff.inserted.isEmpty
                    && changes.inserted.isEmpty
                    && changes.updated.isEmpty

                if isPureSection0Insertion, !context.environment.accessibilityReduceMotion {
                    // 标签、合集或分P 在详情返回后补入时，用局部插入动画自然推开下方列表，避免生硬顶跳。
                    view.performBatchUpdates {
                        publish()
                        view.insertItems(at: section0Diff.inserted)
                    }
                } else {
                    let isFirstRelatedArrival = c.videos.isEmpty && !videos.isEmpty
                    UIView.performWithoutAnimation {
                        view.performBatchUpdates {
                            // UIKit may lay out old items before entering the batch.
                            // Publish the new data together with all section changes.
                            publish()
                            if !reloaded.isEmpty { view.reloadSections(reloaded) }
                            if !section0Diff.deleted.isEmpty { view.deleteItems(at: section0Diff.deleted) }
                            if !section0Diff.inserted.isEmpty { view.insertItems(at: section0Diff.inserted) }
                            if !changes.inserted.isEmpty { view.insertItems(at: changes.inserted) }
                            if !changes.updated.isEmpty { view.reconfigureItems(at: changes.updated) }
                        }
                    }
                    if isFirstRelatedArrival, !context.environment.accessibilityReduceMotion {
                        view.layoutIfNeeded()
                        let relatedCells = view.indexPathsForVisibleItems
                            .filter { $0.section == 1 }
                            .compactMap { view.cellForItem(at: $0) }
                        if !relatedCells.isEmpty {
                            for cell in relatedCells { cell.alpha = 0 }
                            UIView.animate(withDuration: VideoPageAnimation.contentDuration, delay: 0,
                                           options: [.curveEaseInOut, .allowUserInteraction]) {
                                for cell in relatedCells { cell.alpha = 1 }
                            }
                        }
                    }
                }
            } else {
                publish()
            }
            if !section0Diff.reload {
                // Only the changed existing components are rebound. UIKit owns the single
                // self-sizing transaction that moves every following cell.
                let previousByID = Dictionary(uniqueKeysWithValues: previous.map { ($0.id, $0.revision) })
                var nativeSizeChanged = false
                for index in components.indices {
                    guard let oldRevision = previousByID[components[index].id],
                          environmentChanged || oldRevision != components[index].revision else { continue }
                    if let cell = view.cellForItem(at: IndexPath(item: index, section: 0)) {
                        let previousHeight = (cell as? IntroductionCollectionCell)?.measuredHeight
                        let update = { c.configure(cell, at: index) }
                        if context.environment.accessibilityReduceMotion { UIView.performWithoutAnimation(update) }
                        else { update() }
                        if let previousHeight, let native = cell as? IntroductionCollectionCell,
                           previousHeight != native.measuredHeight { nativeSizeChanged = true }
                    }
                }
                if nativeSizeChanged {
                    let update = {
                        view.performBatchUpdates { view.collectionViewLayout.invalidateLayout() }
                    }
                    if context.environment.accessibilityReduceMotion { UIView.performWithoutAnimation(update) }
                    else { update() }
                }
            }
        }
        let manualRequest = !stateChanged && c.manualPageRequest != manualPageRequest
        c.manualPageRequest = manualPageRequest
        if c.selected && (manualRequest || loadsEmptyPage) { c.requestNextPage(manually: manualRequest) }
        if !wasSelected && c.selected {
            for path in view.indexPathsForVisibleItems where path.section == 1 {
                if let cell = view.cellForItem(at: path) { c.prepare(videoAt: path, cell: cell) }
            }
        }
        c.collapse.configure(context.environment.videoScrollContext, page: .description, ownsInsets: true)
        c.collapse.attach()
    }

    static func dismantleUIView(_ view: UICollectionView, coordinator: Coordinator) {
        coordinator.collapse.detach()
        coordinator.cancelPagination()
        coordinator.cancelPrefetches()
        coordinator.preparations.values.forEach { $0.cancel() }
    }

    private struct Section0Changes {
        var reload = false
        var inserted: [IndexPath] = []
        var deleted: [IndexPath] = []
    }

    /// Targeted section-0 diff: async tag arrival inserts only the tag cell instead of tearing
    /// down and rebuilding every UIHostingConfiguration cell in section 0.
    private static func section0Changes(from previous: [VideoDescriptionComponent],
                                        to next: [VideoDescriptionComponent]) -> Section0Changes {
        if componentsMatch(previous, next, checkRevision: false) { return Section0Changes() }
        // Check pure insertion (previous IDs appear in order as a subsequence of next IDs).
        if previous.count < next.count {
            var p = 0
            var inserted: [IndexPath] = []
            for n in next.indices {
                if p < previous.count && previous[p].id == next[n].id {
                    p += 1
                } else {
                    inserted.append(IndexPath(item: n, section: 0))
                }
            }
            if p == previous.count {
                return Section0Changes(reload: false, inserted: inserted, deleted: [])
            }
        }
        // Check pure deletion (next IDs appear in order as a subsequence of previous IDs).
        if previous.count > next.count {
            var n = 0
            var deleted: [IndexPath] = []
            for p in previous.indices {
                if n < next.count && previous[p].id == next[n].id {
                    n += 1
                } else {
                    deleted.append(IndexPath(item: p, section: 0))
                }
            }
            if n == next.count {
                return Section0Changes(reload: false, inserted: [], deleted: deleted)
            }
        }
        return Section0Changes(reload: true)
    }

    private static let lightTraits = UITraitCollection(userInterfaceStyle: .light)
    private static let darkTraits = UITraitCollection(userInterfaceStyle: .dark)

    private static func themesMatch(_ lhs: Color?, _ rhs: Color) -> Bool {
        guard let lhs else { return false }
        let leftUI = UIColor(lhs)
        let rightUI = UIColor(rhs)
        return leftUI.resolvedColor(with: lightTraits) == rightUI.resolvedColor(with: lightTraits)
            && leftUI.resolvedColor(with: darkTraits) == rightUI.resolvedColor(with: darkTraits)
    }

    private static func componentsMatch(_ lhs: [VideoDescriptionComponent], _ rhs: [VideoDescriptionComponent],
                                        checkRevision: Bool) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for index in lhs.indices {
            if lhs[index].id != rhs[index].id { return false }
            if checkRevision && lhs[index].revision != rhs[index].revision { return false }
        }
        return true
    }

    private struct RelatedRowChanges {
        var reload: Bool
        var inserted: [IndexPath] = []
        var updated: [IndexPath] = []

        init(previous: [VideoSummary], next: [VideoSummary], reload: Bool) {
            self.reload = reload || previous.count > next.count
            guard !self.reload, previous != next else { return }
            for index in previous.indices where previous[index] != next[index] {
                guard previous[index].bvid == next[index].bvid else {
                    self.reload = true
                    updated.removeAll()
                    return
                }
                updated.append(IndexPath(item: index, section: 1))
            }
            inserted = (previous.count..<next.count).map { IndexPath(item: $0, section: 1) }
        }
    }

    final class Coordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegate, UICollectionViewDataSourcePrefetching {
        var videos: [VideoSummary] = []
        var components: [VideoDescriptionComponent] = []
        var footers: [VideoDescriptionComponent] = []
        var theme: Color?
        var colorScheme: ColorScheme?
        var environment = EnvironmentValues()
        var account: AccountStore?
        var feedback: ActionFeedback?
        var typeSize: DynamicTypeSize?
        var scrollState: VideoDescriptionScrollState?
        var initialized = false
        var selected = true
        var onSelect: ((VideoSummary) -> Void)?
        var onOpenOwner: ((VideoOwner) -> Void)?
        var manualPageRequest = 0
        var onReachEnd: (@MainActor (Bool) async -> Void)?
        private var pagination: Task<Void, Never>?
        let collapse = PausedVideoCollapseScroll.Observer()
        private var prefetches: [String: (id: UUID, task: Task<Void, Never>)] = [:]
        var preparations: [ObjectIdentifier: Task<Void, Never>] = [:]

        func numberOfSections(in collectionView: UICollectionView) -> Int { 3 }
        func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
            section == 0 ? components.count : section == 1 ? videos.count : footers.count
        }
        func collectionView(_ view: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
            if path.section == 2 {
                let cell = view.dequeueReusableCell(withReuseIdentifier: "header", for: path)
                configure(cell, component: footers[path.item])
                return cell
            }
            if path.section == 0 {
                let cell = view.dequeueReusableCell(withReuseIdentifier: components[path.item].introduction == nil ? "header" : "introduction", for: path)
                configure(cell, at: path.item)
                return cell
            }
            let video = videos[path.item]
            let cell = view.dequeueReusableCell(withReuseIdentifier: "video", for: path) as! RelatedVideoCollectionCell
            cell.configure(video: video, typeSize: environment.dynamicTypeSize, scale: environment.displayScale,
                           pipeline: environment.imagePipeline)
            return cell
        }

        func collectionView(_ view: UICollectionView, shouldSelectItemAt path: IndexPath) -> Bool {
            path.section == 1 && videos.indices.contains(path.item)
        }

        func collectionView(_ view: UICollectionView, shouldHighlightItemAt path: IndexPath) -> Bool {
            path.section == 1 && videos.indices.contains(path.item)
        }

        func collectionView(_ view: UICollectionView, didSelectItemAt path: IndexPath) {
            guard path.section == 1, videos.indices.contains(path.item) else { return }
            view.deselectItem(at: path, animated: false)
            onSelect?(videos[path.item])
        }

        func collectionView(_ view: UICollectionView, contextMenuConfigurationForItemsAt paths: [IndexPath],
                            point: CGPoint) -> UIContextMenuConfiguration? {
            guard let path = paths.first, path.section == 1, videos.indices.contains(path.item) else { return nil }
            let video = videos[path.item]
            let needsElevatedPreview = environment.colorScheme == .dark
            let horizontalInset = max(0, 16 - NativeRelatedVideoCard.contentPadding)
            let cellSize = view.cellForItem(at: path)?.bounds.size ?? CGSize(width: max(1, view.bounds.width - 2 * horizontalInset),
                                                                             height: NativeRelatedVideoCard.cardHeight(typeSize: environment.dynamicTypeSize))
            let typeSize = environment.dynamicTypeSize
            let scale = environment.displayScale
            let pipeline = environment.imagePipeline
            let previewProvider: UIContextMenuContentPreviewProvider? = needsElevatedPreview ? {
                let controller = UIViewController()
                let card = NativeRelatedVideoCard.CardView(frame: CGRect(origin: .zero, size: cellSize), pipeline: pipeline)
                card.traitOverrides.userInterfaceLevel = .elevated
                card.configure(video, typeSize: typeSize, scale: scale)
                card.frame = CGRect(origin: .zero, size: cellSize)
                card.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                controller.view = card
                controller.preferredContentSize = cellSize
                return controller
            } : nil
            return UIContextMenuConfiguration(identifier: nil, previewProvider: previewProvider) { [weak self] _ in
                var actions: [UIAction] = []
                if !video.bvid.isEmpty {
                    actions.append(UIAction(title: String(localized: "复制 \(video.bvid)"), image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                        UIPasteboard.general.string = video.bvid
                        self?.feedback?.show(String(localized: "已复制"))
                    })
                }
                actions.append(UIAction(title: String(localized: "稍后再看"), image: UIImage(systemName: AppSymbol.watchLater)) { [weak self] _ in
                    guard let self, let account = self.account, let feedback = self.feedback else { return }
                    WatchLaterAction.add(aid: video.aid, bvid: video.bvid, services: self.environment.applicationServices,
                                         account: account, feedback: feedback)
                })
                if video.owner.mid > 0, let onOpenOwner = self?.onOpenOwner {
                    actions.append(UIAction(title: String(localized: "访问：\(video.owner.name)"), image: UIImage(systemName: "person.crop.circle")) { _ in
                        onOpenOwner(video.owner)
                    })
                }
                return UIMenu(children: actions)
            }
        }
        func configure(_ cell: UICollectionViewCell, at index: Int) {
            configure(cell, component: components[index])
        }
        func configure(_ cell: UICollectionViewCell, component: VideoDescriptionComponent) {
            cell.accessibilityIdentifier = "description.\(component.id)"
            cell.clipsToBounds = true
            if let native = cell as? IntroductionCollectionCell, let introduction = component.introduction {
                native.configure(introduction, typeSize: environment.dynamicTypeSize,
                                 accentColor: UIColor(environment.appThemeColor),
                                 bottomSpacing: component.bottomSpacing,
                                 fallbackOpenLink: { [weak self] url in
                                     if let seconds = CommentTimeLinks.seconds(from: url) {
                                         self?.environment.commentTimeJump?(seconds)
                                     } else {
                                         self?.environment.openURL(url)
                                     }
                                 })
                return
            }
            cell.contentConfiguration = UIHostingConfiguration {
                component.content
                    .environment(\.self, environment)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .transaction { $0.animation = nil }
            }.margins(.all, 0).minSize(height: 0)
        }
        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            scrollState?.offset = collapse.logicalOffset(for: scrollView)
        }
        func cancelPagination() {
            pagination?.cancel()
            pagination = nil
        }

        func requestNextPage(manually: Bool = false) {
            guard pagination == nil, let onReachEnd else { return }
            pagination = Task { [weak self] in
                guard !Task.isCancelled else { return }
                await onReachEnd(manually)
                if !Task.isCancelled { self?.pagination = nil }
            }
        }

        func cancelPrefetch(for bvid: String) {
            prefetches.removeValue(forKey: bvid)?.task.cancel()
        }

        func cancelPrefetches() {
            prefetches.values.forEach { $0.task.cancel() }
            prefetches.removeAll()
        }

        func collectionView(_ view: UICollectionView, prefetchItemsAt paths: [IndexPath]) {
            guard selected else { return }
            let videoPaths = paths.filter { $0.section == 1 && videos.indices.contains($0.item) }
            if videoPaths.contains(where: { $0.item >= videos.count - 3 }) { requestNextPage() }
            for path in videoPaths {
                let video = videos[path.item]
                let bvid = video.bvid
                guard prefetches[bvid] == nil,
                      let task = BiliImageLoader.prefetch(video.secureCoverURL,
                          pointSize: NativeRelatedVideoCard.coverSize, scale: environment.displayScale,
                          pipeline: environment.imagePipeline) else { continue }
                let id = UUID()
                prefetches[bvid] = (id, task)
                Task { [weak self] in
                    await task.value
                    if self?.prefetches[bvid]?.id == id { self?.prefetches[bvid] = nil }
                }
            }
        }
        func collectionView(_ view: UICollectionView, cancelPrefetchingForItemsAt paths: [IndexPath]) {
            for path in paths where path.section == 1 && path.item < videos.count {
                prefetches.removeValue(forKey: videos[path.item].bvid)?.task.cancel()
            }
        }
        func collectionView(_ view: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt path: IndexPath) {
            guard path.section == 1, videos.indices.contains(path.item) else { return }
            cell.accessibilityIdentifier = "related.\(videos[path.item].bvid)"
            prepare(videoAt: path, cell: cell)
        }

        func prepare(videoAt path: IndexPath, cell: UICollectionViewCell) {
            guard selected, videos.indices.contains(path.item) else { return }
            if path.item >= videos.count - 3 { requestNextPage() }
            let video = videos[path.item]
            let key = ObjectIdentifier(cell)
            preparations.removeValue(forKey: key)?.cancel()
            let preparation = environment.videoPreparation
            preparations[key] = Task {
                await preparation.prefetchWhenSettled(bvid: video.bvid, cid: video.cid)
            }
        }
        func collectionView(_ view: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt path: IndexPath) {
            preparations.removeValue(forKey: ObjectIdentifier(cell))?.cancel()
        }
    }
}

struct NativeRelatedVideoCard: UIViewRepresentable {
    let video: VideoSummary
    var isMenuPreview = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.displayScale) private var scale
    @Environment(\.imagePipeline) private var pipeline
    func makeUIView(context: Context) -> CardView {
        let card = CardView(frame: .zero, pipeline: pipeline)
        if isMenuPreview { card.traitOverrides.userInterfaceLevel = .elevated }
        return card
    }
    func updateUIView(_ view: CardView, context: Context) { view.configure(video, typeSize: typeSize, scale: scale) }

    /// 卡面外的半间距与卡面内的内边距，使按下高亮和上下文菜单抬起时四周都有均匀留白，同时封面左缘仍对齐 16pt 基准线。
    static let verticalInset: CGFloat = VideoListCardLayout.cardVerticalSpacing
    static let contentPadding: CGFloat = VideoListCardLayout.contentPadding
    static let coverSize = CGSize(width: 160, height: 90)
    static let coverTextSpacing: CGFloat = 10
    private static let minimumOwnerY: CGFloat = 54
    static let secondaryTextColor = UIColor.secondaryLabel
    static let tertiaryTextColor = UIColor.tertiaryLabel

    static func cardHeight(typeSize: DynamicTypeSize) -> CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
        let titleFont = AppFont.uiFont(ofSize: AppFont.preferred(.subheadline, traits: traits).pointSize, weight: .medium)
        let titleHeight = ceil(titleLineHeight(for: titleFont) * 2)
        let ownerFont = AppFont.preferred(.caption1, traits: traits)
        let ownerHeight = ceil(max(ownerFont.lineHeight, CJKTextMetrics.metrics(for: ownerFont).lineHeight))
        let metadataHeight = ownerHeight
        let innerHeight = max(coverSize.height, max(minimumOwnerY, titleHeight + 4) + max(18, ownerHeight) + 1 + max(17, metadataHeight))
        return innerHeight + 2 * contentPadding
    }

    /// 15pt 苹方两行标题需要 42pt；之前按 SF Pro 的 `lineHeight` 只留了 36pt。
    private static func titleLineHeight(for font: UIFont) -> CGFloat {
        max(font.lineHeight, CJKTextMetrics.metrics(for: font).lineHeight)
    }

    final class CardView: UIView {
        private let cover: NativeHomeVideoCard.CardImageView
        private let title = UILabel()
        private let owner = UILabel()
        private let playIcon = UIImageView()
        private let playCountLabel = UILabel()
        private let clockIcon = UIImageView()
        private let durationLabel = UILabel()
        private var playCountWidth: CGFloat = 0
        private var durationWidth: CGFloat = 0
        private var video: VideoSummary?
        private var typeSize: DynamicTypeSize?
        private var scale: CGFloat = 0
        override convenience init(frame: CGRect) {
            self.init(frame: frame, pipeline: .live)
        }

        init(frame: CGRect, pipeline: BiliImagePipeline) {
            cover = NativeHomeVideoCard.CardImageView(pipeline: pipeline)
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isOpaque = true
            // 长按时系统会单独抬起卡面，标题与封面共用卡片自身的底色。
            backgroundColor = .systemBackground
            layer.cornerRadius = VideoListCardLayout.cardCornerRadius
            layer.cornerCurve = .continuous
            clipsToBounds = true
            for view in [cover, title, owner, playIcon, playCountLabel, clockIcon, durationLabel] { addSubview(view) }
            // 与横向视频列表卡片封面同一圆角规格，与外层卡片圆角同心。
            cover.layer.cornerRadius = VideoListCardLayout.imageCornerRadius
            cover.layer.cornerCurve = .continuous
            title.numberOfLines = 2
            title.textColor = .label
            owner.textColor = NativeRelatedVideoCard.secondaryTextColor
            playCountLabel.textColor = NativeRelatedVideoCard.tertiaryTextColor
            durationLabel.textColor = NativeRelatedVideoCard.tertiaryTextColor
            playIcon.tintColor = NativeRelatedVideoCard.tertiaryTextColor
            clockIcon.tintColor = NativeRelatedVideoCard.tertiaryTextColor
            playIcon.contentMode = .scaleAspectFit
            clockIcon.contentMode = .scaleAspectFit
            isAccessibilityElement = true
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        func configure(_ video: VideoSummary, typeSize: DynamicTypeSize, scale: CGFloat) {
            guard self.video != video || self.typeSize != typeSize || self.scale != scale else { return }
            if self.typeSize != typeSize {
                let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
                let font = AppFont.preferred(.subheadline, traits: traits)
                let metaFont = AppFont.preferred(.caption1, traits: traits)
                title.font = AppFont.uiFont(ofSize: font.pointSize, weight: .medium)
                owner.font = metaFont
                playCountLabel.font = metaFont
                durationLabel.font = metaFont
                playIcon.image = Self.cachedSymbol("play.rectangle", font: metaFont)
                clockIcon.image = Self.cachedSymbol(AppSymbol.duration, font: metaFont)
            }
            self.video = video; self.typeSize = typeSize; self.scale = scale
            // 两行标题按真实 CJK 行盒排版，和 `cardHeight` 的预留一致，汉字不会被裁切。
            let titleFont = title.font ?? AppFont.uiFont(ofSize: 15, weight: .medium)
            let paragraph = NSMutableParagraphStyle()
            let lineHeight = NativeRelatedVideoCard.titleLineHeight(for: titleFont)
            paragraph.minimumLineHeight = lineHeight
            paragraph.maximumLineHeight = lineHeight
            paragraph.lineBreakMode = .byTruncatingTail
            title.attributedText = NSAttributedString(string: video.title, attributes: [
                .font: titleFont,
                .foregroundColor: UIColor.label,
                .paragraphStyle: paragraph
            ])
            owner.text = video.owner.name
            let viewText = video.stat.view.biliCountText
            let durationText = video.formattedDuration
            playCountLabel.text = viewText
            durationLabel.text = durationText
            playCountWidth = ceil(playCountLabel.intrinsicContentSize.width)
            durationWidth = ceil(durationLabel.intrinsicContentSize.width)
            cover.load(video.secureCoverURL, size: NativeRelatedVideoCard.coverSize, scale: scale)
            accessibilityLabel = String(localized: "\(video.title)，\(video.owner.name)，\(viewText)次播放，\(durationText)")
            setNeedsLayout()
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            let pad = NativeRelatedVideoCard.contentPadding
            cover.frame = CGRect(x: pad, y: pad, width: NativeRelatedVideoCard.coverSize.width, height: NativeRelatedVideoCard.coverSize.height)
            let x = cover.frame.maxX + NativeRelatedVideoCard.coverTextSpacing
            let width = max(0, bounds.width - pad - x)
            let titleLineHeight = NativeRelatedVideoCard.titleLineHeight(for: title.font)
            title.frame = CGRect(x: x, y: pad, width: width, height: ceil(titleLineHeight * 2))
            let ownerLineHeight = max(owner.font.lineHeight, CJKTextMetrics.metrics(for: owner.font).lineHeight)
            owner.frame = CGRect(x: x, y: max(pad + NativeRelatedVideoCard.minimumOwnerY, title.frame.maxY + 4), width: width,
                                 height: max(18, ceil(ownerLineHeight)))
            let metaY = owner.frame.maxY + 1
            let metaFont = playCountLabel.font ?? AppFont.preferred(.caption1)
            let metaMetrics = CJKTextMetrics.metrics(for: metaFont)
            let usesCJKBox = metaMetrics.lineHeight >= metaFont.lineHeight
            let metaLineHeight = usesCJKBox ? metaMetrics.lineHeight : metaFont.lineHeight
            let metaAscent = usesCJKBox ? metaMetrics.ascent : metaFont.ascender
            let metaHeight = max(17, ceil(metaLineHeight))
            // SF Symbol 的图片自带透明留白、宽高比与基线偏移，直接按 `image.size` 放置。
            // 塞进 `pointSize × pointSize` 方框会把 `play.rectangle` 压扁。
            let baseline = metaY + (metaHeight - metaLineHeight) / 2 + metaAscent
            let opticalCenter = baseline - metaMetrics.opticalCenter
            if let playImage = playIcon.image {
                let playSize = playImage.size
                let playY = playImage.baselineOffsetFromBottom.map { baseline - (playSize.height - $0) }
                    ?? (opticalCenter - playSize.height / 2)
                playIcon.frame = CGRect(x: x, y: playY, width: playSize.width, height: playSize.height)
            }
            let playX = playIcon.frame.maxX + 3
            let trailingLimit = bounds.width - pad
            playCountLabel.frame = CGRect(x: playX, y: metaY, width: min(playCountWidth, max(0, trailingLimit - playX)), height: metaHeight)
            let clockX = playCountLabel.frame.maxX + 10
            if let clockImage = clockIcon.image {
                let clockSize = clockImage.size
                let clockY = clockImage.baselineOffsetFromBottom.map { baseline - (clockSize.height - $0) }
                    ?? (opticalCenter - clockSize.height / 2)
                clockIcon.frame = CGRect(x: clockX, y: clockY, width: clockSize.width, height: clockSize.height)
            }
            let durX = clockIcon.frame.maxX + 3
            durationLabel.frame = CGRect(x: durX, y: metaY, width: min(durationWidth, max(0, trailingLimit - durX)), height: metaHeight)
        }

        private static var symbolCache: [String: UIImage] = [:]
        private static func cachedSymbol(_ name: String, font: UIFont) -> UIImage? {
            let key = "\(name)|\(font.fontName)|\(font.pointSize)"
            if let cached = symbolCache[key] { return cached }
            guard let image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(font: font))?
                .withRenderingMode(.alwaysTemplate) else { return nil }
            symbolCache[key] = image
            return image
        }
    }
}

/// 纯原生相关视频复用单元：直接承载 CardView 与按下高亮，彻底省去
/// UIHostingController / GeometryReader / UIViewRepresentable 双重桥接开销。
final class RelatedVideoCollectionCell: UICollectionViewCell {
    private var cardView: NativeRelatedVideoCard.CardView?
    private weak var imageCache: BiliImageCache?
    private let highlightView: UIView = {
        let view = UIView()
        view.backgroundColor = .tertiarySystemFill
        view.layer.cornerRadius = VideoListCardLayout.cardCornerRadius
        view.layer.cornerCurve = .continuous
        view.isUserInteractionEnabled = false
        view.isHidden = true
        return view
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        contentView.addSubview(highlightView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func prepareForReuse() {
        super.prepareForReuse()
        alpha = 1
    }

    override var isHighlighted: Bool {
        didSet { highlightView.isHidden = !isHighlighted }
    }

    func configure(video: VideoSummary, typeSize: DynamicTypeSize, scale: CGFloat, pipeline: BiliImagePipeline) {
        if cardView == nil || imageCache !== pipeline.cache {
            cardView?.removeFromSuperview()
            let card = NativeRelatedVideoCard.CardView(frame: contentView.bounds, pipeline: pipeline)
            contentView.insertSubview(card, belowSubview: highlightView)
            cardView = card
            imageCache = pipeline.cache
        }
        cardView?.configure(video, typeSize: typeSize, scale: scale)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        cardView?.frame = contentView.bounds
        highlightView.frame = contentView.bounds
    }

    override func preferredLayoutAttributesFitting(_ attributes: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
        attributes
    }
}

/// The introduction bypasses UIHostingConfiguration entirely. Its title has a
/// stable native layout; only the cell height and following rows interpolate.
final class IntroductionCollectionCell: UICollectionViewCell {
    let introductionView = NativeVideoIntroductionCard.IntroductionView()
    private var bottomSpacing: CGFloat = 14
    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addSubview(introductionView)
        clipsToBounds = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func configure(_ card: VideoIntroductionCard, typeSize: DynamicTypeSize,
                   accentColor: UIColor = AppTheme.current.uiAccentColor,
                   bottomSpacing: CGFloat,
                   fallbackOpenLink: ((URL) -> Void)? = nil) {
        let spacingChanged = self.bottomSpacing != bottomSpacing
        self.bottomSpacing = bottomSpacing
        let contentChanged = introductionView.configure(title: card.title,
            metadata: card.metadata,
            bvid: card.bvid,
            description: card.desc, expanded: card.isExpanded, typeSize: typeSize,
            accentColor: accentColor)
        introductionView.onCopyBvid = card.onCopyBvid
        introductionView.onOpenLink = card.onOpenLink ?? fallbackOpenLink
        introductionView.onToggle = { [weak self] in
            card.isExpanded.toggle()
            guard let self else { return }
            self.configure(card, typeSize: typeSize, accentColor: accentColor, bottomSpacing: bottomSpacing)
            guard let list = self.superview as? UICollectionView else { return }
            let update = {
                list.performBatchUpdates { list.collectionViewLayout.invalidateLayout() }
            }
            if UIAccessibility.isReduceMotionEnabled { UIView.performWithoutAnimation(update) }
            else { update() }
        }
        if contentChanged || spacingChanged { setNeedsLayout() }
    }
    var measuredHeight: CGFloat { introductionView.height(for: max(1, bounds.width - 32)) + bottomSpacing }
    override func preferredLayoutAttributesFitting(_ layoutAttributes: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
        let attributes = layoutAttributes.copy() as! UICollectionViewLayoutAttributes
        attributes.size.height = introductionView.height(for: max(1, attributes.size.width - 32)) + bottomSpacing
        return attributes
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        introductionView.frame = CGRect(x: 16, y: 0, width: max(1, bounds.width - 32), height: max(0, bounds.height - bottomSpacing))
        introductionView.layoutIfNeeded()
    }
}

/// UICollectionView animates the cell's bounds to reveal more content. The
/// hosting surface must already have its final bounds: animating its backing
/// surface too shifts SwiftUI's rendered text even when layout coordinates stay
/// unchanged. Only the outer cell interpolates; its clipping reveals the body.
final class DescriptionComponentCell: UICollectionViewCell {
    override func layoutSubviews() {
        UIView.performWithoutAnimation {
            super.layoutSubviews()
            @MainActor func settle(_ surface: UIView) {
                for key in ["position", "bounds", "bounds.size"] { surface.layer.removeAnimation(forKey: key) }
                surface.subviews.forEach(settle)
            }
            subviews.forEach(settle)
        }
    }
}

/// Observes list data without publishing per-frame scroll offsets.
struct VideoDescriptionContent: View {
    let store: NowPlayingStore
    let viewModel: VideoDetailViewModel?
    let scrollState: VideoDescriptionScrollState
    let components: [VideoDescriptionComponent]
    var showsRelated = true
    var onOpenOwner: ((VideoOwner) -> Void)? = nil
    let consume: (CGFloat) -> CGFloat
    let canConsume: (CGFloat) -> Bool
    @State private var manualPageRequest = 0
    @Environment(\.videoFiltering) private var filtering
    @Environment(\.hidesPortraitVideos) private var hidesPortraitVideos

    var body: some View {
        let all = viewModel?.related ?? []
        let filtered = viewModel?.filteredRelated(hidesPortraitVideos: hidesPortraitVideos, filtering: filtering)
        let videos = filtered?.videos ?? []
        let relatedError = viewModel?.relatedErrorMessage
        let loading = viewModel?.isLoadingRelated == true || filtered?.hasPendingMetadata == true
        let manualContinuation = viewModel?.needsManualRelatedContinuation == true
        let loadsEmptyPage = showsRelated && videos.isEmpty && !loading && !manualContinuation
            && relatedError == nil && viewModel?.canLoadMoreRelated == true
        let isAwaitingRelated = viewModel?.isWaitingForFirstRelated == true || loading || loadsEmptyPage
        let showsStatus = showsRelated && (relatedError != nil || manualContinuation || (videos.isEmpty && !isAwaitingRelated))
        // 相关视频不加分区标题，直接接在操作栏（或合集、分P 入口）下面，间距由上方组件自带。
        let status = (showsStatus ? [VideoDescriptionComponent("status", revision: [all.isEmpty, relatedError, manualContinuation]) {
            if let relatedError {
                InlineLoadFailure(title: all.isEmpty ? "相关视频加载失败" : "无法加载更多相关视频",
                                  message: relatedError, retryIdentifier: "related.retry") {
                    manualPageRequest += 1
                }
            } else if manualContinuation {
                Button("加载更多") { manualPageRequest += 1 }
                    .secondaryActionGlassStyle()
                    .padding()
            } else {
                Text(all.isEmpty ? "暂时没有相关视频" : "相关视频已被内容过滤设置隐藏")
                    .font(.app(.subheadline)).foregroundStyle(.secondary).padding(16)
            }
        }] : [])
        let rows = components + (videos.isEmpty ? status : [])
        VideoDescriptionCollection(videos: videos, components: rows, footers: videos.isEmpty ? [] : status,
                                   scrollState: scrollState, onSelect: store.openRelated,
                                   onOpenOwner: onOpenOwner,
                                   loadsEmptyPage: loadsEmptyPage, manualPageRequest: manualPageRequest,
                                   onReachEnd: { [weak viewModel] manual in
                                       if manual { await viewModel?.retryRelated(hasVisibleRows: hasVisibleRows) }
                                       else { await viewModel?.loadMoreRelated(hasVisibleRows: hasVisibleRows) }
                                   },
                                   consume: consume, canConsume: canConsume)
            // 列表延伸到顶部栏下方；固定顶部预留与可见裁切窗口由页面滚动协调器同步。
            .ignoresSafeArea(.container, edges: .top)
            .commentLinkHost(fallback: .externalSafari)
            .resolvePortraitVideos(all)
            .environment(\.videoPreparation, store.preparationCache)
    }

    private func hasVisibleRows(_ videos: [VideoSummary]) async -> Bool {
        guard !videos.isEmpty else { return false }
        func visible() -> Bool {
            videos.contains { $0.canDisplayVideo(hidingPortrait: hidesPortraitVideos, filtering: filtering) }
        }
        if visible() { return true }
        let requests = videos.compactMap {
            $0.metadataRequest(hidingPortrait: hidesPortraitVideos, minimumSeconds: filtering.duration.minimumSeconds,
                               filtering: filtering)
        }
        guard !requests.isEmpty else { return false }
        await filtering.metadata.resolveRequests(requests)
        return visible()
    }
}
