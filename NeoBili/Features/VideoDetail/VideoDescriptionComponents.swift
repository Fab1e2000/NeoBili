import NeoBiliDomain
import SwiftUI

/// Builds stable description rows; navigation, player and action tasks remain with the page/model.
@MainActor
struct VideoDescriptionComponents<ActionBar: View> {
    let viewModel: VideoDetailViewModel?
    let contentInset: CGFloat
    let descriptionExpanded: Binding<Bool>
    let currentEpisodeIndex: (UgcSeason) -> Int?
    let currentPartIndex: (VideoDetail) -> Int?
    let followPhase: FollowButtonPhase
    let showsFollowButton: Bool
    let isFollowBusy: Bool
    let onFollow: () -> Void
    let onUnfollow: () -> Void
    let onRetryFollow: () -> Void
    let onOpenSpace: () -> Void
    let onOpenTag: (VideoTag) -> Void
    let onShowSeason: () -> Void
    let onShowParts: () -> Void
    var onCopyBvid: ((String) -> Void)? = nil
    var onOpenLink: ((URL) -> Void)? = nil
    let actionBar: (VideoDetail) -> ActionBar

    /// Each component owns one stable cell. Expanding the introduction never
    /// resizes or rebinds the owner row above it.
    func make(_ detail: VideoDetail) -> [VideoDescriptionComponent] {
        var result: [VideoDescriptionComponent] = []
        result.append(VideoDescriptionComponent("owner", revision: [AnyHashable(detail.owner), AnyHashable(viewModel?.ownerCard), followPhase, showsFollowButton, isFollowBusy],
                                                bottomSpacing: 10) {
            VideoOwnerRow(owner: detail.owner, avatarURL: detail.secureAvatarURL,
                          card: viewModel?.ownerCard,
                          followPhase: followPhase,
                          showsFollowButton: showsFollowButton,
                          isFollowBusy: isFollowBusy,
                          onFollow: onFollow,
                          onUnfollow: onUnfollow,
                          onRetryFollow: onRetryFollow,
                          onOpenSpace: onOpenSpace)
                .padding(.horizontal, contentInset)
                .padding(.top, 12)

        })
        result.append(VideoDescriptionComponent(introduction:
            VideoIntroductionCard(title: detail.title, stat: detail.stat, pubdate: detail.pubdate,
                                  bvid: detail.bvid, desc: detail.desc,
                                  isExpanded: descriptionExpanded,
                                  onCopyBvid: onCopyBvid, onOpenLink: onOpenLink)))
        if let tags = viewModel?.tags, !tags.isEmpty {
            result.append(VideoDescriptionComponent("tags", revision: [AnyHashable(tags)], bottomSpacing: 14) {
                VideoTagsRow(tags: tags, horizontalInset: contentInset) { tag in
                    onOpenTag(tag)
                }
            })
        }
        result.append(VideoDescriptionComponent("actions", revision: [AnyHashable(viewModel?.relation),
                               viewModel?.likeCount ?? 0, viewModel?.coinCount ?? 0, viewModel?.favoriteCount ?? 0,
                               viewModel?.displayedIsLiked ?? false, detail.stat.share], bottomSpacing: 14) {
            actionBar(detail).padding(.horizontal, contentInset)
        })
        if let season = detail.ugcSeason {
            // The collapsed entry renders a summary, not the entire episode graph.
            // Count sections without allocating a flattened episode array.
            let total = (season.sections ?? []).reduce(0) { $0 + ($1.episodes?.count ?? 0) }
            if total > 0 {
                let title = season.title ?? ""
                let currentIndex = currentEpisodeIndex(season)
                result.append(VideoDescriptionComponent("season", revision: [title, total, AnyHashable(currentIndex)],
                                                        bottomSpacing: 14) {
                    VideoPickerRow(content: .season(title), total: total, currentIndex: currentIndex, onTap: onShowSeason)
                        .padding(.horizontal, contentInset)
                })
            }
        }
        if detail.pages.count > 1 {
            let currentIndex = currentPartIndex(detail)
            let currentName = currentIndex.flatMap { index in
                detail.pages.indices.contains(index - 1) ? detail.pages[index - 1].part : nil
            } ?? String(localized: "视频分集")
            let total = detail.pages.count
            result.append(VideoDescriptionComponent("parts", revision: [currentName, total, AnyHashable(currentIndex)],
                                                    bottomSpacing: 14) {
                VideoPickerRow(content: .part(currentName), total: total, currentIndex: currentIndex, onTap: onShowParts)
                    .padding(.horizontal, contentInset)
            })
        }
        // 每一块自带下方间距；最后一块下面直接接相关视频卡片，不再有分区标题。
        return result.map { component in
            if component.introduction != nil { return component }
            return VideoDescriptionComponent(component.id, revision: component.revision) {
                component.content.padding(.bottom, component.bottomSpacing)
            }
        }
    }

}

@MainActor
enum OfflineDescriptionComponents {
    static func make(_ descriptor: OfflinePlaybackDescriptor, entries: [OfflineCacheEntry],
                     contentInset: CGFloat, descriptionExpanded: Binding<Bool>,
                     onShowParts: @escaping () -> Void) -> [VideoDescriptionComponent] {
        let video = descriptor.entry.video
        var components = [VideoDescriptionComponent("owner", revision: [video.author]) {
            VideoOwnerRow(owner: VideoOwner(mid: 0, name: video.author, face: ""), avatarURL: nil,
                          card: nil, followPhase: .pending, showsFollowButton: false,
                          onOpenSpace: {}, isOffline: true)
                .padding(.horizontal, contentInset).padding(.top, 12).padding(.bottom, 10)
        }, VideoDescriptionComponent(introduction: VideoIntroductionCard(
            title: video.title,
            metadata: String(localized: "本地播放 · \(PlaybackQuality.videoTitle(descriptor.entry.quality))"),
            isExpanded: descriptionExpanded)) ]
        if entries.count > 1 || !video.partTitle.isEmpty {
            let index = entries.firstIndex(where: { $0.id == descriptor.entry.id }).map { $0 + 1 }
            components.append(VideoDescriptionComponent("parts", revision: [video.id, entries.count]) {
                Group {
                    if video.groupID.hasPrefix("season:") {
                        VideoPickerRow(content: .season(video.groupTitle), total: entries.count, currentIndex: index) {
                            onShowParts()
                        }
                    } else {
                        VideoPickerRow(content: .part(video.displayTitle), total: entries.count, currentIndex: index) {
                            onShowParts()
                        }
                    }
                }.padding(.horizontal, contentInset).padding(.bottom, 14)
            })
        }
        return components
    }
}
