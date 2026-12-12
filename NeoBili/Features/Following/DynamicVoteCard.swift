import NeoBiliDomain
import SwiftUI

struct DynamicVoteCard: View {
    @Environment(\.appThemeColor) private var themeColor
    let vote: DynamicVote
    let dynamicID: String
    @State private var selectedVote: DynamicVote?

    var body: some View {
        Button { selectedVote = vote } label: {
            HStack(spacing: 12) {
                Image(systemName: "chart.bar.xaxis").font(.app(.title2)).foregroundStyle(themeColor)
                VStack(alignment: .leading, spacing: 6) {
                    Text(vote.title).font(.app(.subheadline, weight: .medium)).foregroundStyle(.primary)
                    Text("\(vote.participantCount.biliCountText) 人参与 · 查看投票")
                        .font(.app(.caption)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.app(.caption)).foregroundStyle(.secondary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: AppLayout.mediumCornerRadius, style: .continuous))
        }
        .buttonStyle(CardPressStyle(cornerRadius: AppLayout.mediumCornerRadius))
        .sheet(item: $selectedVote) { vote in
            DynamicVoteSheet(vote: vote, dynamicID: dynamicID)
                .appTextSize()
        }
    }
}

private struct DynamicVoteSheet: View {
    @Environment(\.applicationServices) private var services
    @Environment(\.appThemeColor) private var themeColor
    let vote: DynamicVote
    let dynamicID: String
    @Environment(AccountStore.self) private var account
    @Environment(\.dismiss) private var dismiss
    @State private var response: DynamicVoteResponse?
    @State private var selection: Set<Int> = []
    @State private var message: String?
    @State private var isLoading = false
    @State private var isSubmitting = false
    @State private var submitted = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(response?.voteInfo.title ?? vote.title).font(.app(.headline))
                    if let response {
                        let info = response.voteInfo
                        let locked = info.hasEnded || !response.myVotes.isEmpty || submitted
                        Text("\(info.participantCount.biliCountText) 人参与 · \(info.hasEnded ? String(localized: "已结束") : locked ? String(localized: "已投票") : String(localized: "最多选择 \(info.choiceCount) 项"))")
                            .font(.app(.caption)).foregroundStyle(.secondary)
                        ForEach(info.options) { option in
                            Button {
                                AppHaptics.selection()
                                if selection.contains(option.id) { selection.remove(option.id) }
                                else if info.choiceCount == 1 { selection = [option.id] }
                                else if selection.count < info.choiceCount { selection.insert(option.id) }
                            } label: {
                                HStack(spacing: 10) {
                                    if !option.imageURL.isEmpty {
                                        CoverThumbnail(url: URL.biliSecure(option.imageURL), aspectRatio: 1)
                                            .frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    }
                                    Text(option.text).frame(maxWidth: .infinity, alignment: .leading)
                                    if locked { Text("\(option.count.biliCountText) 票").font(.app(.caption)).foregroundStyle(.secondary) }
                                    Image(systemName: selection.contains(option.id) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selection.contains(option.id) ? themeColor : Color.secondary)
                                }
                                .padding(12)
                                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(CardPressStyle(cornerRadius: 10))
                            .disabled(locked || isSubmitting)
                        }
                        if !locked {
                            Button { Task { await submit() } } label: {
                                Text(isSubmitting ? "正在投票…" : "投票")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.glassProminent)
                            .tint(themeColor)
                            .controlSize(.large)
                            .disabled(selection.isEmpty || isSubmitting)
                        }
                    }
                    if isLoading { LoadingTaskAnchor() }
                    if let message {
                        Text(message).font(.app(.footnote)).foregroundStyle(.secondary)
                        if response == nil {
                            Button("重试") { Task { await load() } }
                                .buttonStyle(.glass)
                                .disabled(isLoading)
                        }
                    }
                }
                .padding(16)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("投票")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭", systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly)
                }
            }
            .task { await load() }
        }
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(uiColor: .systemGroupedBackground))
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let result = try await services.community.dynamicVoteInfo(id: vote.id)
            response = result
            if !submitted { selection = Set(result.myVotes) }
            message = nil
        } catch { message = error.localizedDescription }
    }

    private func submit() async {
        guard account.isLoggedIn, let mid = account.profile?.mid else { message = String(localized: "请先登录"); return }
        guard !isSubmitting, !selection.isEmpty else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            try await services.community.submitDynamicVote(id: vote.id, options: selection.sorted(), voterMID: mid, dynamicID: dynamicID)
            submitted = true
            AppHaptics.success()
            await load()
        } catch { message = error.localizedDescription }
    }
}
