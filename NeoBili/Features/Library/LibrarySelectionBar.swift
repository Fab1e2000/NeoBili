import SwiftUI

/// Top-bar trigger shared by all library and offline-cache list pages.
struct LibrarySelectionToolbarButton: View {
    let isSelecting: Bool
    var isDisabled = false
    var identifier = "library.select"
    let action: () -> Void

    var body: some View {
        Button(isSelecting ? String(localized: "完成") : String(localized: "选择"), action: action)
            .disabled(isDisabled && !isSelecting)
            .accessibilityIdentifier(identifier)
    }
}

/// Shared selection controls, visible while multi-selecting items in any library or cache list.
struct LibrarySelectionBar: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.appThemeColor) private var themeColor
    let count: Int
    let totalCount: Int
    let isBusy: Bool
    var removeTitle: LocalizedStringKey = "移出所选"
    var toggleAll: () -> Void
    var done: () -> Void
    var remove: () -> Void

    private var isAllSelected: Bool {
        totalCount > 0 && count >= totalCount
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Text("已选择 \(count) 项")
                    .font(.app(.subheadline))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                if isBusy {
                    ProgressView()
                        .controlSize(.small)
                }
                Spacer(minLength: 8)
                Button(isAllSelected ? String(localized: "取消全选") : String(localized: "全选"), action: toggleAll)
                    .font(.app(.subheadline, weight: .medium))
                    .foregroundStyle(themeColor)
                    .buttonStyle(.plain)
                    .disabled(isBusy || totalCount == 0)
                    .accessibilityIdentifier("library.selection.selectAll")
            }
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 12))
            GlassEffectContainer(spacing: 10) {
                layout {
                    Button(action: done) {
                        Text("完成")
                            .font(.app(.subheadline, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.glass)
                    .tint(.primary)
                    .disabled(isBusy)
                    .accessibilityIdentifier("library.selection.done")

                    Button(role: .destructive, action: remove) {
                        Label(removeTitle, systemImage: "trash")
                            .font(.app(.subheadline, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.glassProminent)
                    .tint(.red)
                    .disabled(count == 0 || isBusy)
                    .accessibilityIdentifier("library.selection.remove")
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }
}
