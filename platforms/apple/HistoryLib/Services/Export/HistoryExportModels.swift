import Foundation
import SwiftUI
import UniformTypeIdentifiers

nonisolated enum HistoryExportFormat: String, CaseIterable, Identifiable, Sendable {
    case historyLib
    case safari
    case googleTakeout
    case csv

    var id: String { rawValue }

    var title: String {
        switch self {
        case .historyLib:
            return "HistoryLib"
        case .safari:
            return "Safari"
        case .googleTakeout:
            return "Google Takeout"
        case .csv:
            return "CSV"
        }
    }

    var filePrefix: String {
        switch self {
        case .historyLib:
            return "historylib"
        case .safari:
            return "safari"
        case .googleTakeout:
            return "google-takeout"
        case .csv:
            return "historylib-csv"
        }
    }
}

nonisolated enum HistoryExportSplit: String, CaseIterable, Identifiable, Sendable {
    case single
    case year
    case month
    case day

    var id: String { rawValue }

    var title: String {
        switch self {
        case .single:
            return String(localized: "Single File")
        case .year:
            return String(localized: "One File Per Year")
        case .month:
            return String(localized: "One File Per Month")
        case .day:
            return String(localized: "One File Per Day")
        }
    }

    var token: String {
        switch self {
        case .single:
            return "single"
        case .year:
            return "yearly"
        case .month:
            return "monthly"
        case .day:
            return "daily"
        }
    }
}

nonisolated struct PreparedExportFile: Sendable {
    let fileURL: URL
    let contentType: UTType
    let defaultFilename: String
    let cleanupDirectoryURL: URL
}

nonisolated struct HistoryExportProgress: Sendable {
    enum Phase: Sendable {
        case preparing
        case exporting
        case packaging
    }

    let phase: Phase
    let fraction: Double
    let message: String
}

typealias HistoryExportProgressHandler = @Sendable (HistoryExportProgress) -> Void

struct ExportFileDocument: FileDocument {
    static var readableContentTypes: [UTType] = [.json, .zip, .commaSeparatedText, .data]

    let sourceFileURL: URL

    init(sourceFileURL: URL) {
        self.sourceFileURL = sourceFileURL
    }

    init(configuration: ReadConfiguration) throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("ImportedExportDocument", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        let targetURL = tempRoot.appendingPathComponent("document.data")
        let data = configuration.file.regularFileContents ?? Data()
        try data.write(to: targetURL, options: .atomic)
        sourceFileURL = targetURL
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        try FileWrapper(url: sourceFileURL, options: .immediate)
    }
}
