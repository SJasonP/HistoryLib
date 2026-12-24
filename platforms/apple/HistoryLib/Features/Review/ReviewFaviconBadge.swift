import SwiftUI

#if os(macOS)
import AppKit
private typealias ReviewPlatformImage = NSImage
#else
import UIKit
private typealias ReviewPlatformImage = UIImage
#endif

struct ReviewFaviconBadge: View {
    let urlString: String
    let host: String
    var size: CGFloat = 28
    var cornerRadius: CGFloat = 8
    var showSiteIcons: Bool = true
    var darkSurface: Bool = false

    @State private var platformImage: ReviewPlatformImage?

    var body: some View {
        let hostKey = FaviconImageCache.hostKey(for: urlString)
        let resolvedImage = showSiteIcons
            ? (platformImage ?? hostKey.flatMap { FaviconImageCache.shared.image(forHost: $0) })
            : nil

        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(darkSurface ? Color.white.opacity(0.16) : Color.secondary.opacity(0.12))

            if let resolvedImage {
                faviconImage(resolvedImage)
                    .padding(size * 0.16)
            } else {
                Text(monogram)
                    .font(.system(size: size * 0.44, weight: .bold, design: .rounded))
                    .foregroundStyle(darkSurface ? Color.white.opacity(0.92) : Color.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(darkSurface ? Color.white.opacity(0.22) : Color.primary.opacity(0.08), lineWidth: 0.75)
        }
        .task(id: showSiteIcons ? urlString : "") {
            guard showSiteIcons else {
                platformImage = nil
                return
            }
            await loadFavicon(hostKey: hostKey)
        }
    }

    private var monogram: String {
        let cleaned = host
            .replacingOccurrences(of: "www.", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = cleaned.first {
            return String(first).uppercased()
        }
        return "•"
    }

    @MainActor
    private func loadFavicon(hostKey: String?) async {
        if let hostKey, let cached = FaviconImageCache.shared.image(forHost: hostKey) {
            platformImage = cached
            return
        }
        guard let result = await FaviconStore.shared.decodedFavicon(for: urlString) else {
            return
        }
        guard !Task.isCancelled else { return }
        guard let image = FaviconImageCache.makePlatformImage(
            cgImage: result.cgImage,
            fallbackData: result.fallbackData
        ) else {
            return
        }
        FaviconImageCache.shared.setImage(image, forHost: result.host)
        platformImage = image
    }

    @ViewBuilder
    private func faviconImage(_ image: ReviewPlatformImage) -> some View {
#if os(macOS)
        Image(nsImage: image)
            .resizable()
            .aspectRatio(contentMode: .fit)
#else
        Image(uiImage: image)
            .resizable()
            .aspectRatio(contentMode: .fit)
#endif
    }
}
