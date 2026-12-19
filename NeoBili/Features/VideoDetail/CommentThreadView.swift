import NeoBiliDomain
import SwiftUI

/// @Entry 的默认值在每次读取时都会求值，类类型会因此被反复分配；
/// 兜底动作共用这一个全局实例（没有 host 接住时的空操作）。
/// 实例本身从不被改写（真正的动作都在 host 各自的盒子上），按非隔离常量处理。
nonisolated(unsafe) private let unhostedCommentThreadAction = EnvironmentAction<Comment> { _ in }

extension EnvironmentValues {
    /// 打开某条评论的单独页面。由最近的一个 `commentThreadHost(viewModel:)` 接住。
    /// 用引用盒子而不是裸闭包，见 `EnvironmentAction` 的说明。
    @Entry var openCommentThread = unhostedCommentThreadAction
}

extension View {
    /// 在这一屏挂一个楼中楼页面。评论列表里的任何一行都能通过
    /// `@Environment(\.openCommentThread)` 把它推出来。
    ///
    /// 回复单独呈现；它自己的导航栈用于打开评论者主页。
    func commentThreadHost(viewModel: CommentsViewModel) -> some View {
        modifier(CommentThreadHost(viewModel: viewModel))
    }
}

private struct CommentThreadHost: ViewModifier {
    let viewModel: CommentsViewModel
    @State private var root: Comment?
    @State private var openAction = EnvironmentAction<Comment> { _ in }

    func body(content: Content) -> some View {
        content
            .environment(\.openCommentThread, openAction)
            .onAppear {
                openAction.setHandler { [root = $root] in root.wrappedValue = $0 }
            }
            .sheet(item: $root) { comment in
                CommentThreadView(root: comment, viewModel: viewModel)
                    .environment(\.commentBottomInset, 0)
                    .appTextSize()
            }
    }
}

/// 根评论与全部回复共用视频评论区的原生列表和滚动资源生命周期。
struct CommentThreadView: View {
    let root: Comment
    let viewModel: CommentsViewModel

    @State private var projection = CommentThreadRows()
    @Environment(\.dismiss) private var dismiss
    @Environment(NowPlayingStore.self) private var nowPlaying
    @Environment(ActionFeedback.self) private var feedback
    @Environment(\.searchTabNavigation) private var searchTabNavigation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(root: Comment, viewModel: CommentsViewModel) {
        self.root = root
        self.viewModel = viewModel
    }

    var body: some View {
        let rows = projection.rows(root: root, model: viewModel)
        NavigationStack {
            // 顶部下拉由系统接管：回复列表不安装刷新控件。
            GeometryReader { viewport in
                // Bridge the composer's safe area to UIKit in the same layout pass.
                CommentCollectionView(viewModel: viewModel, rows: rows, rowsRevision: projection.revision, scrollRevision: 0,
                                      threadChange: projection.change,
                                      animatesRemoval: !reduceMotion, thread: root,
                                      composerBottomInset: viewport.safeAreaInsets.bottom)
                    .ignoresSafeArea(edges: .bottom)
            }
            .commentMenuHost(viewModel: viewModel, nativeList: true)
            .background(Color(uiColor: .systemBackground))
            .commentComposer(viewModel: viewModel, root: root, usesNativeScrollEdge: true)
            .commentLinkHost(beforeOpeningVideo: { dismiss() })
            .commentAuthorHost()
            .navigationTitle("回复")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭", systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly)
                        .tint(.primary)
                }
            }
            .imageViewerHost()
        }
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(uiColor: .systemBackground))
        .task { await viewModel.loadRepliesIfNeeded(for: root) }
        .onChange(of: viewModel.deletedIDs.contains(root.id), initial: true) { _, deleted in
            if deleted { dismiss() }
        }
        .onChange(of: nowPlaying.descriptionScroll.id) { dismiss() }
        .onChange(of: nowPlaying.openEventRevision) { dismiss() }
        .onChange(of: nowPlaying.livePlayer.map(ObjectIdentifier.init)) { _, live in
            if live != nil { dismiss() }
        }
        .onChange(of: searchTabNavigation?.request?.id) { _, requestID in
            if requestID != nil { dismiss() }
        }
        .commentActionFeedback(viewModel, using: feedback)
        .actionFeedbackOverlay()
    }
}

/// One cache per presented thread. The sheet keeps reading the model's observable
/// inputs even on a hit, so a later mutation still invalidates the view.
@MainActor
final class CommentThreadRows {
    private struct Appearance {
        let expanded: Set<Int>
        let deleting: Set<Int>
        let pinned: Set<Int>
        let likes: [Int: Bool]
        let uploader: Int?

        @MainActor init(_ model: CommentsViewModel) {
            expanded = model.expandedIDs
            deleting = model.deletingIDs
            pinned = model.pinnedIDs
            likes = model.likeOverrides
            uploader = model.uploaderID
        }

        func changes(from old: Self) -> Set<Int> {
            var ids = expanded.symmetricDifference(old.expanded)
            ids.formUnion(deleting.symmetricDifference(old.deleting))
            ids.formUnion(pinned.symmetricDifference(old.pinned))
            if likes != old.likes {
                ids.formUnion(likes.keys.filter { likes[$0] != old.likes[$0] })
                ids.formUnion(old.likes.keys.filter { likes[$0] == nil })
            }
            return ids
        }
    }

    private var appearance: Appearance?
    private var replyRoot: Comment?
    private var replies: [Comment] = []
    private var result: [CommentRowModel] = []
    private var indices: [Int: Int] = [:]
    private(set) var revision = 0
    private(set) var change: CommentsViewModel.RowChange?

    func rows(root: Comment, model: CommentsViewModel) -> [CommentRowModel] {
        let current = model.currentRoot(root)
        let next = model.allReplies(for: root)
        let state = Appearance(model)
        let sameThread = replyRoot == root
        var changed = appearance.map { state.changes(from: $0) } ?? []
        if current != result.first?.comment { changed.insert(root.id) }

        func project(_ comment: Comment, parent: Comment?) -> CommentRowModel {
            return model.rowModel(for: comment, root: parent, showsReplies: false)
        }

        if sameThread, result.count == next.count + 1, next == replies {
            if state.uploader != appearance?.uploader {
                for row in result where row.isUploader != model.isUploader(row.comment) {
                    changed.insert(row.comment.id)
                }
            }
            changed = changed.filter { indices[$0] != nil }
            if !changed.isEmpty {
                for id in changed {
                    guard let index = indices[id] else { continue }
                    result[index] = project(index == 0 ? current : next[index - 1], parent: index == 0 ? nil : root)
                }
                change = .init(baseRevision: revision, changedIDs: changed, appendedCount: 0)
                revision += 1
            }
        } else {
            let oldCount = result.count
            var rows: [CommentRowModel] = []
            var positions: [Int: Int] = [:]
            func append(_ comment: Comment, parent: Comment?) {
                let id = comment.id
                positions[id] = rows.count
                if sameThread, !changed.contains(id), let index = indices[id],
                   result[index].comment == comment, result[index].isUploader == model.isUploader(comment) {
                    rows.append(result[index])
                } else {
                    if indices[id] != nil { changed.insert(id) }
                    rows.append(project(comment, parent: parent))
                }
            }
            append(current, parent: nil)
            for reply in next { append(reply, parent: root) }
            let appendedOnly = sameThread && oldCount > 0 && rows.count >= oldCount
                && result.indices.allSatisfy { result[$0].comment.id == rows[$0].comment.id }
            change = appendedOnly
                ? .init(baseRevision: revision, changedIDs: changed, appendedCount: rows.count - oldCount) : nil
            result = rows
            indices = positions
            revision += 1
        }
        replyRoot = root
        replies = next
        appearance = state
        return result
    }
}
