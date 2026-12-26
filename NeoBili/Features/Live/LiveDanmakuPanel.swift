import NeoBiliDomain
import SwiftUI

/// 全屏时铺在直播画面上的实时飘幕层。引擎挂在模型上，
/// 新弹幕到达即从右缘进入，不依赖任何播放时间轴。
struct LiveDanmakuFlowView: UIViewRepresentable {
    @AppStorage(DanmakuSettings.fontScaleKey) private var fontScale = DanmakuSettings.defaultFontScale
    @AppStorage(DanmakuSettings.opacityKey) private var opacity = DanmakuSettings.defaultOpacity
    @AppStorage(DanmakuSettings.blockTopKey) private var blockTop = DanmakuSettings.defaultBlockTop
    @AppStorage(DanmakuSettings.blockBottomKey) private var blockBottom = DanmakuSettings.defaultBlockBottom
    @AppStorage(DanmakuSettings.coloredEnabledKey) private var coloredEnabled = true
    let model: LiveDanmakuModel

    func makeCoordinator() -> LiveDanmakuModel { model }

    func makeUIView(context: Context) -> DanmakuEngine {
        let engine = DanmakuEngine()
        engine.mode = .live
        model.attach(flowEngine: engine)
        return engine
    }

    func updateUIView(_ engine: DanmakuEngine, context: Context) {
        engine.coloredEnabled = coloredEnabled
        engine.applyAppearance(fontSize: 18 * fontScale, opacity: opacity, blockTop: blockTop, blockBottom: blockBottom)
        engine.area = 0.5
    }

    static func dismantleUIView(_ engine: DanmakuEngine, coordinator: LiveDanmakuModel) {
        coordinator.detach(flowEngine: engine)
        engine.removeFromSuperview()
    }
}

/// 非全屏时位于播放器下方的独立弹幕容器：SC 置顶 + 实时弹幕列表。
struct LiveDanmakuPanel: View {
    @Bindable var model: LiveDanmakuModel
    @Environment(\.appThemeColor) private var themeColor
    @AppStorage(DanmakuSettings.liveEnabledKey) private var flowEnabled = DanmakuSettings.defaultValue


    var body: some View {
        VStack(spacing: 0) {
            header
            if !model.superChats.isEmpty {
                superChatStrip
            }
            LiveDanmakuMessageList(model: model)

        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("直播间弹幕")
    }

    private var header: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(model.connection == .connected ? Color.green : Color.secondary.opacity(0.35))
                .frame(width: 6, height: 6)
            Text("弹幕")
                .font(.app(.caption, weight: .bold))
                .foregroundStyle(.primary)
            if let popularity = model.popularity {
                Text(Self.popularityText(popularity))
                    .font(.app(.caption2)).monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                flowEnabled.toggle()
            } label: {
                Image(systemName: flowEnabled ? "text.bubble.fill" : "text.bubble")
                    .font(.app(.body))
                    .foregroundStyle(flowEnabled ? themeColor : Color.secondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(flowEnabled ? "关闭飘幕" : "开启飘幕")
        }
        .padding(.bottom, 8)
    }

    private var superChatStrip: some View {
        SuperChatStripView(model: model)
    }

    private static func popularityText(_ value: Int) -> String {
        String(localized: "\(value.biliCountText)人气")
    }
}

enum LiveDanmakuScrollPolicy {
    static let nearBottomThreshold: CGFloat = 72

    static func isNearBottom(
        contentOffsetY: CGFloat,
        contentHeight: CGFloat,
        containerHeight: CGFloat,
        bottomInset: CGFloat = 0,
        threshold: CGFloat = nearBottomThreshold
    ) -> Bool {
        guard containerHeight > 0, contentHeight > containerHeight else { return true }
        let maxOffset = contentHeight + bottomInset - containerHeight
        return (maxOffset - contentOffsetY) <= threshold
    }
}

/// Message arrival invalidates only the scrolling list, not its header and SC cards.
private struct LiveDanmakuMessageList: View {
    let model: LiveDanmakuModel
    @AppStorage(DanmakuSettings.coloredEnabledKey) private var coloredEnabled = true
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var isPinnedToBottom = true
    @State private var isUserScrolling = false
    @State private var lastScrollAt = Date.distantPast
    @State private var scrollTask: Task<Void, Never>?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 7) {
                ForEach(model.messages) { message in
                    DanmakuMessageRow(message: message, coloredEnabled: coloredEnabled)
                        .equatable()
                        .id(message.id)
                }
            }
            .padding(.bottom, 6)
        }
        .onScrollPhaseChange { _, phase in
            isUserScrolling = (phase == .interacting || phase == .decelerating)
        }
        .onScrollGeometryChange(for: Bool.self) { geometry in
            LiveDanmakuScrollPolicy.isNearBottom(
                contentOffsetY: geometry.contentOffset.y,
                contentHeight: geometry.contentSize.height,
                containerHeight: geometry.containerSize.height,
                bottomInset: geometry.contentInsets.bottom
            )
        } action: { _, nearBottom in
            if nearBottom {
                isPinnedToBottom = true
            } else if isUserScrolling {
                isPinnedToBottom = false
            }
        }
        .onChange(of: model.messages.last?.id) { _, _ in
            scrollToLatest()
        }
        .onAppear {
            isPinnedToBottom = true
            scrollToLatest(force: true)
        }
        .onDisappear { scrollTask?.cancel(); scrollTask = nil }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom)
        .defaultScrollAnchor(isPinnedToBottom ? .bottom : .top, for: .sizeChanges)
        .overlay {
            if model.messages.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: AppSymbol.danmaku)
                        .font(.app(.title2))
                    Text(model.connection == .connected ? "暂时没有弹幕" : "正在连接弹幕")
                        .font(.app(.subheadline))
                }
                .foregroundStyle(.secondary)
                .allowsHitTesting(false)
            }
        }
    }

    /// 仅在用户本就停留在底部附近时自动跟随新弹幕；上滑回看历史弹幕时不强拉回底部。
    private func scrollToLatest(force: Bool = false) {
        guard force || isPinnedToBottom else { return }
        guard scrollTask == nil else { return }
        let delay = max(0, 0.15 - Date().timeIntervalSince(lastScrollAt))
        scrollTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            await Task.yield()
            guard !Task.isCancelled else { return }
            defer { scrollTask = nil }
            guard force || isPinnedToBottom else { return }
            lastScrollAt = Date()
            // No trailing animation to compete with a continuous message burst.
            position.scrollTo(edge: .bottom)
        }
    }

}

/// 单条弹幕：[粉丝牌] 名字：内容；表情弹幕（dm_type=1）整条渲染成图片。
struct DanmakuMessageRow: View, Equatable {
    let message: LiveDanmakuModel.Message
    var coloredEnabled: Bool = true

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.message.id == rhs.message.id && lhs.coloredEnabled == rhs.coloredEnabled
    }

    var body: some View {
        HStack(alignment: .center, spacing: 4) {
            if let emoteURL = message.emoteURL {
                emoteRow(emoteURL)
            } else {
                textRow
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// 表情行：基线对齐下图片行高单独算，不再和文字混排。
    private func emoteRow(_ url: URL) -> some View {
        HStack(alignment: .center, spacing: 4) {
            if let medal = message.medal { medalBadge(medal) }
            Text(message.name)
                .font(.app(.caption, weight: .medium))
                .foregroundStyle(.secondary)
            BiliImage(url: url, targetSize: CGSize(width: emoteHeight * 2, height: emoteHeight))
                .aspectRatio(contentMode: .fit)
                .frame(height: emoteHeight)
        }
    }

    private var textRow: some View {
        // 粉丝牌固定宽度并按首行基线对齐，昵称与正文拼为同一段富文本，避免长昵称折成多行把弹幕挤成窄列。
        let namePart = Text("\(message.name)：")
            .font(.app(.caption, weight: .medium))
            .foregroundStyle(.secondary)
        let bodyPart = Text(message.text)
            .font(.app(.subheadline))
            .foregroundStyle(textColor)
        return HStack(alignment: .firstTextBaseline, spacing: 4) {
            if let medal = message.medal {
                medalBadge(medal)
                    .fixedSize()
            }
            Text("\(namePart)\(bodyPart)")
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func medalBadge(_ medal: LiveDanmakuModel.Medal) -> some View {
        Text("\(medal.name) \(medal.level)")
            // 写死 10pt 系统字体不会跟随宋体设置和动态字号。
            .font(.app(.caption2, weight: .semibold))
            .lineLimit(1)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(Color.primary.opacity(0.08)))
    }

    /// 表情显示高度：用服务端下发的原始宽高比，无尺寸信息时按 32pt。
    private var emoteHeight: CGFloat {
        guard let size = message.emoteSize, size.height > 0 else { return 32 }
        let scaled = size.height <= 40 ? size.height : size.height * 0.5
        return min(40, max(20, scaled))
    }

    private var textColor: Color {
        guard coloredEnabled, let color = message.color, color != 0xFF_FFFF, color != 0 else {
            return Color.primary
        }
        return LiveDanmakuModel.readableDanmakuColor(color & 0xFF_FFFF)
    }
}

/// 仅在最早一条 SC 到期时触发过滤刷新，倒计时文字在卡片内部独立按秒跳动，避免每秒重建整条横向滚动列表与头像。
private struct SuperChatStripView: View {
    let model: LiveDanmakuModel
    @State private var expiryTick = 0

    var body: some View {
        let now = Date().timeIntervalSince1970
        let active = model.superChats.filter { $0.remaining(at: now) > 0 }
        let earliestEnd = active.map(\.end).min()
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(active) { item in
                    SuperChatCard(item: item, isCompact: true) {
                        model.hideSuperChat(item.id)
                    }
                    .frame(width: 240)
                }
            }
            .padding(.bottom, 8)
        }
        .task(id: "\(expiryTick)-\(earliestEnd ?? 0)") {
            guard let earliestEnd else { return }
            let delay = max(0.25, earliestEnd - Date().timeIntervalSince1970 + 0.05)
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            expiryTick &+= 1
        }
    }
}

/// SC 卡片：上半（底色区）头像+名字+价格，下半（深色区）留言；右上角倒计时。
/// 容器置顶与全屏横幅共用，`isCompact` 只调文字与间距。
struct SuperChatCard: View {
    let item: LiveDanmakuModel.SuperChat
    var isCompact = false
    var onClose: (() -> Void)?
    private static let closeTarget: CGFloat = 44

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                BiliImage(url: item.faceURL, targetSize: CGSize(width: avatarSize, height: avatarSize))
                    .frame(width: avatarSize, height: avatarSize)
                    .clipShape(Circle())
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.userName)
                        .font(.app(.caption, weight: .semibold))
                        .foregroundStyle(item.userNameColor)
                        .lineLimit(1)
                    Text("¥\(item.price)")
                        .font(.app(.caption2, weight: .bold)).monospacedDigit()
                        .foregroundStyle(item.priceColor)
                }
                Spacer(minLength: 0)
                SuperChatCountdown(item: item)
            }
            .padding(.leading, 10)
            .padding(.trailing, onClose == nil ? 10 : Self.closeTarget)
            .padding(.vertical, 6)
            .frame(minHeight: onClose == nil ? nil : Self.closeTarget)
            .background(item.backgroundColor)
            Text(item.message)
                .font(.app(isCompact ? .caption : .callout))
                .foregroundStyle(item.fontColor)
                .lineLimit(isCompact ? 2 : 3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(item.bottomColor)
        }
        .clipShape(RoundedRectangle(cornerRadius: AppLayout.mediumCornerRadius, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(String(localized: "\(item.userName)的\(item.price)元醒目留言：\(item.message)"))
        .overlay(alignment: .topTrailing) {
            if let onClose {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.app(.caption2, weight: .semibold))
                        .foregroundStyle(item.closeIconColor)
                        .frame(width: Self.closeTarget, height: Self.closeTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭这条醒目留言")
            }
        }
    }

    private var avatarSize: CGFloat { isCompact ? 26 : 34 }
}

private struct SuperChatCountdown: View {
    let item: LiveDanmakuModel.SuperChat

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let remaining = max(0, Int(item.remaining(at: context.date.timeIntervalSince1970)))
            Text(remaining > 0 ? "\(remaining)s" : "")
                .font(.app(.caption2, weight: .semibold)).monospacedDigit()
                .foregroundStyle(item.priceColor)
        }
    }
}

/// 全屏时盖在直播画面左下角的最新 SC 横幅（PiliPlus 同位置：宽 255、
/// 有效展示时间压到最多 10 秒）。
struct SuperChatBanner: View {
    let item: LiveDanmakuModel.SuperChat
    var onClose: () -> Void
    @State private var isVisible = true

    var body: some View {
        Group {
            if isVisible {
                SuperChatCard(item: item, isCompact: false, onClose: onClose)
                    .frame(width: 255)
                    .shadow(color: .black.opacity(0.35), radius: 10, y: 3)
            }
        }
        .task(id: item.id) {
            isVisible = true
            // Freeze the deadline when this item appears. Recomputing now + 10
            // on every timeline tick extends the banner indefinitely.
            let duration = item.bannerDuration(at: Date().timeIntervalSince1970)
            do { try await Task.sleep(for: .seconds(duration)) } catch { return }
            isVisible = false
        }
    }
}
