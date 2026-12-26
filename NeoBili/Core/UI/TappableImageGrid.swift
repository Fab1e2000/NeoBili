import NeoBiliDomain
import SwiftUI
import UIKit

/// 一组可点开查看的图片。动态卡片和动态详情共用同一套排版和交互。
///
/// 单图按原图比例（已压在 3:4 到 16:9 之间），多图排成正方形九宫格。
/// 点任意一张从该缩略图原地 zoom 展开全屏查看器，并承接已加载的缩略图避免闪烁。
struct TappableImageGrid: View {
    struct Item {
        let url: URL?
        let aspectRatio: CGFloat
        let pixelWidth: Int?
        let pixelHeight: Int?

        init(url: URL?, aspectRatio: CGFloat, pixelWidth: Int? = nil, pixelHeight: Int? = nil) {
            self.url = url
            self.aspectRatio = aspectRatio
            self.pixelWidth = pixelWidth
            self.pixelHeight = pixelHeight
        }

        var viewerImage: ViewerImage {
            ViewerImage(url: url, pixelWidth: pixelWidth, pixelHeight: pixelHeight)
        }
    }

    let items: [Item]
    var spacing: CGFloat = 4
    var cornerRadius: CGFloat = 4
    /// 最多画几张。九宫格之外的不画，但仍然会进查看器。
    var displayLimit: Int = 9

    @Environment(\.openImageViewer) private var openImageViewer
    @Environment(\.imagePipeline) private var pipeline
    @State private var sources = ImageViewerSourceRegistry()

    init(
        items: [Item],
        spacing: CGFloat = 4,
        cornerRadius: CGFloat = 4,
        displayLimit: Int = 9
    ) {
        self.items = items
        self.spacing = spacing
        self.cornerRadius = cornerRadius
        self.displayLimit = displayLimit
    }

    init(
        images: [(url: URL?, aspectRatio: CGFloat)],
        spacing: CGFloat = 4,
        cornerRadius: CGFloat = 4,
        displayLimit: Int = 9
    ) {
        self.items = images.map { Item(url: $0.url, aspectRatio: $0.aspectRatio) }
        self.spacing = spacing
        self.cornerRadius = cornerRadius
        self.displayLimit = displayLimit
    }

    var body: some View {
        if items.count == 1, let single = items.first {
            thumbnail(at: 0, item: single, aspectRatio: single.aspectRatio)
        } else {
            let count = min(max(0, displayLimit), items.count)
            let columns = items.count == 2 || items.count == 4 ? 2 : 3
            Grid(horizontalSpacing: spacing, verticalSpacing: spacing) {
                ForEach(0..<((count + columns - 1) / columns), id: \.self) { row in
                    GridRow {
                        ForEach(0..<columns, id: \.self) { column in
                            let index = row * columns + column
                            if index < count {
                                thumbnail(at: index, item: items[index], aspectRatio: 1)
                            } else {
                                Color.clear.aspectRatio(1, contentMode: .fit).accessibilityHidden(true)
                            }
                        }
                    }
                }
            }
        }
    }

    private func thumbnail(at position: Int, item: Item, aspectRatio: CGFloat) -> some View {
        let previewURL = item.viewerImage.gridThumbnailURL
        return Color.clear
            .aspectRatio(aspectRatio, contentMode: .fit)
            .overlay {
                GridImageThumbnail(
                    url: previewURL,
                    cornerRadius: cornerRadius,
                    pipeline: pipeline,
                    registry: sources,
                    index: position
                )
            }
            // 卡片整体也挂着"点进详情"的手势，这里的手势在内层，优先响应。
            .contentShape(Rectangle())
            .onTapGesture {
                let registry = sources
                openImageViewer(ImageViewerPayload(
                    images: items.map(\.viewerImage),
                    startIndex: position,
                    placeholders: registry.currentImages(),
                    sourceViewProvider: { [weak registry] targetIndex in
                        registry?.view(at: targetIndex)
                    }
                ))
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(String(localized: "第 \(position + 1) 张图片，共 \(items.count) 张"))
    }
}

extension TappableImageGrid {
    init(
        dynamicImages: [DynamicImage],
        spacing: CGFloat = 4,
        cornerRadius: CGFloat = 4
    ) {
        self.init(
            items: dynamicImages.map {
                Item(
                    url: $0.secureURL,
                    aspectRatio: $0.displayAspectRatio,
                    pixelWidth: $0.width > 0 ? $0.width : nil,
                    pixelHeight: $0.height > 0 ? $0.height : nil
                )
            },
            spacing: spacing,
            cornerRadius: cornerRadius
        )
    }
}

@MainActor
private final class ImageViewerSourceRegistry {
    private struct WeakBox {
        weak var view: GridThumbnailSourceView?
    }

    private var entries: [Int: WeakBox] = [:]

    func register(_ view: GridThumbnailSourceView, at index: Int) {
        entries[index] = WeakBox(view: view)
    }

    func view(at index: Int) -> UIView? {
        guard let view = entries[index]?.view, view.window != nil, !view.isHidden else { return nil }
        return view
    }

    func currentImages() -> [Int: UIImage] {
        var result: [Int: UIImage] = [:]
        for (index, box) in entries {
            if let image = box.view?.currentImage {
                result[index] = image
            }
        }
        return result
    }
}

private struct GridImageThumbnail: UIViewRepresentable {
    let url: URL?
    let cornerRadius: CGFloat
    let pipeline: BiliImagePipeline
    let registry: ImageViewerSourceRegistry
    let index: Int

    func makeUIView(context: Context) -> GridThumbnailSourceView {
        let view = GridThumbnailSourceView()
        registry.register(view, at: index)
        return view
    }

    func updateUIView(_ view: GridThumbnailSourceView, context: Context) {
        registry.register(view, at: index)
        view.configure(url: url, cornerRadius: cornerRadius, pipeline: pipeline)
    }
}

private final class GridThumbnailSourceView: UIView {
    private let imageView = UIImageView()
    private let failureIcon = UIImageView()
    private var currentURL: URL?
    private var requestedPixelSize: ImagePixelSize?
    private var pipeline: BiliImagePipeline = .live
    private var loadTask: Task<Void, Never>?

    var currentImage: UIImage? { imageView.image }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = true
        backgroundColor = .quaternaryLabel
        layer.cornerCurve = .continuous

        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        imageView.frame = bounds
        addSubview(imageView)

        failureIcon.image = UIImage(systemName: "photo")
        failureIcon.tintColor = .tertiaryLabel
        failureIcon.contentMode = .scaleAspectFit
        failureIcon.isHidden = true
        addSubview(failureIcon)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        loadTask?.cancel()
    }

    func configure(url: URL?, cornerRadius: CGFloat, pipeline: BiliImagePipeline) {
        layer.cornerRadius = cornerRadius
        self.pipeline = pipeline
        if currentURL != url {
            loadTask?.cancel()
            loadTask = nil
            currentURL = url
            requestedPixelSize = nil
            imageView.image = nil
            failureIcon.isHidden = url != nil
        }
        loadIfNeeded()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        failureIcon.frame = CGRect(
            x: (bounds.width - 24) / 2,
            y: (bounds.height - 24) / 2,
            width: 24,
            height: 24
        )
        loadIfNeeded()
    }

    private func loadIfNeeded() {
        guard let url = currentURL else {
            failureIcon.isHidden = false
            return
        }
        guard bounds.width > 0, bounds.height > 0 else { return }
        let scale = max(traitCollection.displayScale, 1)
        guard let measured = ImagePixelSize(points: bounds.size, scale: scale) else { return }
        let targetSize = requestedPixelSize?.expanded(to: measured) ?? measured

        if let cached = BiliImageMemoryCache.image(for: url, pixelSize: targetSize, pipeline: pipeline) {
            imageView.image = cached
            failureIcon.isHidden = true
            requestedPixelSize = targetSize
            return
        }
        if imageView.image == nil, let poster = pipeline.cache.cachedPoster(for: url) {
            imageView.image = poster
            failureIcon.isHidden = true
        }
        guard requestedPixelSize != targetSize else { return }
        requestedPixelSize = targetSize

        loadTask?.cancel()
        let activePipeline = pipeline
        loadTask = Task { [weak self] in
            for attempt in 0..<3 {
                do {
                    let loaded = try await BiliImageLoader.load(url, pixelSize: targetSize, pipeline: activePipeline)
                    guard !Task.isCancelled, let self, self.currentURL == url else { return }
                    self.imageView.image = loaded
                    self.failureIcon.isHidden = true
                    return
                } catch {
                    if Task.isCancelled {
                        if let self, self.currentURL == url, self.requestedPixelSize == targetSize, self.imageView.image == nil {
                            self.requestedPixelSize = nil
                        }
                        return
                    }
                    guard attempt < 2 else {
                        if let self, self.currentURL == url, self.requestedPixelSize == targetSize {
                            self.requestedPixelSize = nil
                            if self.imageView.image == nil {
                                self.failureIcon.isHidden = false
                            }
                        }
                        return
                    }
                    try? await Task.sleep(for: .seconds(attempt == 0 ? 1 : 3))
                }
            }
        }
    }
}
