import NeoBiliDomain
import SwiftUI

struct VideoPickerRow: View {
    enum Content {
        case season(String)
        case part(String)
    }

    let content: Content
    let total: Int
    let currentIndex: Int?
    let onTap: () -> Void

    var body: some View {
        switch content {
        case .season(let name):
            let progress = currentIndex.map { "\($0)/\(total)" } ?? "\(total)"
            row(Text(String(localized: "合集 · \(name)")), symbol: "rectangle.stack", progressText: progress,
                accessibilityTitle: Text(String(localized: "合集 \(name)，\(progress)，展开分集列表")))
        case .part(let name):
            let progress = currentIndex.map { "P\($0)/\(total)" } ?? "\(total)"
            row(Text("分P · \(name)"), symbol: "list.number", progressText: progress,
                accessibilityTitle: Text("分P，\(progress)，展开分P列表"))
        }
    }

    private func row(_ title: Text, symbol: String, progressText: String, accessibilityTitle: Text) -> some View {
        Button(action: onTap) {
            HStack(spacing: 8) {
                Label { title } icon: { Image(systemName: symbol) }
                    .font(.app(.subheadline, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 4) {
                    Text(progressText)
                        .font(.app(.footnote))
                        .monospacedDigit()
                    Image(systemName: "chevron.right")
                        .font(.app(.caption2, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 46)
            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: AppLayout.mediumCornerRadius, style: .continuous))
        }
        .buttonStyle(CardPressStyle(cornerRadius: AppLayout.mediumCornerRadius))
        .accessibilityLabel(accessibilityTitle)
    }
}

/// 分P以独立视频卡片展示，直接铺在页面背景上。
struct VideoPartsSheet: View {
    let parts: [VideoPart]
    let currentCid: Int?
    var coverURL: URL? = nil
    var coverURLs: [Int: URL] = [:]
    var title = "分P"
    let onSelect: (VideoPart) -> Void

    var body: some View {
        VideoPickerSheet(title: title, items: parts, selectedID: parts.first { $0.cid == currentCid }?.id,
                         onSelect: onSelect) { part in
            VideoListCard(coverURL: coverURLs[part.cid] ?? coverURL, title: part.part,
                          author: part.cid == currentCid ? String(localized: "P\(part.page) · 正在播放") : "P\(part.page)",
                          playCount: -1, durationText: part.formattedDuration, showsCardChrome: false)
        } empty: { EmptyView() }
        .videoCardAnimationSource(.collection)
    }
}

struct VideoPickerSheet<Item: Identifiable, Empty: View>: View where Item.ID: Sendable {
    let title: String
    let items: [Item]
    let selectedID: Item.ID?
    let onSelect: (Item) -> Void
    let card: (Item) -> VideoListCard
    @ViewBuilder let empty: () -> Empty
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appThemeColor) private var themeColor
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let cardShape = RoundedRectangle(cornerRadius: VideoListCardLayout.cardCornerRadius, style: .continuous)
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 0) {
                    if items.isEmpty { empty() }
                    ForEach(items) { item in
                        let isSelected = item.id == selectedID
                        Button {
                            if !isSelected { AppHaptics.selection() }
                            onSelect(item)
                        } label: {
                            card(item)
                                .padding(.horizontal, VideoListCardLayout.contentPadding)
                                .background {
                                    cardShape
                                        .fill(Color(uiColor: .secondarySystemGroupedBackground))
                                        .overlay {
                                            if isSelected {
                                                cardShape.fill(themeColor.opacity(colorScheme == .dark ? 0.16 : 0.10))
                                            } else {
                                                cardShape.stroke(
                                                    Color(uiColor: .separator).opacity(VideoListCardLayout.borderOpacity),
                                                    lineWidth: VideoListCardLayout.borderWidth
                                                )
                                            }
                                        }
                                }
                                .overlay(alignment: .bottomTrailing) {
                                    if isSelected {
                                        Image(systemName: "waveform")
                                            .font(.app(.caption, weight: .semibold))
                                            .foregroundStyle(themeColor)
                                            .padding(.trailing, 10)
                                            .padding(.bottom, 8)
                                            .allowsHitTesting(false)
                                            .accessibilityHidden(true)
                                    }
                                }
                                .contentShape(cardShape)
                        }
                        .buttonStyle(.plain)
                        .videoPickerSelection(isSelected)
                        .padding(.horizontal, AppLayout.standardPageInset)
                        .padding(.vertical, VideoListCardLayout.cardVerticalSpacing)
                        .id(item.id)
                    }
                }
                .scrollTargetLayout()
            }
            .videoPickerInitialPosition(target: selectedID)
            .background(Color(uiColor: .systemGroupedBackground))
            .leftEdgeTapDeadZone()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭", systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly)
                        .tint(.primary)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(uiColor: .systemGroupedBackground))
    }
}

/// Position is owned by each presented picker. User scrolling does not change
/// the playback target, so routine redraws never pull the list back to it.
private struct VideoPickerInitialPosition<ID: Hashable & Sendable>: ViewModifier {
    let target: ID?
    @State private var hasPositioned = false

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content
                .task(id: target) {
                    guard !hasPositioned, let target else { return }
                    // Let the lazy stack register its row IDs before requesting
                    // the initial position; no timed animation or delayed jump.
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        proxy.scrollTo(target, anchor: .center)
                    }
                    hasPositioned = true
                }
        }
    }
}

private struct VideoPickerSelection: ViewModifier {
    let selected: Bool
    @Environment(\.appThemeColor) private var themeColor

    func body(content: Content) -> some View {
        content
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: VideoListCardLayout.cardCornerRadius, style: .continuous)
                        .strokeBorder(themeColor, lineWidth: 1.5)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier(selected ? "video-picker.current" : "video-picker.item")
    }
}

extension View {
    func videoPickerInitialPosition<ID: Hashable & Sendable>(target: ID?) -> some View {
        modifier(VideoPickerInitialPosition(target: target))
    }

    func videoPickerSelection(_ selected: Bool) -> some View {
        modifier(VideoPickerSelection(selected: selected))
    }
}

/// 合集、分P 面板的弹出条件本身就是要展示的内容，用 `sheet(item:)` 呈现。
/// 用「先存内容、再翻开关」的 `sheet(isPresented:)` 时，第一次弹出可能沿用
/// 内容为空时的渲染，面板会整片空白；内容随弹出条件一起传入就不会读到旧值。
/// 每次点击都是新的一次呈现，所以标识用新的 UUID。
struct VideoPickerPresentation<Content>: Identifiable {
    let id = UUID()
    let content: Content
}

/// 分P 面板打开时取好的列表和封面；切换分P 期间列表保持不变，当前分P 仍跟随播放状态。
struct VideoPartsPickerContent {
    let parts: [VideoPart]
    let coverURL: URL?
}

struct VideoPartsPlaybackSheet: View {
    let parts: [VideoPart]
    let coverURL: URL?
    @Environment(NowPlayingStore.self) private var store

    var body: some View {
        VideoPartsSheet(parts: parts, currentCid: store.activeCid, coverURL: coverURL) { part in
            store.selectPart(cid: part.cid)
            store.requestPlayback()
        }
    }
}
