import NeoBiliDomain
import SwiftUI
import UIKit

extension EnvironmentValues {
    @Entry var commentBottomInset: CGFloat = 0
    @Entry var commentComposerScrollEdge: CommentComposerScrollEdge? = nil
    /// 用引用盒子而不是裸闭包，见 `EnvironmentAction` 的说明。
    @Entry var replyToComment: EnvironmentAction<Comment>? = nil
}

extension View {
    @ViewBuilder
    func commentComposer(viewModel: CommentsViewModel, root: Comment? = nil, enabled: Bool = true,
                         usesNativeScrollEdge: Bool = false) -> some View {
        if enabled {
            modifier(CommentComposerHost(viewModel: viewModel, root: root, usesNativeScrollEdge: usesNativeScrollEdge))
        } else {
            self
        }
    }
}

private struct CommentComposerHost: ViewModifier {
    @Environment(\.applicationServices) private var services
    let viewModel: CommentsViewModel
    let root: Comment?
    let usesNativeScrollEdge: Bool
    @Environment(AccountStore.self) private var account
    @Environment(ActionFeedback.self) private var feedback
    @Environment(\.commentBottomInset) private var bottomInset
    private var savedDraft: CommentDraft { viewModel.commentDraft(root: root?.rpid ?? 0) }
    @State private var sending = false
    @State private var sendError: String?
    @State private var editing = false
    @State private var replyAction = EnvironmentAction<Comment> { _ in }
    @State private var scrollEdge = CommentComposerScrollEdge()

    // 键盘收起时适当进入底部安全区；编辑时恢复避让，不侵入键盘。
    private var inputBottomInset: CGFloat {
        editing ? bottomInset : max(0, bottomInset - 10)
    }

    private var destination: CommentReplyTarget? {
        savedDraft.target ?? root.map { CommentReplyTarget(root: $0.rpid, parent: $0.rpid, name: $0.member.uname) }
    }

    func body(content: Content) -> some View {
        // 输入栏以底部安全区的形式叠在列表上：列表内容从玻璃下面滑过，
        // 滚动到底时又能停在输入栏上方。安全区随输入栏高度在同一次布局里更新，
        // 多行草稿、回复提示或发送错误让它变高时，不需要先测量高度再回填边距。
        content
            .environment(\.commentComposerScrollEdge, usesNativeScrollEdge ? scrollEdge : nil)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                inputBar
                    .padding(.bottom, inputBottomInset)
            }
            .environment(\.replyToComment, replyAction)
            // 处理闭包记着当前的草稿和楼层；换视频（换评论模型、换草稿）或换楼层时重新装一次。
            // 旧草稿被旧闭包持有，新草稿不会和它撞上同一个对象标识。
            .onChange(of: ReplyHandlerKey(draft: ObjectIdentifier(savedDraft), root: root?.rpid), initial: true) {
                installReplyHandler()
            }
            .onChange(of: account.sessionID) {
                viewModel.clearCommentDrafts()
                sendError = nil
                editing = false
            }
    }

    private struct ReplyHandlerKey: Equatable {
        let draft: ObjectIdentifier
        let root: Int?
    }

    private func installReplyHandler() {
        replyAction.setHandler { [sending = $sending, draft = savedDraft,
                                  rootID = root?.rpid, editing = $editing] comment in
            guard !sending.wrappedValue else { return }
            draft.target = CommentReplyTarget(root: rootID ?? comment.rpid,
                                             parent: comment.rpid, name: comment.member.uname)
            editing.wrappedValue = true
        }
    }

    @ViewBuilder
    private var inputBar: some View {
        // Observe the text in this layout too, so draft growth remeasures the native host.
        let bar = CommentInputBar(draft: savedDraft, text: savedDraft.text, destination: destination,
                                  isLoggedIn: account.isLoggedIn, sending: sending, sendError: sendError,
                                  editing: $editing, send: send)
        if usesNativeScrollEdge {
            NativeCommentInputBar(content: bar, scrollEdge: scrollEdge)
        } else {
            bar
        }
    }

    private func send() {
        guard account.isLoggedIn else { sendError = String(localized: "请先登录"); return }
        let message = savedDraft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sending, !message.isEmpty else { return }
        guard message.count <= 1000 else { sendError = String(localized: "评论不能超过1000字"); return }
        let reply = destination
        let session = account.sessionID
        sending = true
        sendError = nil
        Task { @MainActor in
            defer { sending = false }
            do {
                let result = try await services.comment.sendComment(oid: viewModel.oid, type: viewModel.type,
                    message: message, root: reply?.root ?? 0, parent: reply?.parent ?? 0)
                guard session == account.sessionID else { return }
                viewModel.acceptSubmission(result.reply, root: reply?.root)
                savedDraft.text = ""
                savedDraft.target = nil
                editing = false
                feedback.show(result.successToast ?? String(localized: "发送成功"))
            } catch {
                guard session == account.sessionID else { return }
                sendError = error.localizedDescription
            }
        }
    }
}

private struct CommentInputBar: View {
    let draft: CommentDraft
    let text: String
    let destination: CommentReplyTarget?
    let isLoggedIn: Bool
    let sending: Bool
    let sendError: String?
    @Binding var editing: Bool
    let send: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Bool

    var body: some View {
        GlassEffectContainer(spacing: 0) {
            HStack(alignment: .bottom, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    if let destination {
                        HStack {
                            Text("回复 @\(destination.name)")
                                .font(.app(.caption))
                                .foregroundStyle(.secondary)
                            Spacer()
                            if draft.target != nil {
                                Button("取消") { draft.target = nil }
                                    .font(.app(.caption))
                                    .disabled(sending)
                            }
                        }
                    }
                    if let sendError {
                        Text(sendError).font(.app(.caption)).foregroundStyle(.red)
                    }
                    TextField(isLoggedIn ? "写下你的评论…" : "登录后发表评论",
                              text: Binding(get: { draft.text }, set: { draft.text = $0 }), axis: .vertical)
                        .lineLimit(1...4)
                        .textFieldStyle(.plain)
                        .focused($focused)
                        .disabled(sending)
                        .accessibilityLabel(destination == nil ? "评论内容" : "回复内容")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: 48)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))

                if focused {
                    Button(action: send) {
                        Image(systemName: "arrow.up")
                            .font(.app(.headline))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(CommentSendButtonStyle())
                    .disabled(sending || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("发送评论")
                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .trailing)))
                }
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: focused)
        .onChange(of: editing, initial: true) { _, editing in focused = editing }
        .onChange(of: focused) { _, focused in editing = focused }
        .background {
            CommentOutsideTapObserver(enabled: focused) { focused = false }
        }
        .padding(.horizontal, 24)
        .padding(.top, 8)
        .padding(.bottom, 2)
    }
}

private struct NativeCommentInputBar: UIViewControllerRepresentable {
    let content: CommentInputBar
    let scrollEdge: CommentComposerScrollEdge

    struct Root: View {
        let content: CommentInputBar
        let environment: EnvironmentValues

        var body: some View { content.environment(\.self, environment) }
    }

    func makeCoordinator() -> CommentComposerScrollEdge { scrollEdge }

    func makeUIViewController(context: Context) -> UIHostingController<Root> {
        let host = UIHostingController(rootView: Root(content: content, environment: context.environment))
        // The outer inset already follows the keyboard and device safe areas.
        host.safeAreaRegions = []
        host.sizingOptions = .intrinsicContentSize
        host.view.backgroundColor = .clear
        context.coordinator.setContainer(host.view)
        return host
    }

    func updateUIViewController(_ host: UIHostingController<Root>, context: Context) {
        host.rootView = Root(content: content, environment: context.environment)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiViewController host: UIHostingController<Root>, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        return host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
    }

    static func dismantleUIViewController(_ host: UIHostingController<Root>, coordinator: CommentComposerScrollEdge) {
        coordinator.removeContainer(host.view)
    }
}

/// A composer and its collection register independently, including when a reply sheet covers the video.
@MainActor
final class CommentComposerScrollEdge {
    private weak var container: UIView?
    private weak var collection: UICollectionView?
    private let interaction = UIScrollEdgeElementContainerInteraction()
    private var previousEdge: (style: UIScrollEdgeEffect.Style, isHidden: Bool)?

    func setContainer(_ view: UIView) {
        disconnect()
        container = view
        connect()
    }

    func removeContainer(_ view: UIView) {
        guard container === view else { return }
        disconnect()
        container = nil
    }

    func setCollection(_ view: UICollectionView) {
        disconnect()
        collection = view
        connect()
    }

    func removeCollection(_ view: UICollectionView) {
        guard collection === view else { return }
        disconnect()
        collection = nil
    }

    private func connect() {
        guard let container, let collection else { return }
        let edge = collection.bottomEdgeEffect
        previousEdge = (edge.style, edge.isHidden)
        edge.style = .soft
        edge.isHidden = false
        interaction.scrollView = collection
        interaction.edge = .bottom
        container.addInteraction(interaction)
    }

    private func disconnect() {
        interaction.view?.removeInteraction(interaction)
        if let edge = interaction.scrollView?.bottomEdgeEffect, let previousEdge {
            edge.style = previousEdge.style
            edge.isHidden = previousEdge.isHidden
        }
        interaction.scrollView = nil
        previousEdge = nil
    }
}

/// 编辑时接住输入栏外的首次点击，避免收起键盘的同时触发底层按钮。
private struct CommentOutsideTapObserver: UIViewRepresentable {
    let enabled: Bool
    let onOutside: () -> Void
    func makeUIView(context: Context) -> Observer { Observer() }
    func updateUIView(_ view: Observer, context: Context) {
        view.onOutside = onOutside
        view.setEnabled(enabled)
    }
    static func dismantleUIView(_ view: Observer, coordinator: ()) { view.detach() }

    final class Observer: UIView {
        var onOutside: (() -> Void)?
        private var editing = false
        private lazy var shield: DismissShield = {
            let control = DismissShield()
            control.owner = self
            control.backgroundColor = .clear
            control.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            control.addTarget(self, action: #selector(dismissInput), for: .touchUpInside)
            control.isAccessibilityElement = true
            control.accessibilityLabel = String(localized: "收起评论输入")
            control.accessibilityTraits = .button
            return control
        }()

        func setEnabled(_ enabled: Bool) {
            editing = enabled
            updateShield()
        }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            updateShield()
        }
        private func updateShield() {
            guard editing, let window else { detach(); return }
            if shield.superview !== window {
                shield.removeFromSuperview()
                shield.frame = window.bounds
                window.addSubview(shield)
            }
        }
        func detach() { shield.removeFromSuperview() }
        @objc private func dismissInput() { onOutside?() }
    }

    private final class DismissShield: UIControl {
        weak var owner: Observer?
        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            guard let owner, owner.window != nil else { return false }
            let inputFrame = owner.convert(owner.bounds, to: self)
            // 输入框、发送按钮以及其下方的系统键盘仍正常接收触摸。
            guard !inputFrame.contains(point), point.y < inputFrame.maxY else { return false }
            return super.point(inside: point, with: event)
        }
        override func accessibilityActivate() -> Bool {
            sendActions(for: .touchUpInside)
            return true
        }
    }
}

/// 与单行输入框共用 48pt 外径，不叠加系统 controlSize 的额外内边距。
private struct CommentSendButtonStyle: ButtonStyle {
    @Environment(\.appThemeColor) private var themeColor
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(width: 48, height: 48)
            .foregroundStyle(isEnabled ? Color.white : Color.secondary)
            .glassEffect(.regular.tint(isEnabled ? themeColor : Color.clear).interactive(), in: Circle())
            .contentShape(Circle())
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
    }
}
