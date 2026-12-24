import Foundation
import SwiftData

nonisolated enum HistoryDomainTarget {
    static func normalize(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty,
              trimmed.count <= 253,
              !trimmed.contains(where: { "/:@?#\\".contains($0) || $0.isWhitespace }),
              let host = URL(string: "https://" + trimmed)?.host,
              !host.split(separator: ".", omittingEmptySubsequences: false).contains(where: { $0.isEmpty }) else {
            return nil
        }
        return host.lowercased()
    }

    static func matches(url: String, normalizedDomain: String, includeSubdomains: Bool) -> Bool {
        guard url.localizedCaseInsensitiveContains(normalizedDomain),
              let host = FastURLHost.extractLowercasedHost(from: url) else {
            return false
        }
        if includeSubdomains {
            return host == normalizedDomain || host.hasSuffix("." + normalizedDomain)
        }
        return host == normalizedDomain
    }
}

actor HistoryBatchDeleter {
    private let modelContainer: ModelContainer
    private let scanChunkSize: Int

    init(modelContainer: ModelContainer, scanChunkSize: Int = 1_000) {
        self.modelContainer = modelContainer
        self.scanChunkSize = max(100, scanChunkSize)
    }

    func countRecords(in range: ClosedRange<Date>) throws -> Int {
        let start = range.lowerBound
        let end = range.upperBound
        let context = ModelContext(modelContainer)
        let descriptor = FetchDescriptor<Item>(
            predicate: #Predicate<Item> { item in
                item.visitedAt >= start && item.visitedAt <= end
            }
        )
        return try context.fetchCount(descriptor)
    }

    func deleteRecords(in range: ClosedRange<Date>, batchSize: Int = 500) async throws -> Int {
        let start = range.lowerBound
        let end = range.upperBound
        let limit = max(50, batchSize)
        var deletedTotal = 0

        while true {
            try Task.checkCancellation()
            let context = ModelContext(modelContainer)
            var descriptor = FetchDescriptor<Item>(
                predicate: #Predicate<Item> { item in
                    item.visitedAt >= start && item.visitedAt <= end
                },
                sortBy: [SortDescriptor(\Item.visitedAt, order: .forward)]
            )
            descriptor.fetchLimit = limit

            let records = try context.fetch(descriptor)
            if records.isEmpty {
                break
            }

            for item in records {
                context.delete(item)
            }
            try context.save()
            deletedTotal += records.count
            await Task.yield()
        }

        return deletedTotal
    }

    func countRecords(
        matchingDomain normalizedDomain: String,
        includeSubdomains: Bool,
        dayRange: (start: Date, end: Date)? = nil
    ) async throws -> Int {
        var count = 0
        try await scanMatchingDomainIDs(
            normalizedDomain: normalizedDomain,
            includeSubdomains: includeSubdomains,
            dayRange: dayRange
        ) { _ in
            count += 1
        }
        return count
    }

    func deleteRecords(
        matchingDomain normalizedDomain: String,
        includeSubdomains: Bool,
        dayRange: (start: Date, end: Date)? = nil,
        batchSize: Int = 500
    ) async throws -> Int {
        var idsToDelete: [PersistentIdentifier] = []
        try await scanMatchingDomainIDs(
            normalizedDomain: normalizedDomain,
            includeSubdomains: includeSubdomains,
            dayRange: dayRange
        ) { id in
            idsToDelete.append(id)
        }

        guard !idsToDelete.isEmpty else { return 0 }

        var deletedTotal = 0
        let chunkLimit = max(50, batchSize)
        for chunk in idsToDelete.chunked(into: chunkLimit) {
            try Task.checkCancellation()
            let writeContext = ModelContext(modelContainer)
            var changed = false
            for id in chunk {
                if let item = writeContext.model(for: id) as? Item {
                    writeContext.delete(item)
                    deletedTotal += 1
                    changed = true
                }
            }
            if changed {
                try writeContext.save()
            }
            await Task.yield()
        }

        return deletedTotal
    }

    private func scanMatchingDomainIDs(
        normalizedDomain: String,
        includeSubdomains: Bool,
        dayRange: (start: Date, end: Date)?,
        onMatch: (PersistentIdentifier) -> Void
    ) async throws {
        var cursor = HistoryKeysetCursor.start
        var context = ModelContext(modelContainer)
        var batchCount = 0

        while !cursor.isExhausted {
            try Task.checkCancellation()
            let fetchLimit = scanChunkSize + cursor.seenIDsAtLastVisitedAt.count
            var descriptor = Self.domainDescriptor(
                domain: normalizedDomain,
                dayRange: dayRange,
                upperInclusive: cursor.lastVisitedAt
            )
            descriptor.fetchLimit = fetchLimit
            descriptor.propertiesToFetch = [\.visitedAt, \.url]

            let rawBatch = try context.fetch(descriptor)
            let unseen: [Item]
            if cursor.seenIDsAtLastVisitedAt.isEmpty {
                unseen = rawBatch
            } else {
                unseen = rawBatch.filter { !cursor.seenIDsAtLastVisitedAt.contains($0.persistentModelID) }
            }

            if rawBatch.count < fetchLimit {
                cursor.isExhausted = true
            }

            if let newLastDate = unseen.last?.visitedAt {
                if newLastDate == cursor.lastVisitedAt {
                    cursor.seenIDsAtLastVisitedAt.formUnion(unseen.lazy.map(\.persistentModelID))
                } else {
                    cursor.lastVisitedAt = newLastDate
                    cursor.seenIDsAtLastVisitedAt = Set(
                        unseen.lazy.filter { $0.visitedAt == newLastDate }.map(\.persistentModelID)
                    )
                }
            } else {
                cursor.isExhausted = true
            }

            for item in unseen where HistoryDomainTarget.matches(
                url: item.url,
                normalizedDomain: normalizedDomain,
                includeSubdomains: includeSubdomains
            ) {
                onMatch(item.persistentModelID)
            }

            batchCount += 1
            if batchCount.isMultiple(of: 4) {
                context = ModelContext(modelContainer)
            }
            await Task.yield()
        }
    }

    private static func domainDescriptor(
        domain: String,
        dayRange: (start: Date, end: Date)?,
        upperInclusive: Date?
    ) -> FetchDescriptor<Item> {
        let predicate: Predicate<Item>
        switch (dayRange, upperInclusive) {
        case let (.some(range), .some(upper)):
            let start = range.start
            let end = range.end
            let effectiveUpper = min(upper, end)
            predicate = #Predicate<Item> { item in
                item.visitedAt >= start
                    && item.visitedAt <= effectiveUpper
                    && item.url.localizedStandardContains(domain)
            }
        case let (.some(range), .none):
            let start = range.start
            let end = range.end
            predicate = #Predicate<Item> { item in
                item.visitedAt >= start
                    && item.visitedAt < end
                    && item.url.localizedStandardContains(domain)
            }
        case let (.none, .some(upper)):
            predicate = #Predicate<Item> { item in
                item.visitedAt <= upper
                    && item.url.localizedStandardContains(domain)
            }
        case (.none, .none):
            predicate = #Predicate<Item> { item in
                item.url.localizedStandardContains(domain)
            }
        }
        return FetchDescriptor<Item>(
            predicate: predicate,
            sortBy: [SortDescriptor(\Item.visitedAt, order: .reverse)]
        )
    }
}
