import Charts
import SwiftUI

struct AnnualReviewPalette {
    let isMinimal: Bool

    var primaryText: Color {
        isMinimal ? .primary : .white
    }

    var secondaryText: Color {
        isMinimal ? .secondary : .white.opacity(0.76)
    }

    var mutedText: Color {
        isMinimal ? .secondary : .white.opacity(0.68)
    }

    var strongSecondaryText: Color {
        isMinimal ? .primary.opacity(0.82) : .white.opacity(0.85)
    }

    var panelFill: Color {
        if isMinimal {
#if os(macOS)
            return Color(nsColor: .controlBackgroundColor)
#else
            return Color(uiColor: .secondarySystemGroupedBackground)
#endif
        }
        return Color.white.opacity(0.11)
    }

    var panelBorder: Color {
        isMinimal ? Color.primary.opacity(0.08) : Color.white.opacity(0.18)
    }

    var badgeFill: Color {
        isMinimal ? Color.secondary.opacity(0.12) : Color.white.opacity(0.14)
    }

    var trackFill: Color {
        isMinimal ? Color.secondary.opacity(0.16) : Color.white.opacity(0.14)
    }

    var barDefault: Color {
        isMinimal ? Color.secondary.opacity(0.45) : Color.white.opacity(0.70)
    }

    var barHighlight: Color {
        isMinimal ? Color.accentColor : Color.yellow
    }

    var peakMonthHighlight: Color {
        isMinimal ? Color.accentColor : Color.mint
    }

    var weekdayBar: Color {
        isMinimal ? Color.accentColor : Color.cyan.opacity(0.9)
    }

    var weekendBar: Color {
        isMinimal ? Color.secondary.opacity(0.5) : Color.orange.opacity(0.9)
    }

    var iconAccent: Color {
        isMinimal ? Color.secondary : Color.yellow
    }

    var positiveDelta: Color {
        isMinimal ? Color.green : Color.green.opacity(0.95)
    }

    var negativeDelta: Color {
        isMinimal ? Color.orange : Color.orange.opacity(0.95)
    }

    var deltaPillBackground: Color {
        isMinimal ? Color.secondary.opacity(0.12) : Color.black.opacity(0.24)
    }
}

struct AnnualReviewGlassPanel<Content: View>: View {
    var isMinimal: Bool = false
    @ViewBuilder let content: Content

    var body: some View {
        let palette = AnnualReviewPalette(isMinimal: isMinimal)
        content
            .padding(18)
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(palette.panelFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(palette.panelBorder, lineWidth: 1)
            )
    }
}

struct AnnualReviewCoverCard: View {
    let report: AnnualReviewReport
    var isMinimal: Bool = false

    private var palette: AnnualReviewPalette { AnnualReviewPalette(isMinimal: isMinimal) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Annual Review")
                        .font(.subheadline.weight(.semibold))
                        .textCase(.uppercase)
                        .tracking(1.4)
                        .foregroundStyle(palette.secondaryText)

                    Text(String(report.year))
                        .font(.system(size: 64, weight: .heavy, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(palette.primaryText)
                        .contentTransition(.numericText())
                }

                AnnualReviewGlassPanel(isMinimal: isMinimal) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Total Visits")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(palette.secondaryText)

                        Text(report.totalVisits.formatted())
                            .font(.system(size: 46, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(palette.primaryText)
                            .contentTransition(.numericText())

                        if let comparison = report.comparison, let delta = comparison.visitsDeltaPercent {
                            comparisonBadge(delta: delta, previousYear: comparison.previousYear)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    statTile(
                        title: "Saved Records",
                        value: report.savedRecords.formatted(),
                        icon: "doc.text.fill"
                    )
                    statTile(
                        title: "Active Days",
                        value: "\(report.activeDays.formatted()) / \(report.daysInYear)",
                        icon: "calendar"
                    )
                    statTile(
                        title: "Unique Domains",
                        value: report.uniqueDomains.formatted(),
                        icon: "globe"
                    )
                    statTile(
                        title: "Longest Streak",
                        value: String(localized: "\(report.longestStreakDays) days"),
                        icon: "flame.fill"
                    )
                }

                Text("Saved records count history entries. Visit totals use each entry's stored visit count, so they can be higher.")
                    .font(.caption)
                    .foregroundStyle(palette.mutedText)
                    .padding(.top, 2)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        .scrollIndicators(.hidden)
    }

    private func comparisonBadge(delta: Double, previousYear: Int) -> some View {
        let rounded = Int(delta.rounded())
        let isPositive = rounded >= 0
        let symbol = isPositive ? "arrow.up.right" : "arrow.down.right"
        let formattedDelta = isPositive ? "+\(rounded)%" : "\(rounded)%"

        return HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.caption.weight(.bold))
            Text("\(formattedDelta) vs \(String(previousYear))")
                .font(.footnote.weight(.semibold))
                .monospacedDigit()
        }
        .foregroundStyle(isPositive ? palette.positiveDelta : palette.negativeDelta)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(palette.deltaPillBackground, in: Capsule())
    }

    private func statTile(title: LocalizedStringKey, value: String, icon: String) -> some View {
        AnnualReviewGlassPanel(isMinimal: isMinimal) {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: icon)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(palette.secondaryText)
                Text(value)
                    .font(.title3.bold())
                    .monospacedDigit()
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text(title)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct AnnualReviewRhythmCard: View {
    let report: AnnualReviewReport
    var isMinimal: Bool = false

    private var palette: AnnualReviewPalette { AnnualReviewPalette(isMinimal: isMinimal) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Browsing Rhythm")
                        .font(.subheadline.weight(.semibold))
                        .textCase(.uppercase)
                        .tracking(1.4)
                        .foregroundStyle(palette.secondaryText)

                    HStack(spacing: 10) {
                        Image(systemName: report.dominantBucket.systemImage)
                            .font(.title2)
                            .foregroundStyle(palette.iconAccent)
                        Text(report.dominantBucket.localizedPersonaTitle)
                            .font(.title.bold())
                            .foregroundStyle(palette.primaryText)
                    }

                    Text("Peak hour: \(formattedHour(report.peakHour))")
                        .font(.subheadline)
                        .foregroundStyle(palette.strongSecondaryText)
                }

                AnnualReviewGlassPanel(isMinimal: isMinimal) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Visits by Hour of Day")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.strongSecondaryText)

                        Chart(report.hourlyVisits) { item in
                            BarMark(
                                x: .value("Hour", item.hour),
                                y: .value("Visits", item.visits)
                            )
                            .foregroundStyle(
                                item.hour == report.peakHour
                                    ? palette.barHighlight
                                    : palette.barDefault
                            )
                            .cornerRadius(4)
                        }
                        .chartXScale(domain: 0...23)
                        .chartXAxis {
                            AxisMarks(values: [0, 6, 12, 18, 23]) { value in
                                AxisValueLabel {
                                    if let hour = value.as(Int.self) {
                                        Text(String(format: "%02d", hour))
                                            .font(.caption2)
                                            .foregroundStyle(palette.mutedText)
                                    }
                                }
                            }
                        }
                        .chartYAxis(.hidden)
                        .frame(height: 170)
                    }
                }

                AnnualReviewGlassPanel(isMinimal: isMinimal) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Weekday vs. Weekend")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.strongSecondaryText)

                        GeometryReader { geo in
                            let width = max(geo.size.width, 1)
                            let weekdayWidth = width * report.weekdayShare
                            HStack(spacing: 3) {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(palette.weekdayBar)
                                    .frame(width: max(weekdayWidth - 1.5, 4))
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(palette.weekendBar)
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .frame(height: 14)

                        HStack {
                            Label {
                                Text("Weekdays · \(Int((report.weekdayShare * 100).rounded()))%")
                                    .font(.caption.weight(.medium))
                                    .monospacedDigit()
                            } icon: {
                                Circle().fill(palette.weekdayBar).frame(width: 8, height: 8)
                            }
                            .foregroundStyle(palette.strongSecondaryText)

                            Spacer()

                            Label {
                                Text("Weekends · \(Int((report.weekendShare * 100).rounded()))%")
                                    .font(.caption.weight(.medium))
                                    .monospacedDigit()
                            } icon: {
                                Circle().fill(palette.weekendBar).frame(width: 8, height: 8)
                            }
                            .foregroundStyle(palette.strongSecondaryText)
                        }
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        .scrollIndicators(.hidden)
    }

    private func formattedHour(_ hour: Int) -> String {
        String(format: "%02d:00 – %02d:59", hour, hour)
    }
}

struct AnnualReviewPeaksCard: View {
    let report: AnnualReviewReport
    var isMinimal: Bool = false

    private var palette: AnnualReviewPalette { AnnualReviewPalette(isMinimal: isMinimal) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Peak Moments")
                        .font(.subheadline.weight(.semibold))
                        .textCase(.uppercase)
                        .tracking(1.4)
                        .foregroundStyle(palette.secondaryText)

                    if let peakMonth = report.peakMonth {
                        Text(monthName(peakMonth))
                            .font(.system(size: 40, weight: .bold, design: .rounded))
                            .foregroundStyle(palette.primaryText)
                    } else {
                        Text(String(report.year))
                            .font(.system(size: 40, weight: .bold, design: .rounded))
                            .foregroundStyle(palette.primaryText)
                    }

                    Text("Your most active month of the year")
                        .font(.subheadline)
                        .foregroundStyle(palette.strongSecondaryText)
                }

                AnnualReviewGlassPanel(isMinimal: isMinimal) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Activity by Month")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.strongSecondaryText)

                        Chart(report.monthlyVisits) { item in
                            BarMark(
                                x: .value("Month", shortMonthLabel(item.month)),
                                y: .value("Visits", item.visits)
                            )
                            .foregroundStyle(
                                item.month == report.peakMonth
                                    ? palette.peakMonthHighlight
                                    : palette.barDefault
                            )
                            .cornerRadius(5)
                        }
                        .chartXAxis {
                            AxisMarks { _ in
                                AxisValueLabel()
                                    .font(.caption2)
                                    .foregroundStyle(palette.mutedText)
                            }
                        }
                        .chartYAxis(.hidden)
                        .frame(height: 170)
                    }
                }

                if let busiest = report.busiestDay {
                    AnnualReviewGlassPanel(isMinimal: isMinimal) {
                        HStack(spacing: 14) {
                            Image(systemName: "sparkles")
                                .font(.title2)
                                .foregroundStyle(palette.peakMonthHighlight)
                                .frame(width: 40, height: 40)
                                .background(palette.badgeFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                            VStack(alignment: .leading, spacing: 4) {
                                Text("Busiest Day")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(palette.secondaryText)
                                Text(busiest.date, format: .dateTime.year().month().day())
                                    .font(.headline.bold())
                                    .foregroundStyle(palette.primaryText)
                                Text("\(busiest.visits.formatted()) visits · \(busiest.savedRecords.formatted()) saved records")
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(palette.strongSecondaryText)
                            }
                            Spacer()
                        }
                    }
                }

                AnnualReviewGlassPanel(isMinimal: isMinimal) {
                    HStack(spacing: 14) {
                        Image(systemName: "flame.fill")
                            .font(.title2)
                            .foregroundStyle(isMinimal ? Color.secondary : Color.orange)
                            .frame(width: 40, height: 40)
                            .background(palette.badgeFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Longest Streak")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(palette.secondaryText)
                            Text("\(report.longestStreakDays) consecutive days")
                                .font(.headline.bold())
                                .monospacedDigit()
                                .foregroundStyle(palette.primaryText)
                        }
                        Spacer()
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        .scrollIndicators(.hidden)
    }

    private func monthName(_ month: Int) -> String {
        var comps = DateComponents()
        comps.year = report.year
        comps.month = month
        comps.day = 1
        guard let date = Calendar.current.date(from: comps) else {
            return String(month)
        }
        return date.formatted(.dateTime.month(.wide))
    }

    private func shortMonthLabel(_ month: Int) -> String {
        let symbols = Calendar.current.veryShortStandaloneMonthSymbols
        guard month >= 1, month <= symbols.count else { return "\(month)" }
        return symbols[month - 1]
    }
}

struct AnnualReviewTopSitesCard: View {
    let report: AnnualReviewReport
    let showSiteIcons: Bool
    var isMinimal: Bool = false

    private var palette: AnnualReviewPalette { AnnualReviewPalette(isMinimal: isMinimal) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Top Sites")
                        .font(.subheadline.weight(.semibold))
                        .textCase(.uppercase)
                        .tracking(1.4)
                        .foregroundStyle(palette.secondaryText)

                    Text("Your most visited places")
                        .font(.title.bold())
                        .foregroundStyle(palette.primaryText)

                    Text("Ranked by visits")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }

                if let leader = report.topSites.first {
                    AnnualReviewGlassPanel(isMinimal: isMinimal) {
                        HStack(spacing: 14) {
                            ReviewFaviconBadge(
                                urlString: leader.sampleURL,
                                host: leader.host,
                                size: 48,
                                cornerRadius: 14,
                                showSiteIcons: showSiteIcons,
                                darkSurface: !isMinimal
                            )
                            VStack(alignment: .leading, spacing: 4) {
                                Text("#1")
                                    .font(.caption.weight(.heavy))
                                    .foregroundStyle(palette.iconAccent)
                                Text(leader.host)
                                    .font(.title3.bold())
                                    .foregroundStyle(palette.primaryText)
                                    .lineLimit(1)
                                Text("\(leader.visits.formatted()) visits · \(leader.activeDays.formatted()) active days")
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(palette.strongSecondaryText)
                            }
                            Spacer()
                        }
                    }

                    let maxVisits = max(leader.visits, 1)
                    if report.topSites.count > 1 {
                        AnnualReviewGlassPanel(isMinimal: isMinimal) {
                            VStack(spacing: 14) {
                                ForEach(Array(report.topSites.dropFirst().enumerated()), id: \.element.id) { offset, site in
                                    let rank = offset + 2
                                    let ratio = CGFloat(site.visits) / CGFloat(maxVisits)
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack(spacing: 10) {
                                            Text("#\(rank)")
                                                .font(.caption.weight(.bold))
                                                .monospacedDigit()
                                                .foregroundStyle(palette.secondaryText)
                                                .frame(width: 24, alignment: .leading)

                                            ReviewFaviconBadge(
                                                urlString: site.sampleURL,
                                                host: site.host,
                                                size: 26,
                                                cornerRadius: 7,
                                                showSiteIcons: showSiteIcons,
                                                darkSurface: !isMinimal
                                            )

                                            Text(site.host)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(palette.primaryText)
                                                .lineLimit(1)

                                            Spacer()

                                            Text(site.visits.formatted())
                                                .font(.subheadline.weight(.semibold))
                                                .monospacedDigit()
                                                .foregroundStyle(palette.strongSecondaryText)
                                        }

                                        GeometryReader { geo in
                                            ZStack(alignment: .leading) {
                                                Capsule()
                                                    .fill(palette.trackFill)
                                                Capsule()
                                                    .fill(isMinimal ? Color.accentColor.opacity(0.75) : Color.white.opacity(0.78))
                                                    .frame(width: max(geo.size.width * ratio, 6))
                                            }
                                        }
                                        .frame(height: 6)
                                    }
                                }
                            }
                        }
                    }
                } else {
                    AnnualReviewGlassPanel(isMinimal: isMinimal) {
                        Text("No site data.")
                            .foregroundStyle(palette.secondaryText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        .scrollIndicators(.hidden)
    }
}

struct AnnualReviewBrowsersCard: View {
    let report: AnnualReviewReport
    var isMinimal: Bool = false

    private var palette: AnnualReviewPalette { AnnualReviewPalette(isMinimal: isMinimal) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Visits by Browser")
                        .font(.subheadline.weight(.semibold))
                        .textCase(.uppercase)
                        .tracking(1.4)
                        .foregroundStyle(palette.secondaryText)

                    Text("How you browsed")
                        .font(.title.bold())
                        .foregroundStyle(palette.primaryText)

                    Text("Ranked by visits")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }

                AnnualReviewGlassPanel(isMinimal: isMinimal) {
                    VStack(spacing: 16) {
                        ForEach(report.browserBreakdown) { entry in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(entry.browser)
                                        .font(.headline)
                                        .foregroundStyle(palette.primaryText)
                                    Spacer()
                                    Text("\(Int((entry.share * 100).rounded()))%")
                                        .font(.subheadline.weight(.bold))
                                        .monospacedDigit()
                                        .foregroundStyle(palette.primaryText)
                                }

                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Capsule()
                                            .fill(palette.trackFill)
                                        Capsule()
                                            .fill(palette.weekdayBar)
                                            .frame(width: max(geo.size.width * entry.share, 8))
                                    }
                                }
                                .frame(height: 8)

                                Text("\(entry.visits.formatted()) visits")
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(palette.secondaryText)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        .scrollIndicators(.hidden)
    }
}
