import NeoBiliDomain
import SwiftUI

/// 参考 Apple Music 资料库的极简列表：无封面、纯系统底色与细分隔线，
/// 长按非默认收藏夹支持编辑与删除，页面内直接提供新建收藏夹入口。
/// 使用统一的 `ListPullRefresh` 短距离下拉刷新，与历史、稍后再看、关注等页面对齐。
struct FavoriteFolderList: View {
    @Environment(\.appThemeColor) private var themeColor
    let folders: [FavFolder]
    let contentOpacity: Double
    let animatesChanges: Bool
    let canRefresh: Bool
    let onRefresh: () -> Void
    let onCreate: () -> Void
    let onEdit: (FavFolder) -> Void
    let onDelete: (FavFolder) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(Array(folders.enumerated()), id: \.element.id) { index, folder in
                    folderRow(folder, isFirst: index == 0)
                        .removalFillTransition()
                }
                createRow
            }
            .removalFill(ids: folders.map(\.id), enabled: animatesChanges, scope: .removalAndInlineRestore)
            // 与推荐、历史、稍后再看等页面一致：松手后旧内容淡出，新内容到了再换入淡入。
            .opacity(contentOpacity)
            .allowsHitTesting(contentOpacity == 1)
            .background {
                ListPullRefresh(enabled: canRefresh, onRefresh: onRefresh)
            }
        }
        .scrollBounceBehavior(.always, axes: .vertical)
        .accessibilityAction(named: "刷新收藏夹", onRefresh)
        .background(Color(uiColor: .systemBackground))
    }

    @ViewBuilder
    private func folderRow(_ folder: FavFolder, isFirst: Bool) -> some View {
        let link = NavigationLink(value: folder) {
            HStack(spacing: FavoriteFolderRowMetrics.iconSpacing) {
                Image(systemName: folder.isDefaultFolder ? "star" : "folder")
                    .font(.app(.title3))
                    .foregroundStyle(themeColor)
                    .frame(width: FavoriteFolderRowMetrics.iconWidth, alignment: .center)

                Text(folder.title)
                    .font(.app(.title3))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if folder.isPrivate {
                    Image(systemName: "lock.fill")
                        .font(.app(.caption))
                        .foregroundStyle(.tertiary)
                        .accessibilityLabel("私密")
                }

                Spacer(minLength: 8)

                Text("\(folder.mediaCount)")
                    .font(.app(.subheadline))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                Image(systemName: "chevron.right")
                    .font(.app(.footnote, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, FavoriteFolderRowMetrics.horizontalInset)
            .padding(.vertical, FavoriteFolderRowMetrics.verticalInset)
            .frame(minHeight: FavoriteFolderRowMetrics.minRowHeight)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(FavoriteFolderRowButtonStyle())

        VStack(spacing: 0) {
            if !isFirst {
                rowDivider
            }
            if folder.isDefaultFolder {
                link
            } else {
                link.contextMenu {
                    Button("编辑收藏夹", systemImage: "pencil") { onEdit(folder) }
                    Button("删除收藏夹", systemImage: "trash", role: .destructive) { onDelete(folder) }
                }
            }
        }
    }

    private var createRow: some View {
        VStack(spacing: 0) {
            if !folders.isEmpty {
                rowDivider
            }
            Button(action: onCreate) {
                HStack(spacing: FavoriteFolderRowMetrics.iconSpacing) {
                    Image(systemName: "plus")
                        .font(.app(.title3))
                        .foregroundStyle(themeColor)
                        .frame(width: FavoriteFolderRowMetrics.iconWidth, alignment: .center)

                    Text("新建收藏夹")
                        .font(.app(.title3))
                        .foregroundStyle(themeColor)

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, FavoriteFolderRowMetrics.horizontalInset)
                .padding(.vertical, FavoriteFolderRowMetrics.verticalInset)
                .frame(minHeight: FavoriteFolderRowMetrics.minRowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(FavoriteFolderRowButtonStyle())
            .accessibilityIdentifier("favorites.create")
        }
    }

    private var rowDivider: some View {
        Divider()
            .padding(.leading, FavoriteFolderRowMetrics.horizontalInset + FavoriteFolderRowMetrics.separatorLeading)
    }
}

private struct FavoriteFolderRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Color(uiColor: .systemFill).opacity(0.45) : Color(uiColor: .systemBackground))
    }
}

private enum FavoriteFolderRowMetrics {
    static let horizontalInset: CGFloat = 20
    static let verticalInset: CGFloat = 13
    static let minRowHeight: CGFloat = 50
    static let iconWidth: CGFloat = 28
    static let iconSpacing: CGFloat = 14
    static let separatorLeading: CGFloat = iconWidth + iconSpacing
}
