import NeoBiliDomain
import Synchronization
import UIKit

/// 弹幕渲染引擎。
///
/// 渲染路径刻意全部留在 CALayer 层面：每条弹幕预渲染成一张带黑描边的位图
/// 交给 `CALayer.contents`，CADisplayLink 只更新活动图层的 `position`——
/// 合成器直接消费 transform，不触发任何布局或 SwiftUI 重算，滚动期
/// 主线程开销只有每帧几次位置赋值。位图按「字号+颜色+文本」缓存，同文本
/// 弹幕（刷屏场景）零重复渲染成本。
///
/// 两种时间轴：
/// - `.video`：由 `update(currentTime:)` 驱动注入，暂停冻结，seek 由控制器清场重排；
/// - `.live`：到达即从右缘进入，不依赖任何播放时间。
///
/// 展示规则对齐 PiliPlus（canvas_danmaku）：滚动时长 7s 穿越全屏、
/// 静态停留 4s、显示区域默认半屏、轨道防重叠含追及判定、找不到轨道就丢弃。
final class DanmakuEngine: UIView {
    enum Mode { case video, live }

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
    var isSuppressed = false { didSet {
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
        } else if activeCount > 0 {
            startTickingIfNeeded()
        }
    } }

    private var rowHeight: CGFloat { Self.rowHeight(for: fontSize) }
    private static func rowHeight(for fontSize: CGFloat) -> CGFloat { ceil(fontSize * 1.6) }

    // MARK: 视频时间轴状态

    private var items: [DanmakuItem] = []
    private var cursorIndex = 0
    private var injectedThrough = -1.0
    private var suppressedTime: TimeInterval?
    private var backgroundTime: TimeInterval?

    // MARK: 活动图层

    private struct ScrollItem {
        let layer: CALayer
        let width: CGFloat
        let speed: CGFloat
        var x: CGFloat
    }
    private struct StaticItem {
        let layer: CALayer
        var remaining: TimeInterval
    }
    private var scrollTracks: [[ScrollItem]] = []
    private var staticTracks: [StaticItem?] = []
    private var displayLink: CADisplayLink?
    private var staticExpiryTimer: Timer?
    private var lastStaticTick: TimeInterval = 0
    private var lastTick: TimeInterval = 0
    private var isInBackground = false

    /// 活动图层硬上限：防御异常刷屏把合成器压垮，超出的直接丢弃。
    private static let maximumActiveLayers = 90
    private static let disabledActions: [String: CAAction] = [
        "position": NSNull(),
        "bounds": NSNull(),
        "contents": NSNull(),
        "hidden": NSNull()
    ]
    private var activeCount = 0
    private var scrollActiveCount = 0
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
    /// Deterministic workload evidence for burst admission, without timing noise.
    private(set) var bitmapRequestCount = 0
    private(set) var timelineAdmissionCount = 0
    var isTicking: Bool { displayLink != nil || staticExpiryTimer != nil }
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
    // 2x keeps text legible while using 4/9 of the pixels of a 3x bitmap.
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
#if NEOBILI_REGRESSION
    private(set) var rasterizationCount = 0
#endif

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

    @objc private func resourceStateDidChange() {
        cachedResourceConstrained = ProcessInfo.processInfo.isLowPowerModeEnabled ||
            ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    // 刻意不写 deinit：CADisplayLink 强持有 target 形成的环由「离开窗口即停表」
    // 打破（DanmakuView.dismantle 先 removeFromSuperview，必然触发 didMoveToWindow）；
    // Swift 6 的 deinit 是 nonisolated 的，摸不到本类的主线程状态。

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
        // 画布尺寸变化（内联/全屏切换、旋转）后轨道数失效，按新尺寸重建。
        rebuildTracks()
    }

    // MARK: - 时间轴注入（视频）

    func prepare(items: [DanmakuItem]) {
        prepare(orderedItems: Self.ordered(items), at: 0)
    }

    nonisolated static func ordered(_ items: [DanmakuItem]) -> [DanmakuItem] {
        for index in items.indices.dropFirst() where !(items[index - 1].time <= items[index].time) {
            return items.sorted { $0.time < $1.time }
        }
        return items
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
                cursorIndex = timelinePartition(startingAt: cursorIndex) { $0 <= currentTime }
                break
            }
            let item = items[cursorIndex]
            cursorIndex += 1
            if item.isScroll ? scrollTracksFull : staticTracksFull { continue }
#if NEOBILI_REGRESSION
            timelineAdmissionCount += 1
#endif
            // A synchronous batch doesn't move or expire any layers. Once a
            // class of track fills, further items of that class cannot enter.
            switch present(item) {
            case .all:
                scrollTracksFull = true
                staticTracksFull = true
            case .scroll: scrollTracksFull = true
            case .fixed: staticTracksFull = true
            case nil: break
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

    /// 后台预渲染未来 1.5 秒内即将进入画面的弹幕位图，避免主线程在滚动/播放时被 CoreText 光栅化卡顿。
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

    /// 清空画面并重置注入游标；`keepTimelineAt` 为 seek 后的新位置。
    func clear(keepTimelineAt time: TimeInterval) {
        suppressedTime = nil
        backgroundTime = nil
        prewarmTask?.cancel()
        prewarmTask = nil
        prewarmedThrough = -.infinity
        for track in scrollTracks {
            for item in track { recycle(item.layer) }
        }
        for item in staticTracks {
            if let item { recycle(item.layer) }
        }
        scrollTracks = scrollTracks.map { _ in [] }
        staticTracks = staticTracks.map { _ in nil }
        activeCount = 0
        scrollActiveCount = 0
        stopTicking()
        injectedThrough = time
        // 时间轴已排序，长视频 seek 不必从开头扫描全部弹幕。
        cursorIndex = timelinePartition(startingAt: 0) { $0 < time }
    }

    private func timelinePartition(startingAt start: Int, while isBeforeBoundary: (TimeInterval) -> Bool) -> Int {
        var lower = start
        var upper = items.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if isBeforeBoundary(items[middle].time) { lower = middle + 1 }
            else { upper = middle }
        }
        return lower
    }

    func setTimelinePaused(_ paused: Bool) {
        guard isTimelinePaused != paused else { return }
        isTimelinePaused = paused
        if paused {
            // 立刻停表：已经上屏的弹幕整屏冻结（含静态到期），恢复时从
            // 新的 tick 重新起算，不跳帧。
            stopTicking()
        } else {
            startTickingIfNeeded()
        }
    }

    // MARK: - 实时注入（直播）

    func enqueue(text: String, color: UInt32) {
        guard mode == .live, !isSuppressed else { return }
        present(DanmakuItem(time: 0, text: text, mode: 1, color: color))
    }

    // MARK: - 自己发送的弹幕

    /// 发送成功后立即上屏，不等时间轴走到它。
    func presentImmediately(_ item: DanmakuItem) {
        guard !isSuppressed else { return }
        present(item)
    }

    // MARK: - 轨道分配与摆放

    private var scrollTrackCount: Int {
        max(1, Int(bounds.height * max(0.1, min(area, 1)) / rowHeight))
    }

    private func rebuildTracks() {
        let scroll = scrollTrackCount
        if scrollTracks.count < scroll {
            scrollTracks.append(contentsOf: Array(repeating: [], count: scroll - scrollTracks.count))
        } else if scrollTracks.count > scroll {
            for track in scrollTracks.dropFirst(scroll) {
                for item in track { recycle(item.layer); activeCount -= 1; scrollActiveCount -= 1 }
            }
            scrollTracks.removeLast(scrollTracks.count - scroll)
        }
        let staticCount = max(1, Int(bounds.height / rowHeight))
        if staticTracks.count != staticCount {
            resizeTracked(&staticTracks, to: staticCount) { item in
                recycle(item.layer)
                activeCount -= 1
            }
        }
    }

    /// 轨道数随画布尺寸变化。收缩时保留仍有效的槽位、把被裁掉的活动
    /// 图层移除并同步计数——直接整表置 nil 会留下冻结的残影和虚高的
    /// activeCount，最终提前触发并发上限丢弹幕。
    private func resizeTracked<T>(_ array: inout [T?], to count: Int, removing: (T) -> Void) {
        if array.count < count {
            array.append(contentsOf: Array(repeating: nil, count: count - array.count))
            return
        }
        for index in count..<array.count {
            if let item = array[index] { removing(item) }
        }
        array.removeLast(array.count - count)
    }

    private enum UnavailableTracks { case all, scroll, fixed }

    @discardableResult
    private func present(_ item: DanmakuItem) -> UnavailableTracks? {
        guard !isInBackground, bounds.width > 10, activeCount < Self.maximumActiveLayers else { return .all }
        if !item.isScroll && (item.isTop ? blockTop : blockBottom) { return nil }
        guard activeCount < 30 || !isResourceConstrained() else { return .all }
        rebuildTracks()
        let viewportWidth = bounds.width
        let isScroll = item.isScroll
        let firstTrackIndex: Int
        if isScroll {
            // Find the first open entrance before measuring or rasterizing.
            guard let index = scrollTracks.firstIndex(where: { track in
                guard let previous = track.last else { return true }
                return previous.x + previous.width <= viewportWidth
            }) else { return .scroll }
            firstTrackIndex = index
        } else {
            // Top and bottom comments fill the same lanes from opposite ends.
            let index = item.isTop ? staticTracks.firstIndex(where: { $0 == nil })
                                   : staticTracks.lastIndex(where: { $0 == nil })
            guard let index else { return .fixed }
            firstTrackIndex = index
        }
#if NEOBILI_REGRESSION
        bitmapRequestCount += 1
#endif
        var trackIndex = firstTrackIndex
        var scrollSpeed: CGFloat = 0
        guard let image = Self.bitmapImage(for: item.text, color: coloredEnabled ? item.color : 0xFFFFFF, fontSize: fontSize,
                                           framed: item.isSelf, cache: bitmapCache,
                                           scale: min(window?.screen.scale ?? traitCollection.displayScale,
                                                      Self.bitmapScaleLimit),
                                           canPlace: { [self] width in
                                               guard isScroll else { return true }
                                               let speed = (viewportWidth + width) / CGFloat(max(scrollDuration, 1))
                                               guard let index = scrollTrackIndex(startingAt: firstTrackIndex,
                                                                                  viewportWidth: viewportWidth,
                                                                                  speed: speed) else { return false }
                                               trackIndex = index
                                               scrollSpeed = speed
                                               return true
                                           },
                                           hasBudget: { [self] in hasRasterizationBudget() },
                                           canRasterize: { [self] in admitRasterization() }) else { return nil }
        let layer = dequeueLayer(for: image)
        let width = layer.bounds.width
        let y = rowHeight / 2 + rowHeight * CGFloat(trackIndex)
        if isScroll {
            scrollTracks[trackIndex].append(ScrollItem(layer: layer, width: width, speed: scrollSpeed, x: viewportWidth))
            scrollActiveCount += 1
            layer.position = CGPoint(x: viewportWidth + width / 2, y: y)
        } else {
            staticTracks[trackIndex] = StaticItem(layer: layer, remaining: max(staticDuration, 1))
            layer.position = CGPoint(x: (viewportWidth - width) / 2 + width / 2, y: y)
        }
        install(layer)
        return nil
    }

    /// In an open lane the previous comment must still exit before the new
    /// comment catches it (PiliPlus's width-dependent collision rule).
    private func scrollTrackIndex(startingAt firstIndex: Int, viewportWidth: CGFloat, speed: CGFloat) -> Int? {
        for index in firstIndex..<scrollTracks.count {
            if let previous = scrollTracks[index].last {
                let previousRight = previous.x + previous.width
                guard previousRight <= viewportWidth else { continue }
                if speed > previous.speed {
                    let catchUpTime = (viewportWidth - previousRight) / (speed - previous.speed)
                    let exitTime = previousRight / previous.speed
                    if catchUpTime < exitTime { continue }
                }
            }
            return index
        }
        return nil
    }

    private func install(_ layer: CALayer) {
        layer.isHidden = false
        if layer.superlayer == nil { self.layer.addSublayer(layer) }
        activeCount += 1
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
        guard window != nil, activeCount > 0,
              !isInBackground, !isSuppressed,
              !(mode == .video && isTimelinePaused) else { return }
        if scrollActiveCount > 0 {
            staticExpiryTimer?.invalidate()
            staticExpiryTimer = nil
            guard displayLink == nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
            // 视频页弹幕不设 preferred=60，避免在 ProMotion 屏幕上把系统刷新率仲裁拉向 60Hz 而拖慢下方列表滚动。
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
            // Only static (top/bottom) danmaku are on screen: schedule a one-shot timer
            // for the earliest expiry instead of waking MainActor at 60-120Hz.
            displayLink?.invalidate()
            displayLink = nil
            scheduleStaticExpiryTimer()
        }
    }

    private func scheduleStaticExpiryTimer() {
        staticExpiryTimer?.invalidate()
        staticExpiryTimer = nil
        guard let soonest = staticTracks.compactMap({ $0?.remaining }).min() else { return }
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

    @objc private func tick(_ link: CADisplayLink) {
        var dt = link.timestamp - lastTick
        lastTick = link.timestamp
        // 后台/暂停恢复后的第一帧可能带巨大间隔，钳制避免整屏弹幕瞬移。
        dt = min(dt, 0.25)

        advance(by: dt)
    }

    func advance(by dt: TimeInterval) {
        guard !isInBackground, !isSuppressed, !(mode == .video && isTimelinePaused) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for index in scrollTracks.indices {
            let expired = advanceTrack(&scrollTracks[index], by: CGFloat(max(0, dt)))
            activeCount -= expired
            scrollActiveCount -= expired
        }
        for index in staticTracks.indices {
            guard var item = staticTracks[index] else { continue }
            item.remaining -= max(0, dt)
            if item.remaining <= 0 {
                recycle(item.layer)
                activeCount -= 1
                staticTracks[index] = nil
            } else {
                staticTracks[index] = item
            }
        }
        if activeCount == 0 {
            stopTicking()
        } else if scrollActiveCount == 0 {
            if displayLink != nil {
                displayLink?.invalidate()
                displayLink = nil
            }
            if window != nil { scheduleStaticExpiryTimer() }
        }
    }

    /// Stable in-place compaction keeps each lane's buffer across display-link
    /// ticks, including frames that expire multiple comments. The last survivor
    /// must remain the newest one because admission uses it for collision checks.
    private func advanceTrack(_ track: inout [ScrollItem], by dt: CGFloat) -> Int {
        var survivorCount = 0
        for index in track.indices {
            var item = track[index]
            item.x -= dt * item.speed
            if item.x + item.width <= 0 {
                recycle(item.layer)
            } else {
                item.layer.position.x = item.x + item.width / 2
                track[survivorCount] = item
                survivorCount += 1
            }
        }
        let expiredCount = track.count - survivorCount
        if expiredCount > 0 { track.removeLast(expiredCount) }
        return expiredCount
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

    // MARK: - 位图渲染

    /// 自己发送的弹幕外框：颜色、线宽与 PiliPlus（canvas_danmaku）一致，左右比文字多留一点空隙。
    private nonisolated static let selfFrameColor = UIColor.systemGreen
    private nonisolated static let selfFrameWidth: CGFloat = 1.5
    private nonisolated static let selfFramePadding: CGFloat = 2

    private static func bitmapImage(for text: String, color: UInt32, fontSize: CGFloat, framed: Bool,
                                    cache: NSCache<BitmapKey, UIImage>, scale: CGFloat,
                                    canPlace: (CGFloat) -> Bool, hasBudget: () -> Bool, canRasterize: () -> Bool) -> UIImage? {
        let key = BitmapKey(scale: scale, fontSize: fontSize, color: color, framed: framed, text: text)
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
        let size = CGSize(width: ceil(rawSize.width) + horizontalInset * 2, height: ceil(rawSize.height) + inset * 2)
        guard canPlace(size.width), canRasterize() else { return nil }
        let (image, cost) = Self.renderBitmap(text: text, font: font, textColor: textColor,
                                              strokeAttributes: attributes, size: size,
                                              horizontalInset: horizontalInset, inset: inset,
                                              framed: framed, scale: scale)
        cache.setObject(image, forKey: key, cost: cost)
        return image
    }

    private nonisolated static func renderBitmap(text: String, color: UInt32, fontSize: CGFloat,
                                                 framed: Bool, scale: CGFloat) -> (UIImage, Int) {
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
        let size = CGSize(width: ceil(rawSize.width) + horizontalInset * 2, height: ceil(rawSize.height) + inset * 2)
        return renderBitmap(text: text, font: font, textColor: textColor, strokeAttributes: attributes,
                            size: size, horizontalInset: horizontalInset, inset: inset,
                            framed: framed, scale: scale)
    }

    private nonisolated static func renderBitmap(text: String, font: UIFont, textColor: UIColor,
                                                 strokeAttributes: [NSAttributedString.Key: Any],
                                                 size: CGSize, horizontalInset: CGFloat, inset: CGFloat,
                                                 framed: Bool, scale: CGFloat) -> (UIImage, Int) {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        // Standard 8-bit sRGB halves bitmap memory and GPU texture upload bandwidth vs RGBA16F on P3 screens.
        format.preferredRange = .standard
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let fillAttributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor]
        let nsText = text as NSString
        let image = renderer.image { _ in
            let origin = CGPoint(x: horizontalInset, y: inset)
            // Stroke and fill in separate passes: an attributed-string stroke
            // is centered on the glyph edge and otherwise eats into the stems.
            nsText.draw(at: origin, withAttributes: strokeAttributes)
            nsText.draw(at: origin, withAttributes: fillAttributes)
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
        UIColor(red: CGFloat((value >> 16) & 0xFF) / 255,
                green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255,
                alpha: 1)
    }
}
