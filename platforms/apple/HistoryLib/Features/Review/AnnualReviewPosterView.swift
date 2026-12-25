import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct AnnualReviewPosterSlide: View {
    let report: AnnualReviewReport
    var isMinimal: Bool = false
    @Environment(\.colorScheme) private var colorScheme
    @State private var hideSiteNames = false
    @State private var renderedPosterImage: Image?
    @State private var saveFeedback: String?

    private var palette: AnnualReviewPalette { AnnualReviewPalette(isMinimal: isMinimal) }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                AnnualReviewPosterCard(
                    report: report,
                    hideSiteNames: hideSiteNames,
                    isMinimal: isMinimal
                )
                .frame(maxWidth: 340)
                .shadow(color: .black.opacity(isMinimal ? 0.10 : 0.35), radius: isMinimal ? 12 : 24, y: isMinimal ? 6 : 12)

                AnnualReviewGlassPanel(isMinimal: isMinimal) {
                    Toggle(isOn: $hideSiteNames) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Hide Site Names")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.primaryText)
                            Text("Keep visited domains private when sharing")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                        }
                    }
                    .tint(isMinimal ? .accentColor : .cyan)
                }
                .frame(maxWidth: 340)

                HStack(spacing: 12) {
                    if let renderedPosterImage {
                        ShareLink(
                            item: renderedPosterImage,
                            preview: SharePreview(
                                String(localized: "HistoryLib \(String(report.year))"),
                                image: renderedPosterImage
                            )
                        ) {
                            Label("Share Poster", systemImage: "square.and.arrow.up")
                                .font(.headline)
                                .foregroundStyle(isMinimal ? Color.white : Color.black)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                                .background(isMinimal ? Color.accentColor : Color.white, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }

#if os(macOS)
                    Button {
                        savePosterOnMac()
                    } label: {
                        Label("Save Image", systemImage: "arrow.down.to.line")
                            .font(.headline)
                            .foregroundStyle(palette.primaryText)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 13)
                            .background(palette.badgeFill, in: Capsule())
                    }
                    .buttonStyle(.plain)
#endif
                }
                .frame(maxWidth: 340)

                if let saveFeedback {
                    Text(saveFeedback)
                        .font(.caption)
                        .foregroundStyle(palette.strongSecondaryText)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        .scrollIndicators(.hidden)
        .task(id: "\(report.year)-\(hideSiteNames)-\(report.totalVisits)-\(isMinimal)-\(colorScheme == .dark)") {
            regeneratePosterImage()
        }
    }

    @MainActor
    private func regeneratePosterImage() {
        let card = AnnualReviewPosterCard(
            report: report,
            hideSiteNames: hideSiteNames,
            isMinimal: isMinimal
        )
        .environment(\.colorScheme, colorScheme)
        .frame(width: 380)
        let renderer = ImageRenderer(content: card)
        renderer.scale = 3.0
#if os(macOS)
        if let nsImage = renderer.nsImage {
            renderedPosterImage = Image(nsImage: nsImage)
        } else {
            renderedPosterImage = nil
        }
#else
        if let uiImage = renderer.uiImage {
            renderedPosterImage = Image(uiImage: uiImage)
        } else {
            renderedPosterImage = nil
        }
#endif
    }

#if os(macOS)
    @MainActor
    private func savePosterOnMac() {
        let card = AnnualReviewPosterCard(
            report: report,
            hideSiteNames: hideSiteNames,
            isMinimal: isMinimal
        )
        .environment(\.colorScheme, colorScheme)
        .frame(width: 380)
        let renderer = ImageRenderer(content: card)
        renderer.scale = 3.0
        guard let nsImage = renderer.nsImage,
              let tiff = nsImage.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let pngData = rep.representation(using: .png, properties: [:]) else {
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "HistoryLib-\(report.year)-Review.png"
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let destination = panel.url {
            do {
                try pngData.write(to: destination, options: .atomic)
                saveFeedback = String(localized: "Poster image saved.")
            } catch {
                saveFeedback = error.localizedDescription
            }
        }
    }
#endif
}

struct AnnualReviewPosterCard: View {
    let report: AnnualReviewReport
    let hideSiteNames: Bool
    var isMinimal: Bool = false

    private var palette: AnnualReviewPalette { AnnualReviewPalette(isMinimal: isMinimal) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("ANNUAL REVIEW")
                        .font(.caption2.weight(.bold))
                        .tracking(1.6)
                        .foregroundStyle(palette.secondaryText)
                    Text(String(report.year))
                        .font(.system(size: 40, weight: .heavy, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(palette.primaryText)
                }
                Spacer()
                Image(systemName: report.dominantBucket.systemImage)
                    .font(.title2)
                    .foregroundStyle(palette.iconAccent)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(report.totalVisits.formatted())
                    .font(.system(size: 38, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(palette.primaryText)
                Text("Total Visits")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }

            HStack(spacing: 12) {
                posterMetric(label: "Saved Records", value: report.savedRecords.formatted())
                posterMetric(label: "Active Days", value: "\(report.activeDays)/\(report.daysInYear)")
                posterMetric(label: "Longest Streak", value: "\(report.longestStreakDays)d")
            }

            Divider().overlay(isMinimal ? Color.primary.opacity(0.10) : Color.white.opacity(0.2))

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Browsing Rhythm")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.secondaryText)
                    Spacer()
                    Text(report.dominantBucket.localizedPersonaTitle)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(palette.primaryText)
                }

                if !report.topSites.isEmpty {
                    Text("Top Sites")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.secondaryText)
                        .padding(.top, 4)

                    if hideSiteNames {
                        Text("\(report.uniqueDomains.formatted()) unique domains visited")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(palette.strongSecondaryText)
                    } else {
                        ForEach(Array(report.topSites.prefix(3).enumerated()), id: \.element.id) { index, site in
                            HStack {
                                Text("\(index + 1). \(site.host)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(palette.primaryText)
                                    .lineLimit(1)
                                Spacer()
                                Text(site.visits.formatted())
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(palette.secondaryText)
                            }
                        }
                    }
                }
            }

            HStack {
                Text("HistoryLib")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(palette.secondaryText)
                Spacer()
                Text(String(report.year))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(palette.mutedText)
            }
            .padding(.top, 6)
        }
        .padding(22)
        .background {
            if isMinimal {
                palette.panelFill
            } else {
                LinearGradient(
                    colors: [
                        Color(red: 0.11, green: 0.12, blue: 0.28),
                        Color(red: 0.24, green: 0.12, blue: 0.36),
                        Color(red: 0.08, green: 0.24, blue: 0.34)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(isMinimal ? Color.primary.opacity(0.12) : Color.white.opacity(0.24), lineWidth: 1)
        )
    }

    private func posterMetric(label: LocalizedStringKey, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.subheadline.bold())
                .monospacedDigit()
                .foregroundStyle(palette.primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(label)
                .font(.caption2)
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(
            isMinimal ? Color.secondary.opacity(0.10) : Color.white.opacity(0.1),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }
}
