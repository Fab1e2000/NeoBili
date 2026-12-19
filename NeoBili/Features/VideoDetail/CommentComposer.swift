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

    /// 在纯 SwiftUI `ScrollView` 评论区里把外层滚动视图登记给输入栏，供编辑态轻点列表收起键盘。
    func commentScrollDismissHost() -> some View {
        background {
            CommentScrollDismissProbe()
                .allowsHitTesting(false)
        }
    }
}

private struct CommentFocusRequest: Equatable {
    var revision = 0
    var isFocused = false

    mutating func send(_ focused: Bool) {
        revision &+= 1
        isFocused = focused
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
    @State private var focusRequest = CommentFocusRequest()
    @State private var replyAction = EnvironmentAction<Comment> { _ in }
    @State private var scrollEdge = CommentComposerScrollEdge()

    private var destination: CommentReplyTarget? {
        savedDraft.target ?? root.map { CommentReplyTarget(root: $0.rpid, parent: $0.rpid, name: $0.member.uname) }
    }

    private var configuredScrollEdge: CommentComposerScrollEdge {
        scrollEdge.usesEdgeInteraction = usesNativeScrollEdge
        return scrollEdge
    }

    func body(content: Content) -> some View {
        // 输入栏以底部安全区的形式叠在列表上：列表内容从玻璃下面滑过，
        // 滚动到底时又能停在输入栏上方。安全区随输入栏高度在同一次布局里更新，
        // 多行草稿、回复提示或发送错误让它变高时，不需要先测量高度再回填边距。
        content
            .environment(\.commentComposerScrollEdge, configuredScrollEdge)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                inputBar
                    .padding(.bottom, bottomInset)
            }
            .environment(\.replyToComment, replyAction)
            .onAppear {
                scrollEdge.onDismissTap = { [focusRequest = $focusRequest, scrollEdge] in
                    scrollEdge.setEditing(false)
                    focusRequest.wrappedValue.send(false)
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
            }
            .onDisappear {
                scrollEdge.setEditing(false)
            }
            // 处理闭包记着当前的草稿和楼层；换视频（换评论模型、换草稿）或换楼层时重新装一次。
            // 旧草稿被旧闭包持有，新草稿不会和它撞上同一个对象标识。
            .onChange(of: ReplyHandlerKey(draft: ObjectIdentifier(savedDraft), root: root?.rpid), initial: true) {
                sendError = nil
                installReplyHandler()
            }
            .onChange(of: savedDraft.text) {
                if sendError != nil { sendError = nil }
            }
            .onChange(of: account.sessionID) {
                viewModel.clearCommentDrafts()
                sendError = nil
                focusRequest.send(false)
            }
    }

    private struct ReplyHandlerKey: Equatable {
        let draft: ObjectIdentifier
        let root: Int?
    }

    private func installReplyHandler() {
        replyAction.setHandler { [sending = $sending, draft = savedDraft,
                                  rootID = root?.rpid, focusRequest = $focusRequest,
                                  account, feedback] comment in
            guard account.isLoggedIn else {
                feedback.show(String(localized: "请先登录"))
                return
            }
            guard !sending.wrappedValue else { return }
            draft.target = CommentReplyTarget(root: rootID ?? comment.rpid,
                                             parent: comment.rpid, name: comment.member.uname)
            focusRequest.wrappedValue.send(true)
        }
    }

    @ViewBuilder
    private var inputBar: some View {
        // 在此层读取草稿文字和状态，使高度变化同步触发原生宿主重测尺寸。
        let bar = CommentInputBar(
            draft: savedDraft,
            text: savedDraft.text,
            destination: destination,
            isLoggedIn: account.isLoggedIn,
            sending: sending,
            sendError: sendError,
            focusRequest: focusRequest,
            onFocusChange: { scrollEdge.setEditing($0) },
            onRequireLogin: { feedback.show(String(localized: "请先登录")) },
            send: send
        )
        if usesNativeScrollEdge {
            NativeCommentInputBar(content: bar, scrollEdge: scrollEdge)
        } else {
            bar.background {
                CommentInputBarAnchorProbe(scrollEdge: scrollEdge)
                    .allowsHitTesting(false)
            }
        }
    }

    private func send() {
        guard account.isLoggedIn else {
            feedback.show(String(localized: "请先登录"))
            return
        }
        let message = savedDraft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sending, !message.isEmpty else { return }
        guard message.count <= CommentInputBar.maxLength else {
            sendError = String(localized: "评论不能超过 1000 字")
            return
        }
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
                focusRequest.send(false)
                AppHaptics.success()
                feedback.show(result.successToast ?? String(localized: "发送成功"))
            } catch {
                guard session == account.sessionID else { return }
                sendError = error.localizedDescription
            }
        }
    }
}

private struct CommentInputBar: View {
    static let maxLength = 1000
    static let counterThreshold = 900

    let draft: CommentDraft
    let text: String
    let destination: CommentReplyTarget?
    let isLoggedIn: Bool
    let sending: Bool
    let sendError: String?
    let focusRequest: CommentFocusRequest
    let onFocusChange: (Bool) -> Void
    let onRequireLogin: () -> Void
    let send: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Bool
    @Namespace private var glassNamespace

    private var trimmedText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var characterCount: Int { trimmedText.count }
    private var isOverLimit: Bool { characterCount > Self.maxLength }
    private var showsCounter: Bool { isLoggedIn && characterCount > Self.counterThreshold }
    private var showsSendButton: Bool {
        isLoggedIn && (focused || !trimmedText.isEmpty || sending)
    }

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(alignment: .bottom, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    if isLoggedIn, destination != nil || showsCounter {
                        HStack(spacing: 8) {
                            if let destination {
                                Text("回复 @\(destination.name)")
                                    .font(.app(.caption))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            if showsCounter {
                                Text(verbatim: "\(characterCount)/\(Self.maxLength)")
                                    .font(.app(.caption))
                                    .monospacedDigit()
                                    .foregroundStyle(isOverLimit ? .red : .secondary)
                            }
                            if destination != nil, draft.target != nil {
                                Button("取消") { draft.target = nil }
                                    .font(.app(.caption))
                                    .disabled(sending)
                            }
                        }
                    }
                    if isLoggedIn, let sendError {
                        Text(sendError)
                            .font(.app(.caption))
                            .foregroundStyle(.red)
                    }
                    if isLoggedIn {
                        TextField("写下你的评论…",
                                  text: Binding(
                                      get: { draft.text },
                                      set: { if !sending { draft.text = $0 } }
                                  ),
                                  axis: .vertical)
                            .font(.app(.body))
                            .lineLimit(1...4)
                            .textFieldStyle(.plain)
                            .focused($focused)
                            .accessibilityLabel(destination == nil ? "评论内容" : "回复内容")
                    } else {
                        Text("登录后发表评论")
                            .font(.app(.body))
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityLabel("登录后发表评论")
                            .accessibilityAddTraits(.isButton)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: 48)
                .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .onTapGesture {
                    if isLoggedIn {
                        if !focused { focused = true }
                    } else {
                        onRequireLogin()
                    }
                }
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .glassEffectID("composer", in: glassNamespace)

                if showsSendButton {
                    Button(action: send) {
                        if sending {
                            ProgressView()
                                .tint(.white)
                                .frame(width: 24, height: 24)
                        } else {
                            Image(systemName: "arrow.up")
                                .font(.app(.headline))
                                .frame(width: 24, height: 24)
                        }
                    }
                    .buttonStyle(CommentSendButtonStyle(keepsAccentFill: sending, namespace: glassNamespace))
                    .disabled(sending || trimmedText.isEmpty || isOverLimit)
                    .accessibilityLabel("发送评论")
                }
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: showsSendButton)
        .onChange(of: focusRequest) { _, request in
            applyFocus(request)
        }
        .onChange(of: focused, initial: true) { _, isFocused in
            onFocusChange(isFocused)
        }
        .onDisappear {
            onFocusChange(false)
        }
        .padding(.horizontal, CommentLayout.pageHorizontalInset)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    private func applyFocus(_ request: CommentFocusRequest) {
        guard isLoggedIn || !request.isFocused else {
            focused = false
            return
        }
        focused = request.isFocused
        if request.isFocused {
            // 弹层首帧或原生宿主刚挂载时 UIKit 可能忽略首次聚焦请求，在下一轮主线程补齐。
            let expectedRevision = request.revision
            Task { @MainActor in
                guard focusRequest.revision == expectedRevision, focusRequest.isFocused, !focused else { return }
                focused = true
            }
        }
    }
}

private struct NativeCommentInputBar: UIViewControllerRepresentable {
    let content: CommentInputBar
    let scrollEdge: CommentComposerScrollEdge

    struct Root: View {
        let content: CommentInputBar
        let dynamicTypeSize: DynamicTypeSize
        let themeColor: Color
        let themeFillColor: Color
        let locale: Locale

        var body: some View {
            content
                .appFontStyle()
                .tint(themeColor)
                .environment(\.dynamicTypeSize, min(dynamicTypeSize, .xxxLarge))
                .environment(\.appThemeColor, themeColor)
                .environment(\.appThemeFillColor, themeFillColor)
                .environment(\.locale, locale)
        }
    }

    func makeCoordinator() -> CommentComposerScrollEdge { scrollEdge }

    func makeUIViewController(context: Context) -> UIHostingController<Root> {
        let host = UIHostingController(rootView: makeRoot(environment: context.environment))
        // 外层安全区已跟随键盘与设备底栏，宿主内部不再重复叠加。
        host.safeAreaRegions = []
        host.sizingOptions = .intrinsicContentSize
        host.view.backgroundColor = .clear
        context.coordinator.setContainer(host.view)
        return host
    }

    func updateUIViewController(_ host: UIHostingController<Root>, context: Context) {
        host.rootView = makeRoot(environment: context.environment)
        context.coordinator.syncDismissShield()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiViewController host: UIHostingController<Root>, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        return host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
    }

    static func dismantleUIViewController(_ host: UIHostingController<Root>, coordinator: CommentComposerScrollEdge) {
        coordinator.removeContainer(host.view)
    }

    private func makeRoot(environment: EnvironmentValues) -> Root {
        Root(
            content: content,
            dynamicTypeSize: environment.dynamicTypeSize,
            themeColor: environment.appThemeColor,
            themeFillColor: environment.appThemeFillColor,
            locale: environment.locale
        )
    }
}

/// 连接评论输入栏与其所属滚动列表：维护底部柔化滚动边缘，并在编辑态拦截输入栏外全部点击以收起键盘。
@MainActor
final class CommentComposerScrollEdge {
    var usesEdgeInteraction = false
    var onDismissTap: (() -> Void)?
    private weak var container: UIView?
    private weak var scrollView: UIScrollView?
    private let interaction = UIScrollEdgeElementContainerInteraction()
    private var previousEdge: (style: UIScrollEdgeEffect.Style, isHidden: Bool)?
    private var isEditing = false
    private lazy var dismissShield: ComposerDismissShieldView = {
        let view = ComposerDismissShieldView(frame: .zero)
        view.onDismiss = { [weak self] in self?.handleDismissTap() }
        return view
    }()

    func setEditing(_ editing: Bool) {
        if isEditing != editing {
            isEditing = editing
        }
        syncDismissShield()
    }

    func setContainer(_ view: UIView) {
        disconnectEdge()
        container = view
        connectEdge()
        syncDismissShield()
    }

    func removeContainer(_ view: UIView) {
        guard container === view else { return }
        disconnectEdge()
        container = nil
        syncDismissShield()
    }

    func setCollection(_ view: UICollectionView) {
        setScrollView(view)
    }

    func removeCollection(_ view: UICollectionView) {
        removeScrollView(view)
    }

    func setScrollView(_ view: UIScrollView) {
        guard scrollView !== view else { return }
        disconnectEdge()
        scrollView = view
        connectEdge()
    }

    func removeScrollView(_ view: UIScrollView) {
        guard scrollView === view else { return }
        disconnectEdge()
        scrollView = nil
    }

    private func connectEdge() {
        guard usesEdgeInteraction, let container, let scrollView else { return }
        let edge = scrollView.bottomEdgeEffect
        previousEdge = (edge.style, edge.isHidden)
        edge.style = .soft
        edge.isHidden = false
        interaction.scrollView = scrollView
        interaction.edge = .bottom
        container.addInteraction(interaction)
    }

    private func disconnectEdge() {
        interaction.view?.removeInteraction(interaction)
        if let edge = interaction.scrollView?.bottomEdgeEffect, let previousEdge {
            edge.style = previousEdge.style
            edge.isHidden = previousEdge.isHidden
        }
        interaction.scrollView = nil
        previousEdge = nil
    }

    func syncDismissShield() {
        guard isEditing, let container, let host = shieldHostView(for: container) else {
            dismissShield.inputContainer = nil
            dismissShield.removeFromSuperview()
            return
        }
        dismissShield.inputContainer = container
        if dismissShield.superview !== host {
            dismissShield.removeFromSuperview()
            dismissShield.frame = host.bounds
            host.addSubview(dismissShield)
        } else {
            dismissShield.frame = host.bounds
            host.bringSubviewToFront(dismissShield)
        }
    }

    private func shieldHostView(for container: UIView) -> UIView? {
        guard let window = container.window else { return nil }
        // 挂在当前页面或弹层对应的顶层 window 子视图上：既能完整拦截视频区、顶栏和评论列表，
        // 又不遮挡系统键盘及挂在 window 最上层的编辑菜单/系统弹窗。
        var cursor: UIView = container
        while let parent = cursor.superview, parent !== window {
            cursor = parent
        }
        return cursor
    }

    private func handleDismissTap() {
        onDismissTap?()
    }
}

final class ComposerDismissShieldView: UIView {
    weak var inputContainer: UIView?
    var onDismiss: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleDismiss))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        addGestureRecognizer(tap)
        addGestureRecognizer(pan)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if let container = inputContainer, container.window != nil {
            let pointInContainer = convert(point, to: container)
            if container.bounds.insetBy(dx: 0, dy: -8).contains(pointInContainer) {
                return nil
            }
        }
        return super.hitTest(point, with: event)
    }

    @objc private func handleDismiss() {
        onDismiss?()
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        if gesture.state == .began {
            onDismiss?()
        }
    }
}

/// 纯 SwiftUI 评论输入栏（如动态详情）的宿主锚点：把输入栏实际区域提供给收起遮罩。
private struct CommentInputBarAnchorProbe: UIViewRepresentable {
    let scrollEdge: CommentComposerScrollEdge

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.scrollEdge = scrollEdge
        return view
    }

    func updateUIView(_ view: AnchorView, context: Context) {
        view.scrollEdge = scrollEdge
        scrollEdge.setContainer(view)
    }

    static func dismantleUIView(_ view: AnchorView, coordinator: ()) {
        view.scrollEdge?.removeContainer(view)
        view.scrollEdge = nil
    }

    final class AnchorView: UIView {
        weak var scrollEdge: CommentComposerScrollEdge?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                scrollEdge?.setContainer(self)
            } else {
                scrollEdge?.removeContainer(self)
            }
        }
    }
}

private struct CommentScrollDismissProbe: UIViewRepresentable {
    @Environment(\.commentComposerScrollEdge) private var scrollEdge

    func makeUIView(context: Context) -> ProbeView { ProbeView() }

    func updateUIView(_ view: ProbeView, context: Context) {
        view.update(edge: scrollEdge)
    }

    static func dismantleUIView(_ view: ProbeView, coordinator: ()) {
        view.detach()
    }

    final class ProbeView: UIView {
        private weak var edge: CommentComposerScrollEdge?
        private weak var attachedScroll: UIScrollView?

        func update(edge: CommentComposerScrollEdge?) {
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

        private func attachIfNeeded() {
            guard let edge, window != nil else { return }
            var cursor = superview
            while let current = cursor {
                if let scroll = current as? UIScrollView {
                    if attachedScroll !== scroll {
                        if let old = attachedScroll { edge.removeScrollView(old) }
                        attachedScroll = scroll
                        edge.setScrollView(scroll)
                    }
                    return
                }
                cursor = current.superview
            }
        }

        func detach() {
            if let attachedScroll { edge?.removeScrollView(attachedScroll) }
            attachedScroll = nil
        }
    }
}

/// 与单行输入框共用 48pt 外径，不叠加系统 controlSize 的额外内边距。
private struct CommentSendButtonStyle: ButtonStyle {
    var keepsAccentFill = false
    let namespace: Namespace.ID
    @Environment(\.appThemeFillColor) private var themeFillColor
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let active = isEnabled || keepsAccentFill
        configuration.label
            .frame(width: 48, height: 48)
            .foregroundStyle(active ? Color.white : Color.secondary)
            .glassEffect(.regular.tint(active ? themeFillColor : Color.clear).interactive(), in: Circle())
            .glassEffectID("send", in: namespace)
            .contentShape(Circle())
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
    }
}
