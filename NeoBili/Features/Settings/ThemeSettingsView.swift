import SwiftUI

struct ThemeSettingsView: View {
    @Environment(\.appThemeColor) private var themeColor
    @Environment(\.colorScheme) private var colorScheme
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
                            .background(themeColor.opacity(colorScheme == .dark ? 0.20 : 0.14), in: Capsule())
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
                                Circle().fill(theme.swatchColor)
                                    .frame(width: 48, height: 48)
                                    .overlay {
                                        Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
                                    }
                                    .overlay {
                                        if theme.id == AppTheme.selected(themeID).id {
                                            ZStack {
                                                Circle()
                                                    .fill(Color.black.opacity(0.28))
                                                    .overlay {
                                                        Circle().strokeBorder(Color.white.opacity(0.88), lineWidth: 1.5)
                                                    }
                                                Image(systemName: "checkmark")
                                                    .font(.app(.footnote, weight: .bold))
                                                    .foregroundStyle(.white)
                                            }
                                            .frame(width: 26, height: 26)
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
    }
}
