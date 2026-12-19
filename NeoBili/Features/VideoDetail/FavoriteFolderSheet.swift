import NeoBiliDomain
import SwiftUI

/// 收藏夹选择弹窗。
///
/// 一个视频可以同时收在多个收藏夹里，所以这里是多选而不是单选；打开时已经
/// 收进去的那几个默认打勾（靠 `list-all` 带回来的 `fav_state`），确认时只提交
/// 勾选状态发生变化的部分。
struct FavoriteFolderSheet: View {
    @Environment(\.applicationServices) private var services
    /// 当前账号的 mid，用来查自己的收藏夹。
    let ownerMid: Int
    /// 要收藏的稿件 avid。
    let videoAid: Int
    /// 确认时回调：增删差集，以及最终是否仍在任意收藏夹中。
    let onConfirm: ([Int], [Int], Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.appThemeColor) private var themeColor

    @State private var folders: [FavFolder] = []
    /// 打开弹窗那一刻已经收藏的收藏夹，用来算出最终的增删差集。
    @State private var originalSelection: Set<Int> = []
    @State private var selection: Set<Int> = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    LoadingTaskAnchor().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorMessage {
                    ContentUnavailableView {
                        Label("收藏夹加载失败", systemImage: AppSymbol.loadFailure)
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        Button("重试") { Task { await loadFolders() } }
                            .secondaryActionGlassStyle()
                    }
                } else if folders.isEmpty {
                    ContentUnavailableView("没有收藏夹", systemImage: "star")
                } else {
                    folderList
                }
            }
            // 左缘触控死区：防止边缘误触误选收藏夹。
            .leftEdgeTapDeadZone()
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("收藏到")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .tint(.primary)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onConfirm(
                            Array(selection.subtracting(originalSelection)),
                            Array(originalSelection.subtracting(selection)),
                            !selection.isEmpty
                        )
                        dismiss()
                    }
                    .disabled(isLoading || selection == originalSelection)
                }
            }
            .task { await loadFolders() }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(uiColor: .systemGroupedBackground))
    }

    private var folderList: some View {
        List(folders) { folder in
            let isSelected = selection.contains(folder.id)
            Button {
                AppHaptics.selection()
                if isSelected {
                    selection.remove(folder.id)
                } else {
                    selection.insert(folder.id)
                }
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(folder.title)
                            .foregroundStyle(.primary)
                        Text(String(localized: "\(folder.mediaCount) 个内容"))
                            .font(.app(.caption))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.app(.title3))
                        .foregroundStyle(isSelected ? themeColor : Color(uiColor: .tertiaryLabel))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
    }

    private func loadFolders() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let loaded = try await services.library.favoriteFolders(ownerMid: ownerMid, videoAid: videoAid)
            folders = loaded
            let existing = Set(loaded.filter(\.containsQueriedVideo).map(\.id))
            originalSelection = existing
            selection = existing
        } catch {
            if !error.isCancellation { errorMessage = error.loadFailureDescription }
        }
    }
}
