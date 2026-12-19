import NeoBiliDomain
import SwiftUI

/// 所有关注的 UP 主，每行五个头像、下方名字；轻点进入个人主页。
struct FollowingAllUpsView: View {
    /// 头像条已知的直播与未读状态，用来给同一位 UP 主补上 LIVE 与红点。
    let decorated: [Int: FollowedUp]
    let onOpenUp: (FollowedUp) -> Void

    @Environment(\.applicationStores) private var stores
    @State private var model: FollowingAllUpsModel

    init(mid: Int, services: ApplicationServices, decorated: [Int: FollowedUp], onOpenUp: @escaping (FollowedUp) -> Void) {
        self.decorated = decorated
        self.onOpenUp = onOpenUp
        _model = State(initialValue: FollowingAllUpsModel(mid: mid, services: services))
    }

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 4, alignment: .top), count: 5)

    var body: some View {
        let visibleUps = model.ups.filter { stores.relations.overrideValue(for: $0.mid) != false }
        ScrollView {
            if visibleUps.isEmpty {
                if model.ups.isEmpty {
                    initialState
                        .frame(maxWidth: .infinity, minHeight: 360)
                } else if model.hasMore {
                    LoadingTaskAnchor()
                        .frame(maxWidth: .infinity, minHeight: 360)
                        .task(id: model.ups.count) { await model.loadMore() }
                } else {
                    ContentUnavailableView("还没有关注任何 UP 主", systemImage: "person.2")
                        .frame(maxWidth: .infinity, minHeight: 360)
                }
            } else {
                LazyVGrid(columns: columns, spacing: 18) {
                    ForEach(visibleUps) { up in
                        cell(decorated[up.mid] ?? up)
                            .task { await model.loadMoreIfNeeded(current: up, isLastVisible: up.mid == visibleUps.last?.mid) }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 16)
                footer
            }
        }
        .refreshable { await model.refresh() }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("全部关注")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(.visible, for: .navigationBar)
        .task { await model.loadInitial() }
    }

    private func cell(_ up: FollowedUp) -> some View {
        Button { onOpenUp(up) } label: {
            VStack(spacing: 6) {
                FollowingUpAvatar(item: .up(up), size: 52)
                Text(up.uname)
                    .font(.app(.caption2))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(up.uname + (up.liveRoomID != nil ? String(localized: "，正在直播") : ""))
        .accessibilityHint("打开 UP 主主页")
        .accessibilityIdentifier("following.allUp.\(up.mid)")
    }

    @ViewBuilder
    private var initialState: some View {
        if let message = model.errorMessage {
            ContentUnavailableView {
                Label("关注列表加载失败", systemImage: AppSymbol.loadFailure)
            } description: {
                Text(message)
            } actions: {
                Button("重试") { Task { await model.loadMore() } }
                    .secondaryActionGlassStyle()
            }
        } else if model.isLoading || model.hasMore {
            LoadingTaskAnchor()
        } else {
            ContentUnavailableView("还没有关注任何 UP 主", systemImage: "person.2")
        }
    }

    @ViewBuilder
    private var footer: some View {
        if model.isLoading {
            LoadingTaskAnchor().padding(.bottom, 16)
        } else if let message = model.errorMessage {
            InlineLoadFailure(title: "无法加载更多关注", message: message) {
                Task { await model.loadMore() }
            }
        }
    }
}
