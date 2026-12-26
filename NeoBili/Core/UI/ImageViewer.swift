import NeoBiliDomain
import SwiftUI
import UIKit

/// 图片查看器里的一张图。
struct ViewerImage: Identifiable, Hashable, Sendable {
    let url: URL?
    let pixelWidth: Int?
    let pixelHeight: Int?

    init(url: URL?, pixelWidth: Int? = nil, pixelHeight: Int? = nil) {
        self.url = url
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }

    var id: String { url?.absoluteString ?? "missing-image" }

    /// 已知图片尺寸时用于首帧对齐与超长图判断。
    var knownSize: CGSize? {
        guard let pixelWidth, let pixelHeight, pixelWidth > 0, pixelHeight > 0 else { return nil }
        return CGSize(width: pixelWidth, height: pixelHeight)
    }

    /// 宽高比极端细长的图片（条漫、长截图），用 `@960w_960h_1e` 会把宽度压糊，直接加载原图保证清晰阅读。
    var isLongImage: Bool {
        guard let pixelWidth, let pixelHeight, pixelWidth > 0, pixelHeight > 0 else { return false }
        return Double(pixelHeight) / Double(pixelWidth) > 2.5
    }

    // 仅转换 B 站公开图片 CDN；带查询参数的地址可能已签名，保持原样。
    var originalURL: URL? {
        guard let url, Self.canResize(url), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        parts.path = String(parts.path.split(separator: "@", maxSplits: 1)[0])
        return parts.url
    }

    var previewURL: URL? {
        if isLongImage { return originalURL }
        guard let originalURL, Self.canResize(originalURL),
              var parts = URLComponents(url: originalURL, resolvingAgainstBaseURL: false) else { return url }
        parts.path += "@960w_960h_1e_75q.webp"
        return parts.url
    }

    /// 列表缩略图使用的预览地址（超长图在信息流里仍走压缩缩略图，避免列表消耗过多流量与内存）。
    var gridThumbnailURL: URL? {
        guard let originalURL, Self.canResize(originalURL),
              var parts = URLComponents(url: originalURL, resolvingAgainstBaseURL: false) else { return url }
        if isLongImage {
            parts.path += "@960w_960h_1e_1c_75q.webp"
        } else {
            parts.path += "@960w_960h_1e_75q.webp"
        }
        return parts.url
    }

    static func canResize(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return (host == "hdslb.com" || host.hasSuffix(".hdslb.com"))
            && url.path.hasPrefix("/bfs/") && url.query == nil && url.fragment == nil
    }
}

/// 一次查看请求：一组图、起始序号、已加载的占位缩略图，以及每张图在原页面的视图来源（用于原地 zoom 进出）。
struct ImageViewerPayload: Identifiable {
    let images: [ViewerImage]
    let startIndex: Int
    let placeholders: [Int: UIImage]
    let sourceViewProvider: (@MainActor (Int) -> UIView?)?

    var id: String { "\(startIndex)-" + images.map(\.id).joined(separator: "|") }

    init(
        images: [ViewerImage],
        startIndex: Int = 0,
        placeholders: [Int: UIImage] = [:],
        sourceViewProvider: (@MainActor (Int) -> UIView?)? = nil
    ) {
        self.images = images
        self.startIndex = min(max(startIndex, 0), max(images.count - 1, 0))
        self.placeholders = placeholders
        self.sourceViewProvider = sourceViewProvider
    }

    init(
        urls: [URL?],
        startIndex: Int = 0,
        placeholders: [Int: UIImage] = [:],
        sourceViewProvider: (@MainActor (Int) -> UIView?)? = nil
    ) {
        self.init(
            images: urls.map { ViewerImage(url: $0) },
            startIndex: startIndex,
            placeholders: placeholders,
            sourceViewProvider: sourceViewProvider
        )
    }
}

/// @Entry 的默认值在每次读取时都会求值，类类型会因此被反复分配；
/// 兜底动作共用这一个全局实例（没有 host 接住时的空操作）。
/// 实例本身从不被改写（真正的动作都在 host 各自的盒子上），按非隔离常量处理。
nonisolated(unsafe) private let unhostedImageViewerAction = EnvironmentAction<ImageViewerPayload> { _ in }

struct ImageViewerMediaClient: Sendable {
    var saveToPhotos: @MainActor @Sendable (URL?, UIImage?) async -> ImageViewerMediaActions.SaveResult
    var copyToPasteboard: @MainActor @Sendable (URL?, UIImage?) async -> Bool

    static let live = Self(
        saveToPhotos: { file, fallback in
            await ImageViewerMediaActions.saveToPhotos(file: file, fallbackImage: fallback)
        },
        copyToPasteboard: { file, fallback in
            await ImageViewerMediaActions.copyToPasteboard(file: file, fallbackImage: fallback)
        }
    )
}

extension EnvironmentValues {
    /// 打开图片查看器。由最近的一个 `imageViewerHost()` 接住。
    /// 用引用盒子而不是裸闭包，见 `EnvironmentAction` 的说明。
    @Entry var openImageViewer = unhostedImageViewerAction
    @Entry var imageViewerFileAccess: ImageViewerFileAccess = .live
    @Entry var imageViewerMediaClient: ImageViewerMediaClient = .live
}

extension View {
    /// 在这一屏挂一个图片查看器。它下面的任何视图都能通过
    /// `@Environment(\.openImageViewer)` 打开它。
    ///
    /// 每一屏各挂各的，而不是全 App 共用一个：视频页和动态详情页本身就是
    /// 从根视图 present 出来的，图片查看器直接由当前所在屏幕承载。
    func imageViewerHost() -> some View {
        modifier(ImageViewerHost())
    }
}

private struct ImageViewerHost: ViewModifier {
    @Environment(\.imageViewerFileAccess) private var fileAccess
    @Environment(\.imageViewerMediaClient) private var mediaClient
    @State private var presenter = ImageViewerPresenter()
    @State private var openAction = EnvironmentAction<ImageViewerPayload> { _ in }

    func body(content: Content) -> some View {
        content
            .environment(\.openImageViewer, openAction)
            .background {
                ImageViewerAnchorBridge(
                    presenter: presenter,
                    fileAccess: fileAccess,
                    mediaClient: mediaClient
                )
                .allowsHitTesting(false)
            }
            .onAppear {
                openAction.setHandler { [presenter] payload in
                    presenter.present(payload)
                }
            }
    }
}

@MainActor
private final class ImageViewerPresenter {
    weak var anchorController: UIViewController?
    var fileAccess: ImageViewerFileAccess = .live
    var mediaClient: ImageViewerMediaClient = .live

    func present(_ payload: ImageViewerPayload) {
        guard let host = topmostPresenter() else { return }
        guard !(host is ImageViewerHostingController) else { return }

        let session = ImageViewerSession(selection: payload.startIndex)
        let viewer = ImageViewer(
            payload: payload,
            session: session,
            fileAccess: fileAccess,
            mediaClient: mediaClient
        )
        let controller = ImageViewerHostingController(rootView: viewer, payload: payload, session: session)
        session.dismiss = { [weak controller] in
            controller?.dismiss(animated: true)
        }
        host.present(controller, animated: true)
    }

    private func topmostPresenter() -> UIViewController? {
        var current = anchorController?.view.window?.rootViewController ?? anchorController
        while let presented = current?.presentedViewController, !presented.isBeingDismissed {
            current = presented
        }
        return current
    }
}

private struct ImageViewerAnchorBridge: UIViewControllerRepresentable {
    let presenter: ImageViewerPresenter
    let fileAccess: ImageViewerFileAccess
    let mediaClient: ImageViewerMediaClient

    func makeUIViewController(context: Context) -> UIViewController {
        let controller = UIViewController()
        controller.view.isHidden = true
        controller.view.isUserInteractionEnabled = false
        presenter.anchorController = controller
        presenter.fileAccess = fileAccess
        presenter.mediaClient = mediaClient
        return controller
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        presenter.anchorController = uiViewController
        presenter.fileAccess = fileAccess
        presenter.mediaClient = mediaClient
    }
}

@MainActor
final class ImageViewerSession {
    var selection: Int
    var showsChrome = true {
        didSet {
            if oldValue != showsChrome {
                onChromeChanged?(showsChrome)
            }
        }
    }
    weak var activeScrollView: ViewerZoomScrollView?
    var onChromeChanged: ((Bool) -> Void)?
    var dismiss: (() -> Void)?

    init(selection: Int) {
        self.selection = selection
    }
}

private final class ImageViewerHostingController: UIHostingController<ImageViewer> {
    private let payload: ImageViewerPayload
    private let session: ImageViewerSession

    init(rootView: ImageViewer, payload: ImageViewerPayload, session: ImageViewerSession) {
        self.payload = payload
        self.session = session
        super.init(rootView: rootView)
        modalPresentationStyle = .fullScreen
        view.backgroundColor = .black
        overrideUserInterfaceStyle = .dark

        session.onChromeChanged = { [weak self] _ in
            guard let self else { return }
            if UIAccessibility.isReduceMotionEnabled {
                self.setNeedsStatusBarAppearanceUpdate()
            } else {
                UIView.animate(withDuration: 0.22) {
                    self.setNeedsStatusBarAppearanceUpdate()
                }
            }
            self.setNeedsUpdateOfHomeIndicatorAutoHidden()
        }

        if payload.sourceViewProvider != nil {
            let options = UIViewController.Transition.ZoomOptions()
            options.dimmingColor = UIColor.black.withAlphaComponent(0.92)
            options.interactiveDismissShouldBegin = { [weak session] context in
                guard let session else { return context.willBegin }
                guard context.willBegin else { return false }
                if let scrollView = session.activeScrollView {
                    return scrollView.canBeginInteractiveDismiss(velocity: context.velocity)
                }
                return true
            }
            options.alignmentRectProvider = { [weak self, weak session] context in
                guard let self, let session, let hostView = context.zoomedViewController.view else { return nil }
                if let scrollView = session.activeScrollView,
                   let rect = scrollView.displayedImageRect(in: hostView) {
                    return rect
                }
                let viewport = hostView.bounds.size
                let idx = session.selection
                if self.payload.images.indices.contains(idx),
                   let knownSize = self.payload.images[idx].knownSize {
                    return ViewerZoomScrollView.alignmentRect(imageSize: knownSize, viewport: viewport)
                }
                if let placeholder = self.payload.placeholders[idx] {
                    return ViewerZoomScrollView.alignmentRect(imageSize: placeholder.size, viewport: viewport)
                }
                return nil
            }
            preferredTransition = .zoom(options: options) { [weak self, weak session] _ in
                guard let self, let session else { return nil }
                guard let source = self.payload.sourceViewProvider?(session.selection),
                      source.window != nil, !source.isHidden else { return nil }
                return source
            }
        } else {
            modalTransitionStyle = .crossDissolve
        }
    }

    @MainActor required dynamic init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
    override var prefersStatusBarHidden: Bool { !session.showsChrome }
    override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation { .fade }
    override var prefersHomeIndicatorAutoHidden: Bool { !session.showsChrome }
}

/// 全屏纯黑沉浸式图片查看器：单击显隐工具栏、原地 zoom 进出、长图自适应顶对齐阅读、一键保存与长按菜单。
struct ImageViewer: View {
    let payload: ImageViewerPayload
    let session: ImageViewerSession
    private let mediaClient: ImageViewerMediaClient
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selection: Int
    @State private var model: ImageViewerModel
    @State private var showsChrome = true
    @State private var shareRequest: ImageShareRequest?
    @State private var shareTask: Task<Void, Never>?
    @State private var isSaving = false
    @State private var toastMessage: String?
    @State private var toastTask: Task<Void, Never>?

    init(
        payload: ImageViewerPayload,
        session: ImageViewerSession? = nil,
        fileAccess: ImageViewerFileAccess = .live,
        mediaClient: ImageViewerMediaClient = .live
    ) {
        self.payload = payload
        let resolvedSession = session ?? ImageViewerSession(selection: payload.startIndex)
        self.session = resolvedSession
        self.mediaClient = mediaClient
        _selection = State(initialValue: payload.startIndex)
        _model = State(initialValue: ImageViewerModel(images: payload.images, fileAccess: fileAccess))
    }

    private var currentFile: URL? {
        model.originals[selection] ?? model.previews[selection]
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if payload.images.isEmpty {
                ContentUnavailableView("没有可显示的图片", systemImage: "photo")
                    .foregroundStyle(.white)
            } else {
                ImageGalleryPreview(
                    count: payload.images.count,
                    model: model,
                    placeholders: payload.placeholders,
                    selection: $selection,
                    isActive: shareRequest == nil,
                    onSingleTap: toggleChrome,
                    onZoomChange: handleZoomChange,
                    menuProvider: { index in makeContextMenu(for: index) },
                    onActiveScrollViewChange: { scrollView in
                        session.activeScrollView = scrollView
                    }
                )
                .ignoresSafeArea()
            }

            if showsChrome {
                chromeOverlay
                    .tint(.white)
                    .transition(.opacity)
            }

            if let toastMessage {
                VStack {
                    Spacer()
                    Text(toastMessage)
                        .font(.app(.subheadline, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .glassEffect(.regular, in: Capsule())
                        .padding(.bottom, 86)
                }
                .allowsHitTesting(false)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: showsChrome)
        .animation(reduceMotion ? nil : .spring(duration: 0.28), value: toastMessage)
        .appTextSize()
        .preferredColorScheme(.dark)
        .environment(\.colorScheme, .dark)
        .task(id: selection) {
            session.selection = selection
            await model.prepare(startIndex: selection)
        }
        .sheet(item: $shareRequest) { request in
            ImageShareSheet(source: ImageShareSource(file: request.file, preview: request.preview))
                .appTextSize()
        }
        .onDisappear {
            shareTask?.cancel()
            toastTask?.cancel()
        }
    }

    private var chromeOverlay: some View {
        VStack(spacing: 0) {
            topBar
            Spacer(minLength: 0)
            bottomBar
        }
    }

    private var topBar: some View {
        ZStack {
            if payload.images.count > 1 {
                Text("\(selection + 1) / \(payload.images.count)")
                    .font(.app(.subheadline, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .glassEffect(.regular, in: Capsule())
            }

            HStack {
                Spacer(minLength: 0)
                Button {
                    if let dismissSession = session.dismiss {
                        dismissSession()
                    } else {
                        dismiss()
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.app(.callout, weight: .semibold))
                        .frame(minWidth: 22, minHeight: 22)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .accessibilityLabel("关闭")
                .accessibilityIdentifier("imageViewer.close")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 16)
        .background {
            LinearGradient(
                colors: [Color.black.opacity(0.55), Color.clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
        }
    }

    private var bottomBar: some View {
        HStack(alignment: .bottom, spacing: 12) {
            if currentFile != nil, model.canLoadOriginal(selection) {
                VStack(alignment: .leading, spacing: 6) {
                    if model.originalFailures.contains(selection) {
                        Text("原图加载失败")
                            .font(.app(.caption))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .glassEffect(.regular, in: Capsule())
                    }
                    Button {
                        Task { await model.loadOriginal(selection) }
                    } label: {
                        HStack(spacing: 6) {
                            if model.originalLoading.contains(selection) {
                                ProgressView()
                                    .controlSize(.mini)
                            }
                            Text(
                                model.originalLoading.contains(selection)
                                    ? "正在加载原图"
                                    : (model.originalFailures.contains(selection) ? "重试" : "查看原图")
                            )
                            .font(.app(.footnote, weight: .medium))
                        }
                        .padding(.horizontal, 4)
                        .frame(minHeight: 30)
                    }
                    .buttonStyle(.glass)
                    .disabled(model.originalLoading.contains(selection))
                    .accessibilityIdentifier("imageViewer.original.\(selection)")
                }
            }

            Spacer(minLength: 0)

            if currentFile != nil || payload.placeholders[selection] != nil {
                HStack(spacing: 10) {
                    Button {
                        Task { await saveImage(at: selection) }
                    } label: {
                        Group {
                            if isSaving {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: AppSymbol.saveToPhotos)
                                    .font(.app(.callout, weight: .semibold))
                            }
                        }
                        .frame(minWidth: 22, minHeight: 22)
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .disabled(isSaving)
                    .accessibilityLabel("保存图片")
                    .accessibilityIdentifier("imageViewer.save")

                    if let file = currentFile {
                        Button {
                            presentShare(for: file)
                        } label: {
                            AppCustomIconView(.shareOutline, matching: .callout)
                                .frame(minWidth: 22, minHeight: 22)
                        }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                        .accessibilityLabel("分享图片")
                        .accessibilityIdentifier("imageViewer.share")
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 12)
        .background {
            LinearGradient(
                colors: [Color.clear, Color.black.opacity(0.6)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .bottom)
            .allowsHitTesting(false)
        }
    }

    // MARK: - 交互动作

    private func toggleChrome() {
        showsChrome.toggle()
        session.showsChrome = showsChrome
    }

    private func handleZoomChange(_ zoomed: Bool) {
        if zoomed, showsChrome {
            showsChrome = false
            session.showsChrome = false
        }
    }

    private func showToast(_ text: String) {
        toastTask?.cancel()
        toastMessage = text
        AccessibilityNotification.Announcement(text).post()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            toastMessage = nil
        }
    }

    private func presentShare(for file: URL) {
        shareTask?.cancel()
        shareTask = Task {
            let request = await ImageShareRequest.prepare(for: file)
            guard !Task.isCancelled else { return }
            shareRequest = request
        }
    }

    private func saveImage(at index: Int) async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }

        let needsOriginal = model.canLoadOriginal(index)
        if needsOriginal {
            await model.loadOriginal(index)
        }
        let hasOriginal = !needsOriginal || model.originals[index] != nil
        let targetFile = model.originals[index] ?? model.previews[index]
        let fallbackImage = payload.placeholders[index]
        guard targetFile != nil || fallbackImage != nil else {
            showToast(String(localized: "图片尚未加载完成"))
            return
        }

        let result = await mediaClient.saveToPhotos(targetFile, fallbackImage)
        switch result {
        case .saved:
            if hasOriginal {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                showToast(String(localized: "已保存到相册"))
            } else {
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
                showToast(String(localized: "原图加载失败，已保存预览图"))
            }
        case .permissionDenied:
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            showToast(String(localized: "请在系统设置中允许访问相册"))
        case .failed:
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            showToast(String(localized: "保存失败，请稍后重试"))
        }
    }

    private func copyImage(at index: Int) async {
        let targetFile = model.originals[index] ?? model.previews[index]
        let fallbackImage = payload.placeholders[index]
        let copied = await mediaClient.copyToPasteboard(targetFile, fallbackImage)
        if copied {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            showToast(String(localized: "已复制图片"))
        } else {
            showToast(String(localized: "复制失败"))
        }
    }

    private func makeContextMenu(for index: Int) -> UIMenu? {
        var actions: [UIAction] = []
        actions.append(UIAction(
            title: String(localized: "保存图片"),
            image: UIImage(systemName: AppSymbol.saveToPhotos)
        ) { _ in
            Task { @MainActor in await saveImage(at: index) }
        })

        actions.append(UIAction(
            title: String(localized: "复制图片"),
            image: UIImage(systemName: "doc.on.doc")
        ) { _ in
            Task { @MainActor in await copyImage(at: index) }
        })

        if let file = model.originals[index] ?? model.previews[index] {
            actions.append(UIAction(
                title: String(localized: "分享图片"),
                image: AppCustomIcon.uiImage(.shareOutline)
            ) { _ in
                Task { @MainActor in presentShare(for: file) }
            })
        }

        if model.canLoadOriginal(index), !model.originalLoading.contains(index) {
            actions.append(UIAction(
                title: String(localized: "查看原图"),
                image: UIImage(systemName: "sparkles")
            ) { _ in
                Task { @MainActor in await model.loadOriginal(index) }
            })
        }

        return UIMenu(children: actions)
    }
}
