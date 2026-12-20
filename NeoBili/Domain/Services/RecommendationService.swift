import Foundation

public struct RecommendationService: Sendable {
    public typealias RecommendFeedOp = @Sendable (RecommendationRequest) async throws -> RecommendationBatch
    public typealias FeedDislikeOp = @Sendable (RecommendationFeedbackOptions, RecommendationFeedbackOptions.Reason, UUID?) async throws -> Void
    public typealias FeedDislikeCancelOp = @Sendable (RecommendationFeedbackOptions, UUID?) async throws -> Void
    public typealias FeedbackOptionsOp = @Sendable (VideoSummary, UUID) throws -> RecommendationFeedbackOptions?

    public var recommendFeedOperation: RecommendFeedOp
    public var feedDislikeOperation: FeedDislikeOp
    public var feedDislikeCancelOperation: FeedDislikeCancelOp
    public var feedbackOptionsOperation: FeedbackOptionsOp

    public func recommendFeed(request: RecommendationRequest) async throws -> RecommendationBatch { try await recommendFeedOperation(request) }
    public func feedDislike(_ options: RecommendationFeedbackOptions, reason: RecommendationFeedbackOptions.Reason, expectedSessionID: UUID? = nil) async throws {
        try await feedDislikeOperation(options, reason, expectedSessionID)
    }
    public func feedDislikeCancel(_ options: RecommendationFeedbackOptions, expectedSessionID: UUID? = nil) async throws {
        try await feedDislikeCancelOperation(options, expectedSessionID)
    }
    public func feedbackOptions(for video: VideoSummary, expectedSessionID: UUID) throws -> RecommendationFeedbackOptions? {
        try feedbackOptionsOperation(video, expectedSessionID)
    }

    public init(
        recommendFeedOperation: @escaping RecommendFeedOp = ServiceError.unconfiguredOp("Recommendation.recommendFeed"),
        feedDislikeOperation: @escaping FeedDislikeOp = ServiceError.unconfiguredOp("Recommendation.feedDislike"),
        feedDislikeCancelOperation: @escaping FeedDislikeCancelOp = ServiceError.unconfiguredOp("Recommendation.feedDislikeCancel"),
        feedbackOptionsOperation: @escaping FeedbackOptionsOp = ServiceError.unconfiguredSyncOp("Recommendation.feedbackOptions")
    ) {
        self.recommendFeedOperation = recommendFeedOperation; self.feedDislikeOperation = feedDislikeOperation
        self.feedDislikeCancelOperation = feedDislikeCancelOperation; self.feedbackOptionsOperation = feedbackOptionsOperation
    }
}
