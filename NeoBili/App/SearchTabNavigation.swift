import SwiftUI
import Observation

@MainActor @Observable
final class SearchTabNavigation {
    struct Request: Equatable {
        let id = UUID()
        let keyword: String
    }

    private(set) var request: Request?

    func search(_ keyword: String) {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        request = Request(keyword: trimmed)
    }
}

extension EnvironmentValues {
    @Entry var searchTabNavigation: SearchTabNavigation? = nil
}
