import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct AnnualReviewPosterSlide: View {
    let report: AnnualReviewReport
    @State private var hideSiteNames = false
    @State private var exportedPosterURL: URL?
    @State private var saveFeedback: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                AnnualReviewPosterCard(report: report, hideSiteNames: hideSiteNames)
                    .frame(maxWidth: 340)
                    .shadow(color: .black.opacity(0.35), radius: 24, y: 12)

                AnnualReviewGlassPanel {
                    Toggle(isOn: $hideSiteNames) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Hide Site Names")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Text("Keep visited domains private when sharing")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.72))
                        }
                    }
                    .tint(.cyan)
                }
                .frame(maxWidth: 340)

                HStack(spacing: 12) {
                    if let exportedPosterURL {
                        ShareLink(
                            item: exportedPosterURL,
                            subject: Text("HistoryLib \(String(report.year))"),
                            message: Text("My \(String(report.year)) Annual Review in HistoryLib")
                        ) {
                            Label("Share Poster", systemImage: "square.and.arrow.up")
                                .font(.headline)
                                .foregroundStyle(.black)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                                .background(Color.white, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }

#if os(macOS)
                    Button {
                        savePosterOnMac()
                    } label: {
                        Label("Save Image", systemImage: "arrow.down.to.line")
                            .font(.headline)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 13)
                            .background(Color.white.opacity(0.18), in: Capsule())
                    }
                    .buttonStyle(.plain)
#endif
                }
                .frame(maxWidth: 340)

                if let saveFeedback {
                    Text(saveFeedback)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        .scrollIndicators(.hidden)
        .task(id: "\(report.year)-\(hideSiteNames)-\(report.totalVisits)") {
            regeneratePosterFile()
        }
    }

    @MainActor
    private func renderPosterPNGData() -> Data? {
        let card = AnnualReviewPosterCard(report: report, hideSiteNames: hideSiteNames)
            .frame(width: 380)
        let renderer = ImageRenderer(content: card)
        renderer.scale = 3.0
#if os(macOS)
        guard let nsImage = renderer.nsImage,
              let tiff = nsImage.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else {
            return nil
        }
        return rep.representation(using: .png, properties: [:])
#else
        return renderer.uiImage?.pngData()
#endif
    }

    @MainActor
    private func regeneratePosterFile() {
        guard let pngData = renderPosterPNGData() else {
            exportedPosterURL = nil
            return
        }
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("HistoryLib-\(report.year)-Review.png")
        do {
            try pngData.write(to: tempURL, options: .atomic)
            exportedPosterURL = tempURL
        } catch {
            exportedPosterURL = nil
        }
    }

#if os(macOS)
    @MainActor
    private func savePosterOnMac() {
        guard let pngData = renderPosterPNGData() else { return }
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

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("ANNUAL REVIEW")
                        .font(.caption2.weight(.bold))
                        .tracking(1.6)
                        .foregroundStyle(.white.opacity(0.75))
                    Text(String(report.year))
                        .font(.system(size: 40, weight: .heavy, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                }
                Spacer()
                Image(systemName: report.dominantBucket.systemImage)
                    .font(.title2)
                    .foregroundStyle(.yellow)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(report.totalVisits.formatted())
                    .font(.system(size: 38, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                Text("Total Visits")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.75))
            }

            HStack(spacing: 12) {
                posterMetric(label: "Saved Records", value: report.savedRecords.formatted())
                posterMetric(label: "Active Days", value: "\(report.activeDays)/\(report.daysInYear)")
                posterMetric(label: "Longest Streak", value: "\(report.longestStreakDays)d")
            }

            Divider().overlay(Color.white.opacity(0.2))

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Browsing Rhythm")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.72))
                    Spacer()
                    Text(report.dominantBucket.localizedPersonaTitle)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                }

                if !report.topSites.isEmpty {
                    Text("Top Sites")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.72))
                        .padding(.top, 4)

                    if hideSiteNames {
                        Text("\(report.uniqueDomains.formatted()) unique domains visited")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white.opacity(0.9))
                    } else {
                        ForEach(Array(report.topSites.prefix(3).enumerated()), id: \.element.id) { index, site in
                            HStack {
                                Text("\(index + 1). \(site.host)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Spacer()
                                Text(site.visits.formatted())
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.white.opacity(0.8))
                            }
                        }
                    }
                }
            }

            HStack {
                Text("HistoryLib")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.75))
                Spacer()
                Text(String(report.year))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.6))
            }
            .padding(.top, 6)
        }
        .padding(22)
        .background {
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
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(Color.white.opacity(0.24), lineWidth: 1)
        )
    }

    private func posterMetric(label: LocalizedStringKey, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.subheadline.bold())
                .monospacedDigit()
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
