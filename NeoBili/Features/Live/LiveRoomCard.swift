import NeoBiliDomain
import SwiftUI

struct LiveRoomCard: View {
    let room: LiveRoom

    var body: some View {
        LiveRoomCardContent(room: room)
            .equatable()
            .videoCardEntrance()
    }
}

private struct LiveRoomCardContent: View, Equatable {
    let room: LiveRoom
    @ScaledMetric(relativeTo: .subheadline) private var detailsHeight: CGFloat = 81

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.room == rhs.room }

    var body: some View {
        let radius = AppLayout.mediumCornerRadius
        let topCoverShape = UnevenRoundedRectangle(topLeadingRadius: radius, bottomLeadingRadius: 0,
                                                   bottomTrailingRadius: 0, topTrailingRadius: radius, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            CoverThumbnail(url: room.coverURL)
                .clipShape(topCoverShape)
                .overlay(alignment: .bottom) {
                    LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 48)
                }
                .overlay(alignment: .bottom) {
                    HStack(spacing: 4) {
                        Text(room.areaName).lineLimit(1)
                        Spacer(minLength: 0)
                        if room.online > 0 {
                            Label(room.online.biliCountText, systemImage: "flame.fill")
                                .fixedSize()
                        }
                    }
                    .font(.app(.caption2, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(7)
                }

            VStack(alignment: .leading, spacing: 7) {
                Text(room.title.isEmpty ? String(localized: "直播间 \(room.roomID)") : room.title)
                    .font(.app(.subheadline, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2, reservesSpace: true)

                HStack(spacing: 5) {
                    if let face = room.faceURL {
                        BiliImage(url: face, targetSize: CGSize(width: 16, height: 16))
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 16, height: 16)
                            .clipShape(Circle())
                    }
                    Text(room.username.isEmpty ? String(localized: "房间 \(room.roomID)") : room.username)
                        .font(.app(.caption2))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 8)
            .padding(.bottom, 10)
            .frame(minHeight: detailsHeight, alignment: .top)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(Color(uiColor: .separator).opacity(0.18), lineWidth: 0.5)
        }
        .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(room.username)，\(room.title)，\(room.isLive ? "直播中" : room.isRoundPlay ? "轮播中" : "未开播")")
        .accessibilityHint("打开直播间")
    }
}
