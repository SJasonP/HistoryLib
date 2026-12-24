import Foundation
import SwiftData

@MainActor
enum HistorySearchEngine {
    struct Page {
        let records: [Item]
        let nextCursor: HistoryKeysetCursor
        let nextOffset: Int
        let hasMore: Bool
    }

    nonisolated struct SearchIDPage: Sendable {
        let matchedIDs: [PersistentIdentifier]
        let nextCursor: HistoryKeysetCursor
        let hasMore: Bool
    }

    static func pageInBackground(
        container: ModelContainer,
        resolvingIn context: ModelContext,
        filter: HistorySearchFilter,
        cursor: HistoryKeysetCursor,
        scanLimit: Int = 1_000,
        targetMatches: Int = 300
    ) async throws -> Page {
        let worker = BackgroundHistorySearchWorker()
        let idPage = try await worker.pageIDs(
            modelContainer: container,
            filter: filter,
            cursor: cursor,
            scanLimit: scanLimit,
            targetMatches: targetMatches
        )
        try Task.checkCancellation()
        let records = idPage.matchedIDs.compactMap { context.model(for: $0) as? Item }
        return Page(records: records, nextCursor: idPage.nextCursor, nextOffset: 0, hasMore: idPage.hasMore)
    }

    static func page(
        in context: ModelContext,
        filter: HistorySearchFilter,
        cursor: HistoryKeysetCursor,
        scanLimit: Int = 1_000,
        targetMatches: Int = 300
    ) async throws -> Page {
        let filter = try filter.validated()
        guard scanLimit > 0, targetMatches > 0 else { throw HistorySearchError.invalidCriteria }
        if cursor.isExhausted {
            return Page(records: [], nextCursor: cursor, nextOffset: 0, hasMore: false)
        }

        var nextCursor = cursor
        var records: [Item] = []

        while !nextCursor.isExhausted {
            try Task.checkCancellation()
            let fetchLimit = scanLimit + nextCursor.seenIDsAtLastVisitedAt.count
            var descriptor = Self.descriptor(for: filter, upperInclusive: nextCursor.lastVisitedAt)
            descriptor.fetchLimit = fetchLimit

            let rawBatch = try context.fetch(descriptor)
            let unseen: [Item]
            if nextCursor.seenIDsAtLastVisitedAt.isEmpty {
                unseen = rawBatch
            } else {
                unseen = rawBatch.filter { !nextCursor.seenIDsAtLastVisitedAt.contains($0.persistentModelID) }
            }

            if rawBatch.count < fetchLimit {
                nextCursor.isExhausted = true
            }

            if let newLastDate = unseen.last?.visitedAt {
                if newLastDate == nextCursor.lastVisitedAt {
                    nextCursor.seenIDsAtLastVisitedAt.formUnion(unseen.lazy.map(\.persistentModelID))
                } else {
                    nextCursor.lastVisitedAt = newLastDate
                    nextCursor.seenIDsAtLastVisitedAt = Set(
                        unseen.lazy.filter { $0.visitedAt == newLastDate }.map(\.persistentModelID)
                    )
                }
            } else {
                nextCursor.isExhausted = true
            }

            for item in unseen where filter.matches(
                url: item.url,
                title: item.title,
                browser: item.sourceBrowser,
                visitedAt: item.visitedAt
            ) {
                records.append(item)
            }

            // Keep the entire chunk: dropping its last matches would lose them
            // when the next page resumes from the new cursor.
            if nextCursor.isExhausted || records.count >= targetMatches {
                return Page(records: records, nextCursor: nextCursor, nextOffset: 0, hasMore: !nextCursor.isExhausted)
            }
            await Task.yield()
        }

        return Page(records: records, nextCursor: nextCursor, nextOffset: 0, hasMore: false)
    }

    static func page(
        in context: ModelContext, filter: HistorySearchFilter, offset: Int,
        scanLimit: Int = 1_000, targetMatches: Int = 300
    ) async throws -> Page {
        let filter = try filter.validated()
        guard scanLimit > 0, targetMatches > 0, offset >= 0 else { throw HistorySearchError.invalidCriteria }
        var cursor = offset
        var records: [Item] = []
        while true {
            try Task.checkCancellation()
            var descriptor = Self.descriptor(for: filter, upperInclusive: nil)
            descriptor.fetchLimit = scanLimit
            descriptor.fetchOffset = cursor
            let scanned = try context.fetch(descriptor)
            cursor += scanned.count
            records.append(contentsOf: scanned.filter {
                filter.matches(url: $0.url, title: $0.title, browser: $0.sourceBrowser, visitedAt: $0.visitedAt)
            })
            if scanned.count < scanLimit {
                var exhausted = HistoryKeysetCursor.start
                exhausted.isExhausted = true
                return Page(records: records, nextCursor: exhausted, nextOffset: cursor, hasMore: false)
            }
            if records.count >= targetMatches {
                return Page(records: records, nextCursor: .start, nextOffset: cursor, hasMore: true)
            }
            await Task.yield()
        }
    }

    nonisolated static func descriptor(for filter: HistorySearchFilter, upperInclusive: Date?) -> FetchDescriptor<Item> {
        let browser = filter.browser
        let hasBrowser = !browser.isEmpty
        let domain = filter.domain
        let hasDomain = !domain.isEmpty
        let keyword1 = filter.keywords.first ?? ""
        let hasKeyword1 = !keyword1.isEmpty
        let keyword2 = filter.keywords.count > 1 ? filter.keywords[1] : ""
        let hasKeyword2 = !keyword2.isEmpty
        let hasStringFilter = hasBrowser || hasDomain || hasKeyword1 || hasKeyword2

        let predicate: Predicate<Item>?
        switch (filter.startDate, filter.endDate, upperInclusive) {
        case let (.some(start), .some(end), .some(upper)):
            let effectiveUpper = min(upper, end)
            if hasStringFilter {
                predicate = #Predicate<Item> { item in
                    item.visitedAt >= start
                        && item.visitedAt <= effectiveUpper
                        && (!hasBrowser || item.sourceBrowser.localizedStandardContains(browser))
                        && (!hasDomain || item.url.localizedStandardContains(domain))
                        && (!hasKeyword1 || item.url.localizedStandardContains(keyword1) || item.title.localizedStandardContains(keyword1))
                        && (!hasKeyword2 || item.url.localizedStandardContains(keyword2) || item.title.localizedStandardContains(keyword2))
                }
            } else {
                predicate = #Predicate<Item> { $0.visitedAt >= start && $0.visitedAt <= effectiveUpper }
            }
        case let (.some(start), .some(end), .none):
            if hasStringFilter {
                predicate = #Predicate<Item> { item in
                    item.visitedAt >= start
                        && item.visitedAt < end
                        && (!hasBrowser || item.sourceBrowser.localizedStandardContains(browser))
                        && (!hasDomain || item.url.localizedStandardContains(domain))
                        && (!hasKeyword1 || item.url.localizedStandardContains(keyword1) || item.title.localizedStandardContains(keyword1))
                        && (!hasKeyword2 || item.url.localizedStandardContains(keyword2) || item.title.localizedStandardContains(keyword2))
                }
            } else {
                predicate = #Predicate<Item> { $0.visitedAt >= start && $0.visitedAt < end }
            }
        case let (.some(start), .none, .some(upper)):
            if hasStringFilter {
                predicate = #Predicate<Item> { item in
                    item.visitedAt >= start
                        && item.visitedAt <= upper
                        && (!hasBrowser || item.sourceBrowser.localizedStandardContains(browser))
                        && (!hasDomain || item.url.localizedStandardContains(domain))
                        && (!hasKeyword1 || item.url.localizedStandardContains(keyword1) || item.title.localizedStandardContains(keyword1))
                        && (!hasKeyword2 || item.url.localizedStandardContains(keyword2) || item.title.localizedStandardContains(keyword2))
                }
            } else {
                predicate = #Predicate<Item> { $0.visitedAt >= start && $0.visitedAt <= upper }
            }
        case let (.some(start), .none, .none):
            if hasStringFilter {
                predicate = #Predicate<Item> { item in
                    item.visitedAt >= start
                        && (!hasBrowser || item.sourceBrowser.localizedStandardContains(browser))
                        && (!hasDomain || item.url.localizedStandardContains(domain))
                        && (!hasKeyword1 || item.url.localizedStandardContains(keyword1) || item.title.localizedStandardContains(keyword1))
                        && (!hasKeyword2 || item.url.localizedStandardContains(keyword2) || item.title.localizedStandardContains(keyword2))
                }
            } else {
                predicate = #Predicate<Item> { $0.visitedAt >= start }
            }
        case let (.none, .some(end), .some(upper)):
            let effectiveUpper = min(upper, end)
            if hasStringFilter {
                predicate = #Predicate<Item> { item in
                    item.visitedAt <= effectiveUpper
                        && (!hasBrowser || item.sourceBrowser.localizedStandardContains(browser))
                        && (!hasDomain || item.url.localizedStandardContains(domain))
                        && (!hasKeyword1 || item.url.localizedStandardContains(keyword1) || item.title.localizedStandardContains(keyword1))
                        && (!hasKeyword2 || item.url.localizedStandardContains(keyword2) || item.title.localizedStandardContains(keyword2))
                }
            } else {
                predicate = #Predicate<Item> { $0.visitedAt <= effectiveUpper }
            }
        case let (.none, .some(end), .none):
            if hasStringFilter {
                predicate = #Predicate<Item> { item in
                    item.visitedAt < end
                        && (!hasBrowser || item.sourceBrowser.localizedStandardContains(browser))
                        && (!hasDomain || item.url.localizedStandardContains(domain))
                        && (!hasKeyword1 || item.url.localizedStandardContains(keyword1) || item.title.localizedStandardContains(keyword1))
                        && (!hasKeyword2 || item.url.localizedStandardContains(keyword2) || item.title.localizedStandardContains(keyword2))
                }
            } else {
                predicate = #Predicate<Item> { $0.visitedAt < end }
            }
        case let (.none, .none, .some(upper)):
            if hasStringFilter {
                predicate = #Predicate<Item> { item in
                    item.visitedAt <= upper
                        && (!hasBrowser || item.sourceBrowser.localizedStandardContains(browser))
                        && (!hasDomain || item.url.localizedStandardContains(domain))
                        && (!hasKeyword1 || item.url.localizedStandardContains(keyword1) || item.title.localizedStandardContains(keyword1))
                        && (!hasKeyword2 || item.url.localizedStandardContains(keyword2) || item.title.localizedStandardContains(keyword2))
                }
            } else {
                predicate = #Predicate<Item> { $0.visitedAt <= upper }
            }
        case (.none, .none, .none):
            if hasStringFilter {
                predicate = #Predicate<Item> { item in
                    (!hasBrowser || item.sourceBrowser.localizedStandardContains(browser))
                        && (!hasDomain || item.url.localizedStandardContains(domain))
                        && (!hasKeyword1 || item.url.localizedStandardContains(keyword1) || item.title.localizedStandardContains(keyword1))
                        && (!hasKeyword2 || item.url.localizedStandardContains(keyword2) || item.title.localizedStandardContains(keyword2))
                }
            } else {
                predicate = nil
            }
        }

        return FetchDescriptor(
            predicate: predicate,
            sortBy: [SortDescriptor(\Item.visitedAt, order: .reverse), SortDescriptor(\Item.uniqueKey)]
        )
    }
}

private actor BackgroundHistorySearchWorker {
    func pageIDs(
        modelContainer: ModelContainer,
        filter: HistorySearchFilter,
        cursor: HistoryKeysetCursor,
        scanLimit: Int,
        targetMatches: Int
    ) async throws -> HistorySearchEngine.SearchIDPage {
        let validated = try filter.validated()
        guard scanLimit > 0, targetMatches > 0 else { throw HistorySearchError.invalidCriteria }
        if cursor.isExhausted {
            return HistorySearchEngine.SearchIDPage(matchedIDs: [], nextCursor: cursor, hasMore: false)
        }

        var nextCursor = cursor
        var matchedIDs: [PersistentIdentifier] = []
        var context = ModelContext(modelContainer)
        var batchCount = 0

        while !nextCursor.isExhausted {
            try Task.checkCancellation()
            let fetchLimit = scanLimit + nextCursor.seenIDsAtLastVisitedAt.count
            var descriptor = HistorySearchEngine.descriptor(for: validated, upperInclusive: nextCursor.lastVisitedAt)
            descriptor.fetchLimit = fetchLimit

            let rawBatch = try context.fetch(descriptor)
            let unseen: [Item]
            if nextCursor.seenIDsAtLastVisitedAt.isEmpty {
                unseen = rawBatch
            } else {
                unseen = rawBatch.filter { !nextCursor.seenIDsAtLastVisitedAt.contains($0.persistentModelID) }
            }

            if rawBatch.count < fetchLimit {
                nextCursor.isExhausted = true
            }

            if let newLastDate = unseen.last?.visitedAt {
                if newLastDate == nextCursor.lastVisitedAt {
                    nextCursor.seenIDsAtLastVisitedAt.formUnion(unseen.lazy.map(\.persistentModelID))
                } else {
                    nextCursor.lastVisitedAt = newLastDate
                    nextCursor.seenIDsAtLastVisitedAt = Set(
                        unseen.lazy.filter { $0.visitedAt == newLastDate }.map(\.persistentModelID)
                    )
                }
            } else {
                nextCursor.isExhausted = true
            }

            for item in unseen where validated.matches(
                url: item.url,
                title: item.title,
                browser: item.sourceBrowser,
                visitedAt: item.visitedAt
            ) {
                matchedIDs.append(item.persistentModelID)
            }

            if nextCursor.isExhausted || matchedIDs.count >= targetMatches {
                return HistorySearchEngine.SearchIDPage(
                    matchedIDs: matchedIDs,
                    nextCursor: nextCursor,
                    hasMore: !nextCursor.isExhausted
                )
            }

            batchCount += 1
            if batchCount.isMultiple(of: 4) {
                context = ModelContext(modelContainer)
            }
            await Task.yield()
        }

        return HistorySearchEngine.SearchIDPage(matchedIDs: matchedIDs, nextCursor: nextCursor, hasMore: false)
    }
}
