import Foundation

public enum CardAnimationCategory: String, CaseIterable, Sendable {
    case video, dynamic, page
}

public enum CardAnimationPhase: String, Sendable {
    case enter, exit
}

public enum VideoCardAnimationSource: String, CaseIterable, Identifiable, Sendable {
    case recommendation, relatedVideos, search, space, favorites, history, watchLater, collection, live

    public var id: String { rawValue }

    public var supportedPhases: [CardAnimationPhase] {
        switch self {
        case .recommendation, .live: [.enter, .exit]
        case .search: [.enter]
        case .space: [.exit] // Only the refresh fade-out; space cards have no entrance effect.
        case .relatedVideos: [] // Detail recommendations always appear immediately.
        case .favorites, .history, .watchLater: [.enter, .exit]
        case .collection: [] // The collection picker uses native interactions.
        }
    }
}

public enum CardAnimationSettings {
    public static func supports(category: CardAnimationCategory, phase: CardAnimationPhase,
                                source: VideoCardAnimationSource?) -> Bool {
        switch category {
        case .video: return source?.supportedPhases.contains(phase) == true
        case .dynamic: return phase == .exit
        case .page: return true
        }
    }
}
