import NeoBiliDomain
import Photos
import SwiftUI
import UIKit
import UniformTypeIdentifiers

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
