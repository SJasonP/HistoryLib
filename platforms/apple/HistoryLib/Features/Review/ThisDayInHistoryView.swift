import SwiftUI

private struct ThisDayCalendarBadge: View {
    let date: Date
    let day: Int
    let size: CGFloat
    let cornerRadius: CGFloat
    let dayFont: Font
    let monthFont: Font
    let backgroundOpacity: Double
    var isMinimal: Bool = false

    var body: some View {
        VStack(spacing: 1) {
            Text(date, format: .dateTime.month(.abbreviated))
                .font(monthFont)
                .textCase(.uppercase)
                .foregroundStyle(isMinimal ? Color.secondary : Color.orange)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .padding(.horizontal, 4)

            Text(String(day))
                .font(dayFont)
                .monospacedDigit()
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(width: size, height: size)
        .background(
            (isMinimal ? Color.secondary.opacity(0.12) : Color.orange.opacity(backgroundOpacity)),
            in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        )
    }
}

struct ThisDayInHistoryBannerCard: View {
    let snapshot: ThisDayInHistorySnapshot
    let showSiteIcons: Bool
    var isMinimal: Bool = false

    var body: some View {
        if isMinimal {
            minimalContent
        } else {
            vividContent
        }
    }

    private var minimalContent: some View {
        HStack(spacing: 12) {
            ThisDayCalendarBadge(
                date: snapshot.referenceDate,
                day: snapshot.day,
                size: 40,
                cornerRadius: 10,
                dayFont: .headline.bold(),
                monthFont: .caption2.weight(.semibold),
                backgroundOpacity: 0.12,
                isMinimal: true
            )

            VStack(alignment: .leading, spacing: 2) {
                Text("This Day in History")
                    .font(.headline)
                    .foregroundStyle(.primary)

                Text("\(snapshot.yearCount) earlier years · \(snapshot.totalRecords) records")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            Spacer(minLength: 4)

            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private var vividContent: some View {
        HStack(spacing: 14) {
            ThisDayCalendarBadge(
                date: snapshot.referenceDate,
                day: snapshot.day,
                size: 54,
                cornerRadius: 14,
                dayFont: .title2.bold(),
                monthFont: .caption2.weight(.bold),
                backgroundOpacity: 0.14,
                isMinimal: false
            )

            VStack(alignment: .leading, spacing: 4) {
                Text("This Day in History")
                    .font(.headline)
                    .foregroundStyle(.primary)

                Text("\(snapshot.yearCount) earlier years · \(snapshot.totalRecords) records")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                if !snapshot.previewURLs.isEmpty {
                    HStack(spacing: -6) {
                        ForEach(Array(snapshot.previewURLs.prefix(4).enumerated()), id: \.offset) { _, urlString in
                            let host = FastURLHost.extractLowercasedHost(from: urlString) ?? ""
                            ReviewFaviconBadge(
                                urlString: urlString,
                                host: host,
                                size: 22,
                                cornerRadius: 6,
                                showSiteIcons: showSiteIcons,
                                darkSurface: false
                            )
                        }
                    }
                    .padding(.top, 2)
                }
            }

            Spacer(minLength: 4)

            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(14)
        .background(
            LinearGradient(
                colors: [Color.orange.opacity(0.14), Color.yellow.opacity(0.06)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.24), lineWidth: 1)
        )
    }
}

struct ThisDayInHistoryView: View {
    @Environment(\.openURL) private var openURL
    @AppStorage("show_site_icons") private var showSiteIcons = true
    @AppStorage("show_history_time") private var showHistoryTime = true
    @AppStorage("minimal_review_style") private var minimalReviewStyle = false

    let snapshot: ThisDayInHistorySnapshot
    var onCopyURL: (String) -> Void = { _ in }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerHero

                if snapshot.isEmpty {
                    ContentUnavailableView(
                        "No Memories for This Day",
                        systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90",
                        description: Text("There are no saved records from this calendar date in earlier years.")
                    )
                    .padding(.top, 40)
                } else {
                    VStack(alignment: .leading, spacing: 24) {
                        ForEach(snapshot.sections) { section in
                            timelineYearSection(section)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 16)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("This Day in History")
#if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
#endif
    }

    private var headerHero: some View {
        HStack(spacing: 16) {
            ThisDayCalendarBadge(
                date: snapshot.referenceDate,
                day: snapshot.day,
                size: 66,
                cornerRadius: 18,
                dayFont: .system(size: 32, weight: .heavy, design: .rounded),
                monthFont: .caption.weight(.bold),
                backgroundOpacity: 0.16,
                isMinimal: minimalReviewStyle
            )

            VStack(alignment: .leading, spacing: 4) {
                Text(snapshot.referenceDate, format: .dateTime.month(.wide).day())
                    .font(.title2.bold())
                Text("\(snapshot.yearCount) earlier years · \(snapshot.totalRecords) saved records · \(snapshot.totalVisits) visits")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer()
        }
        .padding(16)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(
                    minimalReviewStyle ? Color.primary.opacity(0.08) : Color.orange.opacity(0.22),
                    lineWidth: 1
                )
        )
    }

    private func timelineYearSection(_ section: ThisDayYearSection) -> some View {
        let accentColor: Color = minimalReviewStyle ? .secondary : .orange
        return HStack(alignment: .top, spacing: 14) {
            // Vertical timeline rail
            VStack(spacing: 6) {
                Circle()
                    .fill(accentColor)
                    .frame(width: 10, height: 10)
                    .overlay(
                        Circle()
                            .stroke(accentColor.opacity(minimalReviewStyle ? 0.18 : 0.28), lineWidth: 4)
                    )
                    .padding(.top, 5)

                Rectangle()
                    .fill(accentColor.opacity(0.22))
                    .frame(width: 2)
                    .frame(maxHeight: .infinity)
            }
            .frame(width: 16)

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(yearsAgoTitle(yearsAgo: section.yearsAgo, year: section.year))
                        .font(.headline)
                    Spacer()
                    Text("\(section.records.count) records")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                VStack(spacing: 8) {
                    ForEach(section.records) { record in
                        timelineRecordRow(record)
                    }
                }
            }
        }
    }

    private func timelineRecordRow(_ record: ThisDayRecord) -> some View {
        Button {
            openRecordInBrowser(record)
        } label: {
            HStack(alignment: .center, spacing: 10) {
                ReviewFaviconBadge(
                    urlString: record.url,
                    host: record.host,
                    size: 30,
                    cornerRadius: 8,
                    showSiteIcons: showSiteIcons,
                    darkSurface: false
                )

                VStack(alignment: .leading, spacing: 3) {
                    Text(record.displayTitle)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        if showHistoryTime {
                            Text(
                                record.visitedAt,
                                format: Date.FormatStyle()
                                    .hour(.twoDigits(amPM: .omitted))
                                    .minute(.twoDigits)
                                    .second(.twoDigits)
                            )
                            .monospacedDigit()
                        }
                        if !record.host.isEmpty {
                            Text(record.host)
                                .lineLimit(1)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer(minLength: 4)

                if record.visitCount > 1 {
                    Text("\(record.visitCount)×")
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                }
            }
            .padding(12)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.75)
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let webURL = normalizedWebURL(from: record.url) {
                Button {
                    openURL(webURL)
                } label: {
                    Label("Open in Browser", systemImage: "safari")
                }
            }
            if let archiveURL = InternetArchiveURLBuilder.waybackURL(for: record.url) {
                Button {
                    openURL(archiveURL)
                } label: {
                    Label("Open in Internet Archive", systemImage: "clock.arrow.circlepath")
                }
            }
            Button {
                onCopyURL(record.url)
            } label: {
                Label("Copy Full URL", systemImage: "doc.on.doc")
            }
        }
    }

    private func yearsAgoTitle(yearsAgo: Int, year: Int) -> String {
        if yearsAgo == 1 {
            return String(localized: "1 year ago · \(String(year))")
        }
        return String(localized: "\(yearsAgo) years ago · \(String(year))")
    }

    private func openRecordInBrowser(_ record: ThisDayRecord) {
        guard let url = normalizedWebURL(from: record.url) else { return }
        openURL(url)
    }

    private func normalizedWebURL(from rawURL: String) -> URL? {
        guard let url = URL(string: rawURL),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        return url
    }
}
