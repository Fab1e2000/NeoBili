import SwiftUI
import NeoBiliDomain

enum OfflineCacheStyle {
    static let background = Color(uiColor: .systemGroupedBackground)
    static let card = Color(uiColor: .secondarySystemGroupedBackground)
    static let radius: CGFloat = AppLayout.mediumCornerRadius

    static func duration(_ seconds: Double) -> String {
        let value = Int(max(0, seconds))
        return value >= 3600 ? String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60)
            : String(format: "%d:%02d", value / 60, value % 60)
    }
}

struct OfflineCover: View {
    let remoteURL: URL?
    var localURL: URL? = nil
    var badge: String? = nil
    var width: CGFloat = 108

    var body: some View {
        let height = width * 9 / 16
        ZStack {
            Rectangle().fill(.quaternary)
            if let localURL {
                BiliImage(url: localURL, targetSize: CGSize(width: width, height: height),
                          placeholder: .symbol("play.rectangle"))
                    .scaledToFill()
            } else if let remoteURL {
                BiliImage(url: remoteURL, targetSize: CGSize(width: width, height: height)).scaledToFill()
            } else {
                Image(systemName: "play.rectangle").foregroundStyle(.tertiary)
            }
        }
        .frame(width: width, height: height)
        .clipped()
        .overlay(alignment: .bottomTrailing) {
            if let badge {
                Text(badge).font(.app(.caption2, weight: .medium)).foregroundStyle(.white)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 4, style: .continuous)).padding(4)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: AppLayout.smallCornerRadius, style: .continuous))
        .accessibilityHidden(true)
    }
}
