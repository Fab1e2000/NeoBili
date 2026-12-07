import NeoBiliDomain
import ImageIO
import SwiftUI
import UIKit

/// 只有放大或浏览超长图时才让图片的平移手势接管触摸；正常大小的横向拖动交给外层分页，
/// 未放大且位于顶部时的向下拖动交还给系统 zoom 退回手势。
struct ZoomableViewerImage: UIViewRepresentable {
    let image: UIImage
    var onSingleTap: () -> Void = {}
    var onZoomChange: (Bool) -> Void = { _ in }
    var menuProvider: () -> UIMenu? = { nil }
    var onScrollViewReady: (ViewerZoomScrollView) -> Void = { _ in }

    func makeUIView(context: Context) -> ViewerZoomScrollView {
        let view = ViewerZoomScrollView()
        onScrollViewReady(view)
        return view
    }

    func updateUIView(_ view: ViewerZoomScrollView, context: Context) {
        view.onSingleTap = onSingleTap
        view.onZoomChange = onZoomChange
        view.menuProvider = menuProvider
        onScrollViewReady(view)
        view.display(image)
    }
}

final class ViewerZoomScrollView: UIScrollView, UIScrollViewDelegate, UIContextMenuInteractionDelegate {
    let imageView = UIImageView()
    var onSingleTap: (() -> Void)?
    var onZoomChange: ((Bool) -> Void)?
    var menuProvider: (() -> UIMenu?)?

    private var viewport: CGSize = .zero
    private var imageSize: CGSize = .zero
    private(set) var isLongImage = false
    private var reportedZoomed = false

    var isZoomed: Bool { zoomScale > minimumZoomScale + 0.01 }

    /// 判断图片是否属于超长图：按屏幕宽度铺满后，若高度超过屏幕高度的 1.45 倍，
    /// 则进入顶对齐、满宽可纵向滑动的阅读模式，避免被压成一条细线。
    static func isLongImage(imageSize: CGSize, viewport: CGSize) -> Bool {
        guard imageSize.width > 0, imageSize.height > 0,
              viewport.width > 0, viewport.height > 0 else { return false }
        let widthFitHeight = imageSize.height * (viewport.width / imageSize.width)
        return widthFitHeight > viewport.height * 1.45
    }

    static func fittedLayout(imageSize: CGSize, viewport: CGSize) -> (size: CGSize, isLong: Bool) {
        guard imageSize.width > 0, imageSize.height > 0,
              viewport.width > 0, viewport.height > 0 else { return (.zero, false) }
        let isLong = isLongImage(imageSize: imageSize, viewport: viewport)
        let scale = isLong
            ? (viewport.width / imageSize.width)
            : min(viewport.width / imageSize.width, viewport.height / imageSize.height)
        return (CGSize(width: imageSize.width * scale, height: imageSize.height * scale), isLong)
    }

    /// 供外层 zoom 转场计算与屏幕内图片对齐的目标区域。
    static func alignmentRect(imageSize: CGSize, viewport: CGSize) -> CGRect? {
        let layout = fittedLayout(imageSize: imageSize, viewport: viewport)
        guard layout.size.width > 0, layout.size.height > 0 else { return nil }
        if layout.isLong {
            return CGRect(x: 0, y: 0, width: viewport.width, height: min(viewport.height, layout.size.height))
        }
        return CGRect(
            x: (viewport.width - layout.size.width) / 2,
            y: (viewport.height - layout.size.height) / 2,
            width: layout.size.width,
            height: layout.size.height
        )
    }

    init() {
        super.init(frame: .zero)
        delegate = self
        minimumZoomScale = 1
        maximumZoomScale = 5
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        indicatorStyle = .white
        alwaysBounceHorizontal = false
        isDirectionalLockEnabled = true
        contentInsetAdjustmentBehavior = .never
        backgroundColor = .clear
        imageView.contentMode = .scaleAspectFit
        imageView.isAccessibilityElement = true
        imageView.accessibilityLabel = String(localized: "图片")
        imageView.accessibilityIdentifier = "imageViewer.image"
        addSubview(imageView)

        isScrollEnabled = false
        panGestureRecognizer.isEnabled = false
        pinchGestureRecognizer?.isEnabled = true

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        addGestureRecognizer(singleTap)

        addInteraction(UIContextMenuInteraction(delegate: self))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func display(_ image: UIImage) {
        imageView.image = image
        if imageSize != image.size {
            let oldRatio = imageSize.height > 0 ? imageSize.width / imageSize.height : 0
            let newRatio = image.size.height > 0 ? image.size.width / image.size.height : 0
            imageSize = image.size
            // 占位缩略图与高清图比例一致时原地替换，不重排、不打断用户当前缩放或滚动位置。
            if abs(oldRatio - newRatio) > 0.02 || viewport == .zero {
                viewport = .zero
                setNeedsLayout()
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if viewport != bounds.size, bounds.width > 0, bounds.height > 0, imageSize.width > 0, imageSize.height > 0 {
            viewport = bounds.size
            setZoomScale(1, animated: false)
            let layout = Self.fittedLayout(imageSize: imageSize, viewport: bounds.size)
            isLongImage = layout.isLong
            imageView.frame = CGRect(origin: .zero, size: layout.size)
            contentSize = imageView.bounds.size
            contentOffset = .zero
            updateScrollBehavior()
            reportZoomIfNeeded()
        }
        centerImage()
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === panGestureRecognizer, !isZoomed {
            let velocity = panGestureRecognizer.velocity(in: self)
            // 未放大时横向滑动交给外层分页器，保证长图也能顺滑左右切图。
            if abs(velocity.x) > abs(velocity.y) {
                return false
            }
            // 长图滚动到最顶部后继续向下拉，交还给系统 zoom 退回手势。
            if isLongImage, contentOffset.y <= 1, velocity.y > 0 {
                return false
            }
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    /// 供 UIViewController.Transition.ZoomOptions.interactiveDismissShouldBegin 询问当前是否允许下拉退回。
    func canBeginInteractiveDismiss(velocity: CGVector) -> Bool {
        if isZoomed { return false }
        if isLongImage {
            return contentOffset.y <= 2 && velocity.dy > 0 && abs(velocity.dy) >= abs(velocity.dx)
        }
        return true
    }

    /// 返回图片当前在目标视图坐标系中的可见矩形，用于 zoom 转场精确对齐。
    func displayedImageRect(in targetView: UIView) -> CGRect? {
        guard imageView.window != nil, !imageView.bounds.isEmpty else { return nil }
        let rectInTarget = imageView.convert(imageView.bounds, to: targetView)
        let clamped = rectInTarget.intersection(targetView.bounds)
        return clamped.isNull || clamped.isEmpty ? nil : clamped
    }

    private func updateScrollBehavior() {
        let scrollable = isZoomed || isLongImage
        isScrollEnabled = scrollable
        panGestureRecognizer.isEnabled = scrollable
        showsVerticalScrollIndicator = isLongImage && !isZoomed
        pinchGestureRecognizer?.isEnabled = true
    }

    private func reportZoomIfNeeded() {
        let zoomed = isZoomed
        if zoomed != reportedZoomed {
            reportedZoomed = zoomed
            onZoomChange?(zoomed)
        }
    }

    private func centerImage() {
        imageView.center = CGPoint(
            x: max(bounds.width, contentSize.width) / 2,
            y: max(bounds.height, contentSize.height) / 2
        )
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        updateScrollBehavior()
        centerImage()
        reportZoomIfNeeded()
    }

    @objc private func handleSingleTap() {
        onSingleTap?()
    }

    @objc private func toggleZoom(_ gesture: UITapGestureRecognizer) {
        if isZoomed {
            setZoomScale(1, animated: true)
            return
        }
        let targetScale: CGFloat = isLongImage ? 2.5 : 3.0
        let point = gesture.location(in: imageView)
        let width = bounds.width / targetScale
        let height = bounds.height / targetScale
        zoom(to: CGRect(x: point.x - width / 2, y: point.y - height / 2, width: width, height: height), animated: true)
    }

    // MARK: - UIContextMenuInteractionDelegate

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let menu = menuProvider?(), !menu.children.isEmpty else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configuration: UIContextMenuConfiguration,
        highlightPreviewForItemWithIdentifier identifier: any NSCopying
    ) -> UITargetedPreview? {
        if !isLongImage, !isZoomed, imageView.window != nil, !imageView.bounds.isEmpty {
            let params = UIPreviewParameters()
            params.backgroundColor = .clear
            params.visiblePath = UIBezierPath(roundedRect: imageView.bounds, cornerRadius: 12)
            return UITargetedPreview(view: imageView, parameters: params)
        }
        return nil
    }
}

/// 在独立 actor 上解码，每次只保留当前帧；离开页面即取消动画，不展开整组动图到内存。
actor ViewerImageFrames {
    private let source: CGImageSource
    nonisolated let count: Int
    private var cachedDurations: [Int: Double] = [:]
    private var cachedDimensions: [Int: (width: Int, height: Int)] = [:]

    init(file: URL) async throws {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else { throw URLError(.cannotDecodeContentData) }
        self.source = source
        count = CGImageSourceGetCount(source)
    }

    func thumbnail(maximumPixelDimension: Int = 256) throws -> CGImage {
        try Task.checkCancellation()
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixelDimension,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary) else { throw URLError(.cannotDecodeContentData) }
        return image
    }

    struct Frame: Sendable { let image: CGImage; let duration: Double }

    nonisolated static func optimalPixelCap(width: Int, height: Int, baseMaximum: Int, isAnimated: Bool) -> Int {
        guard !isAnimated, width > 0, height > 0 else { return baseMaximum }
        let ratio = Double(max(width, height)) / Double(min(width, height))
        guard ratio > 2.5 else { return baseMaximum }
        // 超长图按短边目标 1440px 换算长边上限，最高 10000px，避免长条漫文字被压糊。
        let desiredLongest = Int(ceil(1440.0 * ratio))
        return min(10_000, max(baseMaximum, desiredLongest))
    }

    func frame(_ index: Int, maximumPixelSize: Int = 4096) throws -> Frame {
        try Task.checkCancellation()
        let dimensions: (width: Int, height: Int)
        let duration: Double
        if let cachedSize = cachedDimensions[index], let cachedDuration = cachedDurations[index] {
            dimensions = cachedSize
            duration = cachedDuration
        } else {
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
            let width = max(1, (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 1)
            let height = max(1, (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 1)
            dimensions = (width, height)
            var delay = 0.1
            for (dictionary, unclamped, clamped) in [
                (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
                (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
                (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime)
            ] {
                if let metadata = properties[dictionary] as? [CFString: Any],
                   let value = (metadata[unclamped] ?? metadata[clamped]) as? NSNumber {
                    delay = value.doubleValue
                    break
                }
            }
            duration = delay.isFinite && delay >= 0.02 ? delay : 0.1
            cachedDimensions[index] = dimensions
            cachedDurations[index] = duration
        }
        let longestSide = max(dimensions.width, dimensions.height)
        let cap = Self.optimalPixelCap(
            width: dimensions.width,
            height: dimensions.height,
            baseMaximum: max(1, maximumPixelSize),
            isAnimated: count > 1
        )
        let targetSide = min(longestSide, cap)
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: targetSide,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary) else { throw URLError(.cannotDecodeContentData) }
        return Frame(image: image, duration: duration)
    }
}
