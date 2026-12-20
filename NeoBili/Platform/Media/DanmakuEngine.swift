import NeoBiliDomain
import Synchronization
import UIKit

/// 弹幕渲染引擎。
///
/// 渲染路径全部留在 `CALayer` 层面：每条弹幕预渲染成带黑描边的位图交给 `CALayer.contents`，
/// `CADisplayLink` 通过弱引用代理只更新活动图层的 `position`（打破 `CADisplayLink -> target` 强引用环）。
/// 轨道防碰撞与追及物理由零 UIKit 的 `DanmakuLayoutEngine` 独立驱动。
final class DanmakuEngine: UIView {
    enum Mode { case video, live }

    /// 弱引用转发器：打破 `CADisplayLink` 对 `DanmakuEngine` 的强持有环。
    @MainActor
    private final class DisplayLinkTarget: NSObject {
        weak var delegate: DanmakuEngine?

        init(_ delegate: DanmakuEngine) {
            self.delegate = delegate
            super.init()
        }

        @objc func handleDisplayLink(_ link: CADisplayLink) {
            guard let delegate else {
                link.invalidate()
                return
            }
            delegate.tick(link)
        }
    }

    var mode: Mode = .video
    var coloredEnabled = true
    private var blockTop = false
    private var blockBottom = false

    func applyAppearance(fontSize: CGFloat, opacity: Double, blockTop: Bool, blockBottom: Bool) {
        let size = min(40, max(8, fontSize.isFinite ? fontSize : 15))
        if self.fontSize != size || self.blockTop != blockTop || self.blockBottom != blockBottom {
            clear(keepTimelineAt: max(0, suppressedTime ?? backgroundTime ?? injectedThrough))
            self.fontSize = size
            self.blockTop = blockTop
            self.blockBottom = blockBottom
            setNeedsLayout()
        }
        alpha = min(1, max(0.1, opacity.isFinite ? opacity : 1))
    }

    /// 弹幕铺满的高度比例；0.5 即上半屏（B 站与 PiliPlus 的默认值）。
    var area: CGFloat = 0.5
    var scrollDuration: TimeInterval = 7
    var staticDuration: TimeInterval = 4
    var fontSize: CGFloat = 15
    private(set) var isTimelinePaused = false

    /// 画面收起成标题条时置位：不注入、不推进、不启动逐帧循环。
    var isSuppressed = false {
        didSet {
            guard oldValue != isSuppressed else { return }
            if isSuppressed {
                suppressedTime = nil
                prewarmTask?.cancel()
                prewarmTask = nil
                stopTicking()
            } else if let time = suppressedTime {
                // 播放继续而画面收起时，只同步游标；恢复不能补发整段历史弹幕。
                suppressedTime = nil
                clear(keepTimelineAt: time)
            } else if layoutEngine.activeCount > 0 {
                startTickingIfNeeded()
            }
        }
    }

    private var rowHeight: CGFloat { DanmakuLayoutEngine<CALayer>.rowHeight(for: fontSize) }

    // MARK: - 视频时间轴状态

    private var items: [DanmakuItem] = []
    private var cursorIndex = 0
    private var injectedThrough = -1.0
    private var suppressedTime: TimeInterval?
    private var backgroundTime: TimeInterval?

    // MARK: - 活动图层与排布引擎

    private var layoutEngine = DanmakuLayoutEngine<CALayer>()
    private var displayLink: CADisplayLink?
    private var staticExpiryTimer: Timer?
    private var lastStaticTick: TimeInterval = 0
    private var lastTick: TimeInterval = 0
    private var isInBackground = false

    /// 活动图层硬上限：防御异常刷屏把合成器压垮，超出的直接丢弃。
    private static let maximumActiveLayers = 90
    /// 单条弹幕位图的最大像素宽度上限，防止超长文本撑爆 CGContext / Metal 2D 纹理上限。
    nonisolated static let maximumTexturePixelWidth: CGFloat = 4096
    private static let disabledActions: [String: CAAction] = [
        "position": NSNull(),
        "bounds": NSNull(),
        "contents": NSNull(),
        "hidden": NSNull()
    ]
    private var layerPool: [CALayer] = []
    private var prewarmTask: Task<Void, Never>?
    private var prewarmedThrough: TimeInterval = -.infinity

    private final class BitmapKey: NSObject, @unchecked Sendable {
        let scale: CGFloat
        let fontSize: CGFloat
        let color: UInt32
        let framed: Bool
        let text: String
        private let cachedHash: Int

        init(scale: CGFloat, fontSize: CGFloat, color: UInt32, framed: Bool, text: String) {
            self.scale = scale
            self.fontSize = fontSize
            self.color = color
            self.framed = framed
            self.text = text
            var hasher = Hasher()
            hasher.combine(scale)
            hasher.combine(fontSize)
            hasher.combine(color)
            hasher.combine(framed)
            hasher.combine(text)
            self.cachedHash = hasher.finalize()
        }

        override var hash: Int { cachedHash }
        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? BitmapKey else { return false }
            return cachedHash == other.cachedHash
                && color == other.color
                && framed == other.framed
                && fontSize == other.fontSize
                && scale == other.scale
                && text == other.text
        }
    }

    private struct SendableBitmapCache: @unchecked Sendable {
        let cache: NSCache<BitmapKey, UIImage>
    }

#if NEOBILI_REGRESSION
    private(set) var bitmapRequestCount = 0
    private(set) var timelineAdmissionCount = 0
    var isTicking: Bool { displayLink != nil || staticExpiryTimer != nil }
    private(set) var rasterizationCount = 0
#endif

    private let bitmapCache: NSCache<BitmapKey, UIImage> = {
        let cache = NSCache<BitmapKey, UIImage>()
        cache.countLimit = 600
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()
    private nonisolated static let fontCache = Mutex<[CGFloat: UIFont]>([:])
    private nonisolated static func cachedFont(size: CGFloat) -> UIFont {
        fontCache.withLock { cache in
            if let font = cache[size] { return font }
            let font = AppFont.uiFont(ofSize: size, weight: .medium)
            if cache.count >= 32 { cache.removeAll(keepingCapacity: true) }
            cache[size] = font
            return font
        }
    }

    private static let bitmapScaleLimit: CGFloat = 2
    private var cachedResourceConstrained: Bool = {
        ProcessInfo.processInfo.isLowPowerModeEnabled ||
            ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
    }()
    var renderingTime: () -> TimeInterval = { CACurrentMediaTime() }
    lazy var isResourceConstrained: () -> Bool = { [weak self] in
        self?.cachedResourceConstrained ?? false
    }
    private var rasterWindowStart: TimeInterval = -.infinity
    private var rasterCount = 0

    private func hasRasterizationBudget() -> Bool {
        let now = renderingTime()
        let constrained = isResourceConstrained()
        let interval = constrained ? 1.0 / 30 : 1.0 / 60
        if now - rasterWindowStart >= interval || now < rasterWindowStart {
            rasterWindowStart = now
            rasterCount = 0
        }
        return rasterCount < (constrained ? 2 : 4)
    }

    private func admitRasterization() -> Bool {
        guard hasRasterizationBudget() else { return false }
        rasterCount += 1
#if NEOBILI_REGRESSION
        rasterizationCount += 1
#endif
        return true
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        clearsContextBeforeDrawing = false
        clipsToBounds = true
        isInBackground = UIApplication.shared.applicationState == .background
        NotificationCenter.default.addObserver(self, selector: #selector(didEnterBackground),
            name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(willEnterForeground),
            name: UIApplication.willEnterForegroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(resourceStateDidChange),
            name: .NSProcessInfoPowerStateDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(resourceStateDidChange),
            name: ProcessInfo.thermalStateDidChangeNotification, object: nil)
    }

    // 系统可能在后台线程发送温度和低电量通知，回到主线程后再读取最新状态。
    @objc nonisolated private func resourceStateDidChange() {
        Task { @MainActor [weak self] in
            self?.refreshResourceState()
        }
    }

    private func refreshResourceState() {
        cachedResourceConstrained = ProcessInfo.processInfo.isLowPowerModeEnabled ||
            ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    isolated deinit {
        NotificationCenter.default.removeObserver(self)
        prewarmTask?.cancel()
        stopTicking()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            prewarmTask?.cancel()
            prewarmTask = nil
            stopTicking()
        } else {
            startTickingIfNeeded()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        rebuildTracks()
    }

    // MARK: - 时间轴注入（视频）

    func prepare(items: [DanmakuItem]) {
        prepare(orderedItems: Self.ordered(items), at: 0)
    }

    nonisolated static func ordered(_ items: [DanmakuItem]) -> [DanmakuItem] {
        DanmakuLayoutEngine<CALayer>.ordered(items)
    }

    func prepare(orderedItems: [DanmakuItem], at time: TimeInterval) {
        items = orderedItems
        clear(keepTimelineAt: time)
    }

    func update(currentTime: TimeInterval) {
        guard mode == .video, currentTime.isFinite, !isTimelinePaused else { return }
        if isSuppressed {
            suppressedTime = currentTime
            return
        }
        if isInBackground {
            backgroundTime = currentTime
            return
        }
        guard currentTime >= injectedThrough else { return }
        var scrollTracksFull = false
        var staticTracksFull = blockTop && blockBottom
        while cursorIndex < items.count, items[cursorIndex].time <= currentTime {
            if scrollTracksFull && staticTracksFull {
                cursorIndex = DanmakuLayoutEngine<CALayer>.timelinePartition(items, startingAt: cursorIndex) { $0 <= currentTime }
                break
            }
            let item = items[cursorIndex]
            cursorIndex += 1
            if item.isScroll ? scrollTracksFull : staticTracksFull { continue }
#if NEOBILI_REGRESSION
            timelineAdmissionCount += 1
#endif
            switch present(item) {
            case .all:
                scrollTracksFull = true
                staticTracksFull = true
            case .scroll:
                scrollTracksFull = true
            case .fixed:
                staticTracksFull = true
            case nil:
                break
            }
        }
        injectedThrough = currentTime
        schedulePrewarmIfNeeded(at: currentTime)
    }

    private struct PrewarmJob: Sendable {
        let key: BitmapKey
        let text: String
        let color: UInt32
        let framed: Bool
    }

    private func schedulePrewarmIfNeeded(at currentTime: TimeInterval) {
        guard !RuntimePolicy.isRegression, mode == .video, window != nil,
              !isInBackground, !isSuppressed, !isTimelinePaused,
              !isResourceConstrained(),
              currentTime + 0.5 >= prewarmedThrough,
              cursorIndex < items.count else { return }
        let horizon = currentTime + 1.5
        prewarmedThrough = horizon
        let scale = min(window?.screen.scale ?? traitCollection.displayScale, Self.bitmapScaleLimit)
        let fontSize = self.fontSize
        let colored = self.coloredEnabled
        let blockTop = self.blockTop
        let blockBottom = self.blockBottom
        let cache = bitmapCache
        var jobs: [PrewarmJob] = []
        jobs.reserveCapacity(24)
        var idx = cursorIndex
        while idx < items.count && jobs.count < 24 {
            let item = items[idx]
            if item.time > horizon { break }
            idx += 1
            if !item.isScroll && (item.isTop ? blockTop : blockBottom) { continue }
            let color = colored ? item.color : 0xFFFFFF
            let key = BitmapKey(scale: scale, fontSize: fontSize, color: color, framed: item.isSelf, text: item.text)
            if cache.object(forKey: key) == nil {
                jobs.append(PrewarmJob(key: key, text: item.text, color: color, framed: item.isSelf))
            }
        }
        guard !jobs.isEmpty else { return }
        prewarmTask?.cancel()
        let sendableCache = SendableBitmapCache(cache: cache)
        prewarmTask = Task.detached(priority: .utility) { [jobs, sendableCache, fontSize, scale] in
            for job in jobs {
                if Task.isCancelled { return }
                if sendableCache.cache.object(forKey: job.key) != nil { continue }
                let (image, cost) = Self.renderBitmap(text: job.text, color: job.color, fontSize: fontSize,
                                                      framed: job.framed, scale: scale)
                if Task.isCancelled { return }
                sendableCache.cache.setObject(image, forKey: job.key, cost: cost)
            }
        }
    }

    func seek(to time: TimeInterval) {
        guard mode == .video else { return }
        clear(keepTimelineAt: time)
    }

    func clear(keepTimelineAt time: TimeInterval) {
        suppressedTime = nil
        backgroundTime = nil
        prewarmTask?.cancel()
        prewarmTask = nil
        prewarmedThrough = -.infinity
        layoutEngine.clearAll { recycle($0) }
        stopTicking()
        injectedThrough = time
        cursorIndex = DanmakuLayoutEngine<CALayer>.timelinePartition(items, startingAt: 0) { $0 < time }
    }

    func setTimelinePaused(_ paused: Bool) {
        guard isTimelinePaused != paused else { return }
        isTimelinePaused = paused
        if paused {
            stopTicking()
        } else {
            startTickingIfNeeded()
        }
    }

    // MARK: - 实时注入（直播）与自发弹幕

    func enqueue(text: String, color: UInt32) {
        guard mode == .live, !isSuppressed else { return }
        present(DanmakuItem(time: 0, text: text, mode: 1, color: color))
    }

    func presentImmediately(_ item: DanmakuItem) {
        guard !isSuppressed else { return }
        present(item)
    }

    // MARK: - 轨道分配与摆放

    private func rebuildTracks() {
        layoutEngine.resize(viewportHeight: bounds.height, area: area, rowHeight: rowHeight) { layer in
            recycle(layer)
        }
    }

    private enum UnavailableTracks { case all, scroll, fixed }

    @discardableResult
    private func present(_ item: DanmakuItem) -> UnavailableTracks? {
        guard !isInBackground, bounds.width > 10, layoutEngine.activeCount < Self.maximumActiveLayers else { return .all }
        if !item.isScroll && (item.isTop ? blockTop : blockBottom) { return nil }
        guard layoutEngine.activeCount < 30 || !isResourceConstrained() else { return .all }
        rebuildTracks()
        let viewportWidth = bounds.width
        let isScroll = item.isScroll
        let firstTrackIndex: Int
        if isScroll {
            guard let index = layoutEngine.firstOpenScrollTrack(viewportWidth: viewportWidth) else { return .scroll }
            firstTrackIndex = index
        } else {
            guard let index = layoutEngine.firstOpenStaticTrack(isTop: item.isTop) else { return .fixed }
            firstTrackIndex = index
        }
#if NEOBILI_REGRESSION
        bitmapRequestCount += 1
#endif
        var trackIndex = firstTrackIndex
        var scrollSpeed: CGFloat = 0
        let displayScale = min(window?.screen.scale ?? traitCollection.displayScale, Self.bitmapScaleLimit)
        guard let image = Self.bitmapImage(
            for: item.text,
            color: coloredEnabled ? item.color : 0xFFFFFF,
            fontSize: fontSize,
            framed: item.isSelf,
            cache: bitmapCache,
            scale: displayScale,
            canPlace: { [self] width in
                guard isScroll else { return true }
                guard let placement = layoutEngine.resolveScrollPlacement(
                    startingAt: firstTrackIndex,
                    viewportWidth: viewportWidth,
                    itemWidth: width,
                    scrollDuration: scrollDuration
                ) else { return false }
                trackIndex = placement.trackIndex
                scrollSpeed = placement.speed
                return true
            },
            hasBudget: { [self] in hasRasterizationBudget() },
            canRasterize: { [self] in admitRasterization() }
        ) else { return nil }

        let layer = dequeueLayer(for: image)
        let width = layer.bounds.width
        if isScroll {
            layer.position = layoutEngine.insertScroll(
                payload: layer,
                trackIndex: trackIndex,
                width: width,
                speed: scrollSpeed,
                viewportWidth: viewportWidth,
                rowHeight: rowHeight
            )
        } else {
            layer.position = layoutEngine.insertStatic(
                payload: layer,
                trackIndex: trackIndex,
                width: width,
                duration: staticDuration,
                viewportWidth: viewportWidth,
                rowHeight: rowHeight
            )
        }
        install(layer)
        return nil
    }

    private func install(_ layer: CALayer) {
        layer.isHidden = false
        if layer.superlayer == nil { self.layer.addSublayer(layer) }
        startTickingIfNeeded()
    }

    // MARK: - 逐帧推进

    @objc private func didEnterBackground() {
        isInBackground = true
        backgroundTime = nil
        prewarmTask?.cancel()
        prewarmTask = nil
        stopTicking()
    }

    @objc private func willEnterForeground() {
        isInBackground = false
        if let time = backgroundTime {
            backgroundTime = nil
            clear(keepTimelineAt: time)
        } else {
            startTickingIfNeeded()
        }
    }

    private func startTickingIfNeeded() {
        guard window != nil, layoutEngine.activeCount > 0,
              !isInBackground, !isSuppressed,
              !(mode == .video && isTimelinePaused) else { return }
        if layoutEngine.scrollActiveCount > 0 {
            staticExpiryTimer?.invalidate()
            staticExpiryTimer = nil
            guard displayLink == nil else { return }
            let link = CADisplayLink(target: DisplayLinkTarget(self), selector: #selector(DisplayLinkTarget.handleDisplayLink(_:)))
            let maximum = mode == .video ? Float(window?.windowScene?.screen.maximumFramesPerSecond ?? 60) : 60
            link.preferredFrameRateRange = CAFrameRateRange(
                minimum: min(30, maximum),
                maximum: maximum,
                preferred: mode == .video ? nil : min(60, maximum)
            )
            link.add(to: .main, forMode: .common)
            displayLink = link
            lastTick = CACurrentMediaTime()
        } else {
            displayLink?.invalidate()
            displayLink = nil
            scheduleStaticExpiryTimer()
        }
    }

    private func scheduleStaticExpiryTimer() {
        staticExpiryTimer?.invalidate()
        staticExpiryTimer = nil
        guard let soonest = layoutEngine.soonestStaticExpiry else { return }
        lastStaticTick = CACurrentMediaTime()
        let timer = Timer(timeInterval: max(0.05, soonest), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = CACurrentMediaTime()
                let dt = min(max(0, now - self.lastStaticTick), 10)
                self.lastStaticTick = now
                self.advance(by: dt)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        staticExpiryTimer = timer
    }

    private func stopTicking() {
        displayLink?.invalidate()
        displayLink = nil
        staticExpiryTimer?.invalidate()
        staticExpiryTimer = nil
    }

    private func tick(_ link: CADisplayLink) {
        var dt = link.timestamp - lastTick
        lastTick = link.timestamp
        dt = min(dt, 0.25)
        advance(by: dt)
    }

    func advance(by dt: TimeInterval) {
        guard !isInBackground, !isSuppressed, !(mode == .video && isTimelinePaused) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        layoutEngine.advance(
            by: dt,
            updatePositionX: { layer, centerX in
                layer.position.x = centerX
            },
            removing: { layer in
                recycle(layer)
            }
        )

        if layoutEngine.activeCount == 0 {
            stopTicking()
        } else if layoutEngine.scrollActiveCount == 0 {
            if displayLink != nil {
                displayLink?.invalidate()
                displayLink = nil
            }
            if window != nil { scheduleStaticExpiryTimer() }
        }
    }

    private func dequeueLayer(for image: UIImage) -> CALayer {
        let layer: CALayer
        if let reused = layerPool.popLast() {
            layer = reused
        } else {
            layer = CALayer()
            layer.actions = Self.disabledActions
        }
        layer.bounds = CGRect(origin: .zero, size: image.size)
        layer.contents = image.cgImage
        layer.contentsScale = image.scale
        return layer
    }

    private func recycle(_ layer: CALayer) {
        layer.isHidden = true
        layer.contents = nil
        if layerPool.count < Self.maximumActiveLayers {
            layerPool.append(layer)
        } else {
            layer.removeFromSuperlayer()
        }
    }

    // MARK: - 位图渲染（含超长文本纹理像素宽度硬上限保护）

    private nonisolated static let selfFrameColor = UIColor.systemGreen
    private nonisolated static let selfFrameWidth: CGFloat = 1.5
    private nonisolated static let selfFramePadding: CGFloat = 2

    nonisolated static func clampedBitmapSize(
        rawTextSize: CGSize,
        horizontalInset: CGFloat,
        verticalInset: CGFloat,
        scale: CGFloat
    ) -> CGSize {
        let effectiveScale = max(scale, 1)
        let maxPointWidth = floor(maximumTexturePixelWidth / effectiveScale)
        let unclampedWidth = ceil(rawTextSize.width) + horizontalInset * 2
        let width = max(horizontalInset * 2 + 1, min(unclampedWidth, maxPointWidth))
        let height = max(verticalInset * 2 + 1, ceil(rawTextSize.height) + verticalInset * 2)
        return CGSize(width: width, height: height)
    }

    private static func bitmapImage(
        for text: String,
        color: UInt32,
        fontSize: CGFloat,
        framed: Bool,
        cache: NSCache<BitmapKey, UIImage>,
        scale: CGFloat,
        canPlace: (CGFloat) -> Bool,
        hasBudget: () -> Bool,
        canRasterize: () -> Bool
    ) -> UIImage? {
        let effectiveScale = max(scale, 1)
        let key = BitmapKey(scale: effectiveScale, fontSize: fontSize, color: color, framed: framed, text: text)
        if let image = cache.object(forKey: key) {
            guard canPlace(image.size.width) else { return nil }
            return image
        }
        guard hasBudget() else { return nil }
        let font = cachedFont(size: fontSize)
        let textColor = Self.color(from: color)
        let stroke: CGFloat = 8
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor,
            .strokeColor: UIColor.black,
            .strokeWidth: stroke
        ]
        let rawSize = (text as NSString).size(withAttributes: attributes)
        let inset: CGFloat = 2
        let horizontalInset = inset + (framed ? selfFramePadding : 0)
        let size = clampedBitmapSize(
            rawTextSize: rawSize,
            horizontalInset: horizontalInset,
            verticalInset: inset,
            scale: effectiveScale
        )
        guard canPlace(size.width), canRasterize() else { return nil }
        let (image, cost) = Self.renderBitmap(
            text: text,
            font: font,
            textColor: textColor,
            strokeAttributes: attributes,
            size: size,
            horizontalInset: horizontalInset,
            inset: inset,
            framed: framed,
            scale: effectiveScale
        )
        cache.setObject(image, forKey: key, cost: cost)
        return image
    }

    nonisolated static func renderBitmap(
        text: String,
        color: UInt32,
        fontSize: CGFloat,
        framed: Bool,
        scale: CGFloat
    ) -> (UIImage, Int) {
        let effectiveScale = max(scale, 1)
        let font = cachedFont(size: fontSize)
        let textColor = Self.color(from: color)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor,
            .strokeColor: UIColor.black,
            .strokeWidth: CGFloat(8)
        ]
        let rawSize = (text as NSString).size(withAttributes: attributes)
        let inset: CGFloat = 2
        let horizontalInset = inset + (framed ? selfFramePadding : 0)
        let size = clampedBitmapSize(
            rawTextSize: rawSize,
            horizontalInset: horizontalInset,
            verticalInset: inset,
            scale: effectiveScale
        )
        return renderBitmap(
            text: text,
            font: font,
            textColor: textColor,
            strokeAttributes: attributes,
            size: size,
            horizontalInset: horizontalInset,
            inset: inset,
            framed: framed,
            scale: effectiveScale
        )
    }

    private nonisolated static func renderBitmap(
        text: String,
        font: UIFont,
        textColor: UIColor,
        strokeAttributes: [NSAttributedString.Key: Any],
        size: CGSize,
        horizontalInset: CGFloat,
        inset: CGFloat,
        framed: Bool,
        scale: CGFloat
    ) -> (UIImage, Int) {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        format.preferredRange = .standard
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let fillAttributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor]
        let nsText = text as NSString
        let image = renderer.image { ctx in
            let clipRect = CGRect(
                x: horizontalInset,
                y: inset,
                width: max(1, size.width - horizontalInset * 2),
                height: max(1, size.height - inset * 2)
            )
            ctx.cgContext.saveGState()
            ctx.cgContext.clip(to: clipRect)
            let origin = CGPoint(x: horizontalInset, y: inset)
            nsText.draw(at: origin, withAttributes: strokeAttributes)
            nsText.draw(at: origin, withAttributes: fillAttributes)
            ctx.cgContext.restoreGState()
            if framed {
                let frame = CGRect(origin: .zero, size: size).insetBy(dx: selfFrameWidth / 2, dy: selfFrameWidth / 2)
                selfFrameColor.setStroke()
                let path = UIBezierPath(rect: frame)
                path.lineWidth = selfFrameWidth
                path.stroke()
            }
        }
        let cost = Int(size.width * size.height * scale * scale * 4)
        return (image, cost)
    }

    private nonisolated static func color(from value: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }
}
