import Foundation
import SwiftData

extension ContentView {
    func refreshSummaryStats() {
        do {
            let total = try modelContext.fetchCount(FetchDescriptor<Item>())
            totalRecordCount = total

            var newestDescriptor = FetchDescriptor<Item>(
                sortBy: [SortDescriptor(\Item.visitedAt, order: .reverse)]
            )
            newestDescriptor.fetchLimit = 1
            newestRecordDate = try modelContext.fetch(newestDescriptor).first?.visitedAt

            var oldestDescriptor = FetchDescriptor<Item>(
                sortBy: [SortDescriptor(\Item.visitedAt, order: .forward)]
            )
            oldestDescriptor.fetchLimit = 1
            oldestRecordDate = try modelContext.fetch(oldestDescriptor).first?.visitedAt
        } catch {
            totalRecordCount = 0
            newestRecordDate = nil
            oldestRecordDate = nil
        }
    }

    func loadLatestSummarySnapshot() {
        do {
            let build = Self.currentBuildVersion
            var descriptor = FetchDescriptor<SummarySnapshot>(
                predicate: #Predicate { $0.generatedBuildVersion == build },
                sortBy: [SortDescriptor(\SummarySnapshot.generatedAt, order: .reverse)]
            )
            descriptor.fetchLimit = 1
            latestSummarySnapshot = try modelContext.fetch(descriptor).first
        } catch {
            latestSummarySnapshot = nil
        }
    }

    /// Coalesced entry point for rebuilding all derived UI state after a history
    /// mutation. A burst of imports/deletes collapses into a single refresh
    /// instead of starting several overlapping full-table scans.
    func scheduleDerivedDataRefresh() {
        derivedRefreshTask?.cancel()
        derivedRefreshTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled else { return }
            refreshSummaryStats()
            resetSearchPaginationAndMaybeReload()
            if totalRecordCount == 0 {
                applyCompletedDirectoryCounts([:])
                generateAndPersistSummarySnapshot(alsoUpdateDirectory: false)
            } else {
                generateAndPersistSummarySnapshot(alsoUpdateDirectory: true)
            }
        }
    }

    func scheduleDebouncedSummarySnapshotRefresh(delayNanoseconds: UInt64 = 1_500_000_000) {
        debouncedSummaryTask?.cancel()
        debouncedSummaryTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: delayNanoseconds)
            guard !Task.isCancelled else { return }
            generateAndPersistSummarySnapshot(alsoUpdateDirectory: false)
        }
    }

    func generateAndPersistSummarySnapshot(alsoUpdateDirectory: Bool = false) {
        debouncedSummaryTask?.cancel()
        summaryGenerationToken += 1
        let token = summaryGenerationToken
        summaryGenerationTask?.cancel()

        let directoryGeneration: Int?
        if alsoUpdateDirectory {
            directoryBuildTask?.cancel()
            directoryBuildGeneration += 1
            directoryGeneration = directoryBuildGeneration
            isDirectoryLoading = true
            directoryCountsAreComplete = false
            clearDayCaches()
        } else {
            directoryGeneration = nil
        }

        let generator = SummarySnapshotGenerator(
            modelContainer: modelContext.container,
            calendar: calendar,
            fetchChunkSize: directoryScanChunkSize
        )

        summaryGenerationTask = Task(priority: .utility) {
            do {
                let computed = try await generator.build()
                await MainActor.run {
                    guard !Task.isCancelled, token == summaryGenerationToken else {
                        return
                    }

                    let snapshot = SummarySnapshot(
                        generatedAt: Date(),
                        generatedBuildVersion: Self.currentBuildVersion,
                        totalRecords: computed.totalRecords,
                        averagePerDay: computed.averagePerDay,
                        averagePerMonth: computed.averagePerMonth,
                        averagePerYear: computed.averagePerYear,
                        averagePerActiveDay: computed.averagePerActiveDay,
                        activeDays: computed.activeDays,
                        totalVisits: computed.totalVisits,
                        uniqueDomains: computed.uniqueDomains,
                        oldestVisitedAt: computed.oldestVisitedAt,
                        newestVisitedAt: computed.newestVisitedAt,
                        topSites: computed.topSites,
                        browserBreakdown: computed.browserBreakdown,
                        monthlyTrend: computed.monthlyTrend
                    )

                    // Update UI immediately with the latest computed summary.
                    latestSummarySnapshot = snapshot

                    if let directoryGeneration, directoryGeneration == directoryBuildGeneration {
                        applyCompletedDirectoryCounts(computed.dayCounts)
                    }

                    do {
                        // Older devices may still use another build's summary.
                        // Replace only our build's derived snapshots.
                        let build = Self.currentBuildVersion
                        let existingSnapshots = try modelContext.fetch(FetchDescriptor<SummarySnapshot>(
                            predicate: #Predicate { $0.generatedBuildVersion == build }
                        ))
                        for existing in existingSnapshots {
                            modelContext.delete(existing)
                        }

                        guard !Task.isCancelled, token == summaryGenerationToken else {
                            return
                        }

                        modelContext.insert(snapshot)
                        try modelContext.save()
                    } catch {
                        // Keep the app responsive even if summary persistence fails.
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                if let directoryGeneration {
                    await MainActor.run {
                        if directoryGeneration == directoryBuildGeneration {
                            isDirectoryLoading = false
                        }
                    }
                }
                // Keep the app responsive even if summary generation fails.
            }
        }
    }

    static var currentBuildVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
    }
}

struct SummarySnapshotComputation: Sendable {
    let totalRecords: Int
    let averagePerDay: Double
    let averagePerMonth: Double
    let averagePerYear: Double
    let averagePerActiveDay: Double
    let activeDays: Int
    let totalVisits: Int
    let uniqueDomains: Int
    let oldestVisitedAt: Date?
    let newestVisitedAt: Date?
    let topSites: [SummaryTopSite]
    let browserBreakdown: [SummaryBrowser]
    let monthlyTrend: [SummaryMonth]
    let dayCounts: [Date: Int]
}

actor SummarySnapshotGenerator {
    private let modelContainer: ModelContainer
    private let calendar: Calendar
    private let fetchChunkSize: Int

    init(modelContainer: ModelContainer, calendar: Calendar, fetchChunkSize: Int) {
        self.modelContainer = modelContainer
        self.calendar = calendar
        self.fetchChunkSize = max(200, fetchChunkSize)
    }

    func build() async throws -> SummarySnapshotComputation {
        var context = ModelContext(modelContainer)
        var totalRecords = 0
        var earliestVisitedAt: Date?
        var latestVisitedAt: Date?
        var hostVisitCount: [String: Int] = [:]
        var browserVisitCount: [String: Int] = [:]
        var dayCounts: [Date: Int] = [:]
        var monthlyVisitCount: [Int: Int] = [:]
        var totalVisits = 0
        var cursor = HistoryKeysetCursor.start
        var batchCount = 0

        while !cursor.isExhausted {
            try Task.checkCancellation()

            let batch = try HistoryKeysetScanner.fetchNextBatch(
                in: context,
                cursor: &cursor,
                ascending: false,
                chunkSize: fetchChunkSize,
                propertiesToFetch: [\.visitedAt, \.url, \.visitCount, \.sourceBrowser]
            )
            if batch.isEmpty {
                break
            }

            totalRecords += batch.count

            for item in batch {
                let visitedAt = item.visitedAt
                if let earliest = earliestVisitedAt {
                    if visitedAt < earliest {
                        earliestVisitedAt = visitedAt
                    }
                } else {
                    earliestVisitedAt = visitedAt
                }
                if let latest = latestVisitedAt {
                    if visitedAt > latest {
                        latestVisitedAt = visitedAt
                    }
                } else {
                    latestVisitedAt = visitedAt
                }

                let visits = max(item.visitCount, 1)
                totalVisits += visits
                if let hostKey = FastURLHost.extractLowercasedHost(from: item.url) {
                    hostVisitCount[hostKey, default: 0] += visits
                }
                browserVisitCount[item.sourceBrowser, default: 0] += visits
                dayCounts[calendar.startOfDay(for: visitedAt), default: 0] += 1
                let monthKey = Self.monthKey(from: visitedAt, calendar: calendar)
                monthlyVisitCount[monthKey, default: 0] += visits
            }

            batchCount += 1
            if batchCount.isMultiple(of: 4) {
                context = ModelContext(modelContainer)
            }
            if batchCount.isMultiple(of: 2) {
                await Task.yield()
            }
        }

        let topSites = hostVisitCount
            .sorted {
                if $0.value == $1.value {
                    return $0.key < $1.key
                }
                return $0.value > $1.value
            }
            .prefix(10)
            .map { SummaryTopSite(host: $0.key, visits: $0.value) }

        let browserBreakdown = browserVisitCount
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .map { SummaryBrowser(browser: $0.key, visits: $0.value) }
        let monthlyTrend = monthlyVisitCount
            .sorted { $0.key < $1.key }
            .map { key, visits in
                let year = key / 100
                let month = key % 100
                return SummaryMonth(month: String(format: "%04d-%02d", year, month), visits: visits)
            }

        let daySpan = Self.daySpanCount(from: earliestVisitedAt, to: latestVisitedAt, calendar: calendar)
        let monthSpan = Self.monthSpanCount(from: earliestVisitedAt, to: latestVisitedAt, calendar: calendar)
        let yearSpan = Self.yearSpanCount(from: earliestVisitedAt, to: latestVisitedAt, calendar: calendar)

        let countContext = ModelContext(modelContainer)
        let currentTotalRecords = (try? countContext.fetchCount(FetchDescriptor<Item>())) ?? totalRecords

        return SummarySnapshotComputation(
            totalRecords: currentTotalRecords,
            averagePerDay: Self.average(currentTotalRecords, over: daySpan),
            averagePerMonth: Self.average(currentTotalRecords, over: monthSpan),
            averagePerYear: Self.average(currentTotalRecords, over: yearSpan),
            averagePerActiveDay: Self.average(currentTotalRecords, over: dayCounts.count),
            activeDays: dayCounts.count,
            totalVisits: totalVisits,
            uniqueDomains: hostVisitCount.count,
            oldestVisitedAt: earliestVisitedAt,
            newestVisitedAt: latestVisitedAt,
            topSites: topSites,
            browserBreakdown: browserBreakdown,
            monthlyTrend: monthlyTrend,
            dayCounts: dayCounts
        )
    }

    private static func monthKey(from date: Date, calendar: Calendar) -> Int {
        let components = calendar.dateComponents([.year, .month], from: date)
        return (components.year ?? 0) * 100 + (components.month ?? 0)
    }

    private static func average(_ total: Int, over bucketCount: Int) -> Double {
        guard bucketCount > 0 else { return 0 }
        return Double(total) / Double(bucketCount)
    }

    private static func daySpanCount(from start: Date?, to end: Date?, calendar: Calendar) -> Int {
        guard let start, let end else { return 0 }
        let startDay = calendar.startOfDay(for: start)
        let endDay = calendar.startOfDay(for: end)
        let delta = calendar.dateComponents([.day], from: startDay, to: endDay).day ?? 0
        return max(0, delta) + 1
    }

    private static func monthSpanCount(from start: Date?, to end: Date?, calendar: Calendar) -> Int {
        guard let start, let end else { return 0 }
        let startComponents = calendar.dateComponents([.year, .month], from: start)
        let endComponents = calendar.dateComponents([.year, .month], from: end)
        guard
            let startYear = startComponents.year,
            let startMonth = startComponents.month,
            let endYear = endComponents.year,
            let endMonth = endComponents.month
        else {
            return 0
        }

        let delta = (endYear - startYear) * 12 + (endMonth - startMonth)
        return max(0, delta) + 1
    }

    private static func yearSpanCount(from start: Date?, to end: Date?, calendar: Calendar) -> Int {
        guard let start, let end else { return 0 }
        let startYear = calendar.component(.year, from: start)
        let endYear = calendar.component(.year, from: end)
        return max(0, endYear - startYear) + 1
    }
}
