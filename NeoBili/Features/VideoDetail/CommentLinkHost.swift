import NeoBiliDomain
import SafariServices
import SwiftUI
import UIKit

enum BiliLinkFallback {
    case inAppBrowser
    case externalSafari
}

extension View {
    func commentLinkHost(
        fallback: BiliLinkFallback = .inAppBrowser,
        beforeOpeningVideo: @escaping () -> Void = {}
    ) -> some View {
        modifier(CommentLinkHost(fallback: fallback, beforeOpeningVideo: beforeOpeningVideo))
    }
}

private struct CommentLinkHost: ViewModifier {
    @Environment(\.applicationServices) private var services
    @Environment(\.openCommentAuthor) private var openCommentAuthor
    @Environment(\.searchTabNavigation) private var searchTabNavigation
    let fallback: BiliLinkFallback
    let beforeOpeningVideo: () -> Void
    @Environment(NowPlayingStore.self) private var store
    @Environment(ActionFeedback.self) private var feedback
    @State private var browser: BrowserDestination?
    @State private var spaceSheet: SpaceSheetDestination?
    @State private var dynamicSheet: DynamicSheetDestination?
    @State private var searchSheet: SearchSheetDestination?
    @State private var shortLink: ShortLinkRequest?

    func body(content: Content) -> some View {
        content
            .environment(\.openURL, OpenURLAction { url in
                shortLink = nil
                if let destination = CommentLinks.destination(url) {
                    open(destination)
                } else if let web = CommentLinks.webURL(url.absoluteString) {
                    if CommentLinks.isShortLink(web) {
                        shortLink = ShortLinkRequest(url: web)
                    } else {
                        openFallback(web)
                    }
                } else {
                    feedback.show(String(localized: "暂不支持打开此链接"))
                }
                return .handled
            })
            .sheet(item: $browser) { destination in
                CommentBrowser(url: destination.url)
                    .ignoresSafeArea()
                    .appTextSize()
            }
            .sheet(item: $spaceSheet) { destination in
                RecommendedSpaceSheet(up: destination.up, hostsVideoPresentation: destination.hostsVideoPresentation)
                    .appTextSize()
            }
            .sheet(item: $dynamicSheet) { destination in
                RecommendedDynamicSheet(id: destination.dynamicID, hostsVideoPresentation: destination.hostsVideoPresentation)
                    .appTextSize()
            }
            .sheet(item: $searchSheet) { destination in
                RecommendedSearchSheet(keyword: destination.keyword, hostsVideoPresentation: destination.hostsVideoPresentation)
                    .appTextSize()
            }
            .task(id: shortLink?.id) {
                guard let request = shortLink else { return }
                defer { if shortLink?.id == request.id { shortLink = nil } }
                let resolved = try? await services.links.resolve(request.url)
                guard !Task.isCancelled, shortLink?.id == request.id else { return }
                if let resolved, let destination = CommentLinks.destination(resolved) {
                    open(destination)
                } else if let web = resolved.flatMap({ CommentLinks.webURL($0.absoluteString) }) {
                    openFallback(web)
                } else {
                    openFallback(request.url)
                }
            }
    }

    private func open(_ destination: BiliLinkDestination) {
        switch destination {
        case .video(let route):
            beforeOpeningVideo()
            store.openCommentVideo(route)
        case .space(let mid):
            if let openCommentAuthor {
                openCommentAuthor(CommentMember(mid: mid, uname: "", avatar: ""))
            } else {
                spaceSheet = SpaceSheetDestination(
                    up: FollowedUp(mid: mid, uname: "", face: "", hasUpdate: false),
                    hostsVideoPresentation: !store.isExpanded
                )
            }
        case .live(let roomID):
            beforeOpeningVideo()
            let room = LiveRoom(roomID: roomID, title: String(localized: "直播间 \(roomID)"), username: "")
            store.openLive(room, from: "link-live-\(roomID)")
        case .dynamic(let id):
            dynamicSheet = DynamicSheetDestination(dynamicID: id, hostsVideoPresentation: !store.isExpanded)
        case .search(let keyword):
            if let searchTabNavigation {
                searchTabNavigation.search(keyword)
            } else {
                searchSheet = SearchSheetDestination(keyword: keyword, hostsVideoPresentation: !store.isExpanded)
            }
        }
    }

    private func openFallback(_ url: URL) {
        guard let web = CommentLinks.webURL(url.absoluteString) else {
            feedback.show(String(localized: "暂不支持打开此链接"))
            return
        }
        switch fallback {
        case .inAppBrowser:
            browser = BrowserDestination(url: web)
        case .externalSafari:
            UIApplication.shared.open(web)
        }
    }
}

private struct ShortLinkRequest: Equatable {
    let id = UUID()
    let url: URL
}

private struct BrowserDestination: Identifiable {
    let id = UUID()
    let url: URL
}

private struct SpaceSheetDestination: Identifiable {
    let id = UUID()
    let up: FollowedUp
    let hostsVideoPresentation: Bool
}

private struct DynamicSheetDestination: Identifiable {
    let id = UUID()
    let dynamicID: String
    let hostsVideoPresentation: Bool
}

private struct SearchSheetDestination: Identifiable {
    let id = UUID()
    let keyword: String
    let hostsVideoPresentation: Bool
}

private struct CommentBrowser: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
