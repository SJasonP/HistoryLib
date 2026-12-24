import Foundation
import SwiftData
import Testing
@testable import History_Lib

@Suite("Annual Review & This Day in History")
struct HistoryReviewTests {
    private static func makeUTCContainer() throws -> (ModelContainer, Calendar) {
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: Item.self, SummarySnapshot.self, configurations: config)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return (container, calendar)
    }

    private static func date(
        _ year: Int,
        _ month: Int,
        _ day: Int,
        hour: Int = 12,
        minute: Int = 0,
        calendar: Calendar
    ) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private static func makeItem(
        url: String,
        title: String,
        visitedAt: Date,
        visitCount: Int = 1,
        sourceBrowser: String = "Safari"
    ) -> Item {
        let rawUsec = Int64((visitedAt.timeIntervalSince1970 * 1_000_000).rounded())
        return Item(
            uniqueKey: "\(url)|\(rawUsec)|\(sourceBrowser)",
            url: url,
            title: title,
            visitedAt: visitedAt,
            visitCount: visitCount,
            sourceBrowser: sourceBrowser,
            sourceFileName: "fixture.json",
            rawTimeUsec: rawUsec
        )
    }

    @Test("AnnualReviewBuilder computes metrics, streak, rhythm, top sites, browsers, and YoY")
    func annualReviewComputesComprehensiveReport() async throws {
        let (container, calendar) = try Self.makeUTCContainer()
        let context = ModelContext(container)

        // 2024 baseline: 1 record, 10 visits
        context.insert(Self.makeItem(
            url: "https://example.org/old",
            title: "Old Article",
            visitedAt: Self.date(2024, 6, 15, hour: 10, calendar: calendar),
            visitCount: 10,
            sourceBrowser: "Safari"
        ))

        // 2025 records:
        // 3 consecutive days (Mar 10, 11, 12) + 1 isolated day (Jul 4, Friday) + 1 weekend day (Jul 5, Saturday)
        let items2025: [Item] = [
            Self.makeItem(
                url: "https://docs.example.com/a",
                title: "Docs A",
                visitedAt: Self.date(2025, 3, 10, hour: 23, calendar: calendar),
                visitCount: 5,
                sourceBrowser: "Safari"
            ),
            Self.makeItem(
                url: "https://docs.example.com/b",
                title: "Docs B",
                visitedAt: Self.date(2025, 3, 11, hour: 23, calendar: calendar),
                visitCount: 4,
                sourceBrowser: "Safari"
            ),
            Self.makeItem(
                url: "https://news.example.net/story",
                title: "Story",
                visitedAt: Self.date(2025, 3, 12, hour: 23, calendar: calendar),
                visitCount: 3,
                sourceBrowser: "Chrome"
            ),
            Self.makeItem(
                url: "https://docs.example.com/c",
                title: "Docs C",
                visitedAt: Self.date(2025, 7, 4, hour: 14, calendar: calendar),
                visitCount: 6,
                sourceBrowser: "Safari"
            ),
            Self.makeItem(
                url: "https://weekend.example.org/play",
                title: "Weekend",
                visitedAt: Self.date(2025, 7, 5, hour: 23, calendar: calendar),
                visitCount: 2,
                sourceBrowser: "Chrome"
            )
        ]
        for item in items2025 {
            context.insert(item)
        }
        try context.save()

        let builder = AnnualReviewBuilder(modelContainer: container, calendar: calendar, fetchChunkSize: 2)
        let years = try await builder.availableYears()
        #expect(years == [2025, 2024])

        let report = try await builder.buildReport(for: 2025, availableYears: years)
        #expect(!report.isEmpty)
        #expect(report.year == 2025)
        #expect(report.savedRecords == 5)
        #expect(report.totalVisits == 20)
        #expect(report.activeDays == 5)
        #expect(report.daysInYear == 365)
        #expect(report.uniqueDomains == 3)
        #expect(report.longestStreakDays == 3)
        #expect(report.peakHour == 23)
        #expect(report.dominantBucket == .lateNight)
        #expect(report.peakMonth == 3) // Mar = 12 visits, Jul = 8 visits
        #expect(report.weekendVisits == 2)
        #expect(report.weekdayVisits == 18)

        // Busiest day: Jul 4 had 6 visits (single record) vs Mar 10 had 5 visits
        #expect(report.busiestDay?.visits == 6)
        #expect(report.busiestDay?.savedRecords == 1)

        // Top sites ranked by visits
        #expect(report.topSites.first?.host == "docs.example.com")
        #expect(report.topSites.first?.visits == 15)
        #expect(report.topSites.first?.activeDays == 3)

        // Browsers: Safari (15) vs Chrome (5)
        #expect(report.showsBrowserSlide)
        #expect(report.browserBreakdown.count == 2)
        #expect(report.browserBreakdown[0].browser == "Safari")
        #expect(report.browserBreakdown[0].visits == 15)
        #expect(report.browserBreakdown[1].browser == "Chrome")
        #expect(report.browserBreakdown[1].visits == 5)

        // YoY comparison: 2025 (20) vs 2024 (10) => +100%
        #expect(report.comparison?.previousYear == 2024)
        #expect(report.comparison?.previousVisits == 10)
        #expect(report.comparison?.visitsDeltaPercent == 100.0)
    }

    @Test("AnnualReviewBuilder hides browser slide for single-browser year and handles leap year")
    func annualReviewSingleBrowserAndLeapYear() async throws {
        let (container, calendar) = try Self.makeUTCContainer()
        let context = ModelContext(container)

        context.insert(Self.makeItem(
            url: "https://single.example.com/1",
            title: "Leap Day",
            visitedAt: Self.date(2024, 2, 29, hour: 9, calendar: calendar),
            visitCount: 2,
            sourceBrowser: "Safari"
        ))
        try context.save()

        let builder = AnnualReviewBuilder(modelContainer: container, calendar: calendar)
        let report = try await builder.buildReport(for: 2024)
        #expect(report.daysInYear == 366)
        #expect(!report.showsBrowserSlide)
        #expect(report.comparison == nil)
    }

    @Test("ThisDayInHistoryLoader matches earlier years only and excludes current year")
    func thisDayInHistoryExcludesTodayAndGroupsByYear() async throws {
        let (container, calendar) = try Self.makeUTCContainer()
        let context = ModelContext(container)

        // Current year (2026-12-24) -> MUST be excluded
        context.insert(Self.makeItem(
            url: "https://today.example.com/now",
            title: "Today Entry",
            visitedAt: Self.date(2026, 12, 24, hour: 10, calendar: calendar),
            visitCount: 1,
            sourceBrowser: "Safari"
        ))

        // 1 year ago (2025-12-24) -> included
        context.insert(Self.makeItem(
            url: "https://alpha.example.com/2025",
            title: "2025 Memory",
            visitedAt: Self.date(2025, 12, 24, hour: 15, calendar: calendar),
            visitCount: 3,
            sourceBrowser: "Safari"
        ))

        // 3 years ago (2023-12-24) -> included
        context.insert(Self.makeItem(
            url: "https://beta.example.org/2023",
            title: "2023 Memory",
            visitedAt: Self.date(2023, 12, 24, hour: 8, calendar: calendar),
            visitCount: 2,
            sourceBrowser: "Chrome"
        ))

        // Different day (2025-12-25) -> excluded
        context.insert(Self.makeItem(
            url: "https://other.example.com/nextday",
            title: "Next Day",
            visitedAt: Self.date(2025, 12, 25, hour: 0, minute: 1, calendar: calendar),
            visitCount: 1,
            sourceBrowser: "Safari"
        ))
        try context.save()

        let loader = ThisDayInHistoryLoader(modelContainer: container, calendar: calendar)
        let refDate = Self.date(2026, 12, 24, hour: 18, calendar: calendar)
        let snapshot = try await loader.load(referenceDate: refDate)

        #expect(!snapshot.isEmpty)
        #expect(snapshot.yearCount == 2)
        #expect(snapshot.totalRecords == 2)
        #expect(snapshot.totalVisits == 5)
        #expect(snapshot.sections.map(\.year) == [2025, 2023])
        #expect(snapshot.sections.map(\.yearsAgo) == [1, 3])
        #expect(snapshot.sections[0].records.first?.title == "2025 Memory")
        #expect(snapshot.sections[1].records.first?.title == "2023 Memory")
    }

    @Test("ThisDayInHistoryLoader handles Feb 29 leap day strictly")
    func thisDayInHistoryLeapDay() async throws {
        let (container, calendar) = try Self.makeUTCContainer()
        let context = ModelContext(container)

        // 2020-02-29 (leap year) -> included
        context.insert(Self.makeItem(
            url: "https://leap.example.com/2020",
            title: "Leap 2020",
            visitedAt: Self.date(2020, 2, 29, hour: 12, calendar: calendar),
            visitCount: 1,
            sourceBrowser: "Safari"
        ))
        // 2021-03-01 (non-leap year) -> must NOT match Feb 29
        context.insert(Self.makeItem(
            url: "https://march.example.com/2021",
            title: "March 1 2021",
            visitedAt: Self.date(2021, 3, 1, hour: 12, calendar: calendar),
            visitCount: 1,
            sourceBrowser: "Safari"
        ))
        try context.save()

        let loader = ThisDayInHistoryLoader(modelContainer: container, calendar: calendar)
        let refDate = Self.date(2024, 2, 29, hour: 12, calendar: calendar)
        let snapshot = try await loader.load(referenceDate: refDate)

        #expect(snapshot.sections.map(\.year) == [2020])
        #expect(snapshot.totalRecords == 1)
    }

    @Test("Annual Review is visible only in December and January with natural default year")
    func annualReviewSeasonalWindow() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        for month in 1...12 {
            let date = Self.date(2026, month, 15, calendar: calendar)
            let visible = HistoryReviewFeatureFlags.isAnnualReviewVisible(on: date, calendar: calendar)
            #expect(visible == (month == 1 || month == 12))
        }

        // In January 2027, default to just-finished 2026 even if 2027 already has records
        let jan2027 = Self.date(2027, 1, 5, calendar: calendar)
        #expect(HistoryReviewFeatureFlags.defaultAnnualReviewYear(from: [2027, 2026, 2025], on: jan2027, calendar: calendar) == 2026)

        // In December 2026, default to 2026
        let dec2026 = Self.date(2026, 12, 24, calendar: calendar)
        #expect(HistoryReviewFeatureFlags.defaultAnnualReviewYear(from: [2026, 2025], on: dec2026, calendar: calendar) == 2026)
    }
}
