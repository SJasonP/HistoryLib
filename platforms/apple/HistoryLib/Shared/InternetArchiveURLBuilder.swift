import Foundation

nonisolated enum InternetArchiveURLBuilder {
    static func waybackURL(for rawURL: String) -> URL? {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let target = URL(string: trimmed),
              let scheme = target.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = target.host,
              !host.isEmpty else {
            return nil
        }
        return URL(string: "https://web.archive.org/web/*/\(trimmed)")
    }
}
