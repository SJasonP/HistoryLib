import Foundation
import SwiftData

nonisolated struct ThisDayRecord: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let url: String
    let host: String
    let visitedAt: Date
    let visitCount: Int
    let sourceBrowser: String

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        return host.isEmpty ? url : host
    }
}

nonisolated struct ThisDayYearSection: Identifiable, Equatable, Sendable {
    let year: Int
    let yearsAgo: Int
    let records: [ThisDayRecord]
    let totalVisits: Int

    var id: Int { year }
}

nonisolated struct ThisDayInHistorySnapshot: Equatable, Sendable {
    let referenceDate: Date
    let month: Int
    let day: Int
    let sections: [ThisDayYearSection]
    let totalRecords: Int
    let totalVisits: Int
    let previewURLs: [String]

    var isEmpty: Bool { sections.isEmpty }
    var yearCount: Int { sections.count }
}

actor ThisDayInHistoryLoader {
    private let modelContainer: ModelContainer
    private let calendar: Calendar

    init(modelContainer: ModelContainer, calendar: Calendar = .current) {
        self.modelContainer = modelContainer
        self.calendar = calendar
    }

    /// Loads history records from the same local calendar month and day in
    /// strictly earlier years (`year < currentYear`). Never includes today.
    func load(referenceDate: Date = Date()) async throws -> ThisDayInHistorySnapshot {
        let refComponents = calendar.dateComponents([.year, .month, .day], from: referenceDate)
        guard let currentYear = refComponents.year,
              let month = refComponents.month,
              let day = refComponents.day else {
            return ThisDayInHistorySnapshot(
                referenceDate: referenceDate,
                month: 1,
                day: 1,
                sections: [],
                totalRecords: 0,
                totalVisits: 0,
                previewURLs: []
            )
        }

        let context = ModelContext(modelContainer)
        var oldestDescriptor = FetchDescriptor<Item>(
            sortBy: [SortDescriptor(\Item.visitedAt, order: .forward)]
        )
        oldestDescriptor.fetchLimit = 1
        oldestDescriptor.propertiesToFetch = [\.visitedAt]

        guard let oldestDate = try context.fetch(oldestDescriptor).first?.visitedAt else {
            return ThisDayInHistorySnapshot(
                referenceDate: referenceDate,
                month: month,
                day: day,
                sections: [],
                totalRecords: 0,
                totalVisits: 0,
                previewURLs: []
            )
        }

        let oldestYear = calendar.component(.year, from: oldestDate)
        guard currentYear > oldestYear else {
            return ThisDayInHistorySnapshot(
                referenceDate: referenceDate,
                month: month,
                day: day,
                sections: [],
                totalRecords: 0,
                totalVisits: 0,
                previewURLs: []
            )
        }

        var sections: [ThisDayYearSection] = []
        var totalRecords = 0
        var totalVisits = 0
        var previewURLs: [String] = []
        var seenPreviewHosts: Set<String> = []

        for year in stride(from: currentYear - 1, through: oldestYear, by: -1) {
            try Task.checkCancellation()

            // Verify exact (year, month, day) match so Feb 29 only matches leap years.
            guard let candidateDate = calendar.date(from: DateComponents(year: year, month: month, day: day)) else {
                continue
            }
            let resolved = calendar.dateComponents([.year, .month, .day], from: candidateDate)
            guard resolved.year == year, resolved.month == month, resolved.day == day else {
                continue
            }

            let startOfDay = calendar.startOfDay(for: candidateDate)
            guard let nextDayStart = calendar.date(byAdding: .day, value: 1, to: startOfDay) else {
                continue
            }

            var descriptor = FetchDescriptor<Item>(
                predicate: #Predicate<Item> { $0.visitedAt >= startOfDay && $0.visitedAt < nextDayStart },
                sortBy: [SortDescriptor(\Item.visitedAt, order: .reverse)]
            )
            descriptor.propertiesToFetch = [\.title, \.url, \.visitedAt, \.visitCount, \.sourceBrowser]

            let items = try context.fetch(descriptor)
            guard !items.isEmpty else { continue }

            var yearVisits = 0
            var records: [ThisDayRecord] = []
            records.reserveCapacity(items.count)

            for (index, item) in items.enumerated() {
                let visits = max(item.visitCount, 1)
                let host = FastURLHost.extractLowercasedHost(from: item.url) ?? ""
                yearVisits += visits

                if previewURLs.count < 4, !host.isEmpty, seenPreviewHosts.insert(host).inserted {
                    previewURLs.append(item.url)
                }

                records.append(
                    ThisDayRecord(
                        id: "\(year)-\(index)-\(item.visitedAt.timeIntervalSince1970)-\(item.url)",
                        title: item.title,
                        url: item.url,
                        host: host,
                        visitedAt: item.visitedAt,
                        visitCount: visits,
                        sourceBrowser: item.sourceBrowser
                    )
                )
            }

            totalRecords += records.count
            totalVisits += yearVisits
            sections.append(
                ThisDayYearSection(
                    year: year,
                    yearsAgo: currentYear - year,
                    records: records,
                    totalVisits: yearVisits
                )
            )
        }

        return ThisDayInHistorySnapshot(
            referenceDate: referenceDate,
            month: month,
            day: day,
            sections: sections,
            totalRecords: totalRecords,
            totalVisits: totalVisits,
            previewURLs: previewURLs
        )
    }
}
