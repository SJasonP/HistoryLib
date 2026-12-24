import Foundation
import SwiftData

nonisolated enum AnnualReviewTimeOfDayBucket: String, CaseIterable, Identifiable, Sendable {
    case earlyMorning
    case morning
    case afternoon
    case evening
    case lateNight

    var id: String { rawValue }

    static func bucket(forHour hour: Int) -> AnnualReviewTimeOfDayBucket {
        switch hour {
        case 5...8:
            return .earlyMorning
        case 9...11:
            return .morning
        case 12...17:
            return .afternoon
        case 18...21:
            return .evening
        default:
            return .lateNight
        }
    }

    var systemImage: String {
        switch self {
        case .earlyMorning: return "sunrise.fill"
        case .morning: return "sun.max.fill"
        case .afternoon: return "sun.haze.fill"
        case .evening: return "sunset.fill"
        case .lateNight: return "moon.stars.fill"
        }
    }

    var localizedLabel: String {
        switch self {
        case .earlyMorning: return String(localized: "Early Morning")
        case .morning: return String(localized: "Morning")
        case .afternoon: return String(localized: "Afternoon")
        case .evening: return String(localized: "Evening")
        case .lateNight: return String(localized: "Late Night")
        }
    }

    var localizedPersonaTitle: String {
        switch self {
        case .earlyMorning: return String(localized: "Early Bird Explorer")
        case .morning: return String(localized: "Morning Reader")
        case .afternoon: return String(localized: "Daytime Navigator")
        case .evening: return String(localized: "Evening Wanderer")
        case .lateNight: return String(localized: "Late-Night Explorer")
        }
    }
}

nonisolated struct AnnualReviewHourCount: Identifiable, Equatable, Sendable {
    let hour: Int
    let visits: Int

    var id: Int { hour }
}

nonisolated struct AnnualReviewMonthCount: Identifiable, Equatable, Sendable {
    let month: Int
    let visits: Int
    let savedRecords: Int

    var id: Int { month }
}

nonisolated struct AnnualReviewTopSite: Identifiable, Equatable, Sendable {
    let host: String
    let visits: Int
    let activeDays: Int
    let sampleURL: String

    var id: String { host }
}

nonisolated struct AnnualReviewBrowserShare: Identifiable, Equatable, Sendable {
    let browser: String
    let visits: Int
    let share: Double

    var id: String { browser }
}

nonisolated struct AnnualReviewPeakDay: Equatable, Sendable {
    let date: Date
    let visits: Int
    let savedRecords: Int
}

nonisolated struct AnnualReviewYearComparison: Equatable, Sendable {
    let previousYear: Int
    let previousVisits: Int
    let previousSavedRecords: Int
    let visitsDeltaPercent: Double?
}

nonisolated struct AnnualReviewReport: Equatable, Sendable {
    let year: Int
    let availableYears: [Int]
    let savedRecords: Int
    let totalVisits: Int
    let activeDays: Int
    let daysInYear: Int
    let uniqueDomains: Int
    let comparison: AnnualReviewYearComparison?
    let hourlyVisits: [AnnualReviewHourCount]
    let bucketVisits: [AnnualReviewTimeOfDayBucket: Int]
    let dominantBucket: AnnualReviewTimeOfDayBucket
    let peakHour: Int
    let weekdayVisits: Int
    let weekendVisits: Int
    let monthlyVisits: [AnnualReviewMonthCount]
    let peakMonth: Int?
    let busiestDay: AnnualReviewPeakDay?
    let longestStreakDays: Int
    let topSites: [AnnualReviewTopSite]
    let browserBreakdown: [AnnualReviewBrowserShare]

    var isEmpty: Bool { savedRecords == 0 }
    var showsBrowserSlide: Bool { browserBreakdown.count >= 2 }

    var weekdayShare: Double {
        let total = weekdayVisits + weekendVisits
        guard total > 0 else { return 0 }
        return Double(weekdayVisits) / Double(total)
    }

    var weekendShare: Double {
        let total = weekdayVisits + weekendVisits
        guard total > 0 else { return 0 }
        return Double(weekendVisits) / Double(total)
    }
}

actor AnnualReviewBuilder {
    private let modelContainer: ModelContainer
    private let calendar: Calendar
    private let fetchChunkSize: Int

    init(
        modelContainer: ModelContainer,
        calendar: Calendar = .current,
        fetchChunkSize: Int = 2_000
    ) {
        self.modelContainer = modelContainer
        self.calendar = calendar
        self.fetchChunkSize = max(200, fetchChunkSize)
    }

    /// Discovers natural calendar years that contain at least one history record,
    /// ordered descending (most recent year first).
    func availableYears() async throws -> [Int] {
        let context = ModelContext(modelContainer)

        var newestDescriptor = FetchDescriptor<Item>(
            sortBy: [SortDescriptor(\Item.visitedAt, order: .reverse)]
        )
        newestDescriptor.fetchLimit = 1
        newestDescriptor.propertiesToFetch = [\.visitedAt]

        var oldestDescriptor = FetchDescriptor<Item>(
            sortBy: [SortDescriptor(\Item.visitedAt, order: .forward)]
        )
        oldestDescriptor.fetchLimit = 1
        oldestDescriptor.propertiesToFetch = [\.visitedAt]

        guard let newest = try context.fetch(newestDescriptor).first?.visitedAt,
              let oldest = try context.fetch(oldestDescriptor).first?.visitedAt else {
            return []
        }

        let newestYear = calendar.component(.year, from: newest)
        let oldestYear = calendar.component(.year, from: oldest)
        guard newestYear >= oldestYear else { return [] }

        var years: [Int] = []
        for year in stride(from: newestYear, through: oldestYear, by: -1) {
            try Task.checkCancellation()
            guard let interval = yearInterval(for: year) else { continue }
            let start = interval.start
            let end = interval.end
            let countDescriptor = FetchDescriptor<Item>(
                predicate: #Predicate<Item> { $0.visitedAt >= start && $0.visitedAt < end }
            )
            if try context.fetchCount(countDescriptor) > 0 {
                years.append(year)
            }
        }
        return years
    }

    /// Builds a derived annual review report for a single natural calendar year
    /// using the configured local calendar and time zone.
    func buildReport(
        for year: Int,
        availableYears precomputedYears: [Int]? = nil
    ) async throws -> AnnualReviewReport {
        let years: [Int]
        if let precomputedYears {
            years = precomputedYears
        } else {
            years = try await availableYears()
        }

        guard let interval = yearInterval(for: year) else {
            return emptyReport(for: year, availableYears: years)
        }

        let daysInYear = calendar.range(of: .day, in: .year, for: interval.start)?.count ?? 365

        var savedRecords = 0
        var totalVisits = 0
        var hourlyCounts = Array(repeating: 0, count: 24)
        var bucketCounts: [AnnualReviewTimeOfDayBucket: Int] = [:]
        var weekdayVisits = 0
        var weekendVisits = 0
        var monthVisits = Array(repeating: 0, count: 12)
        var monthRecords = Array(repeating: 0, count: 12)
        var dayStats: [Date: (visits: Int, records: Int)] = [:]
        var hostStats: [String: (visits: Int, days: Set<Date>, sampleURL: String)] = [:]
        var browserVisits: [String: Int] = [:]

        try await scanYear(
            start: interval.start,
            end: interval.end,
            propertiesToFetch: [\.visitedAt, \.url, \.visitCount, \.sourceBrowser]
        ) { item in
            let visitedAt = item.visitedAt
            let visits = max(item.visitCount, 1)

            savedRecords += 1
            totalVisits += visits

            let comps = calendar.dateComponents([.month, .hour], from: visitedAt)
            let hour = min(max(comps.hour ?? 0, 0), 23)
            hourlyCounts[hour] += visits
            let bucket = AnnualReviewTimeOfDayBucket.bucket(forHour: hour)
            bucketCounts[bucket, default: 0] += visits

            if calendar.isDateInWeekend(visitedAt) {
                weekendVisits += visits
            } else {
                weekdayVisits += visits
            }

            if let month = comps.month, (1...12).contains(month) {
                monthVisits[month - 1] += visits
                monthRecords[month - 1] += 1
            }

            let dayStart = calendar.startOfDay(for: visitedAt)
            var existingDay = dayStats[dayStart] ?? (visits: 0, records: 0)
            existingDay.visits += visits
            existingDay.records += 1
            dayStats[dayStart] = existingDay

            if let host = FastURLHost.extractLowercasedHost(from: item.url) {
                if var entry = hostStats[host] {
                    entry.visits += visits
                    entry.days.insert(dayStart)
                    hostStats[host] = entry
                } else {
                    hostStats[host] = (visits: visits, days: [dayStart], sampleURL: item.url)
                }
            }

            browserVisits[item.sourceBrowser, default: 0] += visits
        }

        let hourlyVisits = (0..<24).map { AnnualReviewHourCount(hour: $0, visits: hourlyCounts[$0]) }
        let peakHour = hourlyVisits.max(by: { lhs, rhs in
            if lhs.visits == rhs.visits { return lhs.hour > rhs.hour }
            return lhs.visits < rhs.visits
        })?.hour ?? 0

        let dominantBucket = AnnualReviewTimeOfDayBucket.allCases.max(by: { lhs, rhs in
            let lVal = bucketCounts[lhs, default: 0]
            let rVal = bucketCounts[rhs, default: 0]
            return lVal < rVal
        }) ?? .afternoon

        let monthlyVisits = (1...12).map { month in
            AnnualReviewMonthCount(
                month: month,
                visits: monthVisits[month - 1],
                savedRecords: monthRecords[month - 1]
            )
        }
        let peakMonth = monthlyVisits
            .filter { $0.visits > 0 }
            .max(by: { lhs, rhs in
                if lhs.visits == rhs.visits { return lhs.month > rhs.month }
                return lhs.visits < rhs.visits
            })?.month

        let busiestDay: AnnualReviewPeakDay? = dayStats.max(by: { lhs, rhs in
            if lhs.value.visits == rhs.value.visits {
                if lhs.value.records == rhs.value.records {
                    return lhs.key > rhs.key
                }
                return lhs.value.records < rhs.value.records
            }
            return lhs.value.visits < rhs.value.visits
        }).map { AnnualReviewPeakDay(date: $0.key, visits: $0.value.visits, savedRecords: $0.value.records) }

        let longestStreakDays = computeLongestStreak(activeDayStarts: Array(dayStats.keys))

        let topSites = hostStats
            .sorted { lhs, rhs in
                if lhs.value.visits == rhs.value.visits {
                    return lhs.key < rhs.key
                }
                return lhs.value.visits > rhs.value.visits
            }
            .prefix(5)
            .map { host, stat in
                AnnualReviewTopSite(
                    host: host,
                    visits: stat.visits,
                    activeDays: stat.days.count,
                    sampleURL: stat.sampleURL
                )
            }

        let browserBreakdown: [AnnualReviewBrowserShare] = browserVisits
            .sorted { lhs, rhs in
                if lhs.value == rhs.value { return lhs.key < rhs.key }
                return lhs.value > rhs.value
            }
            .map { browser, visits in
                let share = totalVisits > 0 ? Double(visits) / Double(totalVisits) : 0
                return AnnualReviewBrowserShare(browser: browser, visits: visits, share: share)
            }

        let comparison = try await computeComparison(
            for: year,
            currentVisits: totalVisits,
            availableYears: years
        )

        return AnnualReviewReport(
            year: year,
            availableYears: years,
            savedRecords: savedRecords,
            totalVisits: totalVisits,
            activeDays: dayStats.count,
            daysInYear: daysInYear,
            uniqueDomains: hostStats.count,
            comparison: comparison,
            hourlyVisits: hourlyVisits,
            bucketVisits: bucketCounts,
            dominantBucket: dominantBucket,
            peakHour: peakHour,
            weekdayVisits: weekdayVisits,
            weekendVisits: weekendVisits,
            monthlyVisits: monthlyVisits,
            peakMonth: peakMonth,
            busiestDay: busiestDay,
            longestStreakDays: longestStreakDays,
            topSites: topSites,
            browserBreakdown: browserBreakdown
        )
    }

    private func computeComparison(
        for year: Int,
        currentVisits: Int,
        availableYears: [Int]
    ) async throws -> AnnualReviewYearComparison? {
        let previousYear = year - 1
        guard availableYears.contains(previousYear),
              let prevInterval = yearInterval(for: previousYear) else {
            return nil
        }

        var prevVisits = 0
        var prevRecords = 0
        try await scanYear(
            start: prevInterval.start,
            end: prevInterval.end,
            propertiesToFetch: [\.visitedAt, \.visitCount]
        ) { item in
            prevRecords += 1
            prevVisits += max(item.visitCount, 1)
        }

        guard prevRecords > 0 else { return nil }
        let deltaPercent: Double? = prevVisits > 0
            ? (Double(currentVisits - prevVisits) / Double(prevVisits)) * 100.0
            : nil

        return AnnualReviewYearComparison(
            previousYear: previousYear,
            previousVisits: prevVisits,
            previousSavedRecords: prevRecords,
            visitsDeltaPercent: deltaPercent
        )
    }

    private func scanYear(
        start: Date,
        end: Date,
        propertiesToFetch: [PartialKeyPath<Item>],
        onItem: (Item) -> Void
    ) async throws {
        var context = ModelContext(modelContainer)
        var lastDate: Date?
        var seenIDsAtLastDate: Set<PersistentIdentifier> = []
        var batchCount = 0

        while true {
            try Task.checkCancellation()

            let fetchLimit = fetchChunkSize + seenIDsAtLastDate.count
            let predicate: Predicate<Item>
            if let boundary = lastDate {
                predicate = #Predicate<Item> { $0.visitedAt >= boundary && $0.visitedAt < end }
            } else {
                predicate = #Predicate<Item> { $0.visitedAt >= start && $0.visitedAt < end }
            }

            var descriptor = FetchDescriptor<Item>(
                predicate: predicate,
                sortBy: [SortDescriptor(\Item.visitedAt, order: .forward)]
            )
            descriptor.fetchLimit = fetchLimit
            descriptor.propertiesToFetch = propertiesToFetch

            let rawBatch = try context.fetch(descriptor)
            let unseen: [Item]
            if seenIDsAtLastDate.isEmpty {
                unseen = rawBatch
            } else {
                unseen = rawBatch.filter { !seenIDsAtLastDate.contains($0.persistentModelID) }
            }

            for item in unseen {
                onItem(item)
            }

            if rawBatch.count < fetchLimit || unseen.isEmpty {
                break
            }

            if let newLastDate = unseen.last?.visitedAt {
                if newLastDate == lastDate {
                    seenIDsAtLastDate.formUnion(unseen.lazy.map(\.persistentModelID))
                } else {
                    lastDate = newLastDate
                    seenIDsAtLastDate = Set(
                        unseen.lazy.filter { $0.visitedAt == newLastDate }.map(\.persistentModelID)
                    )
                }
            } else {
                break
            }

            batchCount += 1
            if batchCount.isMultiple(of: 4) {
                context = ModelContext(modelContainer)
            }
            if batchCount.isMultiple(of: 2) {
                await Task.yield()
            }
        }
    }

    private func yearInterval(for year: Int) -> DateInterval? {
        guard let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
              let end = calendar.date(from: DateComponents(year: year + 1, month: 1, day: 1)) else {
            return nil
        }
        return DateInterval(start: start, end: end)
    }

    private func computeLongestStreak(activeDayStarts: [Date]) -> Int {
        guard !activeDayStarts.isEmpty else { return 0 }
        let sortedDays = activeDayStarts.sorted()
        var best = 1
        var current = 1

        for index in 1..<sortedDays.count {
            let previous = sortedDays[index - 1]
            let today = sortedDays[index]
            if let expectedNext = calendar.date(byAdding: .day, value: 1, to: previous),
               calendar.isDate(expectedNext, inSameDayAs: today) {
                current += 1
                if current > best {
                    best = current
                }
            } else if !calendar.isDate(previous, inSameDayAs: today) {
                current = 1
            }
        }
        return best
    }

    private func emptyReport(for year: Int, availableYears: [Int]) -> AnnualReviewReport {
        AnnualReviewReport(
            year: year,
            availableYears: availableYears,
            savedRecords: 0,
            totalVisits: 0,
            activeDays: 0,
            daysInYear: 365,
            uniqueDomains: 0,
            comparison: nil,
            hourlyVisits: (0..<24).map { AnnualReviewHourCount(hour: $0, visits: 0) },
            bucketVisits: [:],
            dominantBucket: .afternoon,
            peakHour: 0,
            weekdayVisits: 0,
            weekendVisits: 0,
            monthlyVisits: (1...12).map { AnnualReviewMonthCount(month: $0, visits: 0, savedRecords: 0) },
            peakMonth: nil,
            busiestDay: nil,
            longestStreakDays: 0,
            topSites: [],
            browserBreakdown: []
        )
    }
}
