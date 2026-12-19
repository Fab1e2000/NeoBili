import NeoBiliCore
import NeoBiliDomain
import SwiftUI
import UIKit

/// 评论表情的图片仓库。
///
/// 表情要嵌在文字行里，所以不能用普通的异步图片视图——`Text` 只接受已经就绪、
/// 且尺寸正确的 `Image`。这里按 URL 合并加载，将原图归一化到最长 512 像素并
/// 有界缓存。后台按「URL + 目标高度 + 显示缩放」生成小图，正文读取对应缓存。
@MainActor
@Observable
final class CommentEmoteStore {
    private nonisolated static let scaledByteBudget = 32 * 1024 * 1024

    @Observable
    final class EmoteState {
        var renderRevision = 0
    }
    // Each comment observes only the URLs it renders, not the whole image dictionary.
    @ObservationIgnored private var emoteStates: [URL: EmoteState] = [:]
    private(set) var memoryWarningRevision = 0

    private func state(for url: URL) -> EmoteState {
        if let existing = emoteStates[url] { return existing }
        let entry = EmoteState()
        emoteStates[url] = entry
        return entry
    }
    @ObservationIgnored private let originalsCache: ImageMemoryCache<URL, UIImage>
    private let notifications: NotificationCenter
    @ObservationIgnored private nonisolated(unsafe) var memoryPressureObserver: (any NSObjectProtocol)?
    @ObservationIgnored private let requests = ImageRequestPool<URL, UIImage>()
    @ObservationIgnored private let renderRequests = ImageRequestPool<RenderRequest, Void>()
    @ObservationIgnored private let loader: @Sendable (URL) async throws -> UIImage
    @ObservationIgnored private let maximumPixelDimension: CGFloat
    @ObservationIgnored private let scaledCache: ImageMemoryCache<RenderRequest, UIImage>

    private nonisolated static func defaultLoad(_ url: URL) async throws -> UIImage {
        let pipeline = BiliImagePipeline.live
        let pixelSize = ImagePixelSize(points: CGSize(width: 192, height: 192), scale: 1)
        let data: Data
        if let pixelSize, let resized = BiliImageLoader.cdnResizedURL(for: url, pixelSize: pixelSize) {
            do { data = try await pipeline.download(resized) }
            catch {
                guard !Task.isCancelled else { throw error }
                data = try await pipeline.download(url)
            }
        } else {
            data = try await pipeline.download(url)
        }
        try await pipeline.decodeGate.enter()
        do {
            try Task.checkCancellation()
            let decoding = Task.detached(priority: .utility) {
                try Task.checkCancellation()
                guard let decoded = ImageDownsampling.decode(data, fitting: pixelSize) else {
                    throw BiliAPIError.invalidURL
                }
                return UIImage(cgImage: decoded)
            }
            let image = try await withTaskCancellationHandler {
                try await decoding.value
            } onCancel: { decoding.cancel() }
            await pipeline.decodeGate.leave()
            return image
        } catch {
            await pipeline.decodeGate.leave()
            throw error
        }
    }

    init(maximumOriginalBytes: Int = 16 * 1024 * 1024,
         notifications: NotificationCenter = .default,
         loader: @escaping @Sendable (URL) async throws -> UIImage = CommentEmoteStore.defaultLoad) {
        let budget = max(4096, maximumOriginalBytes)
        let cache = ImageMemoryCache<URL, UIImage>(maximumBytes: budget, maximumEntries: 256)
        let variants = ImageMemoryCache<RenderRequest, UIImage>(maximumBytes: Self.scaledByteBudget, maximumEntries: 800)
        originalsCache = cache
        scaledCache = variants
        self.notifications = notifications
        // Align to 16 pixels so a 64-byte-aligned RGBA row also fits the budget.
        maximumPixelDimension = min(512, floor(sqrt(CGFloat(budget) / 4) / 16) * 16)
        self.loader = loader
        memoryPressureObserver = notifications.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil
        ) { [weak self] _ in
            cache.removeAll()
            variants.removeAll()
            Task { @MainActor in
                self?.emoteStates.removeAll(keepingCapacity: false)
                self?.memoryWarningRevision &+= 1
            }
        }
    }

    deinit {
        if let memoryPressureObserver { notifications.removeObserver(memoryPressureObserver) }
    }

    struct RenderSize: Hashable, Sendable {
        let points: CGSize
        let scale: CGFloat
    }

    private struct RenderRequest: Hashable, Sendable {
        let url: URL
        let size: RenderSize
    }

    func needsRender(for url: URL, sizes: Set<RenderSize>) -> Bool {
        sizes.contains { scaledCache.value(for: RenderRequest(url: url, size: $0)) == nil }
    }

    /// 返回已按目标高度缩放的表情。未就绪时调用方使用同尺寸占位图。
    func image(for url: URL, size: RenderSize, observesChanges: Bool = true) -> UIImage? {
        let request = RenderRequest(url: url, size: size)
        if let cached = scaledCache.value(for: request) { return cached }
        if observesChanges { _ = state(for: url).renderRevision }
        return nil
    }

    func preload(renderSizes: [URL: Set<RenderSize>]) async {
        let pending = renderSizes.filter { needsRender(for: $0.key, sizes: $0.value) }
        guard !pending.isEmpty else { return }
        var iterator = pending.makeIterator()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<4 {
                guard !Task.isCancelled, let (url, sizes) = iterator.next() else { break }
                group.addTask { [weak self] in await self?.load(url: url, sizes: sizes) }
            }
            for await _ in group {
                guard !Task.isCancelled else { group.cancelAll(); break }
                if let (url, sizes) = iterator.next() {
                    group.addTask { [weak self] in await self?.load(url: url, sizes: sizes) }
                }
            }
        }
    }

    @ObservationIgnored private var renderObservers: [
        UUID: (sizes: [URL: Set<RenderSize>], callback: (URL, RenderSize, UIImage) -> Void)
    ] = [:]

    func observeRenders(_ sizes: [URL: Set<RenderSize>], observer: UUID,
                        onChange: @escaping (URL, RenderSize, UIImage) -> Void) {
        renderObservers[observer] = (sizes, onChange)
    }

    func stopObservingRenders(_ observer: UUID) {
        renderObservers.removeValue(forKey: observer)
    }

    private func load(url: URL, sizes: Set<RenderSize>) async {
        do {
            let prepared: UIImage
            if let cached = originalsCache.value(for: url) {
                prepared = cached
            } else {
                prepared = try await requests.value(for: url) { [originalsCache, loader, maximumPixelDimension] in
                    if let cached = originalsCache.value(for: url) { return cached }
                    let image = try await loader(url)
                    let prepared = try await Self.prepareOriginal(image, maximumDimension: maximumPixelDimension)
                    try Task.checkCancellation()
                    originalsCache.insert(prepared, for: url, cost: Self.pixelCost(prepared))
                    return prepared
                }
            }
            for size in sizes { try await prepareRender(RenderRequest(url: url, size: size), from: prepared) }
        } catch { /* Keep the fixed placeholder until a later appearance can retry. */ }
    }

    private func prepareRender(_ request: RenderRequest, from image: UIImage) async throws {
        guard scaledCache.value(for: request) == nil else { return }
        try await renderRequests.value(for: request) { [weak self, scaledCache] in
            if try await Self.render(image, request: request, cache: scaledCache) {
                await self?.publishRender(request)
            }
        }
    }

    private func publishRender(_ request: RenderRequest) {
        guard let bitmap = scaledCache.value(for: request) else { return }
        emoteStates[request.url]?.renderRevision &+= 1
        for entry in renderObservers.values where entry.sizes[request.url]?.contains(request.size) == true {
            entry.callback(request.url, request.size, bitmap)
        }
    }

    @concurrent
    private static func prepareOriginal(_ image: UIImage, maximumDimension: CGFloat) async throws -> UIImage {
        try Task.checkCancellation()
        return prepared(image, maximumDimension: maximumDimension)
    }

    @concurrent
    private static func render(_ image: UIImage, request: RenderRequest,
                               cache: ImageMemoryCache<RenderRequest, UIImage>) async throws -> Bool {
        try Task.checkCancellation()
        guard cache.value(for: request) == nil else { return false }
        let bitmap = scaled(image, to: request.size.points, scale: request.size.scale)
        try Task.checkCancellation()
        cache.insert(bitmap, for: request, cost: pixelCost(bitmap))
        return true
    }

    private nonisolated static func prepared(_ image: UIImage, maximumDimension: CGFloat) -> UIImage {
        let longestSide = max(image.size.width, image.size.height) * image.scale
        let normalized: UIImage
        let bitmapBytes = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        if longestSide > maximumDimension || bitmapBytes > Int(maximumDimension * maximumDimension * 4) {
            let ratio = min(image.scale, maximumDimension / max(image.size.width, image.size.height))
            let size = CGSize(width: max(1, floor(image.size.width * ratio)),
                              height: max(1, floor(image.size.height * ratio)))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.preferredRange = .standard
            normalized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero, size: size))
            }
        } else { normalized = image }
        return normalized
    }

    private nonisolated static func pixelCost(_ image: UIImage) -> Int {
        guard let cg = image.cgImage else { return 0 }
        return cg.bytesPerRow * cg.height
    }

    /// `Text` 里的图片是按点尺寸原样画的，没法再 resize，所以在这里就缩到位。
    private nonisolated static func scaled(_ image: UIImage, to size: CGSize, scale: CGFloat) -> UIImage {
        let ratio = min(size.width / image.size.width, size.height / image.size.height)
        let fitted = CGSize(width: image.size.width * ratio, height: image.size.height * ratio)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = scale
        format.preferredRange = .standard
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(x: (size.width - fitted.width) / 2, y: (size.height - fitted.height) / 2,
                                  width: fitted.width, height: fitted.height))
        }
    }
}

/// 一段可能带表情的评论正文。
///
/// 正文里的表情是 `[doge]` 这样的字面量。这里把它按表情表切成若干段，
/// 已知表情使用同尺寸的占位图和位图，未知表情保留原文。
struct CommentEmoteText: View {
    let message: String
    let emotes: [String: CommentEmote]
    var links: [String: CommentJumpLink] = [:]
    let font: Font
    /// 表情随这套文字样式的档位一起缩放。`Font` 本身查不回样式信息，
    /// 所以单独传一份进来。
    let textStyle: Font.TextStyle
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appThemeColor) private var themeColor
    @AppStorage(AppTheme.storageKey) private var themeID = AppTheme.defaultID
    @Environment(\.commentTimeJump) private var timeJump
    @Environment(\.openURL) private var openURL

    @Environment(\.commentEmoteStore) private var environmentStore
    private struct LoadIdentity: Equatable {
        let store: ObjectIdentifier?
        let emotes: [String: CommentEmote]
        let textStyle: Font.TextStyle
        let typeSize: DynamicTypeSize
        let scale: CGFloat
        let memoryWarningRevision: Int?
        let needsImages: Bool
    }

    var body: some View {
        let store = emotes.isEmpty ? nil : environmentStore
        let content = composed(using: store)
        let identity = LoadIdentity(store: store.map(ObjectIdentifier.init), emotes: emotes, textStyle: textStyle,
                                    typeSize: typeSize, scale: displayScale,
                                    memoryWarningRevision: store?.memoryWarningRevision,
                                    needsImages: content.hasMissingImages)
        return content.text
            .font(font)
            .environment(\.openURL, OpenURLAction { url in
                guard let seconds = CommentTimeLinks.seconds(from: url) else {
                    openURL(url)
                    return .handled
                }
                timeJump?(seconds)
                return .handled
            })
            .task(id: identity) {
                guard identity.needsImages, let store else { return }
                await Self.preload(emotes, store: store, textStyle: textStyle,
                                   typeSize: typeSize, scale: displayScale)
            }
    }

    static func preload(_ emotes: [String: CommentEmote], store: CommentEmoteStore, textStyle: Font.TextStyle,
                        typeSize: DynamicTypeSize, scale: CGFloat) async {
        let font = scaledFont(textStyle: textStyle, typeSize: typeSize)
        var sizes: [URL: Set<CommentEmoteStore.RenderSize>] = [:]
        for emote in emotes.values {
            guard let url = emote.secureURL else { continue }
            // SwiftUI 的 `Text` 不会为负向 `baselineOffset` 撑开行底，这里只预载
            // 能安全落在行盒里的尺寸，和正文组合时保持一致。
            sizes[url, default: []].insert(renderSize(for: emote, font: font, scale: scale, constrainedToLineBox: true))
        }
        await store.preload(renderSizes: sizes)
    }

    private func composed(using store: CommentEmoteStore?) -> (text: Text, hasMissingImages: Bool) {
        // 一次组合只求一次字号；每个表情不再反复创建 UIFontMetrics / traits。
        let scaledFont = emotes.isEmpty ? nil : Self.scaledFont(textStyle: textStyle, typeSize: typeSize)
        let activeThemeKey = AppTheme.selected(themeID).id
        let uiStyle: UIUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        guard let store else {
            let text = CommentLinks.attributed(
                message,
                metadata: links,
                includesTimes: timeJump != nil,
                linkColor: themeColor,
                themeKey: activeThemeKey
            )
            return (Text(text), false)
        }
        var hasMissingImages = false
        let segments = CommentEmoteSegments.prepared(message: message, emotes: emotes)
        guard !segments.isEmpty else { return (Text(verbatim: ""), false) }
        var interpolation = LocalizedStringKey.StringInterpolation(literalCapacity: 0, interpolationCount: segments.count)
        for segment in segments {
            switch segment {
            case .text(let value):
                interpolation.appendInterpolation(
                    Text(CommentLinks.attributed(
                        value,
                        metadata: links,
                        includesTimes: timeJump != nil,
                        linkColor: themeColor,
                        themeKey: activeThemeKey
                    ))
                )
            case .emote(let literal, let emote):
                guard let url = emote.secureURL, let font = scaledFont else {
                    interpolation.appendInterpolation(Text(verbatim: literal))
                    continue
                }
                let size = Self.renderSize(for: emote, font: font, scale: displayScale, constrainedToLineBox: true)
                let baseline = Self.baseline(for: emote, height: size.points.height, font: font)
                let bitmap = store.image(for: url, size: size)
                if bitmap == nil { hasMissingImages = true }
                let image = bitmap ?? Self.placeholder(size: size, style: uiStyle)
                interpolation.appendInterpolation(Text(Image(uiImage: image)).baselineOffset(baseline))
            }
        }
        return (Text(LocalizedStringKey(stringInterpolation: interpolation)), hasMissingImages)
    }

    private static let placeholders: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 64
        return cache
    }()

    static func placeholder(
        size renderSize: CommentEmoteStore.RenderSize,
        style: UIUserInterfaceStyle = UITraitCollection.current.userInterfaceStyle
    ) -> UIImage {
        let size = renderSize.points
        let resolvedStyle: UIUserInterfaceStyle = style == .dark ? .dark : .light
        let styleToken = resolvedStyle == .dark ? "dark" : "light"
        let key = "\(size.width)|\(size.height)|\(renderSize.scale)|\(styleToken)" as NSString
        if let cached = placeholders.object(forKey: key) { return cached }
        let format = UIGraphicsImageRendererFormat()
        format.scale = renderSize.scale
        let fill = UIColor.secondaryLabel
            .resolvedColor(with: UITraitCollection(userInterfaceStyle: resolvedStyle))
            .withAlphaComponent(0.18)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            fill.setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1),
                         cornerRadius: size.height / 4).fill()
        }
        placeholders.setObject(image, forKey: key)
        return image
    }

    /// - Parameter constrainedToLineBox: SwiftUI `Text` 的负向 `baselineOffset`
    ///   只平移绘制位置，不会像 TextKit 那样撑开行底；此时把表情限制在真实
    ///   CJK 行盒内，避免大表情压到下一行或被裁切。
    nonisolated static func renderSize(for emote: CommentEmote, font: UIFont, scale: CGFloat,
                                       constrainedToLineBox: Bool = false) -> CommentEmoteStore.RenderSize {
        let metrics = CJKTextMetrics.metrics(for: font)
        let envelope = metrics.lineHeight
        let nominal = font.pointSize * 1.4
        var height: CGFloat
        if emote.isLarge {
            height = min(max((nominal * 1.9).rounded(), envelope * 1.4), 44)
            if constrainedToLineBox { height = min(height, envelope) }
        } else {
            // 之前这里用的是 SF Pro 的 `lineHeight`，会把 21pt 的苹方行盒压到
            // 17.9pt；`envelope` 现在已经是真实 CJK 行盒，nominal 可以生效。
            height = min(nominal, envelope)
        }
        height = (height * scale).rounded() / scale
        var width = height
        if let w = emote.width, let h = emote.height, w > 0, h > 0 {
            let ratio = min(4, max(0.75, CGFloat(w) / CGFloat(h)))
            width = (height * ratio * scale).rounded() / scale
        }
        return .init(points: CGSize(width: width, height: height), scale: scale)
    }

    nonisolated static func baseline(for emote: CommentEmote, height: CGFloat, font: UIFont) -> CGFloat {
        // 行内附件围绕汉字光学中心居中：`bounds.origin.y` 是图片底边相对基线的偏移，
        // 所以减去半个表情高度。大表情在 TextKit 中会同步撑开行底；
        // SwiftUI 路径则由 `constrainedToLineBox` 限制尺寸。
        CJKTextMetrics.metrics(for: font).opticalCenter - height / 2
    }

    /// 当前档位下这套样式的实际字体。
    nonisolated static func scaledFont(textStyle: Font.TextStyle, typeSize: DynamicTypeSize) -> UIFont {
        let category = Self.contentCategory(typeSize)
        let traits = UITraitCollection(preferredContentSizeCategory: category)
        let style: UIFont.TextStyle
        let baseSize: CGFloat
        switch textStyle {
        case .caption, .caption2: (style, baseSize) = (.caption1, 12)
        case .footnote: (style, baseSize) = (.footnote, 13)
        case .body: (style, baseSize) = (.body, 17)
        default: (style, baseSize) = (.subheadline, 15)
        }
        return UIFontMetrics(forTextStyle: style)
            .scaledFont(for: AppFont.uiFont(ofSize: baseSize), compatibleWith: traits)
    }

    /// 把 SwiftUI 的档位枚举翻成 UIKit 的内容大小分类。
    nonisolated static func contentCategory(_ size: DynamicTypeSize) -> UIContentSizeCategory {
        switch size {
        case .xSmall: .extraSmall
        case .small: .small
        case .medium: .medium
        case .large: .large
        case .xLarge: .extraLarge
        case .xxLarge: .extraExtraLarge
        case .xxxLarge: .extraExtraExtraLarge
        case .accessibility1: .accessibilityMedium
        case .accessibility2: .accessibilityLarge
        case .accessibility3: .accessibilityExtraLarge
        case .accessibility4: .accessibilityExtraExtraLarge
        case .accessibility5: .accessibilityExtraExtraExtraLarge
        @unknown default: .large
        }
    }

}
