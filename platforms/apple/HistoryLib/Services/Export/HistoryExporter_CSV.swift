import Foundation
import SwiftData
import UniformTypeIdentifiers

nonisolated extension HistoryExporter {
    static let csvHeaderColumns: [String] = [
        "url",
        "title",
        "visited_at_iso8601",
        "visited_at_usec",
        "visit_count",
        "source_browser",
        "source_file_name",
        "raw_time_usec",
        "source_url",
        "source_time_usec",
        "destination_url",
        "destination_time_usec",
        "latest_visit_was_http_get",
        "imported_at_iso8601",
        "imported_at_usec"
    ]

    static func escapeCSVField(_ value: String) -> String {
        guard value.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else {
            return value
        }
        var escaped = String()
        escaped.reserveCapacity(value.count + 4)
        escaped.append("\"")
        for character in value {
            if character == "\"" {
                escaped.append("\"\"")
            } else {
                escaped.append(character)
            }
        }
        escaped.append("\"")
        return escaped
    }

    func prepareCSVExport(
        modelContainer: ModelContainer,
        totalRecords: Int,
        tempRoot: URL,
        progress: HistoryExportProgressHandler?
    ) async throws -> PreparedExportFile {
        let fileManager = FileManager.default
        let outputURL = tempRoot.appendingPathComponent("history-export.csv")
        fileManager.createFile(atPath: outputURL.path, contents: nil)
        HistoryLibSensitiveFiles.applyAttributes(to: outputURL)

        let fileHandle = try FileHandle(forWritingTo: outputURL)
        let flushThreshold = 64 * 1024
        var writeBuffer = Data()
        writeBuffer.reserveCapacity(flushThreshold)

        func flushBuffer() throws {
            guard !writeBuffer.isEmpty else { return }
            if #available(iOS 13.4, macOS 10.15.4, *) {
                try fileHandle.write(contentsOf: writeBuffer)
            } else {
                fileHandle.write(writeBuffer)
            }
            writeBuffer.removeAll(keepingCapacity: true)
        }

        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.timeZone = TimeZone(secondsFromGMT: 0)
        isoFormatter.formatOptions = [.withInternetDateTime]

        var processedRecords = 0
        var progressThrottle = ExportProgressThrottle()

        do {
            let headerLine = Self.csvHeaderColumns.joined(separator: ",") + "\r\n"
            writeBuffer.append(contentsOf: headerLine.utf8)

            try await enumerateAllItems(modelContainer: modelContainer) { item in
                let visitedAtUsec = try recordTimeUsec(from: item)
                let importedAtUsec = try item.rawImportedAtUsec ?? HistoryTimestamp.microseconds(from: item.importedAt)
                let fields: [String] = [
                    Self.escapeCSVField(item.url),
                    Self.escapeCSVField(item.title),
                    isoFormatter.string(from: item.visitedAt),
                    String(visitedAtUsec),
                    String(max(item.visitCount, 1)),
                    Self.escapeCSVField(item.sourceBrowser),
                    Self.escapeCSVField(item.sourceFileName),
                    item.rawTimeUsec > 0 ? String(item.rawTimeUsec) : "",
                    Self.escapeCSVField(item.sourceURL ?? ""),
                    item.sourceTimeUsec.map(String.init) ?? "",
                    Self.escapeCSVField(item.destinationURL ?? ""),
                    item.destinationTimeUsec.map(String.init) ?? "",
                    item.latestVisitWasHTTPGet.map { $0 ? "true" : "false" } ?? "",
                    isoFormatter.string(from: item.importedAt),
                    String(importedAtUsec)
                ]
                let line = fields.joined(separator: ",") + "\r\n"
                writeBuffer.append(contentsOf: line.utf8)
                if writeBuffer.count >= flushThreshold {
                    try flushBuffer()
                }
            } onItemProcessed: {
                processedRecords += 1
                if progressThrottle.shouldReport(processed: processedRecords, total: totalRecords) {
                    reportExportProgress(
                        phase: .exporting,
                        processed: processedRecords,
                        total: totalRecords,
                        start: 0.05,
                        end: 0.98,
                        progress: progress
                    )
                }
            }

            try flushBuffer()
            try fileHandle.close()
        } catch {
            try? fileHandle.close()
            try? fileManager.removeItem(at: outputURL)
            throw error
        }

        progress?(.init(phase: .packaging, fraction: 1.0, message: String(localized: "Export complete.")))
        return PreparedExportFile(
            fileURL: outputURL,
            contentType: .commaSeparatedText,
            defaultFilename: "history-export",
            cleanupDirectoryURL: tempRoot
        )
    }
}
