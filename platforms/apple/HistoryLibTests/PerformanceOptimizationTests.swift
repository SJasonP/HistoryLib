import Foundation
import os
import SwiftData
import Testing
@testable import History_Lib

@MainActor
@Suite("Performance Optimizations")
struct PerformanceOptimizationTests {
    @Test("Keyset scanner handles tied timestamps across chunk boundaries in both orders")
    func keysetScannerHandlesTimestampTies() throws {
        let fixture = try TestFixture()
        defer { fixture.cleanup() }

        let tiedDate = Date(timeIntervalSince1970: 1_710_000_500)
        var expectedKeys: Set<String> = []
        for index in 0..<25 {
            let visitedAt: Date
            if (7..<17).contains(index) {
                visitedAt = tiedDate
            } else {
                visitedAt = Date(timeIntervalSince1970: 1_710_000_000 + Double(index * 100))
            }
            let key = String(format: "keyset-%02d", index)
            expectedKeys.insert(key)
            try fixture.insertItem(
                url: "https://example.com/\(index)",
                title: "Record \(index)",
                visitedAt: visitedAt,
                browser: "Safari",
                uniqueKey: key
            )
        }

        for ascending in [true, false] {
            var cursor = HistoryKeysetCursor.start
            var collected: [Item] = []
            while !cursor.isExhausted {
                let batch = try HistoryKeysetScanner.fetchNextBatch(
                    in: fixture.context,
                    cursor: &cursor,
                    ascending: ascending,
                    chunkSize: 4
                )
                collected.append(contentsOf: batch)
            }

            #expect(collected.count == 25)
            #expect(Set(collected.map(\.uniqueKey)) == expectedKeys)
            for pair in zip(collected, collected.dropFirst()) {
                if ascending {
                    #expect(pair.0.visitedAt <= pair.1.visitedAt)
                } else {
                    #expect(pair.0.visitedAt >= pair.1.visitedAt)
                }
            }
        }
    }

    @Test("Search keyset cursor pagination with predicate pushdown matches ground truth")
    func searchKeysetCursorAndPushdown() async throws {
        let fixture = try TestFixture()
        defer { fixture.cleanup() }

        let tiedDate = Date(timeIntervalSince1970: 1_720_000_100)
        let rows: [(String, String, String, Date, String)] = [
            ("https://docs.github.com/swift-guide", "Swift 指南", "Safari", tiedDate, "s-01"),
            ("https://github.com/apple/swift", "SWIFT Language Guide", "Safari", tiedDate, "s-02"),
            ("https://github.com/org/repo", "Swift 教程 guide", "Safari", tiedDate, "s-03"),
            ("https://notgithub.com/swift-guide", "Swift guide lookalike", "Safari", tiedDate, "s-04"),
            ("https://example.com/github.com/swift-guide", "Swift guide path", "Safari", tiedDate, "s-05"),
            ("https://api.github.com/swift", "Guide Reference", "Chrome", tiedDate, "s-06"),
            ("https://sub.github.com/docs", "SWIFT GUIDE", "Safari", tiedDate.addingTimeInterval(-10), "s-07"),
            ("https://github.com/other", "Unrelated", "Safari", tiedDate.addingTimeInterval(-20), "s-08"),
            ("https://github.com/early", "Swift guide", "Safari", tiedDate.addingTimeInterval(-1_000), "s-09"),
            ("https://github.com/late", "Swift guide", "Safari", tiedDate.addingTimeInterval(1_000), "s-10"),
            ("https://docs.github.com/more", "swift guide 进阶", "Safari", tiedDate.addingTimeInterval(-30), "s-11"),
            ("https://github.com/final", "Swift Guide 中文", "Safari", tiedDate.addingTimeInterval(-40), "s-12")
        ]

        for (url, title, browser, date, key) in rows {
            try fixture.insertItem(url: url, title: title, visitedAt: date, browser: browser, uniqueKey: key)
        }

        let filter = HistorySearchFilter(
            keywords: ["swift", "guide"],
            domain: "github.com",
            browser: "Safari",
            startDate: tiedDate.addingTimeInterval(-100),
            endDate: tiedDate.addingTimeInterval(100)
        )
        let validated = try filter.validated()
        let expected = rows
            .filter { validated.matches(url: $0.0, title: $0.1, browser: $0.2, visitedAt: $0.3) }
            .map(\.4)

        var cursor = HistoryKeysetCursor.start
        var actualKeys: [String] = []
        var more = true
        while more {
            let page = try await HistorySearchEngine.page(
                in: fixture.context,
                filter: filter,
                cursor: cursor,
                scanLimit: 3,
                targetMatches: 1
            )
            cursor = page.nextCursor
            more = page.hasMore
            actualKeys.append(contentsOf: page.records.map(\.uniqueKey))
        }

        #expect(actualKeys.count == expected.count)
        #expect(Set(actualKeys) == Set(expected))
        #expect(Set(actualKeys).count == actualKeys.count)
    }

    @Test("Duplicate cleaner handles multi-batch keyset scan across boundary ties")
    func duplicateCleanerMultiBatchKeyset() async throws {
        let fixture = try TestFixture()
        defer { fixture.cleanup() }

        let baseTime = Date(timeIntervalSince1970: 1_715_000_000)
        let boundaryTime = baseTime.addingTimeInterval(1_000)

        for i in 0..<205 {
            let visitedAt = i >= 198 ? boundaryTime : baseTime.addingTimeInterval(Double(i * 2))
            try fixture.insertItem(
                url: "https://site\(i).example/page",
                title: "Page \(i)",
                visitedAt: visitedAt,
                browser: "Safari",
                uniqueKey: "uniq-\(i)",
                visitCount: 1
            )
        }
        // Duplicate at the batch boundary (same URL, same timestamp, same browser)
        try fixture.insertItem(
            url: "https://site199.example/page",
            title: "Page 199 Dup",
            visitedAt: boundaryTime,
            browser: "Safari",
            uniqueKey: "uniq-199-dup",
            visitCount: 3
        )
        // Near duplicate 1 second after boundary
        try fixture.insertItem(
            url: "https://site200.example/page",
            title: "Page 200 Near",
            visitedAt: boundaryTime.addingTimeInterval(1),
            browser: "Safari",
            uniqueKey: "uniq-200-near",
            visitCount: 2
        )

        let cleaner = HistoryDuplicateCleaner(fetchBatchSize: 200, deleteBatchSize: 50, pruneInterval: 500)
        let report = try await cleaner.deduplicate(
            modelContainer: fixture.container,
            dedupOptions: ImportDedupOptions(enableNearDuplicateTolerance: true, nearDuplicateToleranceSeconds: 1)
        )

        #expect(report.scannedCount == 207)
        #expect(report.removedCount == 2)
        #expect(try fixture.recordCount() == 205)

        let allItems = try fixture.context.fetch(FetchDescriptor<Item>())
        let site199 = try #require(allItems.first(where: { $0.url == "https://site199.example/page" }))
        let site200 = try #require(allItems.first(where: { $0.url == "https://site200.example/page" }))
        #expect(site199.visitCount == 4)
        #expect(site200.visitCount == 3)
    }

    @Test("Buffered exports throttle progress callbacks and round-trip cleanly")
    func bufferedExportAndProgressThrottling() async throws {
        let source = try TestFixture()
        defer { source.cleanup() }

        let base = Date(timeIntervalSince1970: 1_712_000_000)
        for i in 0..<600 {
            try source.insertItem(
                url: "https://export\(i % 20).example/path/\(i)",
                title: "Entry \(i)",
                visitedAt: base.addingTimeInterval(Double(i)),
                browser: i.isMultiple(of: 2) ? "Safari" : "Chrome",
                uniqueKey: "exp-\(i)"
            )
        }

        for format in [HistoryExportFormat.safari, .googleTakeout, .historyLib] {
            let progressState = OSAllocatedUnfairLock(initialState: (count: 0, lastFraction: 0.0))
            let prepared = try await HistoryExporter().prepareExportFile(
                modelContext: source.context,
                format: format,
                split: .single,
                password: nil,
                progress: { progress in
                    progressState.withLock { state in
                        state.count += 1
                        state.lastFraction = progress.fraction
                    }
                }
            )
            defer { try? FileManager.default.removeItem(at: prepared.cleanupDirectoryURL) }

            let finalState = progressState.withLock { $0 }
            #expect(finalState.count < 50)
            #expect(finalState.lastFraction == 1.0)

            if format == .historyLib || format == .safari {
                let target = try TestFixture()
                defer { target.cleanup() }
                let report = try await HistoryImporter().importFrom(
                    url: prepared.fileURL,
                    modelContext: target.context
                )
                #expect(report.importedRecordCount == 600)
                #expect(try target.recordCount() == 600)
            } else {
                let data = try Data(contentsOf: prepared.fileURL)
                let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                let history = parsed?["Browser History"] as? [[String: Any]]
                #expect(history?.count == 600)
            }
        }
    }

    @Test("FastURLHost matches URL host extraction and FaviconImageCache stores thumbnails")
    func fastURLHostAndFaviconCache() {
        let samples = [
            "https://Example.COM/path?a=1#frag",
            "http://sub.domain.test:8080/hello",
            "https://user:pass@example.com/secret",
            "https://[::1]:8443/local",
            "https://example.com",
            "https://example.com?query=1",
            "https://example.com#hash",
            "not a url",
            "ftp://Files.Example.Org/pub"
        ]

        for raw in samples {
            let expected = URL(string: raw)?.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let normalizedExpected = (expected?.isEmpty == false) ? expected : nil
            #expect(FastURLHost.extractLowercasedHost(from: raw) == normalizedExpected)
        }

        // Minimal 1x1 PNG
        let pngBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
        let pngData = Data(base64Encoded: pngBase64)!
        let cgImage = FaviconImageCache.decodeThumbnailCGImage(from: pngData)
        #expect(cgImage != nil)

        let image = FaviconImageCache.makePlatformImage(cgImage: cgImage, fallbackData: nil)
        #expect(image != nil)

        FaviconImageCache.shared.clear()
        FaviconImageCache.shared.setImage(image!, forHost: "cache.example")
        #expect(FaviconImageCache.shared.image(forHost: "cache.example") != nil)
        FaviconImageCache.shared.clear()
        #expect(FaviconImageCache.shared.image(forHost: "cache.example") == nil)
    }

    @Test("SummarySnapshotGenerator computes summary metrics and dayCounts in one pass")
    func summaryGeneratorCombinedOutput() async throws {
        let fixture = try TestFixture()
        defer { fixture.cleanup() }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let day1 = calendar.date(from: DateComponents(year: 2026, month: 3, day: 1, hour: 10))!
        let day2 = calendar.date(from: DateComponents(year: 2026, month: 3, day: 2, hour: 12))!
        let day3 = calendar.date(from: DateComponents(year: 2026, month: 4, day: 5, hour: 9))!

        try fixture.insertItem(url: "https://Alpha.example/1", title: "A1", visitedAt: day1, browser: "Safari", uniqueKey: "sum-1", visitCount: 2)
        try fixture.insertItem(url: "https://alpha.example/2", title: "A2", visitedAt: day1.addingTimeInterval(60), browser: "Safari", uniqueKey: "sum-2", visitCount: 3)
        try fixture.insertItem(url: "https://beta.example/1", title: "B1", visitedAt: day2, browser: "Chrome", uniqueKey: "sum-3", visitCount: 4)
        try fixture.insertItem(url: "https://alpha.example/3", title: "A3", visitedAt: day3, browser: "Safari", uniqueKey: "sum-4", visitCount: 1)

        let generator = SummarySnapshotGenerator(
            modelContainer: fixture.container,
            calendar: calendar,
            fetchChunkSize: 200
        )
        let computed = try await generator.build()

        #expect(computed.totalRecords == 4)
        #expect(computed.totalVisits == 10)
        #expect(computed.activeDays == 3)
        #expect(computed.uniqueDomains == 2)
        #expect(computed.topSites.first?.host == "alpha.example")
        #expect(computed.topSites.first?.visits == 6)
        #expect(computed.browserBreakdown.first?.browser == "Safari")
        #expect(computed.browserBreakdown.first?.visits == 6)
        #expect(computed.monthlyTrend.map(\.month) == ["2026-03", "2026-04"])
        #expect(computed.monthlyTrend.map(\.visits) == [9, 1])

        let start1 = calendar.startOfDay(for: day1)
        let start2 = calendar.startOfDay(for: day2)
        let start3 = calendar.startOfDay(for: day3)
        #expect(computed.dayCounts == [start1: 2, start2: 1, start3: 1])
    }
}
