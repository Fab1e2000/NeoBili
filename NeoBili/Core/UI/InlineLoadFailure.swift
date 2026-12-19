import SwiftUI

extension View {
    /// 全站加载失败、空状态刷新及过滤后继续加载共用的玻璃胶囊按钮样式。
    func secondaryActionGlassStyle() -> some View {
        font(.app(.subheadline, weight: .medium))
            .buttonStyle(.glass)
            .controlSize(.regular)
    }
}

/// A recoverable error that belongs to a section or the end of a loaded list.
struct InlineLoadFailure: View {
    let title: LocalizedStringKey
    let message: String
    var retryTitle: LocalizedStringKey = "重试"
    var retryIdentifier: String? = nil
    var isRetryDisabled = false
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Text(title)
                .font(.app(.subheadline, weight: .medium))
            Text(message)
                .font(.app(.footnote))
                .foregroundStyle(.secondary)

            Button(retryTitle, action: onRetry)
                .secondaryActionGlassStyle()
                .disabled(isRetryDisabled)
                .accessibilityIdentifier(retryIdentifier ?? "", isEnabled: retryIdentifier != nil)
        }
        .multilineTextAlignment(.center)
        .padding(16)
        .frame(maxWidth: .infinity)
    }
}
