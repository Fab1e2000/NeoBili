import NeoBiliDomain
import SwiftUI
import UIKit

extension EnvironmentValues {
    @Entry var commentMenuRegistry: CommentMenuRegistry?
    @Entry var openCommentAuthor: EnvironmentAction<CommentMember>? = nil
}

extension View {
    func commentAuthorHost() -> some View { modifier(CommentAuthorHost()) }
    func commentMenuHost(viewModel: CommentsViewModel, nativeList: Bool = false) -> some View {
        modifier(CommentMenuHost(viewModel: viewModel, nativeList: nativeList))
    }
}

private struct CommentAuthorHost: ViewModifier {
    @State private var author: FollowedUp?
    @State private var openAction = EnvironmentAction<CommentMember> { _ in }

    func body(content: Content) -> some View {
        content
            .environment(\.openCommentAuthor, openAction)
            .onAppear {
                openAction.setHandler { [destination = $author] member in
                    guard let mid = member.mid else { return }
                    destination.wrappedValue = FollowedUp(mid: mid, uname: member.uname, face: member.avatar, hasUpdate: false)
                }
            }
            .navigationDestination(item: $author) { up in SpaceView(up: up) }
    }
}

struct CommentMenuTarget: Hashable {
    let comment: Comment
    let root: Comment?
    let isDeleting: Bool
}

struct CommentMenuCommand: Identifiable {
    let id: String
    let title: String
    let symbol: String
    var destructive = false
    var disabled = false
    let perform: () -> Void

    @MainActor func action() -> UIAction {
        var attributes: UIMenuElement.Attributes = destructive ? .destructive : []
        if disabled { attributes.insert(.disabled) }
        let action = UIAction(title: title, image: UIImage(systemName: symbol), attributes: attributes) { _ in perform() }
        action.accessibilityIdentifier = id
        return action
    }
}

@MainActor @Observable final class CommentMenuRegistry {
    let markers = ResolvedMenuRegistry<CommentMenuTarget>()
    var commands: (CommentMenuTarget) -> [CommentMenuCommand] = { _ in [] }

    init() {
        markers.menu = { [weak self] target in
            UIMenu(children: self?.commands(target).map { $0.action() } ?? [])
        }
    }
}

private struct CommentMenuHost: ViewModifier {
    let viewModel: CommentsViewModel
    let nativeList: Bool
    @Environment(AccountStore.self) private var account
    @State private var registry = CommentMenuRegistry()
    private struct PendingDeletion {
        let model: CommentsViewModel
        let target: CommentsViewModel.Deletion
        let accountSession: UUID
    }
    @State private var deletion: PendingDeletion?

    func body(content: Content) -> some View {
        content
            .environment(\.commentMenuRegistry, registry)
            .background {
                if !nativeList { ResolvedMenuInstaller(registry: registry.markers, menu: registry.markers.menu) }
            }
            .onAppear { registry.commands = commands }
            .onChange(of: ObjectIdentifier(viewModel)) {
                deletion = nil
                registry.commands = commands
            }
            .onDisappear { registry.commands = { _ in [] } }
            .alert("删除这条评论？", isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }),
                   presenting: deletion) { target in
                Button("取消", role: .cancel) {}
                Button("删除", role: .destructive) {
                    guard target.model === viewModel, target.accountSession == account.sessionID else { return }
                    Task { await target.model.delete(target.target, accountID: account.accountID, isLoggedIn: account.isLoggedIn) }
                }
            } message: { _ in Text("删除后无法恢复。") }
            .onChange(of: account.sessionID) { deletion = nil }
    }

    private func commands(_ target: CommentMenuTarget) -> [CommentMenuCommand] {
        let comment = target.comment
        let copy = CommentMenuCommand(id: "comment.copy.\(comment.id)", title: String(localized: "复制全文"),
                                      symbol: "doc.on.doc") {
            UIPasteboard.general.string = comment.message
            viewModel.actionMessage = String(localized: "已复制全文")
        }
        guard viewModel.canDelete(comment, accountID: account.accountID, isLoggedIn: account.isLoggedIn)
        else { return [copy] }
        let session = account.sessionID
        let remove = CommentMenuCommand(id: "comment.delete.\(comment.id)", title: String(localized: "删除评论"),
                                        symbol: "trash", destructive: true, disabled: target.isDeleting) {
            guard account.sessionID == session,
                  let request = viewModel.deletion(for: comment, root: target.root, accountID: account.accountID,
                                                   isLoggedIn: account.isLoggedIn) else { return }
            deletion = PendingDeletion(model: viewModel, target: request, accountSession: session)
        }
        return [copy, remove]
    }
}

extension CommentSort {
    var title: String { self == .hot ? String(localized: "热门") : String(localized: "最新") }
}

struct CommentSortCapsuleMenu: View {
    let sort: CommentSort
    var isBusy = false
    var height: CGFloat = 32
    var isDisabled = false
    let onSelect: (CommentSort) -> Void

    private var sortBinding: Binding<CommentSort> {
        Binding(
            get: { sort },
            set: { next in
                guard next != sort else { return }
                onSelect(next)
            }
        )
    }

    var body: some View {
        Menu {
            Picker("评论排序", selection: sortBinding) {
                ForEach(CommentSort.allCases, id: \.rawValue) { option in
                    Text(option.title).tag(option)
                }
            }
        } label: {
            HStack(spacing: 4) {
                if isBusy {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.app(.caption2, weight: .semibold))
                }
                Text(sort.title)
                    .font(.app(.footnote, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .frame(height: height)
            .glassEffect(.regular.interactive(), in: Capsule())
            .contentShape(Capsule())
        }
        .disabled(isDisabled)
        .accessibilityLabel(String(localized: "评论排序，\(sort.title)"))
        .accessibilityIdentifier("comment.sort")
    }
}

struct CommentSortHeader: View {
    let viewModel: CommentsViewModel
    static let scrollID = "comment-list-top"
    private static let topInset: CGFloat = 8
    private static let bottomInset: CGFloat = 4
    private static let menuHeight: CGFloat = 36
    static let minimumHeight = topInset + menuHeight + bottomInset

    static func height(forLineHeight lineHeight: CGFloat) -> CGFloat {
        max(minimumHeight, topInset + lineHeight + bottomInset)
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(viewModel.displayCount > 0 ? String(localized: "评论 \(viewModel.displayCount)") : String(localized: "评论"))
                .font(.app(.subheadline, weight: .semibold))
            Spacer(minLength: 4)
            CommentSortCapsuleMenu(sort: viewModel.sort, isBusy: viewModel.isRefreshing) { sort in
                Task { await viewModel.changeSort(to: sort) }
            }
        }
        .frame(minHeight: Self.menuHeight)
        .padding(.horizontal, CommentLayout.pageHorizontalInset)
        .padding(.top, Self.topInset)
        .padding(.bottom, Self.bottomInset)
        .id(Self.scrollID)
    }
}
