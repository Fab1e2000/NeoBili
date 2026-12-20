import NeoBiliDomain
import SwiftUI
import UIKit

/// The video canvas and reply sheet share the same deterministic native rows.
struct CommentCollectionView: UIViewRepresentable {
    let viewModel: CommentsViewModel
    let rows: [CommentRowModel]
    let rowsRevision: Int
    let scrollRevision: Int
    var threadChange: CommentsViewModel.RowChange? = nil
    var initialOffset: CGFloat = 0
    var onOffsetChanged: ((CGFloat) -> Void)? = nil
    var collapseConsume: ((CGFloat) -> CGFloat)? = nil
    var canCollapse: ((CGFloat) -> Bool)? = nil
    var animatesRemoval = false
    var thread: Comment? = nil
    var composerBottomInset: CGFloat = 0
    @Environment(AccountStore.self) private var account: AccountStore?

    func makeCoordinator() -> Coordinator { Coordinator(worker: self) }

    func makeUIView(context: Context) -> UICollectionView {
        let view = CommentCollectionScrollView(frame: .zero, collectionViewLayout: CommentCollectionLayout())
        view.backgroundColor = .clear
        view.alwaysBounceVertical = true
        view.keyboardDismissMode = .interactive
        view.selfSizingInvalidation = .disabled
        view.automaticallyAdjustsScrollIndicatorInsets = thread != nil
        if thread != nil {
            view.contentInsetAdjustmentBehavior = .never
            view.topEdgeEffect.style = .soft
            view.bottomEdgeEffect.isHidden = true
        } else {
            view.topEdgeEffect.isHidden = true
        }
        view.delegate = context.coordinator
        view.prefetchDataSource = context.coordinator
        context.coordinator.attach(view)
        context.coordinator.updateComposerEdge(context.environment.commentComposerScrollEdge, for: view)
        return view
    }

    func updateUIView(_ view: UICollectionView, context: Context) {
        context.coordinator.updateComposerEdge(context.environment.commentComposerScrollEdge, for: view)
        context.coordinator.update(worker: self, environment: context.environment)
    }

    static func dismantleUIView(_ view: UICollectionView, coordinator: Coordinator) {
        coordinator.updateComposerEdge(nil, for: view)
        coordinator.detach()
    }

    enum ItemID: Hashable {
        case header
        case comment(Int)
        case footer

        var commentID: Int? {
            if case .comment(let id) = self { return id }
            return nil
        }
    }

    static func deduplicatedRows(_ rows: [CommentRowModel]) -> [CommentRowModel] {
        var seen = Set<Int>()
        return rows.filter { seen.insert($0.comment.id).inserted }
    }

    static func deduplicatedItems(_ items: [ItemID]) -> [ItemID] {
        var seen = Set<ItemID>()
        return items.filter { seen.insert($0).inserted }
    }

    @MainActor
    final class Coordinator: NSObject, UICollectionViewDelegate, UICollectionViewDataSourcePrefetching {
        private struct ChromeState: Equatable {
            let count: Int
            let waiting: Bool
            let loading: Bool
            let error: String?
            let reloadFailed: Bool
            let isEmpty: Bool
        }

        private enum ChromeHeight: Equatable {
            enum Measurement: Equatable {
                case noReplies
                case failure(String, isEmpty: Bool, paging: Bool)
            }

            case replyTitle
            case empty
            case paging
            case measured(Measurement)
        }

        private var worker: CommentCollectionView
        private weak var collectionView: UICollectionView?
        private weak var composerEdge: CommentComposerScrollEdge?
        private var dataSource: UICollectionViewDiffableDataSource<Int, ItemID>?
        private var rows: [CommentRowModel] = []
        private var indices: [Int: Int] = [:]
        private var rowGeometries: [CommentRowGeometry] = []
        private var appliedRowsRevision: Int?
        private var appliedEnvironment: CommentGeometryEnvironment?
        private var requestedEnvironment: CommentGeometryEnvironment?
        private var environment = EnvironmentValues()
        private var actions: CommentRowActions
        private var cachedNativeActions: NativeCommentActions?
        private var layoutTask: Task<Void, Never>?
        private var layoutVersion = 0
        private var requestedRevision: Int?
        private var needsRebind = false
        private let warmupOwner = UUID()
        private var chrome: ChromeState?
        private var chromeHeights: [ItemID: CGFloat] = [:]
        private var stagedChromeHeights: [ItemID: CGFloat] = [:]
        private var chromeEnvironment: CommentGeometryEnvironment?
        private var chromeLocale: Locale?
        private var chromeHeightKinds: [ItemID: ChromeHeight] = [:]
        private var chromeMeasurer: UIHostingController<AnyView>?
        private var lastScrollRevision: Int
        private var restoredOffset = false
        private var lastInsetInputs: (content: CGFloat, minimum: CGFloat, composer: CGFloat)?
        private let prefetch = CommentPrefetchController()
        private var menuCoordinator: ResolvedMenuInstaller<CommentMenuTarget>.Coordinator?
        private let menuHost = ResolvedMenuInstaller<CommentMenuTarget>.Host()
        private var reservation: CGFloat = 0
        private var minimumContentHeight: CGFloat = 0
        private let collapse = PausedVideoCollapseScroll.Observer()
        private var pageSelected = true
        private var pagination: Task<Void, Never>?
        private lazy var refreshControl: UIRefreshControl = {
            let control = UIRefreshControl()
            control.addTarget(self, action: #selector(refreshPulled(_:)), for: .valueChanged)
            return control
        }()

        init(worker: CommentCollectionView) {
            self.worker = worker
            self.lastScrollRevision = worker.scrollRevision
            actions = CommentRowActions(viewModel: worker.viewModel)
        }

        private var layout: CommentCollectionLayout? {
            collectionView?.collectionViewLayout as? CommentCollectionLayout
        }

        func attach(_ view: UICollectionView) {
            collectionView = view
            if worker.thread == nil { view.refreshControl = refreshControl }
            (view as? CommentCollectionScrollView)?.onWidthChange = { [weak self] _ in self?.requestLayout() }
            menuHost.isUserInteractionEnabled = false
            view.addSubview(menuHost)
            if worker.thread == nil {
                collapse.isUserInteractionEnabled = false
                view.addSubview(collapse)
            }
            let native = UICollectionView.CellRegistration<NativeCommentCell, ItemID> { [weak self] cell, _, id in
                self?.configure(cell, id: id)
            }
            let chrome = UICollectionView.CellRegistration<UICollectionViewCell, ItemID> { [weak self] cell, _, id in
                self?.configureChrome(cell, id: id)
            }
            dataSource = UICollectionViewDiffableDataSource(collectionView: view) { view, path, id in
                if id.commentID != nil { return view.dequeueConfiguredReusableCell(using: native, for: path, item: id) }
                return view.dequeueConfiguredReusableCell(using: chrome, for: path, item: id)
            }
            dataSource?.apply(Self.emptySnapshot(), animatingDifferences: false)
        }

        func updateComposerEdge(_ edge: CommentComposerScrollEdge?, for view: UICollectionView) {
            guard composerEdge !== edge else { return }
            composerEdge?.removeCollection(view)
            composerEdge = edge
            edge?.setCollection(view)
        }

        private static func emptySnapshot() -> NSDiffableDataSourceSnapshot<Int, ItemID> {
            var snapshot = NSDiffableDataSourceSnapshot<Int, ItemID>()
            snapshot.appendSections([0])
            snapshot.appendItems([.header, .footer])
            return snapshot
        }

        func detach() {
            worker.viewModel.unregisterPageWarmup(for: warmupOwner)
            layoutTask?.cancel()
            pagination?.cancel()
            pagination = nil
            collectionView?.visibleCells.compactMap { $0 as? NativeCommentCell }.forEach { $0.endDisplaying() }
            prefetch.cancelAll()
            menuCoordinator?.detach()
            collapse.detach()
        }

        func update(worker: CommentCollectionView, environment: EnvironmentValues) {
            let modelChanged = self.worker.viewModel !== worker.viewModel
            let registryChanged = self.environment.commentMenuRegistry !== environment.commentMenuRegistry
            let environmentActionsChanged = registryChanged || self.environment.commentEmoteStore !== environment.commentEmoteStore
                || self.environment.imagePipeline.cache !== environment.imagePipeline.cache
            if modelChanged {
                detach()
                actions = CommentRowActions(viewModel: worker.viewModel)
            }
            self.worker = worker
            self.environment = environment
            if modelChanged { resetRowsForModelChange() }
            if registryChanged { cachedNativeActions = nil }
            let registry = environment.commentMenuRegistry?.markers
            if menuCoordinator?.registry !== registry || modelChanged {
                menuCoordinator?.detach()
                menuCoordinator = registry.map { .init(registry: $0) }
                menuHost.coordinator = menuCoordinator
                menuHost.attachIfNeeded()
            }

            let video = worker.thread == nil ? environment.videoScrollContext : nil
            let selected = video?.isSelected(.comments) ?? true
            if pageSelected != selected {
                pageSelected = selected
                if !selected { prefetch.cancelAll() }
                for case let cell as NativeCommentCell in collectionView?.visibleCells ?? [] {
                    if selected { cell.willDisplay(pipeline: environment.imagePipeline) }
                    else { cell.endDisplaying() }
                }
            }
            minimumContentHeight = video?.minimumContentHeight ?? 0
            let nextReservation = video?.reservation ?? 0
            if nextReservation != reservation {
                reservation = nextReservation
                updateLayoutMetrics()
            }
            requestLayout(rebind: modelChanged || environmentActionsChanged)
            if worker.thread == nil {
                updateMinimumHeightInset()
                configureCollapse()
            } else if let view = collectionView, abs(view.contentInset.bottom - worker.composerBottomInset) > 0.5 {
                view.contentInset.bottom = worker.composerBottomInset
            }
            if let view = collectionView, abs(view.verticalScrollIndicatorInsets.bottom - worker.composerBottomInset) > 0.5 {
                view.verticalScrollIndicatorInsets.bottom = worker.composerBottomInset
            }
        }

        private func resetRowsForModelChange() {
            layoutTask = nil
            layoutVersion &+= 1
            rows.removeAll()
            indices.removeAll()
            rowGeometries.removeAll()
            appliedRowsRevision = nil
            appliedEnvironment = nil
            requestedRevision = nil
            requestedEnvironment = nil
            restoredOffset = false
            lastScrollRevision = worker.scrollRevision
            lastInsetInputs = nil
            chrome = nil
            chromeHeights.removeAll()
            chromeHeightKinds.removeAll()
            chromeMeasurer?.rootView = AnyView(EmptyView())
            layout?.shrinksDeletedItems = false
            updateLayoutMetrics(invalidate: false)
            dataSource?.applySnapshotUsingReloadData(Self.emptySnapshot())
            layout?.invalidateLayout()
            if let view = collectionView {
                view.setContentOffset(CGPoint(x: 0, y: -view.adjustedContentInset.top), animated: false)
            }
        }

        private func geometryEnvironment() -> CommentGeometryEnvironment {
            let width = collectionView?.bounds.width ?? 0
            return environment.commentGeometry(width: width > 0 ? width : 390)
        }

        private func requestLayout(rebind: Bool = false) {
            guard let collectionView else { return }
            needsRebind = needsRebind || rebind
            guard collectionView.bounds.width > 0 else { return }
            let spec = geometryEnvironment()
            if rebind || requestedEnvironment != spec {
                worker.viewModel.registerPageWarmup(for: warmupOwner, rootID: worker.thread?.id) { rows in
                    _ = try await CommentRowGeometry.prepare(rows, environment: spec)
                }
            }
            let chromeChanged = updateChrome(spec)
            let inputsChanged = requestedRevision != worker.rowsRevision
            guard rebind || inputsChanged || requestedEnvironment != spec else {
                if chromeChanged && layoutTask == nil { updateLayoutMetrics() }
                applyScrollChanges()
                schedulePagination()
                return
            }
            layoutTask?.cancel()
            layoutTask = nil
            layoutVersion &+= 1
            let version = layoutVersion
            requestedRevision = worker.rowsRevision
            requestedEnvironment = spec

            let next = CommentCollectionView.deduplicatedRows(worker.rows)
            let revision = worker.rowsRevision
            let refresh = needsRebind || appliedEnvironment != spec
            let delta = refresh ? nil : (worker.thread == nil ? worker.viewModel.rootRowChange : worker.threadChange)
            let incremental = delta?.baseRevision == appliedRowsRevision && delta != nil
                && rows.count + (delta?.appendedCount ?? 0) == next.count
                && next.dropFirst(rows.count).allSatisfy { indices[$0.comment.id] == nil }
            var changedIndices: [Int] = []
            if incremental, let delta {
                changedIndices = delta.changedIDs.compactMap { indices[$0] }
                changedIndices.append(contentsOf: rows.count..<next.count)
            } else {
                changedIndices = next.indices.filter { index in
                    let row = next[index]
                    guard !refresh, let old = indices[row.comment.id] else { return true }
                    return rows[old] != row
                }
            }

            // A single cold rich-text row can cost more than a whole warmed page.
            var prepared: [Int: CommentRowGeometry] = [:]
            var misses: [GeometryMiss] = []
            for index in changedIndices {
                let row = next[index]
                if let geometry = CommentRowGeometry.cached(row, environment: spec) {
                    prepared[index] = geometry
                } else {
                    let previous = indices[row.comment.id].map { rowGeometries[$0] }
                    misses.append(GeometryMiss(index: index, row: row, previous: previous))
                }
            }
            let finish: ([Int: CommentRowGeometry]) -> Void = { [weak self] prepared in
                guard let self, self.layoutVersion == version else { return }
                self.layoutTask = nil
                self.needsRebind = false
                self.commit(next, revision: revision, spec: spec, prepared: prepared,
                            incremental: incremental, rebind: refresh)
            }
            if misses.isEmpty {
                finish(prepared)
            } else {
                layoutTask = Task { [misses, prepared] in
                    guard let completed = try? await Self.prepareMisses(misses, into: prepared, environment: spec),
                          !Task.isCancelled else { return }
                    finish(completed)
                }
            }
        }

        private struct GeometryMiss: Sendable {
            let index: Int
            let row: CommentRowModel
            let previous: CommentRowGeometry?

            func prepare(environment: CommentGeometryEnvironment) -> CommentRowGeometry {
                CommentRowGeometry.prepared(row, environment: environment, reusing: previous)
            }
        }

        @concurrent private static func prepareMisses(_ misses: [GeometryMiss], into prepared: [Int: CommentRowGeometry],
                                                      environment: CommentGeometryEnvironment) async throws -> [Int: CommentRowGeometry] {
            var result = prepared
            for miss in misses {
                try Task.checkCancellation()
                result[miss.index] = miss.prepare(environment: environment)
            }
            return result
        }

        private func commit(_ next: [CommentRowModel], revision: Int, spec: CommentGeometryEnvironment,
                            prepared: [Int: CommentRowGeometry], incremental: Bool, rebind: Bool) {
            guard let dataSource else { return }
            let initial = appliedRowsRevision == nil
            let previousCount = rows.count
            var nestedRemoval = false
            let changed = prepared.keys.compactMap { index -> ItemID? in
                let row = next[index]
                let id = row.comment.id
                guard let oldIndex = indices[id] else { return nil }
                if worker.animatesRemoval && !rebind {
                    nestedRemoval = nestedRemoval || RemovalFill.isRemovalOnly(
                        rows[oldIndex].previewReplies.map(\.comment.id), row.previewReplies.map(\.comment.id))
                }
                return .comment(id)
            }

            var structurallyChanged = initial
            var removal = false
            var replacementIDs: [Int]?
            if incremental {
                structurallyChanged = next.count > previousCount
            } else {
                let oldIDs = rows.map(\.comment.id)
                let ids = next.map(\.comment.id)
                structurallyChanged = initial || oldIDs != ids
                if structurallyChanged {
                    replacementIDs = ids
                    removal = worker.animatesRemoval && !rebind && RemovalFill.isRemovalOnly(oldIDs, ids)
                }
            }

            var metricsChanged = structurallyChanged || appliedEnvironment?.width != spec.width
                || stagedChromeHeights != chromeHeights
            if let ids = replacementIDs {
                rowGeometries = next.indices.map { index in
                    if let geometry = prepared[index] { return geometry }
                    if let oldIndex = indices[next[index].comment.id], rowGeometries.indices.contains(oldIndex) {
                        return rowGeometries[oldIndex]
                    }
                    return CommentRowGeometry.prepared(next[index], environment: spec)
                }
                indices.removeAll(keepingCapacity: true)
                for (index, id) in ids.enumerated() { indices[id] = index }
            } else {
                for (index, geometry) in prepared where index < previousCount {
                    metricsChanged = metricsChanged || rowGeometries[index].totalHeight != geometry.totalHeight
                    rowGeometries[index] = geometry
                }
                for index in previousCount..<next.count {
                    indices[next[index].comment.id] = index
                    let geometry = prepared[index] ?? CommentRowGeometry.prepared(next[index], environment: spec)
                    rowGeometries.append(geometry)
                }
            }
            rows = next
            appliedRowsRevision = revision
            appliedEnvironment = spec
            if rebind, !initial {
                prefetch.cancelAll()
            } else if !changed.isEmpty {
                prefetch.invalidate(ids: Set(changed.compactMap(\.commentID)))
            }

            if metricsChanged {
                var snapshot = dataSource.snapshot()
                if let ids = replacementIDs {
                    snapshot = NSDiffableDataSourceSnapshot<Int, ItemID>()
                    snapshot.appendSections([0])
                    var items = ids.map(ItemID.comment)
                    items.insert(.header, at: worker.thread == nil || items.isEmpty ? 0 : 1)
                    items.append(.footer)
                    snapshot.appendItems(CommentCollectionView.deduplicatedItems(items))
                } else if structurallyChanged {
                    let existing = Set(snapshot.itemIdentifiers)
                    let additions = CommentCollectionView.deduplicatedItems(
                        next[previousCount...].map { .comment($0.comment.id) }
                    ).filter { !existing.contains($0) }
                    if !additions.isEmpty {
                        snapshot.insertItems(additions, beforeItem: .footer)
                    }
                }
                if structurallyChanged {
                    let items = snapshot.itemIdentifiers(inSection: 0)
                    prefetch.reconcile { items.indices.contains($0.item) ? items[$0.item].commentID : nil }
                }
                let validItems = Set(snapshot.itemIdentifiers)
                let changedToReconfigure = CommentCollectionView.deduplicatedItems(changed).filter(validItems.contains)
                if !changedToReconfigure.isEmpty { snapshot.reconfigureItems(changedToReconfigure) }
                if rebind, !initial {
                    let chromeToReconfigure = [ItemID.header, .footer].filter(validItems.contains)
                    if !chromeToReconfigure.isEmpty { snapshot.reconfigureItems(chromeToReconfigure) }
                }
                let changes = { [self] in
                    self.updateLayoutMetrics(invalidate: false)
                    if structurallyChanged || rebind || !changed.isEmpty {
                        dataSource.apply(snapshot, animatingDifferences: removal || nestedRemoval) { [weak self] in
                            self?.collectionView?.setNeedsLayout()
                            self?.updateMinimumHeightInset()
                            self?.schedulePagination()
                        }
                    }
                    self.layout?.invalidateLayout()
                }
                if removal || nestedRemoval {
                    layout?.shrinksDeletedItems = removal
                    RemovalFill.perform {
                        changes()
                        self.collectionView?.layoutIfNeeded()
                    } completion: { [weak self] _ in
                        self?.layout?.shrinksDeletedItems = false
                        self?.updateMinimumHeightInset()
                    }
                } else {
                    changes()
                }
            } else {
                // UIKit also returns already prepared cells that have yet to appear.
                for id in changed {
                    guard let path = dataSource.indexPath(for: id),
                          let cell = collectionView?.cellForItem(at: path) as? NativeCommentCell else { continue }
                    configure(cell, id: id)
                }
            }
            updateMinimumHeightInset()
            applyScrollChanges()
            schedulePagination()
        }

        private func applyScrollChanges() {
            guard let view = collectionView else { return }
            if worker.scrollRevision != lastScrollRevision {
                lastScrollRevision = worker.scrollRevision
                restoredOffset = true
                let collapseDistance = worker.thread == nil ? (environment.videoScrollContext?.distance() ?? 0) : 0
                view.setContentOffset(CGPoint(x: 0, y: collapseDistance - view.adjustedContentInset.top), animated: false)
            } else if !restoredOffset, !rows.isEmpty {
                restoredOffset = true
                let offset = worker.initialOffset
                guard offset > 0 else { return }
                let revision = lastScrollRevision
                DispatchQueue.main.async { [weak self, weak view, model = worker.viewModel] in
                    guard let self, self.worker.viewModel === model, self.worker.scrollRevision == revision else { return }
                    view?.layoutIfNeeded()
                    view?.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
                }
            }
        }

        private func updateLayoutMetrics(invalidate: Bool = true) {
            guard let layout else { return }
            var values = rowGeometries.map(\.totalHeight)
            stagedChromeHeights = chromeHeights
            values.insert(chromeHeights[.header] ?? 0, at: worker.thread == nil || values.isEmpty ? 0 : 1)
            values.append(chromeHeights[.footer] ?? 0)
            layout.stageHeights(values, width: appliedEnvironment?.width ?? geometryEnvironment().width, reservation: reservation)
            if invalidate { layout.invalidateLayout() }
        }

        private func configureCollapse() {
            collapse.consume = worker.collapseConsume
            collapse.canConsume = { [weak self] distance in self?.worker.canCollapse?(distance) ?? false }
            collapse.configure(environment.videoScrollContext, page: .comments, ownsInsets: false)
            collapse.attach()
        }

        private func updateMinimumHeightInset() {
            guard worker.thread == nil, let view = collectionView else { return }
            let content = layout?.contentHeight ?? view.contentSize.height
            let composer = worker.composerBottomInset
            if let lastInsetInputs, abs(lastInsetInputs.content - content) <= 0.5,
               abs(lastInsetInputs.minimum - minimumContentHeight) <= 0.5,
               abs(lastInsetInputs.composer - composer) <= 0.5 { return }
            lastInsetInputs = (content, minimumContentHeight, composer)
            let needed = composer + max(0, minimumContentHeight - content)
            if abs(view.contentInset.bottom - needed) > 0.5 { view.contentInset.bottom = needed }
        }

        private func configure(_ cell: NativeCommentCell, id: ItemID) {
            guard let commentID = id.commentID, let index = indices[commentID] else { return }
            bind(cell, row: rows[index], geometry: rowGeometries[index])
        }

        private func nativeActions() -> NativeCommentActions {
            if let cached = cachedNativeActions { return cached }
            let built = NativeCommentActions(
                author: { [weak self] in self?.environment.openCommentAuthor?($0) },
                link: { [weak self] url in
                    if let time = CommentTimeLinks.seconds(from: url) { self?.environment.commentTimeJump?(time) }
                    else { self?.environment.openURL(url) }
                },
                like: { [weak self] comment in
                    guard let self else { return }
                    let loggedIn = self.worker.account?.isLoggedIn ?? false
                    if loggedIn { AppHaptics.tap() }
                    self.actions.toggleLike(comment, isLoggedIn: loggedIn)
                },
                reply: { [weak self] in self?.environment.replyToComment?($0) },
                expand: { [weak self] in self?.actions.toggleExpansion($0) },
                thread: { [weak self] in self?.environment.openCommentThread($0) },
                picture: { [weak self] in self?.environment.openImageViewer($0) },
                menu: environment.commentMenuRegistry)
            cachedNativeActions = built
            return built
        }

        private func bind(_ cell: NativeCommentCell, row: CommentRowModel, geometry: CommentRowGeometry) {
            cell.configure(row: row, layout: geometry, actions: nativeActions(),
                           store: environment.commentEmoteStore, pipeline: environment.imagePipeline)
        }

        private func updateChrome(_ spec: CommentGeometryEnvironment) -> Bool {
            let model = worker.viewModel
            let state: ChromeState
            if let root = worker.thread {
                state = ChromeState(count: model.replyCount(for: root), waiting: model.isWaitingForFirstReplies(root),
                    loading: model.isLoadingReplies(root), error: model.replyErrors[root.id], reloadFailed: false,
                    isEmpty: worker.rows.count <= 1)
            } else {
                state = ChromeState(count: model.displayCount, waiting: false,
                    loading: model.isLoadingMore, error: model.errorMessage, reloadFailed: model.didFailReload,
                    isEmpty: worker.rows.isEmpty)
            }
            let appearanceChanged = chromeEnvironment != spec || chromeLocale != environment.locale
            guard state != chrome || appearanceChanged else { return false }
            let oldCount = chrome?.count
            chrome = state
            chromeEnvironment = spec
            chromeLocale = environment.locale
            let thread = worker.thread != nil
            let header: ChromeHeight
            let footer: ChromeHeight
            if thread {
                header = .replyTitle
                if state.loading { footer = .paging }
                else if state.waiting { footer = .empty }
                else if let error = state.error { footer = .measured(.failure(error, isEmpty: state.isEmpty, paging: false)) }
                else { footer = state.isEmpty ? .measured(.noReplies) : .empty }
            } else {
                header = state.error.flatMap { state.reloadFailed && !state.isEmpty
                    ? .measured(.failure($0, isEmpty: false, paging: false)) : nil } ?? .empty
                if let error = state.error, !state.reloadFailed, !state.isEmpty {
                    footer = .measured(.failure(error, isEmpty: false, paging: state.loading))
                } else { footer = state.loading ? .paging : .empty }
            }
            var needsLayout = false
            for (id, kind) in [(ItemID.header, header), (.footer, footer)] {
                let kindChanged = chromeHeightKinds[id] != kind
                if kindChanged || appearanceChanged {
                    chromeHeightKinds[id] = kind
                    let height = chromeHeight(for: id, kind: kind, spec: spec)
                    needsLayout = needsLayout || chromeHeights[id] != height
                    chromeHeights[id] = height
                }
                if kindChanged || appearanceChanged || (id == .header && thread && oldCount != state.count) {
                    reconfigureVisibleChrome(id)
                }
            }
            return needsLayout
        }

        private func chromeHeight(for id: ItemID, kind: ChromeHeight, spec: CommentGeometryEnvironment) -> CGFloat {
            switch kind {
            case .replyTitle:
                let titleFont = spec.font(.footnote, weight: .medium)
                let lineHeight = max(titleFont.lineHeight, CJKTextMetrics.metrics(for: titleFont).lineHeight)
                return Self.replyTitleTop + Self.replyTitleBottom + 1 / spec.scale + spec.aligned(lineHeight)
            case .empty:
                return 0
            case .paging:
                return LoadingTaskAnchor.side + 2 * CommentLayout.paginationFooterPadding
            case .measured:
                let host = chromeMeasurer ?? UIHostingController(rootView: AnyView(EmptyView()))
                chromeMeasurer = host
                host.rootView = AnyView(chromeContent(for: id)
                    .environment(\.dynamicTypeSize, spec.size)
                    .environment(\.displayScale, spec.scale)
                    .environment(\.legibilityWeight, environment.legibilityWeight)
                    .environment(\.locale, environment.locale)
                    .environment(\.layoutDirection, environment.layoutDirection))
                let size = host.sizeThatFits(in: CGSize(width: spec.width, height: .greatestFiniteMagnitude))
                host.rootView = AnyView(EmptyView())
                return max(0, spec.aligned(size.height))
            }
        }

        private func reconfigureVisibleChrome(_ id: ItemID) {
            guard let path = dataSource?.indexPath(for: id),
                  let cell = collectionView?.cellForItem(at: path) else { return }
            configureChrome(cell, id: id)
        }

        private static let replyTitleTop: CGFloat = 14
        private static let replyTitleBottom: CGFloat = 6

        private func configureChrome(_ cell: UICollectionViewCell, id: ItemID) {
            cell.contentConfiguration = UIHostingConfiguration {
                chromeContent(for: id).environment(\.self, environment)
            }.margins(.all, 0).minSize(height: 0)
        }

        @ViewBuilder
        private func chromeContent(for id: ItemID) -> some View {
            if let root = worker.thread, let chrome {
                if id == .header {
                    VStack(alignment: .leading, spacing: 0) {
                        Divider()
                        Text(chrome.count > 0 ? String(localized: "全部回复 \(chrome.count)") : String(localized: "全部回复"))
                            .font(.app(.footnote, weight: .medium))
                            .foregroundStyle(.primary.opacity(CommentLayout.emphasisOpacity))
                            .padding(.horizontal, CommentLayout.pageHorizontalInset)
                            .lineLimit(1)
                            .padding(.top, Self.replyTitleTop).padding(.bottom, Self.replyTitleBottom)
                    }
                } else if chrome.loading {
                    LoadingTaskAnchor().frame(maxWidth: .infinity).padding(CommentLayout.paginationFooterPadding)
                } else if chrome.waiting {
                    EmptyView()
                } else if let error = chrome.error {
                    let viewModel = worker.viewModel
                    InlineLoadFailure(title: chrome.isEmpty ? "回复加载失败" : "无法加载更多回复", message: error) {
                        Task { await viewModel.retryReplies(for: root) }
                    }
                } else if chrome.isEmpty {
                    ContentUnavailableView("还没有回复", systemImage: "bubble.left").padding(.vertical, 40)
                }
            } else if id == .header {
                if let message = chrome?.error, chrome?.isEmpty == false, chrome?.reloadFailed == true {
                    CommentListLoadFailure(viewModel: worker.viewModel, message: message)
                }
            } else {
                CommentListFooter(viewModel: worker.viewModel)
            }
        }

        @objc private func refreshPulled(_ control: UIRefreshControl) {
            let model = worker.viewModel
            Task { await model.refresh(); control.endRefreshing() }
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            updateMinimumHeightInset()
            worker.onOffsetChanged?(scrollView.contentOffset.y)
        }

        func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell,
                            forItemAt indexPath: IndexPath) {
            updateMinimumHeightInset()
            guard let cell = cell as? NativeCommentCell,
                  let id = dataSource?.itemIdentifier(for: indexPath)?.commentID else { return }
            guard pageSelected else { return }
            prefetch.willDisplay(cellID: ObjectIdentifier(cell), at: indexPath, id: id)
            cell.willDisplay(pipeline: environment.imagePipeline)
            schedulePagination(entering: id)
        }

        func collectionView(_ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell,
                            forItemAt indexPath: IndexPath) {
            let id = ObjectIdentifier(cell)
            prefetch.didEndDisplaying(cellID: id)
            // UIKit may redisplay a prepared cell without running its registration again.
            // Its background layout is still useful. Image consumers are tied to visibility.
            (cell as? NativeCommentCell)?.endDisplaying()
        }

        private func schedulePagination(entering id: Int? = nil) {
            let model = worker.viewModel
            guard pageSelected, pagination == nil, let collectionView, let dataSource else { return }
            let tail: [CommentRowModel]
            if let root = worker.thread {
                guard model.hasMoreReplies(root), !model.isLoadingReplies(root), model.replyErrors[root.id] == nil else { return }
                tail = Array(rows.dropFirst().suffix(3))
            } else {
                guard model.hasMore, !model.isLoading, !model.isRefreshing, !model.isLoadingMore, model.errorMessage == nil else { return }
                tail = Array(rows.suffix(CommentsViewModel.paginationWindow))
            }
            let visible = id.map { [$0] } ?? collectionView.indexPathsForVisibleItems.compactMap {
                dataSource.itemIdentifier(for: $0)?.commentID
            }
            guard let comment = tail.last(where: { visible.contains($0.comment.id) })?.comment else { return }
            pagination = Task { [weak self, root = worker.thread] in
                if let root { await model.loadMoreRepliesIfNeeded(current: comment, root: root) }
                else { await model.loadMoreIfNeeded(current: comment) }
                guard !Task.isCancelled else { return }
                self?.pagination = nil
            }
        }

        func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
            guard pageSelected else { return }
            let spec = appliedEnvironment ?? geometryEnvironment()
            let fallbackRows = CommentCollectionView.deduplicatedRows(worker.rows)
            for path in indexPaths {
                let id = dataSource?.itemIdentifier(for: path)?.commentID
                let index = id.flatMap { indices[$0] }
                let row: CommentRowModel
                if let index { row = rows[index]; schedulePagination(entering: row.comment.id) }
                else if !(collectionView is CommentCollectionScrollView), fallbackRows.indices.contains(path.item - 1) {
                    row = fallbackRows[path.item - 1]
                } else { continue }
                prefetch.prefetch(at: path, row: row, environment: spec, store: environment.commentEmoteStore,
                                  pipeline: environment.imagePipeline, geometry: index.map { rowGeometries[$0] })
            }
        }

        func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
            prefetch.cancel(at: indexPaths)
        }
    }
}
