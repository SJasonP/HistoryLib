import Foundation
import Network
import SwiftData
import SwiftUI

#if !os(macOS)
import UIKit
#else
import AppKit
#endif

private final class NetworkStatusProbeResolution: @unchecked Sendable {
    private let continuation: CheckedContinuation<NWPath.Status, Never>
    private let monitor: NWPathMonitor
    private let lock = NSLock()
    nonisolated(unsafe) private var resolved = false

    nonisolated init(
        continuation: CheckedContinuation<NWPath.Status, Never>,
        monitor: NWPathMonitor
    ) {
        self.continuation = continuation
        self.monitor = monitor
    }

    nonisolated func finish(with status: NWPath.Status) {
        lock.lock()
        defer { lock.unlock() }
        guard !resolved else { return }
        resolved = true
        continuation.resume(returning: status)
        monitor.cancel()
    }
}

extension ContentView {
    private func detectCurrentNetworkPathStatus(timeout: TimeInterval = 1.0) async -> NWPath.Status {
        await withCheckedContinuation { continuation in
            let monitor = NWPathMonitor()
            let queue = DispatchQueue(label: "HistoryLib.NetworkStatusProbe")
            let resolution = NetworkStatusProbeResolution(
                continuation: continuation,
                monitor: monitor
            )

            monitor.pathUpdateHandler = { path in
                resolution.finish(with: path.status)
            }
            monitor.start(queue: queue)

            queue.asyncAfter(deadline: .now() + timeout) {
                resolution.finish(with: monitor.currentPath.status)
            }
        }
    }

    func startImport() {
        isFileImporterPresented = true
    }

    /// Copies a picked file or folder into the app's own temporary container and
    /// returns the local copy's URL. Uses a coordinated read inside the
    /// security-scoped access window so iCloud items are materialized and the
    /// sandbox permits the copy. The caller owns cleanup of the returned URL's
    /// parent staging directory.
    nonisolated static func stageImportedItem(_ sourceURL: URL) throws -> URL {
        let fileManager = FileManager.default
        let stagingRoot = fileManager.temporaryDirectory
            .appendingPathComponent("Staging", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        let destinationURL = stagingRoot.appendingPathComponent(sourceURL.lastPathComponent)

        let didStartAccessing = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if didStartAccessing {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        var coordinatorError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: sourceURL, options: [], error: &coordinatorError) { readURL in
            do {
                if fileManager.fileExists(atPath: destinationURL.path) {
                    try fileManager.removeItem(at: destinationURL)
                }
                try fileManager.copyItem(at: readURL, to: destinationURL)
            } catch {
                copyError = error
            }
        }
        if let copyError { throw copyError }
        if let coordinatorError { throw coordinatorError }

        var mutableDestinationURL = destinationURL
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableDestinationURL.setResourceValues(values)
#if os(iOS)
        try? fileManager.setAttributes(
            [.protectionKey: FileProtectionType.complete],
            ofItemAtPath: destinationURL.path
        )
#endif
        return destinationURL
    }

    func handleImporterResult(_ result: Result<URL, Error>) {
        guard canMutateHistoryData else {
            importFeedbackMessage = storageModeMessage
            showingImportFeedback = true
            return
        }
        guard !isImporting else { return }

        let url: URL
        do {
            url = try result.get()
        } catch {
            importFeedbackMessage = error.localizedDescription
            showingImportFeedback = true
            return
        }

        isImporting = true
        isCancellingImport = false
        importProgressFraction = nil
        importProgressMessage = String(localized: "Preparing import...")
        importProgressImportedRecordCount = 0
        importProgressSkippedRecordCount = 0

        importTask = Task { @MainActor in
            var stagedURL: URL?
            var retainStagedItem = false
            defer {
                if let stagedURL, !retainStagedItem {
                    try? FileManager.default.removeItem(at: stagedURL.deletingLastPathComponent())
                }
                isImporting = false
                isCancellingImport = false
                importTask = nil
            }

            // Let the progress overlay paint before the (potentially heavy) copy.
            await Task.yield()

            do {
                // Copy the picked item into our own container first, then import
                // from the local copy. The picked URL is security-scoped and lives
                // elsewhere (Files / iCloud Drive); reading or memory-mapping it in
                // place can be denied by the sandbox on iOS. Working on a local
                // copy avoids that and any security-scope lifetime issues.
                let localURL = try await Task.detached(priority: .userInitiated) {
                    try Self.stageImportedItem(url)
                }.value
                stagedURL = localURL

                if HistoryLibEncryptedArchive.isEncryptedArchive(localURL) {
                    retainStagedItem = true
                    pendingEncryptedImportURL = localURL
                    importArchivePassword = ""
                    importPasswordErrorMessage = ""
                    showingImportPasswordPrompt = true
                    return
                }

                let report = try await importer.importFrom(
                    url: localURL,
                    modelContainer: modelContext.container,
                    progress: { progress in
                        Task { @MainActor in
                            importProgressFraction = progress.fraction
                            importProgressMessage = progress.message
                            importProgressImportedRecordCount = progress.importedRecordCount
                            importProgressSkippedRecordCount = progress.skippedRecordCount
                        }
                    }
                )

                applyImportReport(report)
            } catch is CancellationError {
                importFeedbackMessage = [
                    String(localized: "Import cancelled. Already imported records remain."),
                    String(localized: "Imported records: \(importProgressImportedRecordCount)"),
                    String(localized: "Skipped records: \(importProgressSkippedRecordCount)")
                ].joined(separator: "\n")
                showingImportFeedback = true
                scheduleDerivedDataRefresh()
            } catch {
                importFeedbackMessage = error.localizedDescription
                showingImportFeedback = true
            }
        }
    }

    func submitPasswordProtectedImport() {
        guard let stagedURL = pendingEncryptedImportURL, !isImporting else { return }
        let password = HistoryLibEncryptedArchive.normalizedPassword(importArchivePassword)
        guard !password.isEmpty else { return }

        showingImportPasswordPrompt = false
        importArchivePassword = ""
        importPasswordErrorMessage = ""
        isImporting = true
        isCancellingImport = false
        importProgressFraction = nil
        importProgressMessage = String(localized: "Decrypting archive...")
        importProgressImportedRecordCount = 0
        importProgressSkippedRecordCount = 0

        importTask = Task { @MainActor in
            var retainStagedItem = false
            defer {
                if !retainStagedItem {
                    cleanupPendingEncryptedImport()
                }
                isImporting = false
                isCancellingImport = false
                importTask = nil
            }

            do {
                let report = try await importer.importFrom(
                    url: stagedURL,
                    modelContainer: modelContext.container,
                    password: password,
                    progress: { progress in
                        Task { @MainActor in
                            importProgressFraction = progress.fraction
                            importProgressMessage = progress.message
                            importProgressImportedRecordCount = progress.importedRecordCount
                            importProgressSkippedRecordCount = progress.skippedRecordCount
                        }
                    }
                )
                applyImportReport(report)
            } catch is CancellationError {
                importFeedbackMessage = [
                    String(localized: "Import cancelled. Already imported records remain."),
                    String(localized: "Imported records: \(importProgressImportedRecordCount)"),
                    String(localized: "Skipped records: \(importProgressSkippedRecordCount)")
                ].joined(separator: "\n")
                showingImportFeedback = true
                scheduleDerivedDataRefresh()
            } catch HistoryLibEncryptedArchiveError.authenticationFailed {
                retainStagedItem = true
                importPasswordErrorMessage = String(localized: "The password is incorrect or the archive is damaged.")
                showingImportPasswordPrompt = true
            } catch {
                importFeedbackMessage = error.localizedDescription
                showingImportFeedback = true
            }
        }
    }

    func cancelPasswordProtectedImport() {
        showingImportPasswordPrompt = false
        importArchivePassword = ""
        importPasswordErrorMessage = ""
        cleanupPendingEncryptedImport()
    }

    func cleanupPendingEncryptedImport() {
        if let url = pendingEncryptedImportURL {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
        pendingEncryptedImportURL = nil
    }

    func applyImportReport(_ report: HistoryImportReport) {
        importFeedbackMessage = [
            String(localized: "Detected format: \(report.format.title)"),
            String(localized: "Scanned files: \(report.scannedFileCount)"),
            String(localized: "Valid files: \(report.validFileCount)"),
            String(localized: "Imported records: \(report.importedRecordCount)"),
            String(localized: "Skipped records: \(report.skippedRecordCount)"),
            report.failures.isEmpty ? nil : String(localized: "Failed files: \(report.failures.count)")
        ]
        .compactMap { $0 }
        .joined(separator: "\n")
        showingImportFeedback = true
        scheduleDerivedDataRefresh()
    }

    func cancelImport() {
        guard isImporting, !isCancellingImport else { return }
        isCancellingImport = true
        importProgressMessage = String(localized: "Cancelling import...")
        importTask?.cancel()
    }

    func openRecordInBrowserIfNeeded(_ item: Item) {
        switch HistoryRecordTapAction(rawValue: recordTapActionRaw) ?? .openBrowser {
        case .none:
            return
        case .copyURL:
            copyFullURLWithFeedback(item.url)
        case .openBrowser:
            guard let url = normalizedWebURL(from: item.url) else { return }
            openURL(url)
        }
    }

    func copyFullURLWithFeedback(_ value: String) {
#if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
#else
        UIPasteboard.general.string = value
#endif

        copyFeedbackTask?.cancel()
        withAnimation(.easeOut(duration: 0.15)) {
            showingCopyFeedback = true
        }
        copyFeedbackTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.15)) {
                showingCopyFeedback = false
            }
        }
    }

    func normalizedWebURL(from rawURL: String) -> URL? {
        if let direct = URL(string: rawURL),
           let scheme = direct.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            return direct
        }
        return nil
    }

    func scheduleBackgroundDedupIfNeeded(reason: String) {
        guard canMutateHistoryData else { return }
        guard !isBackgroundDedupRunning else { return }
        guard !isPreparingExport else { return }

        let now = Date()
        let minimumInterval: TimeInterval = 180
        guard now.timeIntervalSince(lastBackgroundDedupRunAt) >= minimumInterval else { return }

        backgroundDedupTask?.cancel()
        backgroundDedupTask = Task { @MainActor in
            let networkStatus = await detectCurrentNetworkPathStatus(timeout: 0.7)
            guard networkStatus == .satisfied else { return }
            await runBackgroundDedup(reason: reason)
        }
    }

    func runBackgroundDedup(reason: String) async {
        guard !isBackgroundDedupRunning else { return }
        isBackgroundDedupRunning = true
        defer { isBackgroundDedupRunning = false }

        lastBackgroundDedupRunAt = Date()

        let cleaner = HistoryDuplicateCleaner()

        do {
            let report = try await cleaner.deduplicate(
                modelContainer: modelContext.container,
                dedupOptions: ImportDedupOptions()
            )

            guard !Task.isCancelled else { return }
            guard report.removedCount > 0 else { return }

            scheduleDerivedDataRefresh()
        } catch is CancellationError {
            return
        } catch {
            #if DEBUG
            print("Background dedup (\(reason)) failed: \(error)")
            #endif
        }
    }

    func deleteSingleRecord(_ item: Item) {
        guard canMutateHistoryData else {
            deleteFeedbackMessage = storageModeMessage
            showingDeleteFeedback = true
            return
        }

        let dayStart = calendar.startOfDay(for: item.visitedAt)
        let removedDayFromDirectory = applyOptimisticSingleDelete(item, dayStart: dayStart)

        Task { @MainActor in
            do {
                modelContext.delete(item)
                try modelContext.save()
                refreshSummaryStats()
                scheduleDebouncedSummarySnapshotRefresh()
                persistDirectoryCountCacheFromStateIfComplete()
            } catch {
                rollbackOptimisticSingleDelete(item, dayStart: dayStart, dayWasRemoved: removedDayFromDirectory)
                persistDirectoryCountCacheFromStateIfComplete()
                deleteFeedbackMessage = String(localized: "Delete failed: \(error.localizedDescription)")
                showingDeleteFeedback = true
            }
        }
    }

    func applyOptimisticSingleDelete(_ item: Item, dayStart: Date) -> Bool {
        var removedDayFromDirectory = false

        if var items = dayLoadedItems[dayStart] {
            items.removeAll { $0.persistentModelID == item.persistentModelID }
            dayLoadedItems[dayStart] = items
        }

        searchResults.removeAll { $0.persistentModelID == item.persistentModelID }
        if isSearching, !shouldShowDirectSearchResults {
            rebuildCachedSearchGroups()
        }

        if let count = dayItemCounts[dayStart] {
            let newCount = max(0, count - 1)
            dayItemCounts[dayStart] = newCount

            if newCount == 0 {
                removedDayFromDirectory = directoryDayStarts.contains(dayStart)
                directoryDayStarts.removeAll { $0 == dayStart }
                rebuildCachedDirectoryYearGroups()
                dayLoadedItems[dayStart] = []
                dayItemOffsets[dayStart] = 0
                dayHasMoreItems[dayStart] = false
                expandedDays.remove(dayStart)
            }
        }

        totalRecordCount = max(0, totalRecordCount - 1)
        if latestSummarySnapshot != nil {
            latestSummarySnapshot?.totalRecords = totalRecordCount
        }

        return removedDayFromDirectory
    }

    func rollbackOptimisticSingleDelete(_ item: Item, dayStart: Date, dayWasRemoved: Bool) {
        insertItemIntoDayLoadedItemsIfNeeded(item, dayStart: dayStart)
        insertItemIntoSearchResultsIfNeeded(item)

        if let count = dayItemCounts[dayStart] {
            dayItemCounts[dayStart] = count + 1
        }

        if dayWasRemoved && !directoryDayStarts.contains(dayStart) {
            directoryDayStarts.append(dayStart)
            directoryDayStarts.sort(by: >)
            rebuildCachedDirectoryYearGroups()
        }

        totalRecordCount += 1
        if latestSummarySnapshot != nil {
            latestSummarySnapshot?.totalRecords = totalRecordCount
        }
    }

    func insertItemIntoDayLoadedItemsIfNeeded(_ item: Item, dayStart: Date) {
        guard var items = dayLoadedItems[dayStart] else { return }
        if items.contains(where: { $0.persistentModelID == item.persistentModelID }) {
            return
        }

        items.append(item)
        items.sort { $0.visitedAt > $1.visitedAt }
        dayLoadedItems[dayStart] = items
    }

    func insertItemIntoSearchResultsIfNeeded(_ item: Item) {
        guard isSearching else { return }
        if !matchesSearchQuery(item, query: normalizedSearchText) {
            return
        }
        if searchResults.contains(where: { $0.persistentModelID == item.persistentModelID }) {
            return
        }

        searchResults.append(item)
        searchResults.sort { $0.visitedAt > $1.visitedAt }
        if !shouldShowDirectSearchResults {
            rebuildCachedSearchGroups()
        }
    }

    func matchesSearchQuery(_ item: Item, query: String) -> Bool {
        guard !query.isEmpty else { return false }
        return item.url.localizedCaseInsensitiveContains(query)
            || item.title.localizedCaseInsensitiveContains(query)
    }

    func countRecords(in range: ClosedRange<Date>) async -> Int {
        do {
            let deleter = HistoryBatchDeleter(modelContainer: modelContext.container)
            return try await deleter.countRecords(in: range)
        } catch {
            return 0
        }
    }

    func deleteRecordsInRange(_ range: ClosedRange<Date>) async -> Int {
        guard canMutateHistoryData else {
            deleteFeedbackMessage = storageModeMessage
            showingDeleteFeedback = true
            return 0
        }

        isBatchDeleting = true
        defer { isBatchDeleting = false }

        do {
            if modelContext.hasChanges {
                try modelContext.save()
            }
            let deleter = HistoryBatchDeleter(modelContainer: modelContext.container)
            let deletedTotal = try await deleter.deleteRecords(in: range, batchSize: 500)
            scheduleDerivedDataRefresh()
            return deletedTotal
        } catch is CancellationError {
            scheduleDerivedDataRefresh()
            return 0
        } catch {
            deleteFeedbackMessage = String(localized: "Batch delete failed: \(error.localizedDescription)")
            showingDeleteFeedback = true
            return 0
        }
    }

    func countRecords(matchingDomain domain: String, includeSubdomains: Bool) async -> Int {
        do {
            let deleter = HistoryBatchDeleter(modelContainer: modelContext.container)
            return try await deleter.countRecords(matchingDomain: domain, includeSubdomains: includeSubdomains)
        } catch {
            return 0
        }
    }

    func deleteRecords(matchingDomain domain: String, includeSubdomains: Bool) async -> Int {
        guard canMutateHistoryData else {
            deleteFeedbackMessage = storageModeMessage
            showingDeleteFeedback = true
            return 0
        }

        isBatchDeleting = true
        defer { isBatchDeleting = false }

        do {
            if modelContext.hasChanges {
                try modelContext.save()
            }
            let deleter = HistoryBatchDeleter(modelContainer: modelContext.container)
            let deletedTotal = try await deleter.deleteRecords(
                matchingDomain: domain,
                includeSubdomains: includeSubdomains,
                batchSize: 500
            )
            scheduleDerivedDataRefresh()
            return deletedTotal
        } catch is CancellationError {
            scheduleDerivedDataRefresh()
            return 0
        } catch {
            deleteFeedbackMessage = String(localized: "Domain delete failed: \(error.localizedDescription)")
            showingDeleteFeedback = true
            return 0
        }
    }

    func requestDeleteSiteForDay(_ item: Item) {
        guard enableDelete, canMutateHistoryData else { return }
        guard let host = FastURLHost.extractLowercasedHost(from: item.url) else { return }
        let (start, end) = dayRange(for: item.visitedAt)

        Task { @MainActor in
            do {
                if modelContext.hasChanges {
                    try modelContext.save()
                }
                let deleter = HistoryBatchDeleter(modelContainer: modelContext.container)
                let count = try await deleter.countRecords(
                    matchingDomain: host,
                    includeSubdomains: false,
                    dayRange: (start, end)
                )
                guard count > 0 else { return }
                pendingSiteDayDelete = PendingSiteDayDelete(host: host, start: start, end: end, count: count)
                showingSiteDayDeleteConfirmation = true
            } catch {
                deleteFeedbackMessage = String(localized: "Domain delete failed: \(error.localizedDescription)")
                showingDeleteFeedback = true
            }
        }
    }

    func confirmDeleteSiteForDay(_ pending: PendingSiteDayDelete) {
        pendingSiteDayDelete = nil
        guard enableDelete, canMutateHistoryData else { return }

        isBatchDeleting = true
        Task { @MainActor in
            defer { isBatchDeleting = false }
            do {
                if modelContext.hasChanges {
                    try modelContext.save()
                }
                let deleter = HistoryBatchDeleter(modelContainer: modelContext.container)
                _ = try await deleter.deleteRecords(
                    matchingDomain: pending.host,
                    includeSubdomains: false,
                    dayRange: (pending.start, pending.end),
                    batchSize: 500
                )
                scheduleDerivedDataRefresh()
            } catch is CancellationError {
                scheduleDerivedDataRefresh()
            } catch {
                deleteFeedbackMessage = String(localized: "Domain delete failed: \(error.localizedDescription)")
                showingDeleteFeedback = true
            }
        }
    }

    func measureClearCacheStorageUsage() async -> ClearCacheStorageUsage {
        await ClearCacheStorageUsageCalculator.measure(databaseURLs: modelContext.container.configurations.map(\.url))
    }

    func clearCaches() async -> DatabaseJournalMaintenance.Outcome {
        guard !isImporting, !isPreparingExport, !isFileExporterPresented,
              !isFileImporterPresented, !showingImportPasswordPrompt else { return .busy }
        searchReloadTask?.cancel()
        searchLoadTask?.cancel()
        searchGeneration += 1
        searchResults.removeAll(keepingCapacity: false)
        rebuildCachedSearchGroups()
        isLoadingSearchResults = false
        hasMoreSearchResults = isSearching
        searchCursor = .start
        clearDayCaches()
        directoryBuildTask?.cancel()
        directoryBuildGeneration += 1
        isDirectoryLoading = false
        DirectoryCountCache.clear()
        directoryCountsAreComplete = false
        URLCache.shared.removeAllCachedResponses()
        await FaviconStore.shared.clearAllCache()
        await ClearCacheStorageUsageCalculator.clearCacheDirectories()
        await FaviconStore.shared.ensureCacheDirectoryExists()
        return await DatabaseJournalMaintenance.reclaim(databaseURLs: modelContext.container.configurations.map(\.url))
    }

    func exportHistory(_ format: HistoryExportFormat, _ split: HistoryExportSplit, _ password: String?) {
        guard !isPreparingExport else { return }

        isPreparingExport = true
        isCancellingExport = false
        exportProgressFraction = 0.02
        exportProgressMessage = String(localized: "Preparing export...")

        let task = Task {
            defer {
                isPreparingExport = false
                isCancellingExport = false
                exportPreparationTask = nil
            }

            do {
                cleanupPreparedExportFiles()
                if modelContext.hasChanges {
                    try modelContext.save()
                }
                let prepared = try await exporter.prepareExportFile(
                    modelContainer: modelContext.container,
                    format: format,
                    split: split,
                    password: password,
                    progress: { progress in
                        Task { @MainActor in
                            exportProgressFraction = progress.fraction
                            exportProgressMessage = progress.message
                        }
                    }
                )
                try Task.checkCancellation()

                exportDocument = ExportFileDocument(sourceFileURL: prepared.fileURL)
                exportContentType = prepared.contentType
                exportFilename = prepared.defaultFilename
                exportCleanupDirectoryURL = prepared.cleanupDirectoryURL
                isFileExporterPresented = true
            } catch is CancellationError {
                cleanupPreparedExportFiles()
            } catch {
                cleanupPreparedExportFiles()
                exportFeedbackMessage = String(localized: "Export failed: \(error.localizedDescription)")
                showingExportFeedback = true
            }
        }

        exportPreparationTask = task
    }

    func cancelExportPreparation() {
        guard isPreparingExport, !isCancellingExport else { return }
        isCancellingExport = true
        exportProgressMessage = String(localized: "Cancelling export...")
        exportPreparationTask?.cancel()
    }

    func handleFileExporterCompletion(_ result: Result<URL, Error>) {
        defer { cleanupPreparedExportFiles() }

        switch result {
        case .success:
            exportFeedbackMessage = String(localized: "Export completed.")
            showingExportFeedback = true
        case .failure(let error):
            if isUserCancelledFileExport(error) {
                return
            }
            exportFeedbackMessage = String(localized: "Export failed: \(error.localizedDescription)")
            showingExportFeedback = true
        }
    }

    func cleanupPreparedExportFiles() {
        if let cleanupURL = exportCleanupDirectoryURL {
            try? FileManager.default.removeItem(at: cleanupURL)
        }
        exportCleanupDirectoryURL = nil
        exportDocument = nil
    }

    func isUserCancelledFileExport(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain, nsError.code == NSUserCancelledError {
            return true
        }
        if let cocoaError = error as? CocoaError, cocoaError.code == .userCancelled {
            return true
        }
        return false
    }

#if !os(macOS)
    func openSystemAppSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else {
            return
        }
        openURL(url)
    }
#endif
}
