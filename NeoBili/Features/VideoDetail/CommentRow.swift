import SwiftUI
import UIKit

/// Hosts the shared native comment renderer inside the dynamic detail scroll view.
struct CommentRow: UIViewRepresentable, Equatable {
    let model: CommentRowModel
    let actions: CommentRowActions
    @Environment(AccountStore.self) private var account
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appThemeColor) private var appThemeColor
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.legibilityWeight) private var legibilityWeight

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.model == rhs.model && lhs.actions === rhs.actions
    }

    func makeUIView(context: Context) -> Host { Host() }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Host, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let geometry = CommentRowGeometry.prepared(model, environment: context.environment.commentGeometry(width: width))
        return CGSize(width: width, height: geometry.totalHeight)
    }

    func updateUIView(_ host: Host, context: Context) {
        let environment = context.environment
        let commands = NativeCommentActions(
            author: { environment.openCommentAuthor?($0) },
            link: { url in
                if let time = CommentTimeLinks.seconds(from: url) { environment.commentTimeJump?(time) }
                else { environment.openURL(url) }
            },
            like: { [account] in actions.toggleLike($0, isLoggedIn: account.isLoggedIn) },
            reply: { environment.replyToComment?($0) },
            expand: { comment in withAnimation(.easeInOut(duration: 0.2)) { actions.toggleExpansion(comment) } },
            thread: { environment.openCommentThread($0) },
            picture: { environment.openImageViewer($0) },
            menu: environment.commentMenuRegistry)
        host.configure = { cell, width in
            let geometry = CommentRowGeometry.prepared(model, environment: environment.commentGeometry(width: width))
            cell.configure(row: model, layout: geometry, actions: commands,
                           store: environment.commentEmoteStore, pipeline: environment.imagePipeline)
            if cell.window != nil { cell.willDisplay(pipeline: environment.imagePipeline) }
        }
        host.setNeedsLayout()
    }

    static func dismantleUIView(_ host: Host, coordinator: ()) {
        host.configure = nil
        host.cell.prepareForReuse()
    }

    final class Host: UIView {
        let cell = NativeCommentCell(frame: .zero)
        var configure: ((NativeCommentCell, CGFloat) -> Void)? { didSet { renderedWidth = nil } }
        private var renderedWidth: CGFloat?

        override init(frame: CGRect) {
            super.init(frame: frame)
            addSubview(cell)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { cell.endDisplaying() }
            renderedWidth = nil
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            cell.frame = bounds
            guard bounds.width > 0, renderedWidth != bounds.width else { return }
            renderedWidth = bounds.width
            configure?(cell, bounds.width)
        }
    }
}
