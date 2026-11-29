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
    func commentThreadHost(viewModel: CommentsViewModel, showsLoadingSkeleton: Bool = false) -> some View {
        modifier(CommentThreadHost(viewModel: viewModel, showsLoadingSkeleton: showsLoadingSkeleton))
    }
}

private struct CommentThreadHost: ViewModifier {
    let viewModel: CommentsViewModel
    let showsLoadingSkeleton: Bool
    @State private var root: Comment?
    @State private var openAction = EnvironmentAction<Comment> { _ in }

    func body(content: Content) -> some View {
        content
            .environment(\.openCommentThread, openAction)
            .onAppear {
                openAction.setHandler { [root = $root] in root.wrappedValue = $0 }
            }
            .sheet(item: $root) { comment in
                CommentThreadView(root: comment, viewModel: viewModel, showsLoadingSkeleton: showsLoadingSkeleton)
                    .environment(\.commentBottomInset, 0)
            }
    }
}

/// 根评论与全部回复共用视频评论区的原生列表和滚动资源生命周期。
struct CommentThreadView: View {
    let root: Comment
    let viewModel: CommentsViewModel
    let showsLoadingSkeleton: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(ActionFeedback.self) private var feedback
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(CardAnimationSettings.masterKey) private var cardAnimations = CardAnimationSettings.defaultValue

    init(root: Comment, viewModel: CommentsViewModel, showsLoadingSkeleton: Bool = false) {
        self.root = root
        self.viewModel = viewModel
        self.showsLoadingSkeleton = showsLoadingSkeleton
    }

    var body: some View {
        let current = viewModel.currentRoot(root)
        let rows = [viewModel.rowModel(for: current, root: nil, showsReplies: false)]
            + viewModel.allReplies(for: root).map { viewModel.rowModel(for: $0, root: root, showsReplies: false) }
        NavigationStack {
            // 顶部下拉由系统接管：回复列表不安装刷新控件。
            GeometryReader { viewport in
                // Bridge the composer's safe area to UIKit in the same layout pass.
                CommentCollectionView(viewModel: viewModel, rows: rows, rowsRevision: 0, scrollRevision: 0,
                                      animatesRemoval: cardAnimations && !reduceMotion, thread: root,
                                      showsReplySkeleton: showsLoadingSkeleton, threadBottomInset: viewport.safeAreaInsets.bottom)
                    .ignoresSafeArea(edges: .bottom)
            }
            .commentMenuHost(viewModel: viewModel, nativeList: true)
            .background(Color(uiColor: .systemBackground))
            .commentComposer(viewModel: viewModel, root: root)
            .commentAuthorHost()
            .navigationTitle("回复")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭", systemImage: "xmark") { dismiss() }
                }
            }
            .imageViewerHost()
            .commentLinkHost(beforeOpeningVideo: { dismiss() })
        }
        .presentationDragIndicator(.visible)
        .task { await viewModel.loadRepliesIfNeeded(for: root) }
        .onChange(of: viewModel.deletedIDs.contains(root.id), initial: true) { _, deleted in
            if deleted { dismiss() }
        }
        .onChange(of: viewModel.actionMessage) { _, message in
            guard let message else { return }
            feedback.show(message)
            viewModel.actionMessage = nil
        }
        .actionFeedbackOverlay()
    }
}
