import NeoBiliDomain
import SwiftUI
import UIKit

/// 推荐列表由 UICollectionView 承载，每张卡独占原生 cell 和 SwiftUI 宿主，
/// 隔离系统 zoom 对来源宿主的变换。普通卡双列排列，大卡和分隔条跨两列。
struct HomeFeedCollection: UIViewRepresentable {
    let rows: [HomeFeedRow]
    let viewModel: HomeViewModel
    let hidesPortraitVideos: Bool
    let isRefreshing: Bool
    /// 刷新淡出期间列表不接收触摸。
    let isInteractionEnabled: Bool
    var exposureEnabled: Bool = false
    var inlinePlaybackEnabled: Bool = false
    let refreshDistance: Double
    let controller: HomeFeedScrollController
    let onRefresh: () -> Void
    let onOpenLastSeen: () -> Void
    /// 列表忽略安全区铺满全屏，状态栏（+ 固定标题栏）和标签栏的高度由外层量好传入。
    var safeInsets = EdgeInsets()
    /// 切换标签时卡片的淡入进度。只作用在格子内容上，列表本身保持不透明。
    var contentOpacity: Double = 1
    /// 移除卡片（不感兴趣、点踩、拉黑）时，后面的卡片挪过来补位的动画时长；nil 表示不做动画
    /// （卡片动画关闭或系统开启了「减弱动态效果」）。
    var removalAnimationDuration: Double? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UICollectionView {
        let coordinator = context.coordinator
        let configuration = UICollectionViewCompositionalLayoutConfiguration()
        configuration.interSectionSpacing = HomeCardLayout.rowSpacing
        let layout = HomeFeedLayout(sectionProvider: { [weak coordinator] index, environment in
            coordinator?.layoutSection(at: index, environment: environment)
        }, configuration: configuration)

        let view = HomeFeedCollectionView(frame: .zero, collectionViewLayout: layout)
        view.backgroundColor = .clear
        // 对应 PiliPlus 的 AlwaysScrollableScrollPhysics：即使卡片不足一屏，也允许向下拉动刷新。
        view.alwaysBounceVertical = true
        view.showsHorizontalScrollIndicator = false
        // 内容和滚动条边距统一使用外层量出的 safeInsets，关闭 UIKit 的安全区叠加。
        view.contentInsetAdjustmentBehavior = .never
        view.automaticallyAdjustsScrollIndicatorInsets = false
        applyInsets(to: view)
        // 顶部沿用系统默认的 scroll edge effect，与历史、收藏等原生列表一致；底部不加。
        view.topEdgeEffect.isHidden = false
        view.bottomEdgeEffect.isHidden = true
        view.delegate = coordinator
        view.prefetchDataSource = coordinator
        coordinator.attach(view)
        view.onWindowChanged = { [weak coordinator] in coordinator?.updateExposure() }
        controller.collectionView = view
        return view
    }

    func updateUIView(_ view: UICollectionView, context: Context) {
        let coordinator = context.coordinator
        coordinator.viewModel = viewModel
        coordinator.hidesPortraitVideos = hidesPortraitVideos
        coordinator.onRefresh = onRefresh
        coordinator.onOpenLastSeen = onOpenLastSeen
        let opacity = CGFloat(contentOpacity)
        let opacityChanged = coordinator.contentOpacity != opacity
        if opacityChanged {
            coordinator.contentOpacity = opacity
            context.animate { coordinator.applyContentOpacityToVisibleCells() }
        }
        let exposureStateChanged = coordinator.exposureEnabled != exposureEnabled
            || coordinator.inlinePlaybackEnabled != inlinePlaybackEnabled
            || opacityChanged
        coordinator.exposureEnabled = exposureEnabled
        coordinator.inlinePlaybackEnabled = inlinePlaybackEnabled
        coordinator.removalAnimationDuration = removalAnimationDuration
        applyInsets(to: view)
        coordinator.state.setRefreshing(isRefreshing)
        coordinator.pull.threshold = CGFloat(HomeRefreshSettings.clamped(refreshDistance))
        coordinator.pull.enabled = !isRefreshing
        coordinator.pull.onRefresh = { [weak coordinator] in coordinator?.onRefresh() }
        // 淡出期间只屏蔽触摸，不关闭滚动：下拉松手时列表还在回弹，这时关掉滚动会打断
        // 回弹、改由 UIKit 用另一套动画把位置拉回去，途中更新的图层（例如封面图）会被
        // 带进那段动画，出现一缩一放。
        if view.isUserInteractionEnabled != isInteractionEnabled { view.isUserInteractionEnabled = isInteractionEnabled }
        controller.collectionView = view
        coordinator.update(environment: context.environment, hidesPortraitVideos: hidesPortraitVideos)
        let rowsChanged = coordinator.apply(rows)
        if rowsChanged || exposureStateChanged {
            coordinator.restoreDisplacedVisibleCellsIfIdle()
            coordinator.scheduleExposureUpdate()
        }
    }

    private func applyInsets(to view: UICollectionView) {
        let inset = UIEdgeInsets(top: safeInsets.top + HomeCardLayout.verticalInset, left: 0,
                                 bottom: safeInsets.bottom + HomeCardLayout.verticalInset, right: 0)
        guard view.contentInset != inset else { return }
        // 安全区量出来之前列表可能已按旧边距停在顶部；边距变了要把它一并移到新的顶部，
        // 否则第一排卡片会被状态栏或标题栏挡住。
        let wasAtTop = view.contentOffset.y <= -view.adjustedContentInset.top + 1
        view.contentInset = inset
        view.verticalScrollIndicatorInsets = UIEdgeInsets(top: safeInsets.top, left: 0, bottom: safeInsets.bottom, right: 0)
        if wasAtTop {
            view.setContentOffset(CGPoint(x: view.contentOffset.x, y: -view.adjustedContentInset.top), animated: false)
        }
    }

    static func dismantleUIView(_ view: UICollectionView, coordinator: Coordinator) {
        coordinator.pull.detach()
        coordinator.cancelImagePrefetches()
        coordinator.exposureEnabled = false
        coordinator.inlinePlaybackEnabled = false
        coordinator.updateExposure()
        #if PERFORMANCE_DEMO
        coordinator.scrollProbe.stop()
        #endif
    }

    enum Section: Hashable {
        /// 连续的普通卡共用一节；全宽大卡单独成节。首张卡提供稳定标识。
        case cards(String)
        /// 「上次看到这里」独立成节，高度由 HomeCardLayout 按文字与字号计算。
        case marker
    }

    /// 格子里的 SwiftUI 内容和列表所在的视图树不相连，App 级的依赖要显式带过去。
    fileprivate struct CellEnvironment {
        var nowPlaying: NowPlayingStore?
        var account: AccountStore?
        var feedback: ActionFeedback?
        var namespace: Namespace.ID?
        var zoomSources: VideoZoomSourceRegistry?
        var animationSource: VideoCardAnimationSource?
        var dynamicTypeSize: DynamicTypeSize = .large
        var services: ApplicationServices = .live
        var imagePipeline: BiliImagePipeline = .live
        var hidesPortraitVideos = false
        var themeID: String = AppTheme.defaultID

        /// 格子的环境快照；账号、外观、过滤或依赖变化时重新配置已显示格子。
        struct Signature: Equatable {
            var nowPlaying: ObjectIdentifier?
            var account: ObjectIdentifier?
            var feedback: ObjectIdentifier?
            var namespace: Namespace.ID?
            var zoomSources: ObjectIdentifier?
            var animationSource: VideoCardAnimationSource?
            var dynamicTypeSize: DynamicTypeSize
            var hidesPortraitVideos: Bool
            var themeID: String
        }

        var signature: Signature {
            Signature(nowPlaying: nowPlaying.map(ObjectIdentifier.init),
                      account: account.map(ObjectIdentifier.init),
                      feedback: feedback.map(ObjectIdentifier.init),
                      namespace: namespace,
                      zoomSources: zoomSources.map(ObjectIdentifier.init),
                      animationSource: animationSource,
                      dynamicTypeSize: dynamicTypeSize,
                      hidesPortraitVideos: hidesPortraitVideos,
                      themeID: themeID)
        }
    }

    @MainActor
    final class Coordinator: NSObject, UICollectionViewDelegate, UICollectionViewDataSourcePrefetching {
        var viewModel: HomeViewModel?
        var hidesPortraitVideos = false
        var onRefresh: () -> Void = {}
        var onOpenLastSeen: () -> Void = {}
        var contentOpacity: CGFloat = 1
        var exposureEnabled = false
        var inlinePlaybackEnabled = false {
            didSet {
                // A pending dwell can expire before the next visibility sample.
                if oldValue && !inlinePlaybackEnabled { preview.stop() }
            }
        }
        let preview = HomeInlinePreview()
        private let exposure = RecommendationExposureTracker()
        let state = HomeFeedCellState()
        let pull = ShortPullRefresh.ObserverView()
        #if PERFORMANCE_DEMO
        let scrollProbe = FeedScrollProbe()
        #endif

        private weak var collectionView: UICollectionView?
        private var dataSource: UICollectionViewDiffableDataSource<Section, String>?
        private var itemsByID: [String: HomeFeedItem] = [:]
        // Retain the value-semantic input so unrelated page updates can skip
        // flattening, deduplication, dictionary construction and snapshot reads.
        private var appliedRows: [HomeFeedRow]?
        private var inputIsPacked = false
        private var latestIDs: [String] = []
        private var earlierIDs: [String] = []
        private var hasMarker = false
        /// Layout callbacks must not materialize a diffable snapshot per section.
        private var largeSections: Set<Section> = []
        private var paginationTriggerIDs: Set<String> = []
        private var environment = CellEnvironment()
        private var needsReconfigureAll = false
        /// 推荐页的入场时钟。格子不直接观察它（见 `TimedFeedEntrance`），由这里监听后
        /// 把起点推给格子。
        private weak var clock: VideoEntranceClock?
        private final class ConfiguredEntrance {
            let id: String
            let start: TimeInterval?
            init(id: String, start: TimeInterval?) { self.id = id; self.start = start }
        }
        private let configuredEntrances = NSMapTable<UICollectionViewCell, ConfiguredEntrance>.weakToStrongObjects()
        private let imagePrefetcher = HomeFeedImagePrefetcher()
        /// App 的文字档位，决定标题预排版用的字号。
        var removalAnimationDuration: Double?
        /// 滚动回调里的曝光与内联预览采样按固定间隔合并；滚动停止时再补一次最终位置。
        private var lastObservationSample: CFTimeInterval = 0
        private var pendingObservationSample: Task<Void, Never>?
        private static let observationInterval: CFTimeInterval = 0.1

        func attach(_ view: UICollectionView) {
            collectionView = view
            #if PERFORMANCE_DEMO
            scrollProbe.attach(view)
            #endif
            let persistentRegistration = UICollectionView.CellRegistration<PersistentFeedHostingCell, String> { [weak self] cell, _, id in
                self?.configure(cell, id: id)
            }
            #if PERFORMANCE_DEMO
            let usesConfiguration = ProcessInfo.processInfo.arguments.contains("--configuration-feed-hosts")
            let registration = UICollectionView.CellRegistration<UICollectionViewCell, String> { [weak self] cell, _, id in
                self?.configure(cell, id: id)
            }
            #endif
            dataSource = UICollectionViewDiffableDataSource(collectionView: view) { view, indexPath, id in
                #if PERFORMANCE_DEMO
                if usesConfiguration {
                    return view.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: id)
                }
                #endif
                return view.dequeueConfiguredReusableCell(using: persistentRegistration, for: indexPath, item: id)
            }
            view.addSubview(pull)
            view.accessibilityCustomActions = [
                UIAccessibilityCustomAction(name: String(localized: "刷新推荐")) { [weak self] _ in
                    self?.onRefresh()
                    return true
                }
            ]
        }

        func layoutSection(at index: Int, environment layoutEnvironment: NSCollectionLayoutEnvironment) -> NSCollectionLayoutSection {
            let sectionID = dataSource?.sectionIdentifier(for: index)
            let isMarker = sectionID == .marker
            let isLarge = sectionID.map(largeSections.contains) ?? false
            let width = layoutEnvironment.container.effectiveContentSize.width
            // 卡片行高度固定（4:3 封面加文字区），不必逐个测量。分隔条的高度也由布局直接给定
            // （见 `HomeCardLayout.lastSeenHeight`）：让格子自己量高度，会在它进出屏幕和安全区时
            // 重新测量，布局反复失效，最终被 UIKit 断言终止。
            let height: NSCollectionLayoutDimension = isMarker
                ? .absolute(HomeCardLayout.lastSeenHeight(for: width, dynamicTypeSize: environment.dynamicTypeSize))
                : .absolute(isLarge
                    ? HomeCardLayout.largeCardHeight(for: width, dynamicTypeSize: environment.dynamicTypeSize)
                    : HomeCardLayout.cardHeight(for: width, dynamicTypeSize: environment.dynamicTypeSize))
            let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: height)
            let group: NSCollectionLayoutGroup
            if isMarker || isLarge {
                group = .vertical(layoutSize: size, subitems: [NSCollectionLayoutItem(layoutSize: size)])
            } else {
                let item = NSCollectionLayoutItem(layoutSize: NSCollectionLayoutSize(
                    widthDimension: .fractionalWidth(0.5), heightDimension: .fractionalHeight(1)))
                group = .horizontal(layoutSize: size, repeatingSubitem: item, count: 2)
                group.interItemSpacing = .fixed(HomeCardLayout.columnSpacing)
            }
            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = HomeCardLayout.rowSpacing
            section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: HomeCardLayout.horizontalInset,
                                                            bottom: 0, trailing: HomeCardLayout.horizontalInset)
            return section
        }

        func update(environment values: EnvironmentValues, hidesPortraitVideos: Bool) {
            let updated = CellEnvironment(
                nowPlaying: values[NowPlayingStore.self],
                account: values[AccountStore.self],
                feedback: values[ActionFeedback.self],
                namespace: values.videoTransitionNamespace,
                zoomSources: values.videoZoomSources,
                animationSource: values.videoCardAnimationSource,
                dynamicTypeSize: values.dynamicTypeSize,
                services: values.applicationServices,
                imagePipeline: values.imagePipeline,
                hidesPortraitVideos: hidesPortraitVideos,
                themeID: AppTheme.current.id
            )
            if updated.signature != environment.signature { needsReconfigureAll = true }
            if updated.nowPlaying?.hasMedia == true || updated.nowPlaying?.hasOpenVideoLayer == true {
                preview.stop()
            }
            let sizeChanged = updated.dynamicTypeSize != environment.dynamicTypeSize
            environment = updated
            if sizeChanged {
                // 分隔条和卡片文字区的高度都随字号变化，字号变了要让布局重新取高度。
                collectionView?.collectionViewLayout.invalidateLayout()
            }
            let clock = values.videoEntranceClocks.first?.clock
            if clock !== self.clock {
                self.clock = clock
                // 换了时钟（首次出现）先对齐一次，之后跟着时钟的变化走。
                Task { @MainActor [weak self, weak clock] in self?.observeEntrance(of: clock) }
            }
        }

        @discardableResult
        func apply(_ rows: [HomeFeedRow]) -> Bool {
            guard let dataSource else { return false }
            guard appliedRows != rows || needsReconfigureAll else { return false }
            defer { appliedRows = rows }
            if !needsReconfigureAll, inputIsPacked, let previous = appliedRows,
               let additions = appendedItems(from: previous, to: rows) {
                appendPage(additions, to: dataSource)
                return true
            }
            var byID: [String: HomeFeedItem] = [:]
            var packing = HomeFeedRow.Packing()
            var duplicate = false
            var changed: [String] = []
            let titleLimit = titlePrefetchLimit
            var newTitles: [HomeFeedItem] = []
            func insert(_ item: HomeFeedItem) {
                let id = item.id
                guard byID[id] == nil else { duplicate = true; return }
                byID[id] = item
                packing.append(item)
                if let old = itemsByID[id] {
                    guard !Self.sameContent(old, item) else { return }
                    changed.append(id)
                }
                if newTitles.count < titleLimit { newTitles.append(item) }
            }
            for row in rows {
                switch row {
                case .lastSeen: insert(.lastSeen)
                case .videos(let videos): for video in videos { insert(.video(video)) }
                }
            }
            var latest: [String] = []
            var earlier: [String] = []
            var marker = false
            // Deduplication can leave another half row. Use the packed order for
            // the snapshot, refresh boundary, removal comparison and pagination.
            let packedRows = packing.rows
            inputIsPacked = !duplicate && rows == packedRows
            let packedItems = HomeFeedRow.collectionItems(packedRows)
            for row in packedItems {
                switch row {
                case .lastSeen: marker = true
                case .video: if marker { earlier.append(row.id) } else { latest.append(row.id) }
                }
            }

            let structureChanged = dataSource.snapshot().sectionIdentifiers.isEmpty || latest != latestIDs || earlier != earlierIDs || marker != hasMarker
            // 只是移除了几张卡（其余卡片、分隔条都还在，先后顺序不变）时，才用补位动画；
            // 翻页、刷新、设置变化仍然直接套用，不引入额外的动画。
            let previous = latestIDs + earlierIDs
            let current = latest + earlier
            let isRemovalOnly = RemovalFill.isRemovalOnly(previous, current) && marker == hasMarker
                && changed.isEmpty && !needsReconfigureAll
            // 没有变化时直接返回：刷新淡出、滚动开关这些状态也会触发这里。
            guard structureChanged || !changed.isEmpty || needsReconfigureAll else { return false }
            // Index paths can point at different cards after refresh/removal.
            // Their old prefetch handles must not survive the snapshot change.
            cancelImagePrefetches()

            // 只有原本就在列表里的行需要重配；新插入的行出现时自然会配置。
            let existing = needsReconfigureAll ? Set(itemsByID.keys) : []
            if !newTitles.isEmpty { prepareTitles(for: newTitles) }
            itemsByID = byID
            latestIDs = latest
            earlierIDs = earlier
            hasMarker = marker
            paginationTriggerIDs = Set(current.suffix(6))

            var snapshot = NSDiffableDataSourceSnapshot<Section, String>()
            var updatedLargeSections: Set<Section> = []
            appendSections(for: packedItems, to: &snapshot, large: &updatedLargeSections)
            let layoutKindsChanged = largeSections != updatedLargeSections
            largeSections = updatedLargeSections
            if needsReconfigureAll {
                snapshot.reconfigureItems(snapshot.itemIdentifiers.filter(existing.contains))
            } else if !changed.isEmpty {
                // 同一行里换了视频（例如「不感兴趣」换一条）只重配这一行。
                snapshot.reconfigureItems(changed)
            }
            needsReconfigureAll = false
            if isRemovalOnly, removalAnimationDuration != nil,
               let collectionView, let layout = collectionView.collectionViewLayout as? HomeFeedLayout {
                // 被移除的卡缩小淡出，后面的卡用略带回弹的曲线移到新位置。
                layout.shrinksDeletedItems = true
                RemovalFill.perform {
                    dataSource.apply(snapshot, animatingDifferences: true)
                } completion: { _ in
                    layout.shrinksDeletedItems = false
                }
            } else {
                dataSource.apply(snapshot, animatingDifferences: false)
                if layoutKindsChanged { collectionView?.collectionViewLayout.invalidateLayout() }
            }
            return true
        }

        /// The last incomplete pair may change when its partner arrives. Compare
        /// from the last finished pair, falling back if any retained card moves
        /// or changes content. Cached finished rows share their video arrays.
        private func appendedItems(from previous: [HomeFeedRow], to rows: [HomeFeedRow]) -> [HomeFeedItem]? {
            guard !previous.isEmpty, rows.count >= previous.count else { return nil }
            let boundary = previous.lastIndex {
                if case .videos(let videos) = $0 { return videos.count == 2 }
                return false
            }.map { $0 + 1 } ?? 0
            guard rows.prefix(boundary).elementsEqual(previous.prefix(boundary)) else { return nil }
            let oldTail = HomeFeedRow.collectionItems(previous[boundary...])
            let tail = HomeFeedRow.collectionItems(rows[boundary...])
            guard tail.count > oldTail.count, tail.starts(with: oldTail, by: Self.sameContent),
                  rows[boundary...].elementsEqual(HomeFeedRow.group(tail)) else { return nil }
            let additions = Array(tail.dropFirst(oldTail.count))
            var seen: Set<String> = []
            for item in additions {
                guard case .video = item, itemsByID[item.id] == nil, seen.insert(item.id).inserted else { return nil }
            }
            return additions
        }

        private func appendPage(_ items: [HomeFeedItem], to source: UICollectionViewDiffableDataSource<Section, String>) {
            var snapshot = source.snapshot()
            appendSections(for: items, to: &snapshot, large: &largeSections)
            prepareTitles(for: items.prefix(titlePrefetchLimit))
            for item in items {
                itemsByID[item.id] = item
                if hasMarker { earlierIDs.append(item.id) } else { latestIDs.append(item.id) }
            }
            paginationTriggerIDs = Set((latestIDs.suffix(6) + earlierIDs.suffix(6)).suffix(6))
            // All previous index paths still identify the same images and cells.
            source.apply(snapshot, animatingDifferences: false)
        }

        private func appendSections(for items: [HomeFeedItem], to snapshot: inout NSDiffableDataSourceSnapshot<Section, String>,
                                    large: inout Set<Section>) {
            var last = snapshot.sectionIdentifiers.last
            var normalIDs: [String] = []
            func flushNormal() {
                guard let first = normalIDs.first else { return }
                if let last, last != .marker, !large.contains(last) {
                    snapshot.appendItems(normalIDs, toSection: last)
                } else {
                    let section = Section.cards(first)
                    snapshot.appendSections([section])
                    snapshot.appendItems(normalIDs, toSection: section)
                    last = section
                }
                normalIDs.removeAll(keepingCapacity: true)
            }
            for item in items {
                let section: Section
                switch item {
                case .lastSeen: section = .marker
                case .video(let video) where video.isLargeRecommendationCard: section = .cards(item.id)
                case .video: normalIDs.append(item.id); continue
                }
                flushNormal()
                if section != .marker { large.insert(section) }
                snapshot.appendSections([section])
                snapshot.appendItems([item.id], toSection: section)
                last = section
            }
            flushNormal()
        }

        private static func sameContent(_ lhs: HomeFeedItem, _ rhs: HomeFeedItem) -> Bool {
            switch (lhs, rhs) {
            case (.video(let a), .video(let b)): a == b
            case (.lastSeen, .lastSeen): true
            default: false
            }
        }

        private func configure(_ cell: UICollectionViewCell, id: String) {
            let environment = environment
            guard let row = itemsByID[id], let viewModel else { return }
            let start = entranceStart(for: row)
            configuredEntrances.setObject(ConfiguredEntrance(id: id, start: start), forKey: cell)
            let content = HomeFeedCellView(
                    item: row,
                    viewModel: viewModel,
                    state: state,
                    entranceStart: start,
                    onOpenLastSeen: { [weak self] in self?.onOpenLastSeen() }, preview: preview
                )
                .environment(environment.nowPlaying)
                .environment(environment.account)
                .environment(environment.feedback)
                .environment(\.videoTransitionNamespace, environment.namespace)
                .environment(\.videoZoomSources, environment.zoomSources)
                .environment(\.hasExternalZoomSourceContainer, true)
                .environment(\.videoCardAnimationSource, environment.animationSource)
                .environment(\.hidesPortraitVideos, environment.hidesPortraitVideos)
                .environment(\.imagePipeline, environment.imagePipeline)
                .environment(\.applicationServices, environment.services)
                .appTextSize()
                .dynamicTypeSize(environment.dynamicTypeSize)
            if let cell = cell as? PersistentFeedHostingCell {
                cell.setContent(AnyView(content))
                if case .video(let video) = row {
                    cell.bindZoomSource(id: video.bvid, registry: environment.zoomSources)
                } else {
                    cell.bindZoomSource(id: nil, registry: nil)
                }
            } else {
                cell.contentConfiguration = UIHostingConfiguration { content }.margins(.all, 0)
            }
            cell.backgroundConfiguration = .clear()
            // 不要在这里强制布局（layoutIfNeeded）：配置可能发生在 SwiftUI 更新外层
            // 页面的过程中，嵌套渲染格子里的 SwiftUI 内容会丢失它对入场时钟的观察，
            // 卡片会一直停在入场动画的起点（透明），表现为刷新后出现空白行。
        }

        // MARK: 入场起点

        private func entranceStart(for item: HomeFeedItem) -> TimeInterval? {
            switch item {
            case .video(let video): clock?.starts[video.bvid]
            case .lastSeen: clock?.starts.values.min()
            }
        }

        private func updateEntrance(of cell: UICollectionViewCell, at path: IndexPath) {
            guard let id = dataSource?.itemIdentifier(for: path), let item = itemsByID[id] else { return }
            let configured = configuredEntrances.object(forKey: cell)
            if configured?.id != id || configured?.start != entranceStart(for: item) { configure(cell, id: id) }
        }

        /// UIKit may prepare an offscreen cell. It receives the current start in
        /// willDisplay; only cells already onscreen need a clock notification.
        private func observeEntrance(of clock: VideoEntranceClock?) {
            guard self.clock === clock else { return }
            if let clock {
                withObservationTracking {
                    _ = clock.starts
                } onChange: { [weak self, weak clock] in
                    Task { @MainActor in self?.observeEntrance(of: clock) }
                }
            }
            guard let collectionView else { return }
            for cell in collectionView.visibleCells {
                if let path = collectionView.indexPath(for: cell) { updateEntrance(of: cell, at: path) }
            }
        }

        /// 新批次先预排一屏，后续标题跟随 UIKit 的滚动预取。
        private var titlePrefetchLimit: Int {
            guard let bounds = collectionView?.bounds, bounds.width > 0, bounds.height > 0 else { return 0 }
            return 2 * Int(ceil(bounds.height / HomeCardLayout.cardHeight(
                for: bounds.width, dynamicTypeSize: environment.dynamicTypeSize)))
        }

        private func prepareTitles(for rows: some Sequence<HomeFeedItem>) {
            guard let collectionView else { return }
            let fontSize = PreparedTitle.fontSize(for: environment.dynamicTypeSize)
            let scale = collectionView.traitCollection.displayScale
            let width = HomeCardLayout.titleWidth(for: collectionView.bounds.width)
            for row in rows {
                guard case .video(let video) = row, !video.isLargeRecommendationCard else { continue }
                if let key = PreparedTitle.Key(title: video.title, width: width, fontSize: fontSize, scale: scale) {
                    PreparedTitle.prepare(key)
                }
            }
        }

        // MARK: UICollectionViewDataSourcePrefetching

        /// 行快要进入屏幕时提前下载、解码封面和头像；尺寸和卡片显示时请求的一致，
        /// 卡片出现的第一帧就能直接画出来。
        func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
            guard let dataSource else { return }
            let scale = collectionView.traitCollection.displayScale
            prepareTitles(for: indexPaths.compactMap { dataSource.itemIdentifier(for: $0).flatMap { itemsByID[$0] } })
            for indexPath in indexPaths {
                guard let id = dataSource.itemIdentifier(for: indexPath),
                      case .video(let video)? = itemsByID[id] else { continue }
                imagePrefetcher.prefetch(indexPath: indexPath, video: video,
                    width: collectionView.bounds.width, scale: scale, pipeline: environment.imagePipeline)
            }
        }

        func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
            imagePrefetcher.cancel(indexPaths: indexPaths)
        }

        func cancelImagePrefetches() { imagePrefetcher.cancelAll() }

        // MARK: 切换淡入

        func applyContentOpacityToVisibleCells() {
            collectionView?.visibleCells.forEach { applyContentOpacity(to: $0) }
        }

        private func applyContentOpacity(to cell: UICollectionViewCell) {
            if cell.contentView.alpha != contentOpacity { cell.contentView.alpha = contentOpacity }
        }

        // MARK: UICollectionViewDelegate

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            restoreDisplacedVisibleCellsIfIdle()
            if CACurrentMediaTime() - lastObservationSample >= Self.observationInterval {
                updateExposure()
            } else {
                scheduleExposureUpdate()
            }
        }

        func restoreDisplacedVisibleCellsIfIdle() {
            guard exposureEnabled,
                  !(environment.zoomSources?.isTransitionActive ?? false),
                  let collectionView else { return }
            for cell in collectionView.visibleCells {
                (cell as? PersistentFeedHostingCell)?.restoreZoomContainerIfNeeded(reattachIfNeeded: true)
            }
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate { updateExposure() }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            updateExposure()
        }

        func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
            updateExposure()
        }

        func scrollViewDidChangeAdjustedContentInset(_ scrollView: UIScrollView) {
            scrollViewDidScroll(scrollView)
        }

        func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell,
                            forItemAt indexPath: IndexPath) {
            scheduleExposureUpdate()
            // Keep the prefetch consumer cancellable until this cell leaves.
            // Key visible handles by cell identity: a snapshot may reuse the
            // old index path for a different card before didEndDisplaying.
            imagePrefetcher.willDisplay(cellID: ObjectIdentifier(cell), indexPath: indexPath)
            applyContentOpacity(to: cell)
            if exposureEnabled, !(environment.zoomSources?.isTransitionActive ?? false) {
                (cell as? PersistentFeedHostingCell)?.restoreZoomContainerIfNeeded(reattachIfNeeded: true)
            }
            // 提前准备好的格子可能错过了重新配置：显示前核对一次入场起点。
            updateEntrance(of: cell, at: indexPath)
            // 显示到最后几行时翻页；是否真的需要加载仍由 ViewModel 按末尾可见视频判断。
            guard let dataSource, let viewModel,
                  let id = dataSource.itemIdentifier(for: indexPath),
                  case .video(let video)? = itemsByID[id] else { return }
            guard paginationTriggerIDs.contains(id) else { return }
            let hides = hidesPortraitVideos
            Task { await viewModel.loadMoreIfNeeded(current: video, hidingKnownPortraitVideos: hides) }
        }

        func collectionView(_ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell,
                            forItemAt indexPath: IndexPath) {
            imagePrefetcher.didEndDisplaying(cellID: ObjectIdentifier(cell))
            scheduleExposureUpdate()
        }

        func scheduleExposureUpdate() {
            guard pendingObservationSample == nil else { return }
            let delay = max(0, Self.observationInterval - (CACurrentMediaTime() - lastObservationSample))
            // Cell callbacks can precede UIKit's visible-item update. Sample after layout yields.
            pendingObservationSample = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard !Task.isCancelled, let self else { return }
                pendingObservationSample = nil
                updateExposure()
            }
        }

        func updateExposure() {
            pendingObservationSample?.cancel()
            pendingObservationSample = nil
            lastObservationSample = CACurrentMediaTime()
            let timestamp = Int(Date().timeIntervalSince1970 * 1000)
            updateInlinePreview()
            guard exposureEnabled, contentOpacity > 0.99, let collectionView,
                  collectionView.window != nil, let dataSource else {
                exposure.update([], timestamp: timestamp); return
            }
            var viewport = collectionView.bounds
            viewport.origin.y += collectionView.adjustedContentInset.top
            viewport.size.height = max(0, viewport.height - collectionView.adjustedContentInset.top - collectionView.adjustedContentInset.bottom)
            let cards: [RecommendationExposureTracker.Card] = collectionView.indexPathsForVisibleItems.compactMap { index in
                guard let id = dataSource.itemIdentifier(for: index), case .video(let video)? = itemsByID[id],
                      video.playbackEntry.source == .recommendation,
                      let position = video.recommendationPosition,
                      let cell = collectionView.cellForItem(at: index), !cell.isHidden, cell.alpha > 0,
                      cell.frame.height > 0, cell.frame.width > 0 else { return nil }
                let intersection = viewport.intersection(cell.frame)
                guard !intersection.isNull, !intersection.isEmpty else { return nil }
                let ratio = Double((intersection.width / cell.frame.width) * (intersection.height / cell.frame.height))
                return .init(video: video, position: position, visibleRatio: ratio)
            }
            exposure.update(cards, timestamp: timestamp, policy: viewModel?.exposurePolicy ?? .init())
        }

        private func updateInlinePreview() {
            guard inlinePlaybackEnabled, let collectionView, collectionView.window != nil, let dataSource else {
                preview.stop(); return
            }
            var viewport = collectionView.bounds
            viewport.origin.y += collectionView.adjustedContentInset.top
            viewport.size.height = max(0, viewport.height - collectionView.adjustedContentInset.top - collectionView.adjustedContentInset.bottom)
            let candidates = collectionView.indexPathsForVisibleItems.sorted().compactMap { index -> VideoSummary? in
                guard let id = dataSource.itemIdentifier(for: index), case .video(let video)? = itemsByID[id],
                      video.isLargeRecommendationCard, let cell = collectionView.cellForItem(at: index),
                      cell.frame.height > 0, viewport.intersection(cell.frame).height >= min(cell.frame.height,viewport.height) * 0.8 else { return nil }
                return video
            }
            if let video = candidates.first { preview.select(video) } else { preview.stop() }
        }
    }
}
