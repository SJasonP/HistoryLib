import CryptoKit
import Foundation
import SwiftData
import ZIPFoundation

nonisolated enum HistoryLibImportError: LocalizedError, Sendable {
    case unsupportedInputType
    case missingManifest
    case invalidManifest
    case unsupportedFormatVersion(Int)
    case missingChunkIndex
    case invalidChunkIndex
    case manifestCountMismatch(field: String, expected: Int, actual: Int)
    case checksumMismatch(chunkPath: String)
    case invalidChunkRecord(chunkPath: String, line: Int)
    case noChunkFiles
    case invalidPath(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedInputType:
            return String(localized: "HistoryLib import supports .hlz, .zip, or a directory.")
        case .missingManifest:
            return String(localized: "No HistoryLib manifest.json file was found.")
        case .invalidManifest:
            return String(localized: "Invalid HistoryLib manifest format.")
        case .unsupportedFormatVersion(let version):
            return String(localized: "Unsupported HistoryLib format version: \(version).")
        case .missingChunkIndex:
            return String(localized: "Missing required chunk index for HistoryLib archive.")
        case .invalidChunkIndex:
            return String(localized: "Invalid chunks index in HistoryLib archive.")
        case .manifestCountMismatch(let field, let expected, let actual):
            return String(localized: "Manifest validation failed for \(field): expected \(expected), actual \(actual).")
        case .checksumMismatch(let chunkPath):
            return String(localized: "Chunk checksum validation failed: \(chunkPath)")
        case .invalidChunkRecord(let chunkPath, let line):
            return String(localized: "Invalid chunk record at \(chunkPath): line \(line).")
        case .noChunkFiles:
            return String(localized: "No HistoryLib chunk files were found.")
        case .invalidPath(let path):
            return String(localized: "Invalid archive path: \(path)")
        }
    }
}

nonisolated final class HistoryLibArchiveImporter {
    private let insertBatchSize = 1_000
    private let decoder = JSONDecoder()
    private let maxManifestBytes = 1 * 1024 * 1024
    private let maxIndexBytes = 64 * 1024 * 1024

    func importFrom(
        url: URL,
        modelContext: ModelContext,
        modelContainer: ModelContainer? = nil,
        password: String? = nil,
        dedupOptions: ImportDedupOptions = ImportDedupOptions(),
        progress: HistoryImportProgressHandler? = nil
    ) async throws -> HistoryImportReport {
        let fm = FileManager.default
        var isDirectory = ObjCBool(false)
        _ = fm.fileExists(atPath: url.path, isDirectory: &isDirectory)

        if isDirectory.boolValue {
            return try await importFromDirectory(url, modelContext: modelContext, modelContainer: modelContainer, dedupOptions: dedupOptions, progress: progress)
        }

        let ext = url.pathExtension.lowercased()
        if ext == "hlz" || ext == "zip" {
            if HistoryLibEncryptedArchive.isEncryptedArchive(url) {
                let normalizedPassword = password.map(HistoryLibEncryptedArchive.normalizedPassword) ?? ""
                guard !normalizedPassword.isEmpty else {
                    throw HistoryLibEncryptedArchiveError.passwordRequired
                }
                return try await importFromEncryptedFile(
                    url,
                    password: normalizedPassword,
                    modelContext: modelContext,
                    modelContainer: modelContainer,
                    dedupOptions: dedupOptions,
                    progress: progress
                )
            }
            return try await importFromZipFile(url, modelContext: modelContext, modelContainer: modelContainer, dedupOptions: dedupOptions, progress: progress)
        }

        throw HistoryLibImportError.unsupportedInputType
    }

    private func importFromEncryptedFile(
        _ encryptedURL: URL,
        password: String,
        modelContext: ModelContext,
        modelContainer: ModelContainer?,
        dedupOptions: ImportDedupOptions,
        progress: HistoryImportProgressHandler?
    ) async throws -> HistoryImportReport {
        let fileManager = FileManager.default
        let tempRoot = fileManager.temporaryDirectory
            .appendingPathComponent("EncryptedImport", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        HistoryLibSensitiveFiles.applyAttributes(to: tempRoot)
        defer { try? fileManager.removeItem(at: tempRoot) }

        let decryptedURL = tempRoot.appendingPathComponent("decrypted.hlz")
        progress?(HistoryImportProgress(fraction: nil, message: String(localized: "Decrypting archive...")))
        try HistoryLibEncryptedArchive.decrypt(
            sourceURL: encryptedURL,
            destinationURL: decryptedURL,
            password: password,
            progress: { fraction in
                progress?(HistoryImportProgress(
                    fraction: 0.15 * fraction,
                    message: String(localized: "Decrypting archive...")
                ))
            }
        )
        try Task.checkCancellation()
        return try await importFromZipFile(
            decryptedURL,
            modelContext: modelContext,
            modelContainer: modelContainer,
            dedupOptions: dedupOptions,
            progress: progress
        )
    }

    func looksLikeHistoryLibSource(_ url: URL) -> Bool {
        let fm = FileManager.default
        var isDirectory = ObjCBool(false)
        _ = fm.fileExists(atPath: url.path, isDirectory: &isDirectory)

        if isDirectory.boolValue {
            return findHistoryLibManifest(in: url) != nil
        }

        let ext = url.pathExtension.lowercased()
        if ext == "hlz" {
            return true
        }
        if ext == "zip" {
            return zipContainsHistoryLibManifest(url)
        }

        return false
    }

    private func importFromZipFile(
        _ zipURL: URL,
        modelContext: ModelContext,
        modelContainer: ModelContainer?,
        dedupOptions: ImportDedupOptions,
        progress: HistoryImportProgressHandler?
    ) async throws -> HistoryImportReport {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("Import", isDirectory: true)
        let tempDir = tempRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        HistoryLibSensitiveFiles.applyAttributes(to: tempDir)
        defer {
            try? fm.removeItem(at: tempDir)
        }

        progress?(HistoryImportProgress(fraction: nil, message: String(localized: "Extracting archive...")))
        await Task.yield()
        try await ImportZipArchive.extractInBackground(at: zipURL, to: tempDir)
        return try await importFromDirectory(tempDir, modelContext: modelContext, modelContainer: modelContainer, dedupOptions: dedupOptions, progress: progress)
    }

    private func importFromDirectory(
        _ directoryURL: URL,
        modelContext: ModelContext,
        modelContainer: ModelContainer?,
        dedupOptions: ImportDedupOptions,
        progress: HistoryImportProgressHandler?
    ) async throws -> HistoryImportReport {
        guard let (manifestURL, manifest) = findHistoryLibManifest(in: directoryURL) else {
            throw HistoryLibImportError.missingManifest
        }
        guard manifest.format.lowercased() == "historylib" else {
            throw HistoryLibImportError.invalidManifest
        }
        guard manifest.formatVersion == 1 else {
            throw HistoryLibImportError.unsupportedFormatVersion(manifest.formatVersion)
        }

        let archiveRoot = manifestURL.deletingLastPathComponent()

        // Validate the whole archive (structure, checksums, counts) before
        // trusting any chunk, so a corrupt archive imports nothing. This pass
        // also validates bounded record syntax before any batch is committed.
        let chunkEntries = try await validatedChunkEntries(manifest: manifest, archiveRoot: archiveRoot, progress: progress)

        let totalRecords = max(chunkEntries.reduce(0) { $0 + $1.recordCount }, 1)
        var importedRecordCount = 0
        var skippedRecordCount = 0
        var processedRecords = 0
        var pendingRecords: [PendingImportRecord] = []
        var pendingBytes = 0
        var activeContext = modelContext
        var flushCount = 0

        // Flush inside a chunk, bounded by both count and retained string bytes.
        for entry in chunkEntries {
            try Task.checkCancellation()
            let chunkURL = try safeArchiveURL(forRelativePath: entry.path, archiveRoot: archiveRoot)
            try await appendChunkRecords(
                from: chunkURL,
                chunkPath: entry.path
            ) { record in
                pendingRecords.append(record)
                pendingBytes += record.retainedBytes
                if pendingRecords.count >= self.insertBatchSize || pendingBytes >= HistoryTransferLimits.batchBytes {
                    let flushResult = try ImportDeduplicator.flush(
                        &pendingRecords,
                        modelContext: activeContext,
                        dedupOptions: dedupOptions
                    )
                    importedRecordCount += flushResult.imported
                    skippedRecordCount += flushResult.skipped
                    pendingBytes = 0
                    flushCount += 1
                    if let modelContainer, flushCount.isMultiple(of: 10) {
                        activeContext = ModelContext(modelContainer)
                    }
                    await Task.yield()
                }
            }
            processedRecords += entry.recordCount

            progress?(HistoryImportProgress(
                fraction: 0.2 + 0.8 * (Double(processedRecords) / Double(totalRecords)),
                message: String(localized: "Importing records (\(processedRecords)/\(totalRecords))..."),
                importedRecordCount: importedRecordCount,
                skippedRecordCount: skippedRecordCount
            ))
            await Task.yield()
        }

        if !pendingRecords.isEmpty {
            let flushResult = try ImportDeduplicator.flush(
                &pendingRecords,
                modelContext: activeContext,
                dedupOptions: dedupOptions
            )
            importedRecordCount += flushResult.imported
            skippedRecordCount += flushResult.skipped
        }

        return HistoryImportReport(
            format: .historyLib,
            scannedFileCount: chunkEntries.count,
            validFileCount: chunkEntries.count,
            importedRecordCount: importedRecordCount,
            skippedRecordCount: skippedRecordCount,
            failures: []
        )
    }

    private func appendChunkRecords(
        from chunkURL: URL,
        chunkPath: String,
        onRecord: (PendingImportRecord) async throws -> Void
    ) async throws {
        _ = try await readChunkLines(at: chunkURL) { lineData, line in
            let record = try self.decodedRecord(lineData, chunkPath: chunkPath, line: line)
            let rawURLValue = record.u!.trimmingCharacters(in: .whitespacesAndNewlines)
            let timeUsec = record.ts!

            let visitedAt = Date(timeIntervalSince1970: TimeInterval(timeUsec) / 1_000_000)
            let browserName: String
            if let source = record.sb?.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines), !source.isEmpty {
                browserName = source
            } else {
                browserName = "Safari"
            }

            let dedupEntry = ImportDedup.makeEntry(
                rawURL: rawURLValue,
                visitedAt: visitedAt,
                browserName: browserName
            )
            let importedUniqueKey = record.uk?.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
            let uniqueKey = (importedUniqueKey?.isEmpty == false) ? importedUniqueKey! : dedupEntry.signature

            let importedAt: Date
            if let importedAtUsec = record.ia {
                importedAt = Date(timeIntervalSince1970: TimeInterval(importedAtUsec) / 1_000_000)
            } else {
                importedAt = Date()
            }

            try await onRecord(
                PendingImportRecord(
                    uniqueKey: uniqueKey,
                    dedup: dedupEntry,
                    url: rawURLValue,
                    title: record.t?.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines) ?? "",
                    visitedAt: visitedAt,
                    visitCount: max(record.vc ?? 1, 1),
                    browserName: browserName,
                    sourceFileName: record.sf?.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines) ?? chunkURL.lastPathComponent,
                    rawTimeUsec: (record.rt ?? 0) > 0 ? (record.rt ?? 0) : timeUsec,
                    sourceURL: record.su,
                    sourceTimeUsec: record.st,
                    destinationURL: record.du,
                    destinationTimeUsec: record.dt,
                    latestVisitWasHTTPGet: record.hg,
                    importedAt: importedAt,
                    rawImportedAtUsec: record.ia
                )
            )
        }
    }

    private func validatedChunkEntries(
        manifest: HLManifestEnvelope,
        archiveRoot: URL,
        progress: HistoryImportProgressHandler?
    ) async throws -> [HLChunkIndexEntryEnvelope] {
        guard let chunksIndexPath = manifest.indexes?.chunks,
              !chunksIndexPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw HistoryLibImportError.missingChunkIndex
        }

        let indexURL = try safeArchiveURL(forRelativePath: chunksIndexPath, archiveRoot: archiveRoot)
        guard FileManager.default.fileExists(atPath: indexURL.path) else {
            throw HistoryLibImportError.missingChunkIndex
        }

        let indexData = try boundedData(contentsOf: indexURL, maximumBytes: maxIndexBytes)
        let parsedEntries = try decoder.decode([HLChunkIndexEntryEnvelope].self, from: indexData)
        if parsedEntries.isEmpty {
            if manifest.recordCount == 0, manifest.chunkCount == 0 {
                return []
            }
            throw HistoryLibImportError.noChunkFiles
        }

        let sortedEntries = parsedEntries.sorted { lhs, rhs in
            if lhs.id == rhs.id {
                return lhs.path < rhs.path
            }
            return lhs.id < rhs.id
        }

        var seenChunkPaths: Set<String> = []
        for (index, entry) in sortedEntries.enumerated() {
            try Task.checkCancellation()
            progress?(HistoryImportProgress(
                fraction: 0.2 * (Double(index) / Double(sortedEntries.count)),
                message: String(localized: "Validating archive...")
            ))
            await Task.yield()
            guard entry.id == index + 1 else {
                throw HistoryLibImportError.invalidChunkIndex
            }
            guard entry.recordCount > 0 else {
                throw HistoryLibImportError.invalidChunkIndex
            }
            guard !entry.sha256.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw HistoryLibImportError.invalidChunkIndex
            }
            guard seenChunkPaths.insert(entry.path).inserted else {
                throw HistoryLibImportError.invalidChunkIndex
            }

            let chunkURL = try safeArchiveURL(forRelativePath: entry.path, archiveRoot: archiveRoot)
            guard FileManager.default.fileExists(atPath: chunkURL.path) else {
                throw HistoryLibImportError.invalidPath(entry.path)
            }

            let validation = try await validateChunkFile(at: chunkURL, chunkPath: entry.path)
            let sha256 = validation.sha256
            guard sha256.lowercased() == entry.sha256.lowercased() else {
                throw HistoryLibImportError.checksumMismatch(chunkPath: entry.path)
            }

            let actualRecordCount = validation.recordCount
            if actualRecordCount != entry.recordCount {
                throw HistoryLibImportError.manifestCountMismatch(
                    field: "record_count(\(entry.path))",
                    expected: entry.recordCount,
                    actual: actualRecordCount
                )
            }
        }

        if manifest.chunkCount != sortedEntries.count {
            throw HistoryLibImportError.manifestCountMismatch(
                field: "chunk_count",
                expected: manifest.chunkCount,
                actual: sortedEntries.count
            )
        }

        let indexedRecordCount = sortedEntries.reduce(0) { $0 + $1.recordCount }
        if manifest.recordCount != indexedRecordCount {
            throw HistoryLibImportError.manifestCountMismatch(
                field: "record_count",
                expected: manifest.recordCount,
                actual: indexedRecordCount
            )
        }

        return sortedEntries
    }

    private func decodedRecord(_ data: Data, chunkPath: String, line: Int) throws -> HLChunkRecord {
        guard let record = try? decoder.decode(HLChunkRecord.self, from: data),
              let url = record.u?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty,
              record.ts != nil else {
            throw HistoryLibImportError.invalidChunkRecord(chunkPath: chunkPath, line: line)
        }
        return record
    }

    private func validateChunkFile(at url: URL, chunkPath: String) async throws -> (sha256: String, recordCount: Int) {
        var hasher = SHA256()
        let count = try await readChunkLines(at: url, onBlock: { hasher.update(data: $0) }) { data, line in
            _ = try self.decodedRecord(data, chunkPath: chunkPath, line: line)
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (digest, count)
    }

    private func readChunkLines(
        at url: URL,
        onBlock: (Data) -> Void = { _ in },
        onLine: (Data, Int) async throws -> Void
    ) async throws -> Int {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var pendingLine = Data()
        var physicalLine = 1
        var count = 0

        func process() async throws {
            if pendingLine.last == 13 { pendingLine.removeLast() }
            if !pendingLine.isEmpty {
                try await onLine(pendingLine, physicalLine)
                count += 1
            }
            pendingLine.removeAll(keepingCapacity: true)
            physicalLine += 1
        }
        while let data = try handle.read(upToCount: 64 * 1024), !data.isEmpty {
            try Task.checkCancellation()
            onBlock(data)
            for byte in data {
                if byte == 10 {
                    try await process()
                } else {
                    guard pendingLine.count < HistoryTransferLimits.nativeRecordBytes else {
                        throw HistoryTransferError.resourceLimitExceeded
                    }
                    pendingLine.append(byte)
                }
            }
            await Task.yield()
        }
        if !pendingLine.isEmpty { try await process() }
        return count
    }

    private func boundedData(contentsOf url: URL, maximumBytes: Int) throws -> Data {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= maximumBytes else { throw HistoryLibImportError.invalidManifest }
        return try Data(contentsOf: url, options: [.mappedIfSafe])
    }

    private func findHistoryLibManifest(in directoryURL: URL) -> (URL, HLManifestEnvelope)? {
        guard let enumerator = FileManager.default.enumerator(
            at: directoryURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        var bestResult: (url: URL, manifest: HLManifestEnvelope)?
        var bestDepth: Int = .max

        for case let fileURL as URL in enumerator {
            guard fileURL.lastPathComponent.lowercased() == "manifest.json" else {
                continue
            }
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey]),
                  values.isRegularFile == true else {
                continue
            }
            guard let data = try? boundedData(contentsOf: fileURL, maximumBytes: maxManifestBytes),
                  let manifest = try? decoder.decode(HLManifestEnvelope.self, from: data),
                  manifest.format.lowercased() == "historylib" else {
                continue
            }

            let depth = fileURL.pathComponents.count
            if depth < bestDepth {
                bestDepth = depth
                bestResult = (fileURL, manifest)
            }
        }

        if let bestResult {
            return (bestResult.url, bestResult.manifest)
        }
        return nil
    }

    private func zipContainsHistoryLibManifest(_ zipURL: URL) -> Bool {
        let archive: Archive
        do {
            archive = try Archive(url: zipURL, accessMode: .read, pathEncoding: nil)
        } catch {
            return false
        }

        for entry in archive where entry.type != .directory {
            let path = entry.path.lowercased()
            guard path == "manifest.json" || path.hasSuffix("/manifest.json") else {
                continue
            }

            var data = Data()
            do {
                guard UInt64(entry.uncompressedSize) <= UInt64(maxManifestBytes) else { continue }
                _ = try archive.extract(entry) { chunk in
                    guard data.count <= self.maxManifestBytes - chunk.count else { return }
                    data.append(chunk)
                }
                guard data.count <= maxManifestBytes else { continue }
                let manifest = try decoder.decode(HLManifestEnvelope.self, from: data)
                if manifest.format.lowercased() == "historylib" {
                    return true
                }
            } catch {
                continue
            }
        }

        return false
    }

    private func safeArchiveURL(forRelativePath relativePath: String, archiveRoot: URL) throws -> URL {
        let trimmedPath = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else {
            throw HistoryLibImportError.invalidPath(relativePath)
        }

        let normalizedPath = trimmedPath.replacingOccurrences(of: "\\", with: "/")
        let unsafeURL = archiveRoot.appendingPathComponent(normalizedPath)
        let standardizedURL = unsafeURL.standardizedFileURL
        let rootPath = archiveRoot.standardizedFileURL.resolvingSymlinksInPath().path
        let targetURL = standardizedURL.resolvingSymlinksInPath()
        let targetPath = targetURL.path
        let isInsideRoot = targetPath == rootPath || targetPath.hasPrefix(rootPath + "/")
        guard isInsideRoot else {
            throw HistoryLibImportError.invalidPath(relativePath)
        }
        return targetURL
    }
}

private nonisolated struct HLManifestEnvelope: Decodable {
    let format: String
    let formatVersion: Int
    let recordCount: Int
    let chunkCount: Int
    let indexes: HLManifestIndexesEnvelope?

    private enum CodingKeys: String, CodingKey {
        case format
        case formatVersion = "format_version"
        case recordCount = "record_count"
        case chunkCount = "chunk_count"
        case indexes
    }
}

private nonisolated struct HLManifestIndexesEnvelope: Decodable {
    let chunks: String?
}

private nonisolated struct HLChunkIndexEntryEnvelope: Decodable {
    let id: Int
    let path: String
    let recordCount: Int
    let minTs: Int64?
    let maxTs: Int64?
    let sha256: String

    private enum CodingKeys: String, CodingKey {
        case id
        case path
        case recordCount = "record_count"
        case minTs = "min_ts"
        case maxTs = "max_ts"
        case sha256
    }
}

private nonisolated struct HLChunkRecord: Decodable {
    let u: String?
    let ts: Int64?
    let t: String?
    let vc: Int?
    let uk: String?
    let sb: String?
    let ia: Int64?
    let rt: Int64?
    let sf: String?
    let su: String?
    let st: Int64?
    let du: String?
    let dt: Int64?
    let hg: Bool?

    private enum CodingKeys: String, CodingKey {
        case u
        case ts
        case t
        case vc
        case uk
        case sb
        case ia
        case rt
        case sf
        case su
        case st
        case du
        case dt
        case hg
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        u = try container.decodeIfPresent(String.self, forKey: .u)
        ts = container.decodeFlexibleInt64IfPresent(forKey: .ts)
        t = try container.decodeIfPresent(String.self, forKey: .t)
        vc = container.decodeFlexibleIntIfPresent(forKey: .vc)
        uk = try container.decodeIfPresent(String.self, forKey: .uk)
        sb = try container.decodeIfPresent(String.self, forKey: .sb)
        ia = container.decodeFlexibleInt64IfPresent(forKey: .ia)
        rt = container.decodeFlexibleInt64IfPresent(forKey: .rt)
        sf = try container.decodeIfPresent(String.self, forKey: .sf)
        su = try container.decodeIfPresent(String.self, forKey: .su)
        st = container.decodeFlexibleInt64IfPresent(forKey: .st)
        du = try container.decodeIfPresent(String.self, forKey: .du)
        dt = container.decodeFlexibleInt64IfPresent(forKey: .dt)
        hg = try container.decodeIfPresent(Bool.self, forKey: .hg)
    }
}
