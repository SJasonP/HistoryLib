import Foundation
import SwiftData
import UniformTypeIdentifiers

nonisolated extension HistoryExporter {
    func prepareSafariExport(
        modelContainer: ModelContainer,
        totalRecords: Int,
        split: HistoryExportSplit,
        tempRoot: URL,
        progress: HistoryExportProgressHandler?
    ) async throws -> PreparedExportFile {
        let fileManager = FileManager.default
        let exportTime = Date()
        let baseFilename = "safari-export-\(split.token)"
        var processedRecords = 0

        let payloadDirectoryURL = tempRoot.appendingPathComponent("payload", isDirectory: true)
        try fileManager.createDirectory(at: payloadDirectoryURL, withIntermediateDirectories: true)

        var currentRelativePath: String?
        var currentWriter: JSONHistoryFileWriter?
        var progressThrottle = ExportProgressThrottle()

        try await enumerateAllItems(modelContainer: modelContainer) { item in
            let relativePath = safariGroupedRelativePath(for: item.visitedAt, split: split)
            if currentRelativePath != relativePath {
                try currentWriter?.finish()
                currentRelativePath = relativePath

                let outputURL = payloadDirectoryURL.appendingPathComponent(relativePath)
                let parent = outputURL.deletingLastPathComponent()
                try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
                currentWriter = try JSONHistoryFileWriter(fileURL: outputURL, format: .safari, exportTime: exportTime)
            }

            try currentWriter?.appendSafari(item: item)
        } onItemProcessed: {
            processedRecords += 1
            if progressThrottle.shouldReport(processed: processedRecords, total: totalRecords) {
                reportExportProgress(
                    phase: .exporting,
                    processed: processedRecords,
                    total: totalRecords,
                    start: 0.05,
                    end: 0.86,
                    progress: progress
                )
            }
        }

        if currentWriter == nil {
            let outputURL = payloadDirectoryURL.appendingPathComponent("empty.json")
            currentWriter = try JSONHistoryFileWriter(fileURL: outputURL, format: .safari, exportTime: exportTime)
        }

        try currentWriter?.finish()

        progress?(.init(phase: .packaging, fraction: 0.92, message: String(localized: "Compressing archive...")))
        try Task.checkCancellation()
        let zipURL = tempRoot.appendingPathComponent("\(baseFilename).zip")
        try zipDirectory(at: payloadDirectoryURL, to: zipURL)
        progress?(.init(phase: .packaging, fraction: 1.0, message: String(localized: "Export complete.")))

        return PreparedExportFile(
            fileURL: zipURL,
            contentType: .zip,
            defaultFilename: baseFilename,
            cleanupDirectoryURL: tempRoot
        )
    }
}
