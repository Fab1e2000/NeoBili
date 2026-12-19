import NeoBiliDomain
import Photos
import SwiftUI
import UIKit
import UniformTypeIdentifiers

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

        if model.canLoadOriginal(index) {
            await model.loadOriginal(index)
        }
        let targetFile = model.originals[index] ?? model.previews[index]
        let fallbackImage = payload.placeholders[index]
        guard targetFile != nil || fallbackImage != nil else {
            showToast(String(localized: "图片尚未加载完成"))
            return
        }

        let result = await mediaClient.saveToPhotos(targetFile, fallbackImage)
        switch result {
        case .saved:
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            showToast(String(localized: "已保存到相册"))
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

/// 图片保存与复制工具，保留动图与原始格式。
enum ImageViewerMediaActions {
    enum SaveResult {
        case saved
        case permissionDenied
        case failed
    }

    static func saveToPhotos(file: URL?, fallbackImage: UIImage?) async -> SaveResult {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            return .permissionDenied
        }

        if let file {
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    let request = PHAssetCreationRequest.forAsset()
                    request.addResource(with: .photo, fileURL: file, options: nil)
                }
                return .saved
            } catch {
                // 少数特殊容器格式若相册拒绝直接写入原文件，回退为解码后的位图写入。
                if let image = await decodeStaticImage(from: file) ?? fallbackImage {
                    do {
                        try await PHPhotoLibrary.shared().performChanges {
                            PHAssetChangeRequest.creationRequestForAsset(from: image)
                        }
                        return .saved
                    } catch {
                        return .failed
                    }
                }
                return .failed
            }
        }

        if let fallbackImage {
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.creationRequestForAsset(from: fallbackImage)
                }
                return .saved
            } catch {
                return .failed
            }
        }
        return .failed
    }

    @MainActor
    static func copyToPasteboard(file: URL?, fallbackImage: UIImage?) async -> Bool {
        if let file {
            let ext = file.pathExtension.lowercased()
            if ext == "gif", let data = await Task.detached(priority: .userInitiated, operation: { try? Data(contentsOf: file) }).value {
                UIPasteboard.general.setData(data, forPasteboardType: UTType.gif.identifier)
                return true
            }
            if let image = await decodeStaticImage(from: file) {
                UIPasteboard.general.image = image
                return true
            }
        }
        if let fallbackImage {
            UIPasteboard.general.image = fallbackImage
            return true
        }
        return false
    }

    private static func decodeStaticImage(from file: URL) async -> UIImage? {
        guard let frames = try? await ViewerImageFrames(file: file),
              let cgImage = try? await frames.frame(0, maximumPixelSize: 4096).image else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

/// Owner-scoped file access keeps the viewer independent of its disk cache implementation.
struct ImageViewerFileAccess: Sendable {
    let localFile: @Sendable (URL, UUID) async throws -> URL
    let invalidate: @Sendable (URL, URL) async -> Void
    let release: @Sendable (UUID) async -> Void
}

@MainActor
@Observable
final class ImageViewerModel {
    private(set) var previews: [Int: URL] = [:]
    private(set) var originals: [Int: URL] = [:]
    var files: [Int: URL] { previews.merging(originals) { _, original in original } }
    private(set) var failures: Set<Int> = []
    private(set) var originalFailures: Set<Int> = []
    private(set) var originalLoading: Set<Int> = []
    @ObservationIgnored private var loading: [Request: Task<URL, Error>] = [:]
    private let images: [ViewerImage]
    private let fetch: @Sendable (URL) async throws -> URL
    private struct Request: Hashable { let index: Int; let original: Bool }

    @ObservationIgnored private let fileAccess: ImageViewerFileAccess?
    @ObservationIgnored private let owner = UUID()

    init(images: [ViewerImage], fileAccess: ImageViewerFileAccess = .live,
         fetch: (@Sendable (URL) async throws -> URL)? = nil) {
        self.images = images
        self.fileAccess = fetch == nil ? fileAccess : nil
        let owner = self.owner
        self.fetch = fetch ?? { try await fileAccess.localFile($0, owner) }
    }

    deinit {
        if let fileAccess {
            let owner = owner
            Task { await fileAccess.release(owner) }
        }
    }

    func decodingFailed(_ index: Int, file: URL) async {
        guard images.indices.contains(index) else { return }
        let original = originals[index] == file
        guard original || previews[index] == file else { return }
        if original {
            originals[index] = nil
            originalFailures.insert(index)
        } else {
            previews[index] = nil
            failures.insert(index)
        }
        let remote = original ? images[index].originalURL : images[index].previewURL
        if let remote, let fileAccess { await fileAccess.invalidate(remote, file) }
    }

    func canLoadOriginal(_ index: Int) -> Bool {
        images.indices.contains(index) && images[index].originalURL != nil
            && images[index].originalURL != images[index].previewURL && originals[index] == nil
    }

    func prepare(startIndex: Int) async {
        // 三个独立请求：慢图不能挡住所选页或另一侧相邻页。不自动下载整组原图。
        await withTaskGroup(of: Void.self) { group in
            for index in [startIndex, startIndex - 1, startIndex + 1] where images.indices.contains(index) {
                group.addTask { await self.load(index) }
            }
        }
    }

    func load(_ index: Int, retry: Bool = false) async {
        await load(index, original: false, retry: retry)
    }

    func loadOriginal(_ index: Int) async {
        await load(index, original: true, retry: true)
    }

    private func load(_ index: Int, original: Bool, retry: Bool) async {
        guard images.indices.contains(index) else { return }
        if original {
            guard originals[index] == nil else { return }
        } else {
            guard previews[index] == nil, originals[index] == nil, retry || !failures.contains(index) else { return }
        }
        let remote = original ? images[index].originalURL : images[index].previewURL
        guard let remote else { failures.insert(index); return }
        if original { originalFailures.remove(index); originalLoading.insert(index) }
        else { failures.remove(index) }
        let key = Request(index: index, original: original)
        let task: Task<URL, Error>
        if let existing = loading[key] { task = existing }
        else {
            let fetch = fetch
            task = Task { try await fetch(remote) }
            loading[key] = task
        }
        do {
            let file = try await task.value
            // 下载结果按页与清晰度存储；迟到的预览不能覆盖已加载的原图。
            if original { originals[index] = file }
            else { previews[index] = file }
        } catch {
            if !error.isCancellation {
                if original { originalFailures.insert(index) }
                else { failures.insert(index) }
            }
        }
        loading[key] = nil
        if original { originalLoading.remove(index) }
    }
}

/// 页数只由图片列表决定；加载、失败、解码都不会增删或禁用页面。
struct ImageGalleryPreview: UIViewControllerRepresentable {
    @Environment(\.scenePhase) private var scenePhase
    let count: Int
    let model: ImageViewerModel
    let placeholders: [Int: UIImage]
    @Binding var selection: Int
    var isActive = true
    var onSingleTap: () -> Void = {}
    var onZoomChange: (Bool) -> Void = { _ in }
    var menuProvider: (Int) -> UIMenu? = { _ in nil }
    var onActiveScrollViewChange: (ViewerZoomScrollView?) -> Void = { _ in }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            count: count,
            model: model,
            placeholders: placeholders,
            selection: $selection,
            onSingleTap: onSingleTap,
            onZoomChange: onZoomChange,
            menuProvider: menuProvider,
            onActiveScrollViewChange: onActiveScrollViewChange
        )
    }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let pager = UIPageViewController(
            transitionStyle: .scroll,
            navigationOrientation: .horizontal,
            options: [.interPageSpacing: 20]
        )
        pager.view.backgroundColor = .black
        pager.dataSource = context.coordinator
        pager.delegate = context.coordinator
        if let page = context.coordinator.page(selection) {
            pager.setViewControllers([page], direction: .forward, animated: false)
        }
        return pager
    }

    func updateUIViewController(_ pager: UIPageViewController, context: Context) {
        context.coordinator.onSingleTap = onSingleTap
        context.coordinator.onZoomChange = onZoomChange
        context.coordinator.menuProvider = menuProvider
        context.coordinator.onActiveScrollViewChange = onActiveScrollViewChange
        context.coordinator.updateSelection(selection, isForeground: isActive && scenePhase == .active)
    }

    @MainActor
    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
        let count: Int
        let model: ImageViewerModel
        let placeholders: [Int: UIImage]
        let selection: Binding<Int>
        var onSingleTap: () -> Void
        var onZoomChange: (Bool) -> Void
        var menuProvider: (Int) -> UIMenu?
        var onActiveScrollViewChange: (ViewerZoomScrollView?) -> Void

        private var pages: [Int: Page] = [:]
        private var scrollViews: [Int: WeakScrollView] = [:]
        private var current: Int
        var isForeground = true

        private struct WeakScrollView {
            weak var value: ViewerZoomScrollView?
        }

        init(
            count: Int,
            model: ImageViewerModel,
            placeholders: [Int: UIImage],
            selection: Binding<Int>,
            onSingleTap: @escaping () -> Void,
            onZoomChange: @escaping (Bool) -> Void,
            menuProvider: @escaping (Int) -> UIMenu?,
            onActiveScrollViewChange: @escaping (ViewerZoomScrollView?) -> Void
        ) {
            self.count = count
            self.model = model
            self.placeholders = placeholders
            self.selection = selection
            self.onSingleTap = onSingleTap
            self.onZoomChange = onZoomChange
            self.menuProvider = menuProvider
            self.onActiveScrollViewChange = onActiveScrollViewChange
            current = selection.wrappedValue
        }

        private func makePageView(index: Int, active: Bool, nearby: Bool) -> ImageViewerPage {
            ImageViewerPage(
                model: model,
                index: index,
                placeholder: placeholders[index],
                active: active,
                nearby: nearby,
                onSingleTap: { [weak self] in self?.onSingleTap() },
                onZoomChange: { [weak self] zoomed in
                    guard let self, self.current == index else { return }
                    self.onZoomChange(zoomed)
                },
                menuProvider: { [weak self] in self?.menuProvider(index) },
                onScrollViewReady: { [weak self] scrollView in
                    guard let self else { return }
                    self.scrollViews[index] = WeakScrollView(value: scrollView)
                    if self.current == index {
                        self.onActiveScrollViewChange(scrollView)
                    }
                }
            )
        }

        func page(_ index: Int) -> Page? {
            guard (0..<count).contains(index) else { return nil }
            if let existing = pages[index] { return existing }
            let page = Page(
                index: index,
                rootView: makePageView(index: index, active: index == current && isForeground, nearby: true)
            )
            page.safeAreaRegions = []
            page.view.backgroundColor = .clear
            pages[index] = page
            return page
        }

        func updateSelection(_ index: Int, isForeground: Bool? = nil) {
            let foreground = isForeground ?? self.isForeground
            guard current != index || self.isForeground != foreground else { return }
            self.isForeground = foreground
            current = index
            for (position, page) in pages {
                page.rootView = makePageView(
                    index: position,
                    active: position == index && foreground,
                    nearby: abs(position - index) <= 1
                )
            }
            pages = pages.filter { abs($0.key - index) <= 1 }
            scrollViews = scrollViews.filter { abs($0.key - index) <= 1 }
            onActiveScrollViewChange(scrollViews[index]?.value)
        }

        func pageViewController(_ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController) -> UIViewController? {
            guard let page = viewController as? Page else { return nil }
            return self.page(page.index - 1)
        }

        func pageViewController(_ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController) -> UIViewController? {
            guard let page = viewController as? Page else { return nil }
            return self.page(page.index + 1)
        }

        func pageViewController(_ pageViewController: UIPageViewController, didFinishAnimating finished: Bool, previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
            guard completed, let page = pageViewController.viewControllers?.first as? Page else { return }
            updateSelection(page.index)
            selection.wrappedValue = page.index
        }
    }

    final class Page: UIHostingController<ImageViewerPage> {
        let index: Int
        init(index: Int, rootView: ImageViewerPage) {
            self.index = index
            super.init(rootView: rootView)
        }
        @MainActor required dynamic init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    }
}

struct ImageViewerPage: View {
    let model: ImageViewerModel
    let index: Int
    let placeholder: UIImage?
    let active: Bool
    let nearby: Bool
    var onSingleTap: () -> Void = {}
    var onZoomChange: (Bool) -> Void = { _ in }
    var menuProvider: () -> UIMenu? = { nil }
    var onScrollViewReady: (ViewerZoomScrollView) -> Void = { _ in }

    @State private var decoded: UIImage?
    @State private var decodedFile: URL?
    @State private var decodedMaxPixels = 0
    @State private var frameCount = 0
    @State private var decodeFailed = false
    @State private var decodeAttempt = 0
    private var file: URL? { model.originals[index] ?? model.previews[index] }
    private struct DisplayRequest: Hashable { let file: URL?; let active: Bool; let nearby: Bool; let attempt: Int }

    private var displayedImage: UIImage? { decoded ?? placeholder }

    var body: some View {
        ZStack {
            Color.black

            if let displayedImage {
                ZoomableViewerImage(
                    image: displayedImage,
                    onSingleTap: onSingleTap,
                    onZoomChange: onZoomChange,
                    menuProvider: menuProvider,
                    onScrollViewReady: onScrollViewReady
                )
            } else if decodeFailed || model.failures.contains(index) {
                VStack(spacing: 12) {
                    Text("图片加载失败")
                        .foregroundStyle(.white)
                    Button("重试") {
                        decodeAttempt += 1
                        Task { await model.load(index, retry: true) }
                    }
                    .buttonStyle(.glass)
                    .tint(.white)
                    .accessibilityIdentifier("imageViewer.retry")
                }
            } else {
                ProgressView()
                    .tint(.white)
                    .controlSize(.large)
                    .accessibilityLabel("正在加载图片")
                    .accessibilityIdentifier("imageViewer.loading.\(index)")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            if !active {
                decoded = nil
                decodedFile = nil
                decodedMaxPixels = 0
                frameCount = 0
            }
        }
        .task(id: DisplayRequest(file: file, active: active, nearby: nearby, attempt: decodeAttempt)) {
            guard nearby, let file else { decoded = nil; decodedFile = nil; decodedMaxPixels = 0; frameCount = 0; return }
            let targetPixels = active ? 4096 : 1600
            // 分享面板覆盖时保留最后一帧；静态图在已有足够分辨率时不重复解码。
            if decodedFile == file, decoded != nil, decodedMaxPixels >= targetPixels, (!active || frameCount == 1) { return }
            decodeFailed = false
            do {
                let frames = try await ViewerImageFrames(file: file)
                frameCount = frames.count
                let frameCap = frames.count > 1 ? 1600 : targetPixels
                var frameIndex = 0
                repeat {
                    try Task.checkCancellation()
                    let decodeStart = ContinuousClock.now
                    let frame = try await frames.frame(frameIndex, maximumPixelSize: frameCap)
                    try Task.checkCancellation()
                    decoded = UIImage(cgImage: frame.image)
                    decodedFile = file
                    decodedMaxPixels = frameCap
                    guard active, frames.count > 1 else { return }
                    let elapsed = decodeStart.duration(to: .now)
                    let remaining = Duration.seconds(frame.duration) - elapsed
                    if remaining > .zero {
                        try await Task.sleep(for: remaining)
                    } else {
                        await Task.yield()
                    }
                    frameIndex = (frameIndex + 1) % frames.count
                } while !Task.isCancelled
            } catch {
                if !error.isCancellation, !Task.isCancelled {
                    // 保留已显示的有效预览；失败原图回到可重试状态，并清除坏文件。
                    if decodedFile == file { decoded = nil; decodedFile = nil; decodedMaxPixels = 0; frameCount = 0 }
                    decodeFailed = true
                    await model.decodingFailed(index, file: file)
                }
            }
        }
    }
}
