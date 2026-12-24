import Foundation

/// Centralized feature flags for time-based review experiences.
/// Set either flag to `false` to hide the corresponding entry point from Summary
/// without removing any underlying code or data.
nonisolated enum HistoryReviewFeatureFlags {
    static let annualReviewEnabled: Bool = true
    static let thisDayInHistoryEnabled: Bool = true

    /// Annual Review is seasonally visible only during December and January
    /// in the device's current local calendar and time zone.
    static func isAnnualReviewVisible(
        on date: Date = Date(),
        calendar: Calendar = .current
    ) -> Bool {
        guard annualReviewEnabled else { return false }
        let month = calendar.component(.month, from: date)
        return month == 12 || month == 1
    }

    /// Selects the most natural default review year for the current date:
    /// in January, prefer the just-completed previous year when available;
    /// in December, prefer the current year when available.
    static func defaultAnnualReviewYear(
        from availableYears: [Int],
        on date: Date = Date(),
        calendar: Calendar = .current
    ) -> Int? {
        guard !availableYears.isEmpty else { return nil }
        let comps = calendar.dateComponents([.year, .month], from: date)
        if let year = comps.year, let month = comps.month {
            let preferredYear = (month == 1) ? (year - 1) : year
            if availableYears.contains(preferredYear) {
                return preferredYear
            }
        }
        return availableYears.first
    }

    static func anyReviewFeatureEnabled(
        on date: Date = Date(),
        calendar: Calendar = .current
    ) -> Bool {
        isAnnualReviewVisible(on: date, calendar: calendar) || thisDayInHistoryEnabled
    }
}
