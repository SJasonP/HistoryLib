import Foundation
import SwiftData

nonisolated struct HistoryKeysetCursor: Equatable, Sendable {
    var lastVisitedAt: Date?
    var seenIDsAtLastVisitedAt: Set<PersistentIdentifier> = []
    var isExhausted: Bool = false

    static let start = HistoryKeysetCursor()
}

nonisolated enum HistoryKeysetScanner {
    static func fetchNextBatch(
        in context: ModelContext,
        cursor: inout HistoryKeysetCursor,
        ascending: Bool,
        chunkSize: Int,
        propertiesToFetch: [PartialKeyPath<Item>]? = nil
    ) throws -> [Item] {
        guard !cursor.isExhausted, chunkSize > 0 else { return [] }

        let fetchLimit = chunkSize + cursor.seenIDsAtLastVisitedAt.count
        let predicate: Predicate<Item>?
        if let boundary = cursor.lastVisitedAt {
            if ascending {
                predicate = #Predicate<Item> { $0.visitedAt >= boundary }
            } else {
                predicate = #Predicate<Item> { $0.visitedAt <= boundary }
            }
        } else {
            predicate = nil
        }

        var descriptor = FetchDescriptor<Item>(
            predicate: predicate,
            sortBy: [SortDescriptor(\Item.visitedAt, order: ascending ? .forward : .reverse)]
        )
        descriptor.fetchLimit = fetchLimit
        if let propertiesToFetch {
            descriptor.propertiesToFetch = propertiesToFetch
        }

        let rawBatch = try context.fetch(descriptor)
        let unseen: [Item]
        if cursor.seenIDsAtLastVisitedAt.isEmpty {
            unseen = rawBatch
        } else {
            unseen = rawBatch.filter { !cursor.seenIDsAtLastVisitedAt.contains($0.persistentModelID) }
        }

        if rawBatch.count < fetchLimit {
            cursor.isExhausted = true
        }

        if let newLastDate = unseen.last?.visitedAt {
            if newLastDate == cursor.lastVisitedAt {
                cursor.seenIDsAtLastVisitedAt.formUnion(unseen.lazy.map(\.persistentModelID))
            } else {
                cursor.lastVisitedAt = newLastDate
                cursor.seenIDsAtLastVisitedAt = Set(
                    unseen.lazy.filter { $0.visitedAt == newLastDate }.map(\.persistentModelID)
                )
            }
        } else {
            cursor.isExhausted = true
        }

        return unseen
    }
}

nonisolated enum FastURLHost {
    static func extractLowercasedHost(from rawURL: String) -> String? {
        let utf8 = rawURL.utf8
        guard let schemeEnd = findSchemeDelimiter(in: utf8) else {
            return fallbackHost(from: rawURL)
        }

        let schemeSlice = utf8[utf8.startIndex..<schemeEnd]
        let isHTTPOrHTTPS = equalsIgnoringCaseASCII(schemeSlice, "http")
            || equalsIgnoringCaseASCII(schemeSlice, "https")
        guard isHTTPOrHTTPS else {
            return fallbackHost(from: rawURL)
        }

        let authorityStart = utf8.index(schemeEnd, offsetBy: 3)
        var authorityEnd = authorityStart
        var colonIndex: String.UTF8View.Index?
        while authorityEnd < utf8.endIndex {
            let byte = utf8[authorityEnd]
            if byte == UInt8(ascii: "/") || byte == UInt8(ascii: "?") || byte == UInt8(ascii: "#") {
                break
            }
            if byte == UInt8(ascii: "@")
                || byte == UInt8(ascii: "[")
                || byte == UInt8(ascii: "]")
                || byte == UInt8(ascii: "%")
                || byte == UInt8(ascii: "\\")
                || byte <= 0x20
                || byte >= 0x7F {
                return fallbackHost(from: rawURL)
            }
            if byte == UInt8(ascii: ":") {
                if colonIndex != nil {
                    return fallbackHost(from: rawURL)
                }
                colonIndex = authorityEnd
            }
            authorityEnd = utf8.index(after: authorityEnd)
        }

        let hostEnd = colonIndex ?? authorityEnd
        if let colonIndex {
            let portStart = utf8.index(after: colonIndex)
            var portIndex = portStart
            while portIndex < authorityEnd {
                let byte = utf8[portIndex]
                guard byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9") else {
                    return fallbackHost(from: rawURL)
                }
                portIndex = utf8.index(after: portIndex)
            }
        }

        guard hostEnd > authorityStart else {
            return fallbackHost(from: rawURL)
        }

        let hostSlice = utf8[authorityStart..<hostEnd]
        var needsLowercasing = false
        for byte in hostSlice where byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z") {
            needsLowercasing = true
            break
        }
        let host = String(decoding: hostSlice, as: UTF8.self)
        return needsLowercasing ? host.lowercased() : host
    }

    private static func fallbackHost(from rawURL: String) -> String? {
        guard let host = URL(string: rawURL)?.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !host.isEmpty else {
            return nil
        }
        return host.lowercased()
    }

    private static func findSchemeDelimiter(in utf8: String.UTF8View) -> String.UTF8View.Index? {
        var index = utf8.startIndex
        while index < utf8.endIndex {
            if utf8[index] == UInt8(ascii: ":") {
                let slash1 = utf8.index(after: index)
                guard slash1 < utf8.endIndex, utf8[slash1] == UInt8(ascii: "/") else { return nil }
                let slash2 = utf8.index(after: slash1)
                guard slash2 < utf8.endIndex, utf8[slash2] == UInt8(ascii: "/") else { return nil }
                return index
            }
            index = utf8.index(after: index)
        }
        return nil
    }

    private static func equalsIgnoringCaseASCII(_ slice: String.UTF8View.SubSequence, _ target: StaticString) -> Bool {
        guard slice.count == target.utf8CodeUnitCount else { return false }
        var sliceIndex = slice.startIndex
        for offset in 0..<target.utf8CodeUnitCount {
            var byte = slice[sliceIndex]
            if byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z") {
                byte &+= 32
            }
            if byte != target.utf8Start[offset] {
                return false
            }
            sliceIndex = slice.index(after: sliceIndex)
        }
        return true
    }
}
