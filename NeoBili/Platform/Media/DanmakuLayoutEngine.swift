import CoreGraphics
import Foundation
import NeoBiliDomain

/// 零 UIKit 依赖的弹幕轨道排布与防碰撞物理引擎：
/// - 滚动轨道：入口不重叠 + 速度追及判定（新弹幕离开左缘前不追上前一条弹幕右缘）；
/// - 顶部/底部静态轨道：共享同一组纵向槽位，分别自顶向下、自底向上分配；
/// - 视口伸缩时保留有效轨道并精准回收被裁剪槽位的载荷。
struct DanmakuLayoutEngine<Payload> {
    struct ScrollItem {
        let payload: Payload
        let width: CGFloat
        let speed: CGFloat
        var x: CGFloat
    }

    struct StaticItem {
        let payload: Payload
        var remaining: TimeInterval
    }

    private(set) var scrollTracks: [[ScrollItem]] = []
    private(set) var staticTracks: [StaticItem?] = []
    private(set) var activeCount = 0
    private(set) var scrollActiveCount = 0

    static func rowHeight(for fontSize: CGFloat) -> CGFloat {
        ceil(fontSize * 1.6)
    }

    static func ordered(_ items: [DanmakuItem]) -> [DanmakuItem] {
        for index in items.indices.dropFirst() where !(items[index - 1].time <= items[index].time) {
            return items.sorted { $0.time < $1.time }
        }
        return items
    }

    static func timelinePartition(
        _ items: [DanmakuItem],
        startingAt start: Int,
        while isBeforeBoundary: (TimeInterval) -> Bool
    ) -> Int {
        var lower = start
        var upper = items.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if isBeforeBoundary(items[middle].time) {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return lower
    }

    var soonestStaticExpiry: TimeInterval? {
        staticTracks.compactMap { $0?.remaining }.min()
    }

    mutating func resize(
        viewportHeight: CGFloat,
        area: CGFloat,
        rowHeight: CGFloat,
        removing: (Payload) -> Void
    ) {
        let safeRowHeight = max(1, rowHeight)
        let clampedArea = max(0.1, min(area, 1))
        let desiredScrollCount = max(1, Int(viewportHeight * clampedArea / safeRowHeight))
        if scrollTracks.count < desiredScrollCount {
            scrollTracks.append(contentsOf: Array(repeating: [], count: desiredScrollCount - scrollTracks.count))
        } else if scrollTracks.count > desiredScrollCount {
            for track in scrollTracks.dropFirst(desiredScrollCount) {
                for item in track {
                    removing(item.payload)
                    activeCount -= 1
                    scrollActiveCount -= 1
                }
            }
            scrollTracks.removeLast(scrollTracks.count - desiredScrollCount)
        }

        let desiredStaticCount = max(1, Int(viewportHeight / safeRowHeight))
        if staticTracks.count < desiredStaticCount {
            staticTracks.append(contentsOf: Array(repeating: nil, count: desiredStaticCount - staticTracks.count))
        } else if staticTracks.count > desiredStaticCount {
            for index in desiredStaticCount..<staticTracks.count {
                if let item = staticTracks[index] {
                    removing(item.payload)
                    activeCount -= 1
                }
            }
            staticTracks.removeLast(staticTracks.count - desiredStaticCount)
        }
    }

    func firstOpenScrollTrack(viewportWidth: CGFloat) -> Int? {
        scrollTracks.firstIndex { track in
            guard let previous = track.last else { return true }
            return previous.x + previous.width <= viewportWidth
        }
    }

    func firstOpenStaticTrack(isTop: Bool) -> Int? {
        isTop
            ? staticTracks.firstIndex(where: { $0 == nil })
            : staticTracks.lastIndex(where: { $0 == nil })
    }

    func resolveScrollPlacement(
        startingAt firstIndex: Int,
        viewportWidth: CGFloat,
        itemWidth: CGFloat,
        scrollDuration: TimeInterval
    ) -> (trackIndex: Int, speed: CGFloat)? {
        let speed = (viewportWidth + itemWidth) / CGFloat(max(scrollDuration, 1))
        guard speed > 0, firstIndex >= 0, firstIndex < scrollTracks.count else { return nil }
        for index in firstIndex..<scrollTracks.count {
            if let previous = scrollTracks[index].last {
                let previousRight = previous.x + previous.width
                guard previousRight <= viewportWidth else { continue }
                if speed > previous.speed, previous.speed > 0 {
                    let catchUpTime = (viewportWidth - previousRight) / (speed - previous.speed)
                    let exitTime = previousRight / previous.speed
                    if catchUpTime < exitTime { continue }
                }
            }
            return (index, speed)
        }
        return nil
    }

    @discardableResult
    mutating func insertScroll(
        payload: Payload,
        trackIndex: Int,
        width: CGFloat,
        speed: CGFloat,
        viewportWidth: CGFloat,
        rowHeight: CGFloat
    ) -> CGPoint {
        scrollTracks[trackIndex].append(ScrollItem(payload: payload, width: width, speed: speed, x: viewportWidth))
        activeCount += 1
        scrollActiveCount += 1
        let y = rowHeight / 2 + rowHeight * CGFloat(trackIndex)
        return CGPoint(x: viewportWidth + width / 2, y: y)
    }

    @discardableResult
    mutating func insertStatic(
        payload: Payload,
        trackIndex: Int,
        width: CGFloat,
        duration: TimeInterval,
        viewportWidth: CGFloat,
        rowHeight: CGFloat
    ) -> CGPoint {
        staticTracks[trackIndex] = StaticItem(payload: payload, remaining: max(duration, 1))
        activeCount += 1
        let y = rowHeight / 2 + rowHeight * CGFloat(trackIndex)
        return CGPoint(x: (viewportWidth - width) / 2 + width / 2, y: y)
    }

    mutating func advance(
        by dt: TimeInterval,
        updatePositionX: (Payload, CGFloat) -> Void,
        removing: (Payload) -> Void
    ) {
        let clampedDT = CGFloat(max(0, dt))
        for index in scrollTracks.indices {
            let expired = Self.advanceScrollTrack(
                &scrollTracks[index],
                by: clampedDT,
                updatePositionX: updatePositionX,
                removing: removing
            )
            activeCount -= expired
            scrollActiveCount -= expired
        }
        let elapsedSeconds = max(0, dt)
        for index in staticTracks.indices {
            guard var item = staticTracks[index] else { continue }
            item.remaining -= elapsedSeconds
            if item.remaining <= 0 {
                removing(item.payload)
                activeCount -= 1
                staticTracks[index] = nil
            } else {
                staticTracks[index] = item
            }
        }
    }

    mutating func clearAll(removing: (Payload) -> Void) {
        for track in scrollTracks {
            for item in track { removing(item.payload) }
        }
        for item in staticTracks {
            if let item { removing(item.payload) }
        }
        scrollTracks = scrollTracks.map { _ in [] }
        staticTracks = staticTracks.map { _ in nil }
        activeCount = 0
        scrollActiveCount = 0
    }

    private static func advanceScrollTrack(
        _ track: inout [ScrollItem],
        by dt: CGFloat,
        updatePositionX: (Payload, CGFloat) -> Void,
        removing: (Payload) -> Void
    ) -> Int {
        var survivorCount = 0
        for index in track.indices {
            var item = track[index]
            item.x -= dt * item.speed
            if item.x + item.width <= 0 {
                removing(item.payload)
            } else {
                updatePositionX(item.payload, item.x + item.width / 2)
                track[survivorCount] = item
                survivorCount += 1
            }
        }
        let expiredCount = track.count - survivorCount
        if expiredCount > 0 { track.removeLast(expiredCount) }
        return expiredCount
    }
}
