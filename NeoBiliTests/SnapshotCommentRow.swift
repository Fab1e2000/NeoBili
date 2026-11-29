import NeoBiliDomain
import SwiftUI
@testable import NeoBili

/// 布局测试用真实评论行渲染模型当前的快照。
struct SnapshotCommentRow: View {
    let comment: Comment
    let viewModel: CommentsViewModel
    var showsReplies = true
    var root: Comment? = nil

    var body: some View {
        CommentRow(model: viewModel.rowModel(for: comment, root: root, showsReplies: showsReplies),
                   actions: CommentRowActions(viewModel: viewModel))
    }
}
