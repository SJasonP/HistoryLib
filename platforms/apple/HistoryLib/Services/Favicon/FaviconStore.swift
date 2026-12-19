import CoreGraphics
import Foundation
import ImageIO

struct DecodedFaviconResult: Sendable {
    let host: String
    let cgImage: CGImage?
    let fallbackData: Data?
}

actor FaviconStore {
    static let shared = FaviconStore()

    private static let linkTagRegex = try! NSRegularExpression(pattern: "<link\\b[^>]*>", options: [.caseInsensitive])
    private static let relAttrRegex = try! NSRegularExpression(
        pattern: "rel\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))",
        options: [.caseInsensitive]
    )
    private static let hrefAttrRegex = try! NSRegularExpression(
        pattern: "href\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))",
        options: [.caseInsensitive]
    )

    private var memoryCache: [String: Data] = [:]
    private var memoryCacheOrder: [String] = []
    private var missingHostRetryAt: [String: Date] = [:]
    private var inFlightByHost: [String: Task<Data?, Never>] = [:]
    private var activeFetches = 0
    private var fetchWaiters: [CheckedContinuation<Void, Never>] = []

    private let cacheDirectory: URL
    private let session: URLSession
    private let maxMemoryCacheEntries = 800
    private let missingHostRetryInterval: TimeInterval = 6 * 60 * 60
    private let maxConcurrentFetches = 6

    init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        cacheDirectory = caches.appendingPathComponent("Favicons", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 12
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        session = URLSession(configuration: configuration, delegate: FaviconRedirectDelegate(), delegateQueue: nil)
    }

    func decodedFavicon(for pageURLString: String) async -> DecodedFaviconResult? {
        guard let host = FaviconImageCache.hostKey(for: pageURLString),
              let data = await faviconData(for: pageURLString) else {
            return nil
        }
        let cgImage = FaviconImageCache.decodeThumbnailCGImage(from: data)
        return DecodedFaviconResult(
            host: host,
            cgImage: cgImage,
            fallbackData: cgImage == nil ? data : nil
        )
    }

    func faviconData(for pageURLString: String) async -> Data? {
        guard let pageURL = URL(string: pageURLString),
              let host = pageURL.host?.lowercased(),
              !host.isEmpty else {
            return nil
        }

        if let cached = memoryCache[host] {
            return cached
        }

        if let retryAt = missingHostRetryAt[host], retryAt > Date() {
            return nil
        }
        missingHostRetryAt.removeValue(forKey: host)

        let diskURL = cacheFileURL(for: host)
        if let size = try? diskURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           size <= 5 * 1024 * 1024,
           let diskData = try? Data(contentsOf: diskURL), isValidImageData(diskData) {
            cacheInMemory(host: host, data: diskData)
            return diskData
        }

        if let inFlight = inFlightByHost[host] {
            return await inFlight.value
        }

        let task = Task<Data?, Never> { [self] in
            await acquireFetchSlot()
            defer { releaseFetchSlot() }
            guard !Task.isCancelled else { return nil }

            if let fetched = await fetchFaviconData(for: pageURL) {
                guard !Task.isCancelled else { return nil }
                cacheInMemory(host: host, data: fetched)
                try? fetched.write(to: diskURL, options: .atomic)
                return fetched
            }

            guard !Task.isCancelled else { return nil }
            missingHostRetryAt[host] = Date().addingTimeInterval(missingHostRetryInterval)
            return nil
        }

        inFlightByHost[host] = task
        let result = await task.value
        inFlightByHost.removeValue(forKey: host)
        return result
    }

    func clearAllCache() async {
        for task in inFlightByHost.values {
            task.cancel()
        }
        memoryCache.removeAll(keepingCapacity: false)
        memoryCacheOrder.removeAll(keepingCapacity: false)
        missingHostRetryAt.removeAll(keepingCapacity: false)
        inFlightByHost.removeAll(keepingCapacity: false)
        await MainActor.run {
            FaviconImageCache.shared.clear()
        }

        guard let fileURLs = try? FileManager.default.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: nil
        ) else {
            return
        }

        for fileURL in fileURLs {
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    func ensureCacheDirectoryExists() {
        try? FileManager.default.createDirectory(
            at: cacheDirectory,
            withIntermediateDirectories: true
        )
    }

    private func fetchFaviconData(for pageURL: URL) async -> Data? {
        let candidates = await faviconCandidates(for: pageURL)
        for url in candidates {
            if let data = await fetchData(url: url), isValidImageData(data) {
                return data
            }
        }
        return nil
    }

    private func faviconCandidates(for pageURL: URL) async -> [URL] {
        var urls: [URL] = []
        var seen: Set<String> = []

        guard let origin = FaviconRequestPolicy.origin(for: pageURL) else { return [] }
        if let html = await fetchHTML(url: origin) {
            for iconURL in parseIconURLs(fromHTML: html, pageURL: origin) {
                if FaviconRequestPolicy.permitsIcon(iconURL, from: origin),
                   seen.insert(iconURL.absoluteString).inserted {
                    urls.append(iconURL)
                }
            }
        }
        for fallback in FaviconRequestPolicy.fallbackURLs(for: origin) {
            if seen.insert(fallback.absoluteString).inserted { urls.append(fallback) }
        }

        return urls
    }

    private func fetchHTML(url: URL) async -> String? {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }

        var request = URLRequest(url: url)
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.timeoutInterval = 8

        guard let data = await BoundedFaviconResponse.data(
            for: request, session: session, maximumBytes: 300_000
        ) else {
            return nil
        }

        if let html = String(data: data, encoding: .utf8) {
            return String(html.prefix(300_000))
        }
        if let html = String(data: data, encoding: .isoLatin1) {
            return String(html.prefix(300_000))
        }
        return nil
    }

    private func fetchData(url: URL) async -> Data? {
        var request = URLRequest(url: url)
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        request.timeoutInterval = 8

        guard let data = await BoundedFaviconResponse.data(
            for: request, session: session, maximumBytes: 5 * 1024 * 1024
        ) else {
            return nil
        }

        return data
    }

    private func parseIconURLs(fromHTML html: String, pageURL: URL) -> [URL] {
        let source = html as NSString
        let range = NSRange(location: 0, length: source.length)
        let matches = Self.linkTagRegex.matches(in: html, options: [], range: range)

        var urls: [URL] = []
        for match in matches {
            let tag = source.substring(with: match.range)

            let relValue = attributeValue(matching: Self.relAttrRegex, in: tag)?.lowercased() ?? ""
            guard relValue.contains("icon") else {
                continue
            }

            guard let href = attributeValue(matching: Self.hrefAttrRegex, in: tag)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                !href.isEmpty,
                !href.lowercased().hasPrefix("data:"),
                let resolved = URL(string: href, relativeTo: pageURL)?.absoluteURL,
                let scheme = resolved.scheme?.lowercased(),
                scheme == "http" || scheme == "https" else {
                continue
            }

            urls.append(resolved)
        }

        let originalHost = pageURL.host?.lowercased()
        return urls.filter { $0.host?.lowercased() == originalHost }
    }

    private func attributeValue(matching regex: NSRegularExpression, in tag: String) -> String? {
        let source = tag as NSString
        let range = NSRange(location: 0, length: source.length)
        guard let match = regex.firstMatch(in: tag, options: [], range: range) else {
            return nil
        }

        for group in 1...3 where match.range(at: group).location != NSNotFound {
            return source.substring(with: match.range(at: group))
        }
        return nil
    }

    private func cacheFileURL(for host: String) -> URL {
        var sanitized = String()
        sanitized.unicodeScalars.reserveCapacity(host.unicodeScalars.count)
        for scalar in host.unicodeScalars {
            let v = scalar.value
            let isAllowed = (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
                || (v >= 0x30 && v <= 0x39)
                || v == 0x2E
                || v == 0x5F
                || v == 0x2D
            sanitized.unicodeScalars.append(isAllowed ? scalar : UnicodeScalar(0x5F)!)
        }
        return cacheDirectory.appendingPathComponent("\(sanitized).bin")
    }

    private func cacheInMemory(host: String, data: Data) {
        memoryCache[host] = data
        memoryCacheOrder.removeAll { $0 == host }
        memoryCacheOrder.append(host)

        while memoryCacheOrder.count > maxMemoryCacheEntries {
            let oldestHost = memoryCacheOrder.removeFirst()
            memoryCache.removeValue(forKey: oldestHost)
        }
    }

    private func acquireFetchSlot() async {
        if activeFetches < maxConcurrentFetches {
            activeFetches += 1
            return
        }

        await withCheckedContinuation { continuation in
            fetchWaiters.append(continuation)
        }
    }

    private func releaseFetchSlot() {
        if let next = fetchWaiters.first {
            fetchWaiters.removeFirst()
            next.resume()
        } else {
            activeFetches = max(0, activeFetches - 1)
        }
    }

    private func isValidImageData(_ data: Data) -> Bool {
        guard data.count <= 5 * 1024 * 1024 else { return false }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return false
        }
        return CGImageSourceGetCount(source) > 0
    }
}

private final class FaviconRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // Imported history is untrusted; do not turn a favicon lookup into a
        // redirect-based request to an unrelated or private destination.
        completionHandler(nil)
    }
}
