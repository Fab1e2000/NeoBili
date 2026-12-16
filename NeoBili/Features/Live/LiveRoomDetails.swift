import NeoBiliDomain
import Synchronization
import SwiftUI

/// 与视频详情共用独立容器的主播信息。
struct LiveRoomOwnerRow: View {
    let room: LiveRoom
    let card: SpaceCard?
    let isFollowing: Bool?
    let isLoading: Bool
    let isToggling: Bool
    let isOwnAccount: Bool
    let onFollow: () -> Void
    let onUnfollow: () -> Void
    let onRetry: () -> Void

    private var name: String {
        if let card, !card.name.isEmpty { return card.name }
        return room.username
    }
    private var followPhase: FollowButtonPhase {
        if room.uid <= 0 { return .pending }
        if let isFollowing { return isFollowing ? .following : .notFollowing }
        return isLoading ? .pending : .retry
    }

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 10) {
                BiliImage(url: card?.secureAvatarURL ?? room.faceURL)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 40, height: 40)
                    .clipShape(Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(name.isEmpty ? String(localized: "主播") : name)
                        .font(.app(.subheadline, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let card {
                        Text(String(localized: "\(card.follower.biliCountText)粉丝 · \(card.archiveCount)视频"))
                            .font(.app(.caption))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)

            if !isOwnAccount {
                followButton
            }

        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("live.owner")
    }

    private var followButton: some View {
        FollowCapsuleButton(
            phase: followPhase,
            targetName: name,
            isBusy: isToggling,
            onFollow: onFollow,
            onUnfollow: onUnfollow,
            onRetry: onRetry
        )
        .disabled(room.uid <= 0)
        .accessibilityIdentifier("live.owner.follow")
    }
}

/// 标题与直播元信息的独立容器，轻点展开简介/公告。
struct LiveRoomIntroductionCard: View {
    let room: LiveRoom
    let isOffline: Bool
    var isRoundPlay = false
    var hasConnectionError = false
    @Binding var isExpanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .title3) private var titleLineHeight: CGFloat = 25

    private var announcement: String? { LiveRoomText.readable(room.announcement) }
    private var description: String? { LiveRoomText.readable(room.description) }
    private var hasDetails: Bool { announcement != nil || description != nil }

    var body: some View {
        if hasDetails {
            card
                .contentShape(Rectangle())
                .onTapGesture(perform: toggleDetails)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("直播简介")
                .accessibilityValue(isExpanded ? "已展开" : "已收起")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { toggleDetails() }
                .accessibilityActions {
                    Button(isExpanded ? "收起直播简介" : "展开直播简介", action: toggleDetails)
                }
        } else {
            card
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(room.title)
                .font(.app(.title3, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(isExpanded ? nil : 2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, hasDetails ? 24 : 0)
                .accessibilityIdentifier("live.introduction.title")
                .overlay(alignment: .topTrailing) {
                    if hasDetails {
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.app(.footnote, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(height: titleLineHeight)
                            .accessibilityHidden(true)
                    }
                }

            Text([
                statusText,
                room.online > 0 ? String(localized: "\(room.online.biliCountText)人气") : nil,
                room.areaName.isEmpty ? nil : room.areaName,
                String(localized: "房间 \(room.roomID)")
            ].compactMap { $0 }.joined(separator: " · "))
            .font(.app(.footnote))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("live.introduction.metadata")

            if isExpanded, hasDetails {
                Divider()
                    .padding(.vertical, 4)
                VStack(alignment: .leading, spacing: 12) {
                    if let announcement {
                        detailsSection(String(localized: "直播公告"), text: announcement)
                    }
                    if let description, description != announcement {
                        detailsSection(String(localized: "直播间简介"), text: description)
                    }
                }
                .accessibilityIdentifier("live.introduction.description")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 2)
    }

    private var statusText: String {
        if isRoundPlay { return String(localized: "轮播中") }
        if isOffline { return String(localized: "未开播") }
        if hasConnectionError { return String(localized: "连接中断") }
        return String(localized: "直播中")
    }

    private func toggleDetails() {
        guard hasDetails else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            isExpanded.toggle()
        }
    }

    private func detailsSection(_ title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.app(.subheadline, weight: .semibold))
                .foregroundStyle(.primary)
            Text(text)
                .font(.app(.subheadline))
                .lineSpacing(4)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

enum LiveRoomText {
    private static let cache = Mutex<[String: String?]>([:])
    private static let brRegex = try! NSRegularExpression(pattern: #"<br\s*/?>"#, options: .caseInsensitive)
    private static let tagRegex = try! NSRegularExpression(pattern: #"<[^>]+>"#)

    static func readable(_ html: String?) -> String? {
        guard let html, !html.isEmpty else { return nil }
        return cache.withLock { storage in
            if let existing = storage[html] { return existing }
            let prefix = String(html.prefix(8_000))
            let result: String?
            if !prefix.contains("<") && !prefix.contains("&") {
                let trimmed = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
                result = trimmed.isEmpty ? nil : trimmed
            } else {
                let mutable = NSMutableString(string: prefix)
                brRegex.replaceMatches(in: mutable, range: NSRange(location: 0, length: mutable.length), withTemplate: "\n")
                tagRegex.replaceMatches(in: mutable, range: NSRange(location: 0, length: mutable.length), withTemplate: "")
                let text = (mutable as String)
                    .replacingOccurrences(of: "&nbsp;", with: " ")
                    .replacingOccurrences(of: "&amp;", with: "&")
                    .replacingOccurrences(of: "&lt;", with: "<")
                    .replacingOccurrences(of: "&gt;", with: ">")
                    .replacingOccurrences(of: "&quot;", with: "\"")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                result = text.isEmpty ? nil : text
            }
            if storage.count >= 32 { storage.removeAll(keepingCapacity: true) }
            storage[html] = result
            return result
        }
    }
}
