import SwiftUI

/// Headers, request coalescing and a decoded bitmap sized to the actual view.
/// Geometry observation leaves the caller's aspect ratio and layout untouched.
struct BiliImage: View {
    enum Placeholder {
        case standard
        case symbol(String)
        case bitmap(UIImage)
        case playback
        case hidden
    }

    let url: URL?
    /// 调用方已经知道的显示尺寸（点）。给了就不用等布局测量：第一帧就能按这个
    /// 尺寸取缓存或开始加载，也和列表预取用同一个缓存键。
    var targetSize: CGSize? = nil
    var placeholder: Placeholder = .standard
    @Environment(\.displayScale) private var displayScale
    @Environment(\.imagePipeline) private var pipeline
    @State private var image: Image?
    @State private var loadedURL: URL?
    @State private var failed = false
    @State private var measuredSize: ImagePixelSize?

    private struct Request: Hashable {
        let url: URL?
        let pixelSize: ImagePixelSize?
    }

    private var pixelSize: ImagePixelSize? {
        if let targetSize { return ImagePixelSize(points: targetSize, scale: displayScale) }
        return measuredSize
    }

    /// 自己加载好的图优先；还没加载时，已经解码过（或被预取过）的图直接画，不先闪空白。
    private var displayedImage: Image? {
        if loadedURL == url, let image { return image }
        guard let url, let pixelSize,
              let cached = BiliImageMemoryCache.image(for: url, pixelSize: pixelSize, pipeline: pipeline) else { return nil }
        return Image(uiImage: cached)
    }

    var body: some View {
        let resolvedImage = displayedImage
        let request = resolvedImage == nil ? Request(url: url, pixelSize: pixelSize) : nil
        Group {
            if let image = resolvedImage {
                image.resizable()
            } else {
                placeholderView
            }
        }
        .modifier(MeasuredPixelSize(enabled: targetSize == nil, scale: displayScale, size: $measuredSize))
        .task(id: request) {
            guard let request else { return }
            await load(request)
        }
    }

    @ViewBuilder private var placeholderView: some View {
        switch placeholder {
        case .standard where !failed:
            Rectangle().fill(.quaternary)
                .overlay(LoadingTaskAnchor().controlSize(.small))
        case .standard:
            symbolPlaceholder("photo")
        case .playback:
            Color(uiColor: UIColor.systemGray5.resolvedColor(with: .init(userInterfaceStyle: .dark)))
        case .bitmap(let image):
            Image(uiImage: image).resizable()
        case .symbol(let name):
            symbolPlaceholder(name)
        case .hidden:
            Color.clear
        }
    }

    private func symbolPlaceholder(_ name: String) -> some View {
        Rectangle().fill(.quaternary)
            .overlay { Image(systemName: name).foregroundStyle(.tertiary) }
    }

    private func load(_ request: Request) async {
        guard !Task.isCancelled else { return }
        if loadedURL != request.url {
            image = nil
            loadedURL = request.url
        }
        failed = false
        guard let url = request.url else {
            failed = true
            return
        }
        guard let pixelSize = request.pixelSize else { return }
        if let cached = BiliImageMemoryCache.image(for: url, pixelSize: pixelSize, pipeline: pipeline) {
            image = Image(uiImage: cached)
            return
        }
        // 网络抖动或请求排队超时不应让图片一直停在失败图标：稍等后再试两次。
        for attempt in 0..<3 {
            do {
                let loaded = try await BiliImageLoader.load(url, pixelSize: pixelSize, pipeline: pipeline)
                if !Task.isCancelled { image = Image(uiImage: loaded) }
                return
            } catch {
                guard !Task.isCancelled else { return }
                guard attempt < 2 else {
                    failed = true
                    return
                }
                do { try await Task.sleep(for: .seconds(attempt == 0 ? 1 : 3)) } catch { return }
            }
        }
    }
}

/// Reuse the entry card's poster until video pixels arrive. A miss follows the
/// normal measured-size pipeline, including request coalescing and cancellation.
struct VideoPlaybackPoster: View {
    let url: URL?
    var upgradeURL: URL? = nil
    var isReplacement = false
    @Environment(\.imagePipeline) private var pipeline

    var body: some View {
        let seed = url.flatMap { pipeline.cache.cachedPoster(for: $0) }
        let fallback: BiliImage.Placeholder = isReplacement ? .playback : .standard
        if let upgradeURL {
            BiliImage(url: upgradeURL, placeholder: seed.map(BiliImage.Placeholder.bitmap) ?? fallback)
        } else if let seed {
            Image(uiImage: seed).resizable()
        } else {
            BiliImage(url: url, placeholder: fallback)
        }
    }
}

/// 没有给出显示尺寸的图片才需要等布局测量自己的大小。
private struct MeasuredPixelSize: ViewModifier {
    let enabled: Bool
    let scale: CGFloat
    @Binding var size: ImagePixelSize?

    func body(content: Content) -> some View {
        if enabled {
            content.onGeometryChange(for: ImagePixelSize?.self) { proxy in
                ImagePixelSize(points: proxy.size, scale: scale)
            } action: { newSize in
                guard let newSize else { return }
                let next = size?.expanded(to: newSize) ?? newSize
                if next != size { size = next }
            }
        } else {
            content
        }
    }
}
