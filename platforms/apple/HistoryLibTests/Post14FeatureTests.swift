import Foundation
import os
import SwiftData
import Testing
@testable import History_Lib

@MainActor
@Suite("Post-1.4 Features")
struct Post14FeatureTests {
    @Test("Internet Archive URL builder wraps valid HTTP/HTTPS URLs and rejects unsafe schemes")
    func internetArchiveURLs() {
        #expect(
            InternetArchiveURLBuilder.waybackURL(for: "https://example.com/path?a=1&b=2#top")?.absoluteString
                == "https://web.archive.org/web/*/https://example.com/path?a=1&b=2#top"
        )
        #expect(
            InternetArchiveURLBuilder.waybackURL(for: "  http://sub.example.com:8080/page  ")?.absoluteString
                == "https://web.archive.org/web/*/http://sub.example.com:8080/page"
        )
        #expect(InternetArchiveURLBuilder.waybackURL(for: "javascript:alert(1)") == nil)
        #expect(InternetArchiveURLBuilder.waybackURL(for: "file:///etc/passwd") == nil)
        #expect(InternetArchiveURLBuilder.waybackURL(for: "") == nil)
        #expect(InternetArchiveURLBuilder.waybackURL(for: "not a url") == nil)
    }

    @Test("CSV export writes RFC 4180 UTF-8 header, escapes special characters, and throttles progress")
    func csvExportRoundTrip() async throws {
        let fixture = try TestFixture()
        defer { fixture.cleanup() }

        let base = Date(timeIntervalSince1970: 1_720_000_000)
        let special = Item(
            uniqueKey: "csv-special",
            url: "https://example.com/search?q=a,b",
            title: "Line 1, \"Quoted\"\nLine 2 中文",
            visitedAt: base,
            visitCount: 4,
            sourceBrowser: "Safari",
            sourceFileName: "History,1.json",
            rawTimeUsec: 1_720_000_000_123_456,
            sourceURL: "https://origin.example/from",
            sourceTimeUsec: 1_719_999_999_000_000,
            destinationURL: "https://dest.example/to",
            destinationTimeUsec: 1_720_000_001_000_000,
            latestVisitWasHTTPGet: true,
            importedAt: base.addingTimeInterval(60),
            rawImportedAtUsec: 1_720_000_060_000_000
        )
        fixture.context.insert(special)
        for i in 1...305 {
            fixture.context.insert(Item(
                uniqueKey: "csv-\(i)",
                url: "https://bulk.example/\(i)",
                title: "Item \(i)",
                visitedAt: base.addingTimeInterval(Double(i)),
                visitCount: 1,
                sourceBrowser: "Chrome",
                sourceFileName: "takeout.json",
                rawTimeUsec: Int64((base.timeIntervalSince1970 + Double(i)) * 1_000_000),
                importedAt: base.addingTimeInterval(100)
            ))
        }
        try fixture.context.save()

        let progressState = OSAllocatedUnfairLock(initialState: (count: 0, lastFraction: 0.0))
        let prepared = try await HistoryExporter().prepareExportFile(
            modelContainer: fixture.container,
            format: .csv,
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

        #expect(prepared.fileURL.pathExtension.lowercased() == "csv")
        let finalState = progressState.withLock { $0 }
        #expect(finalState.count < 40)
        #expect(finalState.lastFraction == 1.0)

        let text = try String(contentsOf: prepared.fileURL, encoding: .utf8)
        let rows = parseRFC4180CSV(text)
        try #require(rows.count == 307) // header + 306 records
        #expect(rows[0] == HistoryExporter.csvHeaderColumns)
        let first = rows[1]
        #expect(first[0] == "https://example.com/search?q=a,b")
        #expect(first[1] == "Line 1, \"Quoted\"\nLine 2 中文")
        #expect(first[3] == "1720000000123456")
        #expect(first[4] == "4")
        #expect(first[5] == "Safari")
        #expect(first[6] == "History,1.json")
        #expect(first[8] == "https://origin.example/from")
        #expect(first[9] == "1719999999000000")
        #expect(first[10] == "https://dest.example/to")
        #expect(first[11] == "1720000001000000")
        #expect(first[12] == "true")
        #expect(first[14] == "1720000060000000")
    }

    @Test("Domain normalization and exact/subdomain/site-day deletions enforce strict boundaries")
    func domainAndSiteDayDeletion() async throws {
        #expect(HistoryDomainTarget.normalize("  Example.COM ") == "example.com")
        #expect(HistoryDomainTarget.normalize("https://example.com") == nil)
        #expect(HistoryDomainTarget.normalize("example.com/path") == nil)
        #expect(HistoryDomainTarget.normalize("example.com:8080") == nil)
        #expect(HistoryDomainTarget.normalize("user@example.com") == nil)
        #expect(HistoryDomainTarget.normalize("example..com") == nil)

        var calendar = Calendar(identifier: .gregorian)
        let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        calendar.timeZone = zone
        // DST spring-forward day (23 hours)
        let dayStart = calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 0))!
        let nextDayStart = calendar.date(byAdding: .day, value: 1, to: dayStart)!
        #expect(nextDayStart.timeIntervalSince(dayStart) == 23 * 3_600)

        let fixture = try TestFixture()
        defer { fixture.cleanup() }
        let entries: [(String, Date, String)] = [
            ("https://example.com/a", dayStart.addingTimeInterval(3_600), "exact-day"),
            ("https://example.com/b", nextDayStart.addingTimeInterval(-1), "exact-day-end"),
            ("https://example.com/next", nextDayStart, "exact-next-day"),
            ("https://example.com/prev", dayStart.addingTimeInterval(-1), "exact-prev-day"),
            ("https://sub.example.com/s", dayStart.addingTimeInterval(3_600), "sub-day"),
            ("https://notexample.com/n", dayStart.addingTimeInterval(3_600), "lookalike"),
            ("https://other.test/example.com", dayStart.addingTimeInterval(3_600), "path-match"),
        ]
        for (url, date, key) in entries {
            try fixture.insertItem(url: url, title: key, visitedAt: date, browser: "Safari", uniqueKey: key)
        }

        let deleter = HistoryBatchDeleter(modelContainer: fixture.container)
        #expect(try await deleter.countRecords(matchingDomain: "example.com", includeSubdomains: false, dayRange: (dayStart, nextDayStart)) == 2)
        let deletedDay = try await deleter.deleteRecords(matchingDomain: "example.com", includeSubdomains: false, dayRange: (dayStart, nextDayStart))
        #expect(deletedDay == 2)
        #expect(try fixture.recordCount() == 5)

        // Exact domain remaining (next day + prev day)
        #expect(try await deleter.countRecords(matchingDomain: "example.com", includeSubdomains: false) == 2)
        // With subdomains (+ sub.example.com)
        #expect(try await deleter.countRecords(matchingDomain: "example.com", includeSubdomains: true) == 3)
        let deletedSubs = try await deleter.deleteRecords(matchingDomain: "example.com", includeSubdomains: true)
        #expect(deletedSubs == 3)

        let remainingKeys = Set(try ModelContext(fixture.container).fetch(FetchDescriptor<Item>()).map(\.uniqueKey))
        #expect(remainingKeys == ["lookalike", "path-match"])
    }

    @Test("Background search and multi-batch range delete operate accurately")
    func backgroundSearchAndRangeDelete() async throws {
        let fixture = try TestFixture()
        defer { fixture.cleanup() }

        let base = Date(timeIntervalSince1970: 1_730_000_000)
        for i in 0..<620 {
            fixture.context.insert(Item(
                uniqueKey: "bg-\(i)",
                url: i.isMultiple(of: 10) ? "https://match.example/\(i)" : "https://other.example/\(i)",
                title: i.isMultiple(of: 10) ? "Target \(i)" : "Noise \(i)",
                visitedAt: base.addingTimeInterval(Double(i)),
                visitCount: 1,
                sourceBrowser: "Safari",
                sourceFileName: "fixture.json",
                rawTimeUsec: Int64((base.timeIntervalSince1970 + Double(i)) * 1_000_000),
                importedAt: base
            ))
        }
        try fixture.context.save()

        let filter = HistorySearchFilter(keywords: ["target"], domain: "match.example", browser: "Safari")
        var cursor = HistoryKeysetCursor.start
        var matchedKeys: [String] = []
        var hasMore = true
        while hasMore {
            let page = try await HistorySearchEngine.pageInBackground(
                container: fixture.container,
                resolvingIn: fixture.context,
                filter: filter,
                cursor: cursor,
                scanLimit: 100,
                targetMatches: 20
            )
            cursor = page.nextCursor
            hasMore = page.hasMore
            matchedKeys.append(contentsOf: page.records.map(\.uniqueKey))
        }
        #expect(matchedKeys.count == 62)
        #expect(Set(matchedKeys).count == 62)

        let deleter = HistoryBatchDeleter(modelContainer: fixture.container)
        let range = base...(base.addingTimeInterval(619))
        #expect(try await deleter.countRecords(in: range) == 620)
        #expect(try await deleter.deleteRecords(in: range, batchSize: 200) == 620)
        #expect(try ModelContext(fixture.container).fetchCount(FetchDescriptor<Item>()) == 0)
    }

    private func parseRFC4180CSV(_ text: String) -> [[String]] {
        let scalars = Array(text.unicodeScalars)
        var rows: [[String]] = []
        var row: [String] = []
        var field = String.UnicodeScalarView()
        var inQuotes = false
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            if inQuotes {
                if scalar == "\"" {
                    if index + 1 < scalars.count && scalars[index + 1] == "\"" {
                        field.append("\"")
                        index += 2
                        continue
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(scalar)
                }
            } else {
                if scalar == "\"" {
                    inQuotes = true
                } else if scalar == "," {
                    row.append(String(field))
                    field = String.UnicodeScalarView()
                } else if scalar == "\r" {
                    if index + 1 < scalars.count && scalars[index + 1] == "\n" {
                        index += 1
                    }
                    row.append(String(field))
                    field = String.UnicodeScalarView()
                    rows.append(row)
                    row = []
                } else if scalar == "\n" {
                    row.append(String(field))
                    field = String.UnicodeScalarView()
                    rows.append(row)
                    row = []
                } else {
                    field.append(scalar)
                }
            }
            index += 1
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(String(field))
            rows.append(row)
        }
        return rows
    }
}
