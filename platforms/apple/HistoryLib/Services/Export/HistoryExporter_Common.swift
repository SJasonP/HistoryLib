import Foundation
import SwiftData

nonisolated extension HistoryExporter {
    struct ExportProgressThrottle {
        private let stepSize: Int
        private let minInterval: Duration
        private var lastReportedCount = 0
        private var lastReportedInstant: ContinuousClock.Instant

        init(stepSize: Int = 250, minInterval: Duration = .milliseconds(80)) {
            self.stepSize = max(1, stepSize)
            self.minInterval = minInterval
            self.lastReportedInstant = ContinuousClock.now - .seconds(1)
        }

        mutating func shouldReport(processed: Int, total: Int) -> Bool {
            let now = ContinuousClock.now
            if processed <= 1
                || (total > 0 && processed >= total)
                || (processed - lastReportedCount >= stepSize)
                || (now - lastReportedInstant >= minInterval) {
                lastReportedCount = processed
                lastReportedInstant = now
                return true
            }
            return false
        }
    }

    func enumerateAllItems(
        modelContainer: ModelContainer,
        handler: (Item) throws -> Void,
        onItemProcessed: (() -> Void)? = nil
    ) async throws {
        var cursor = HistoryKeysetCursor.start
        var batchCount = 0
        var context = ModelContext(modelContainer)

        while !cursor.isExhausted {
            try Task.checkCancellation()
            let batch = try HistoryKeysetScanner.fetchNextBatch(
                in: context,
                cursor: &cursor,
                ascending: true,
                chunkSize: fetchChunkSize
            )
            if batch.isEmpty {
                break
            }

            for (index, item) in batch.enumerated() {
                try handler(item)
                onItemProcessed?()
                if index.isMultiple(of: 200) {
                    try Task.checkCancellation()
                    await Task.yield()
                }
            }

            batchCount += 1
            if batchCount.isMultiple(of: 4) {
                context = ModelContext(modelContainer)
            }
        }
    }

    func countAllItems(modelContext: ModelContext) throws -> Int {
        let descriptor = FetchDescriptor<Item>()
        return try modelContext.fetchCount(descriptor)
    }

    func reportExportProgress(
        phase: HistoryExportProgress.Phase,
        processed: Int,
        total: Int,
        start: Double,
        end: Double,
        progress: HistoryExportProgressHandler?
    ) {
        guard total > 0 else {
            progress?(.init(phase: phase, fraction: end, message: String(localized: "Exporting records...")))
            return
        }

        let ratio = min(max(Double(processed) / Double(total), 0), 1)
        let fraction = start + (end - start) * ratio
        progress?(.init(phase: phase, fraction: fraction, message: String(localized: "Exporting records (\(processed)/\(total))...")))
    }

    func safariGroupedRelativePath(for date: Date, split: HistoryExportSplit) -> String {
        switch split {
        case .single:
            return "all.json"
        case .year:
            return "\(yearString(from: date)).json"
        case .month:
            return "\(yearString(from: date))/\(monthString(from: date)).json"
        case .day:
            return "\(yearString(from: date))/\(monthString(from: date))/\(dayString(from: date)).json"
        }
    }

    func yearString(from date: Date) -> String {
        let year = calendar.component(.year, from: date)
        return String(format: "%04d", year)
    }

    func monthString(from date: Date) -> String {
        let components = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", components.year ?? 0, components.month ?? 0)
    }

    func dayString(from date: Date) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(
            format: "%04d-%02d-%02d",
            components.year ?? 0,
            components.month ?? 0,
            components.day ?? 0
        )
    }

    func zipDirectory(at directoryURL: URL, to zipURL: URL) throws {
        try MinimalZipArchive.createZip(fromDirectory: directoryURL, to: zipURL)
    }

    func writeJSON<T: Encodable>(_ value: T, to fileURL: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(value)
        try data.write(to: fileURL, options: .atomic)
    }
}
