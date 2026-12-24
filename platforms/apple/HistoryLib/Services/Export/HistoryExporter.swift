import Foundation
import SwiftData

nonisolated struct HistoryExporter: Sendable {
    let calendar: Calendar
    let fetchChunkSize = 1_000
    let hlChunkTargetRecords = 50_000

    init(calendar: Calendar = .current) {
        self.calendar = calendar
    }

    func prepareExportFile(
        modelContainer: ModelContainer,
        format: HistoryExportFormat,
        split: HistoryExportSplit,
        password: String? = nil,
        progress: HistoryExportProgressHandler? = nil
    ) async throws -> PreparedExportFile {
        let worker = BackgroundHistoryExportWorker(exporter: self)
        return try await worker.prepareExportFile(
            modelContainer: modelContainer,
            format: format,
            split: split,
            password: password,
            progress: progress
        )
    }

    @MainActor
    func prepareExportFile(
        modelContext: ModelContext,
        format: HistoryExportFormat,
        split: HistoryExportSplit,
        password: String? = nil,
        progress: HistoryExportProgressHandler? = nil
    ) async throws -> PreparedExportFile {
        if modelContext.hasChanges {
            try modelContext.save()
        }
        return try await prepareExportFile(
            modelContainer: modelContext.container,
            format: format,
            split: split,
            password: password,
            progress: progress
        )
    }
}

private actor BackgroundHistoryExportWorker {
    let exporter: HistoryExporter

    init(exporter: HistoryExporter) {
        self.exporter = exporter
    }

    func prepareExportFile(
        modelContainer: ModelContainer,
        format: HistoryExportFormat,
        split: HistoryExportSplit,
        password: String?,
        progress: HistoryExportProgressHandler?
    ) async throws -> PreparedExportFile {
        let fileManager = FileManager.default
        let tempRoot = fileManager.temporaryDirectory
            .appendingPathComponent("Export", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        HistoryLibSensitiveFiles.applyAttributes(to: tempRoot)

        let countContext = ModelContext(modelContainer)
        let totalRecords = try exporter.countAllItems(modelContext: countContext)
        progress?(.init(phase: .preparing, fraction: 0.02, message: String(localized: "Preparing export...")))
        try Task.checkCancellation()

        do {
            switch format {
            case .historyLib:
                return try await exporter.prepareHistoryLibExport(
                    modelContainer: modelContainer,
                    totalRecords: totalRecords,
                    tempRoot: tempRoot,
                    password: password,
                    progress: progress
                )
            case .safari:
                return try await exporter.prepareSafariExport(
                    modelContainer: modelContainer,
                    totalRecords: totalRecords,
                    split: split,
                    tempRoot: tempRoot,
                    progress: progress
                )
            case .googleTakeout:
                return try await exporter.prepareGoogleTakeoutExport(
                    modelContainer: modelContainer,
                    totalRecords: totalRecords,
                    tempRoot: tempRoot,
                    progress: progress
                )
            case .csv:
                return try await exporter.prepareCSVExport(
                    modelContainer: modelContainer,
                    totalRecords: totalRecords,
                    tempRoot: tempRoot,
                    progress: progress
                )
            }
        } catch {
            try? fileManager.removeItem(at: tempRoot)
            throw error
        }
    }
}
