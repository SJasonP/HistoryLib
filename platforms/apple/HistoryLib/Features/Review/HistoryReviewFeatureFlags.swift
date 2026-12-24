import Foundation

/// Centralized feature flags for time-based review experiences.
/// Set either flag to `false` to hide the corresponding entry point from Summary
/// without removing any underlying code or data.
nonisolated enum HistoryReviewFeatureFlags {
    static let annualReviewEnabled: Bool = true
    static let thisDayInHistoryEnabled: Bool = true

    static var anyReviewFeatureEnabled: Bool {
        annualReviewEnabled || thisDayInHistoryEnabled
    }
}
