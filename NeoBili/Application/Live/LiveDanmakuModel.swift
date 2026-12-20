import NeoBiliDomain
import Foundation
import Synchronization
import SwiftUI
import UIKit

/// 直播间弹幕与 SC 的展示状态；连接生命周期由注入的实时通道负责。
///
/// 协议对齐 PiliPlus（lib/tcp/live.dart）：`getDanmuInfo` 拿 token 与服务器列表，
/// WebSocket 认证包 protover 2（zlib 压缩，iOS 用系统 Compression 解，不引第三方），
/// 30 秒心跳，op=5 的 JSON 消息里只消费 `DANMU_MSG` 与 SC 两类——其余
/// （进场、礼物、舰长）按 PiliPlus 的默认行为静默丢弃。
@MainActor
@Observable
final class LiveDanmakuModel {
    typealias SuperChatLoader = @MainActor (Int) async throws -> [[String: Any]]

    struct ConnectionContext: Equatable {
        let roomID: Int
        let hasRenderedFirstFrame: Bool
        let scenePhase: ScenePhase
    }

    struct Medal: Hashable, Sendable {
        let name: String
        let level: Int
    }

    struct Message: Identifiable, Sendable {
        let id: String
        let name: String
        let text: String
        /// 服务端下发的弹幕颜色（ARGB）；nil 用默认白色。
        let color: UInt32?
        /// 表情弹幕（dm_type=1）的图片与原始尺寸。
        let emoteURL: URL?
        let emoteSize: CGSize?
        let medal: Medal?
    }

    struct SuperChat: Identifiable, Sendable {
        let id: Int
        let price: Int
        let message: String
        let userName: String
        let faceURL: URL?
        let start: TimeInterval
        let end: TimeInterval
        let backgroundColor: Color
        let bottomColor: Color
        let userNameColor: Color
        let closeIconColor: Color
        let priceColor: Color
        let fontColor: Color

        func remaining(at now: TimeInterval = Date().timeIntervalSince1970) -> TimeInterval { end - now }
        var isValid: Bool { remaining() > 0 }
        func bannerDuration(at now: TimeInterval) -> TimeInterval { max(0, min(10, remaining(at: now))) }
    }

    typealias ConnectionState = LiveDanmakuConnectionState

    private(set) var messages: [Message] = []
    private(set) var superChats: [SuperChat] = []
    private(set) var popularity: Int?
    private(set) var connection: ConnectionState = .idle

    /// 全屏飘幕引擎由 overlay 挂载；新弹幕到达时直接推给它。
    private weak var flowEngine: DanmakuEngine?
    private var hiddenSuperChatIDs: Set<Int> = []
    private var deletedSuperChatIDs: Set<Int> = []

    private var roomID = 0
    @ObservationIgnored private let stream: any LiveDanmakuStreaming
    private var connectGeneration = 0
    @ObservationIgnored private var pendingStart: Task<Void, Never>?
    @ObservationIgnored private var historyTask: Task<Void, Never>?
    @ObservationIgnored private let superChatLoader: SuperChatLoader
    @ObservationIgnored private var pendingMessages: [Message] = []
    @ObservationIgnored private var messageFlushTask: Task<Void, Never>?

    static let messageLimit = 200
    private static let messageTrimmedCount = 150
    private static let superChatLimit = 5

    init(stream: any LiveDanmakuStreaming = ApplicationServices.makeLiveDanmakuStream(), superChatLoader: @escaping SuperChatLoader = { try await ApplicationServices.live.streaming.superChatList(roomID: $0) }) {
        self.stream = stream
        self.superChatLoader = superChatLoader
    }

    // MARK: - 生命周期

    func updateConnection(from previous: ConnectionContext, to current: ConnectionContext) {
        if current.scenePhase == .background, previous.scenePhase != .background {
            stop()
            return
        }
        pendingStart?.cancel()
        pendingStart = nil
        guard current.scenePhase == .active, current.roomID > 0, current.roomID != roomID else { return }
        if current.hasRenderedFirstFrame || previous.scenePhase != .active {
            start(roomID: current.roomID)
            return
        }
        // Give the first media request a head start, while keeping chat available if video stalls.
        pendingStart = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(800)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            pendingStart = nil
            start(roomID: current.roomID)
        }
    }

    func start(roomID newRoomID: Int) {
        guard newRoomID > 0, roomID != newRoomID else { return }
        stop()
        roomID = newRoomID
        connectGeneration += 1
        let generation = connectGeneration
        stream.start(roomID: newRoomID) { [weak self] event in
            guard let self, self.connectGeneration == generation else { return }
            self.receive(event, generation: generation)
        }
        historyTask = Task { await loadSuperChats(roomID: newRoomID, generation: generation) }
    }

    func stop() {
        pendingStart?.cancel()
        pendingStart = nil
        roomID = 0
        connectGeneration += 1
        stream.stop()
        historyTask?.cancel()
        historyTask = nil
        connection = .idle
        messageFlushTask?.cancel()
        messageFlushTask = nil
        pendingMessages.removeAll(keepingCapacity: true)
        messages = []
        superChats = []
        popularity = nil
        // A reconnect can keep the same mounted fullscreen renderer. Its weak
        // attachment belongs to the representable lifecycle, not the socket.
        flowEngine?.clear(keepTimelineAt: 0)
        hiddenSuperChatIDs = []
        deletedSuperChatIDs = []
    }

    func attach(flowEngine engine: DanmakuEngine) { flowEngine = engine }
    func detach(flowEngine engine: DanmakuEngine) {
        if self.flowEngine === engine { flowEngine = nil }
    }

    func hideSuperChat(_ id: Int) { hiddenSuperChatIDs.insert(id); pruneSuperChats() }

    // MARK: - 连接

    func receive(_ event: LiveDanmakuEvent, generation: Int? = nil) {
        if let generation {
            guard roomID > 0, generation == connectGeneration else { return }
        }
        switch event {
        case .connection(let state): connection = state
        case .popularity(let value): popularity = value
        case .parsed(let event): apply(event)
        }
    }

    /// 数据层已解析完成；这里只把结果转成展示值，不再接触原始 JSON。
    private func apply(_ event: LiveDanmakuParsedEvent) {
        switch event {
        case .danmaku(let payload):
            let size = payload.emoteURL.map { _ in CGSize(width: payload.emoteWidth, height: payload.emoteHeight) }
            append(message: Message(
                id: UUID().uuidString, name: payload.name, text: payload.text,
                color: payload.color, emoteURL: payload.emoteURL, emoteSize: size,
                medal: payload.medal.map { Medal(name: $0.name, level: $0.level) }
            ))
        case .superChat(let payload):
            append(superChat: payload)
        case .superChatDeleted(let ids):
            deletedSuperChatIDs.formUnion(ids)
            pruneSuperChats()
        }
    }

    func append(message: Message) {
        // The fullscreen renderer stays real-time. Only the SwiftUI history list
        // coalesces bursts, so it does not diff 200 rows for every network message.
        flowEngine?.enqueue(text: message.text, color: message.color ?? 0xFF_FFFF)
        pendingMessages.append(message)
        if pendingMessages.count > Self.messageLimit {
            pendingMessages.removeFirst(pendingMessages.count - Self.messageTrimmedCount)
        }
        guard messageFlushTask == nil else { return }
        let generation = connectGeneration
        messageFlushTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            guard let self, self.connectGeneration == generation else { return }
            self.flushMessages()
        }
    }

    func flushMessages() {
        messageFlushTask?.cancel()
        messageFlushTask = nil
        guard !pendingMessages.isEmpty else { return }
        var updated = messages + pendingMessages
        pendingMessages.removeAll(keepingCapacity: true)
        if updated.count > Self.messageLimit {
            updated.removeFirst(updated.count - Self.messageTrimmedCount)
        }
        messages = updated
    }

    private func append(superChat payload: LiveDanmakuSuperChatPayload) {
        let superChat = Self.makeSuperChat(payload)
        deletedSuperChatIDs.remove(superChat.id)
        hiddenSuperChatIDs.remove(superChat.id)
        // 新 SC 置顶，重复推送只保留最新一条。
        superChats.removeAll { $0.id == superChat.id }
        superChats.insert(superChat, at: 0)
        pruneSuperChats()
    }

    private static func makeSuperChat(_ payload: LiveDanmakuSuperChatPayload) -> SuperChat {
        let bgRGB = parseHexRGB(payload.backgroundColor) ?? (0.929, 0.961, 1.0) // #EDF5FF
        let bottomRGB = parseHexRGB(payload.bottomColor) ?? (0.165, 0.376, 0.698) // #2A60B2
        let rawPriceRGB = parseHexRGB(payload.priceColor) ?? (0.455, 0.592, 0.804) // #7497CD
        let rawFontRGB = parseHexRGB(payload.fontColor) ?? (1.0, 1.0, 1.0)

        let bgLum = relativeLuminance(bgRGB)
        let bottomLum = relativeLuminance(bottomRGB)
        let usesDarkHeaderInk = bgLum > 0.36
        let clampedPrice = clampedRGB(rawPriceRGB, backgroundLuminance: bgLum, preferDark: usesDarkHeaderInk, targetContrast: 3.0)
        let resolvedFontColor: Color = if contrastRatio(relativeLuminance(rawFontRGB), bottomLum) >= 3.0 {
            Color(red: rawFontRGB.0, green: rawFontRGB.1, blue: rawFontRGB.2)
        } else {
            bottomLum > 0.36 ? Color.black.opacity(0.86) : .white
        }

        return SuperChat(
            id: payload.id,
            price: payload.price,
            message: payload.message,
            userName: payload.userName,
            faceURL: payload.faceURL,
            start: payload.start,
            end: payload.end,
            backgroundColor: Color(red: bgRGB.0, green: bgRGB.1, blue: bgRGB.2),
            bottomColor: Color(red: bottomRGB.0, green: bottomRGB.1, blue: bottomRGB.2),
            userNameColor: usesDarkHeaderInk ? Color.black.opacity(0.84) : Color.white.opacity(0.94),
            closeIconColor: usesDarkHeaderInk ? Color.black.opacity(0.58) : Color.white.opacity(0.78),
            priceColor: Color(red: clampedPrice.0, green: clampedPrice.1, blue: clampedPrice.2),
            fontColor: resolvedFontColor
        )
    }

    // MARK: - 颜色对比度自适应（SC 与列表弹幕）

    private nonisolated static let danmakuColorCache = Mutex<[UInt32: UIColor]>([:])

    /// 仅对白底过浅（如纯黄、浅青）或黑底过暗的极端弹幕色做温和可读性收敛（浅色 >= 2.6:1、深色 >= 3.0:1），保留 B 站原本鲜艳明快的饱和色彩。
    nonisolated static func readableDanmakuColor(_ rgb24: UInt32) -> Color {
        let key = rgb24 & 0xFF_FFFF
        let uiColor = danmakuColorCache.withLock { cache -> UIColor in
            if let existing = cache[key] { return existing }
            let r = Double((key >> 16) & 0xFF) / 255.0
            let g = Double((key >> 8) & 0xFF) / 255.0
            let b = Double(key & 0xFF) / 255.0
            let hls = rgbToHLS(r, g, b)
            let resolved: UIColor
            if hls.s < 0.10 && (hls.l > 0.88 || hls.l < 0.12) {
                resolved = .label
            } else {
                let lightRGB = clampedRGB((r, g, b), backgroundLuminance: 1.0, preferDark: true, targetContrast: 2.6)
                let darkRGB = clampedRGB((r, g, b), backgroundLuminance: 0.0, preferDark: false, targetContrast: 3.0)
                let lightUIColor = UIColor(red: lightRGB.0, green: lightRGB.1, blue: lightRGB.2, alpha: 1)
                let darkUIColor = UIColor(red: darkRGB.0, green: darkRGB.1, blue: darkRGB.2, alpha: 1)
                resolved = UIColor { traits in
                    traits.userInterfaceStyle == .dark ? darkUIColor : lightUIColor
                }
            }
            if cache.count >= 128 { cache.removeAll(keepingCapacity: true) }
            cache[key] = resolved
            return resolved
        }
        return Color(uiColor: uiColor)
    }

    private nonisolated static func parseHexRGB(_ hex: String?) -> (Double, Double, Double)? {
        guard var value = hex, value.hasPrefix("#") else { return nil }
        value.removeFirst()
        guard value.count == 6, let number = UInt32(value, radix: 16) else { return nil }
        return (
            Double((number >> 16) & 0xFF) / 255.0,
            Double((number >> 8) & 0xFF) / 255.0,
            Double(number & 0xFF) / 255.0
        )
    }

    private nonisolated static func relativeLuminance(_ rgb: (Double, Double, Double)) -> Double {
        func linear(_ c: Double) -> Double {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.0) + 0.7152 * linear(rgb.1) + 0.0722 * linear(rgb.2)
    }

    private nonisolated static func contrastRatio(_ l1: Double, _ l2: Double) -> Double {
        let lighter = max(l1, l2)
        let darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }

    private nonisolated static func clampedRGB(
        _ rgb: (Double, Double, Double),
        backgroundLuminance bgLum: Double,
        preferDark: Bool,
        targetContrast: Double
    ) -> (Double, Double, Double) {
        if contrastRatio(relativeLuminance(rgb), bgLum) >= targetContrast {
            return rgb
        }
        let hls = rgbToHLS(rgb.0, rgb.1, rgb.2)
        // 浅色底压暗纯正柠檬黄（50°–70°）时微向暖金偏移，避免等比降亮呈现暗橄榄绿。
        let adjustedHue: Double = if preferDark, hls.s > 0.35, hls.h >= 0.138, hls.h <= 0.195 {
            0.118
        } else {
            hls.h
        }
        var lo = preferDark ? 0.06 : hls.l
        var hi = preferDark ? hls.l : 0.94
        for _ in 0..<16 {
            let mid = (lo + hi) * 0.5
            let candidate = hlsToRGB(adjustedHue, mid, hls.s)
            let ratio = contrastRatio(relativeLuminance(candidate), bgLum)
            if preferDark {
                if ratio < targetContrast { hi = mid } else { lo = mid }
            } else {
                if ratio < targetContrast { lo = mid } else { hi = mid }
            }
        }
        let finalL = preferDark ? lo : hi
        return hlsToRGB(adjustedHue, finalL, hls.s)
    }

    private nonisolated static func rgbToHLS(_ r: Double, _ g: Double, _ b: Double) -> (h: Double, l: Double, s: Double) {
        let maxC = max(r, g, b)
        let minC = min(r, g, b)
        let l = (maxC + minC) * 0.5
        guard maxC != minC else { return (0, l, 0) }
        let d = maxC - minC
        let s = l > 0.5 ? d / (2.0 - maxC - minC) : d / (maxC + minC)
        let h: Double
        if maxC == r {
            h = ((g - b) / d + (g < b ? 6.0 : 0.0)) / 6.0
        } else if maxC == g {
            h = ((b - r) / d + 2.0) / 6.0
        } else {
            h = ((r - g) / d + 4.0) / 6.0
        }
        return (h, l, s)
    }

    private nonisolated static func hlsToRGB(_ h: Double, _ l: Double, _ s: Double) -> (Double, Double, Double) {
        guard s > 0 else { return (l, l, l) }
        let q = l < 0.5 ? l * (1.0 + s) : l + s - l * s
        let p = 2.0 * l - q
        func hueToChannel(_ tRaw: Double) -> Double {
            var t = tRaw
            if t < 0 { t += 1 }
            if t > 1 { t -= 1 }
            if t < 1.0 / 6.0 { return p + (q - p) * 6.0 * t }
            if t < 0.5 { return q }
            if t < 2.0 / 3.0 { return p + (q - p) * (2.0 / 3.0 - t) * 6.0 }
            return p
        }
        return (
            hueToChannel(h + 1.0 / 3.0),
            hueToChannel(h),
            hueToChannel(h - 1.0 / 3.0)
        )
    }

    /// SC 一次开播可能很多：只保留有效期内且未被删除/关闭的最新几条。
    private func pruneSuperChats() {
        superChats = superChats.filter { item in
            item.isValid && !deletedSuperChatIDs.contains(item.id) && !hiddenSuperChatIDs.contains(item.id)
        }
        if superChats.count > Self.superChatLimit {
            superChats.removeLast(superChats.count - Self.superChatLimit)
        }
    }

    private func loadSuperChats(roomID: Int, generation: Int) async {
        guard generation == connectGeneration, !Task.isCancelled else { return }
        let list = (try? await superChatLoader(roomID)) ?? []
        // stop()/重连之后返回的结果不能再进已清空的列表。
        guard generation == connectGeneration, !Task.isCancelled, !list.isEmpty else { return }
        // 在线推送已经更新了列表时，历史从最新一条开始补齐余下的位置。
        let currentIDs = superChats.map(\.id)
        var seen = Set(currentIDs)
        var merged = superChats.filter(\.isValid)
        for entry in list.reversed() {
            guard merged.count < Self.superChatLimit else { break }
            guard let payload = LiveDanmakuMessageParser.superChat(from: entry),
                  !deletedSuperChatIDs.contains(payload.id),
                  !hiddenSuperChatIDs.contains(payload.id),
                  seen.insert(payload.id).inserted,
                  payload.end > Date().timeIntervalSince1970 else { continue }
            merged.append(Self.makeSuperChat(payload))
        }
        if merged.map(\.id) != currentIDs { superChats = merged }
    }

}
