import SwiftUI

struct ThemeSettingsView: View {
    @Environment(\.appThemeColor) private var themeColor
    @Environment(ThemeIconController.self) private var themeIcon
    @AppStorage(AppTheme.storageKey) private var themeID = AppTheme.defaultID
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 4)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(String(localized: "当前主题 · \(AppTheme.selected(themeID).name)"))
                        .font(.app(.headline))
                    HStack {
                        Label("主题预览", systemImage: "heart.fill")
                            .foregroundStyle(themeColor)
                        Spacer()
                        Text("已应用")
                            .font(.app(.subheadline, weight: .medium))
                            .foregroundStyle(themeColor)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(themeColor.opacity(0.14), in: Capsule())
                    }
                }
                .padding(16)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: AppLayout.mediumCornerRadius, style: .continuous))

                if let message = themeIcon.errorMessage {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(message).font(.app(.footnote)).foregroundStyle(.secondary)
                        Button("重试更新桌面图标") {
                            Task { await themeIcon.apply(themeID: themeID) }
                        }
                    }
                }

                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(AppTheme.presets) { theme in
                        Button {
                            themeID = theme.id
                        } label: {
                            VStack(spacing: 8) {
                                Circle().fill(theme.color)
                                    .frame(width: 48, height: 48)
                                    .overlay {
                                        if theme.id == AppTheme.selected(themeID).id {
                                            Image(systemName: "checkmark")
                                                .font(.app(.footnote, weight: .semibold))
                                                .foregroundStyle(.primary)
                                                .padding(7)
                                                .background(Color(uiColor: .systemBackground), in: Circle())
                                        }
                                    }
                                Text(theme.name).font(.app(.caption)).foregroundStyle(.primary)
                            }
                            .frame(maxWidth: .infinity, minHeight: 82)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(theme.name)
                        .accessibilityAddTraits(theme.id == AppTheme.selected(themeID).id ? [.isSelected] : [])
                        .accessibilityIdentifier("theme.\(theme.id)")
                    }
                }
                Button("恢复默认樱花粉") { themeID = AppTheme.defaultID }
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .padding(AppLayout.standardPageInset)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("主题色")
        .navigationBarTitleDisplayMode(.inline)
        .appTheme()
    }
}
