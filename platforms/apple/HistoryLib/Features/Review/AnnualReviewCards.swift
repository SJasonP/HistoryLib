import Charts
import SwiftUI

struct AnnualReviewGlassPanel<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(18)
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color.white.opacity(0.11))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
            )
    }
}

struct AnnualReviewCoverCard: View {
    let report: AnnualReviewReport

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Annual Review")
                        .font(.subheadline.weight(.semibold))
                        .textCase(.uppercase)
                        .tracking(1.4)
                        .foregroundStyle(.white.opacity(0.76))

                    Text(String(report.year))
                        .font(.system(size: 64, weight: .heavy, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .contentTransition(.numericText())
                }

                AnnualReviewGlassPanel {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Total Visits")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white.opacity(0.75))

                        Text(report.totalVisits.formatted())
                            .font(.system(size: 46, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white)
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
                    .foregroundStyle(.white.opacity(0.68))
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
        .foregroundStyle(isPositive ? Color.green.opacity(0.95) : Color.orange.opacity(0.95))
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.black.opacity(0.24), in: Capsule())
    }

    private func statTile(title: LocalizedStringKey, value: String, icon: String) -> some View {
        AnnualReviewGlassPanel {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: icon)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.8))
                Text(value)
                    .font(.title3.bold())
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct AnnualReviewRhythmCard: View {
    let report: AnnualReviewReport

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Browsing Rhythm")
                        .font(.subheadline.weight(.semibold))
                        .textCase(.uppercase)
                        .tracking(1.4)
                        .foregroundStyle(.white.opacity(0.76))

                    HStack(spacing: 10) {
                        Image(systemName: report.dominantBucket.systemImage)
                            .font(.title2)
                            .foregroundStyle(.yellow)
                        Text(report.dominantBucket.localizedPersonaTitle)
                            .font(.title.bold())
                            .foregroundStyle(.white)
                    }

                    Text("Peak hour: \(formattedHour(report.peakHour))")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.82))
                }

                AnnualReviewGlassPanel {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Visits by Hour of Day")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.85))

                        Chart(report.hourlyVisits) { item in
                            BarMark(
                                x: .value("Hour", item.hour),
                                y: .value("Visits", item.visits)
                            )
                            .foregroundStyle(
                                item.hour == report.peakHour
                                    ? Color.yellow
                                    : Color.white.opacity(0.72)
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
                                            .foregroundStyle(.white.opacity(0.7))
                                    }
                                }
                            }
                        }
                        .chartYAxis(.hidden)
                        .frame(height: 170)
                    }
                }

                AnnualReviewGlassPanel {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Weekday vs. Weekend")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.85))

                        GeometryReader { geo in
                            let width = max(geo.size.width, 1)
                            let weekdayWidth = width * report.weekdayShare
                            HStack(spacing: 3) {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color.cyan.opacity(0.9))
                                    .frame(width: max(weekdayWidth - 1.5, 4))
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color.orange.opacity(0.9))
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
                                Circle().fill(Color.cyan).frame(width: 8, height: 8)
                            }
                            .foregroundStyle(.white.opacity(0.88))

                            Spacer()

                            Label {
                                Text("Weekends · \(Int((report.weekendShare * 100).rounded()))%")
                                    .font(.caption.weight(.medium))
                                    .monospacedDigit()
                            } icon: {
                                Circle().fill(Color.orange).frame(width: 8, height: 8)
                            }
                            .foregroundStyle(.white.opacity(0.88))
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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Peak Moments")
                        .font(.subheadline.weight(.semibold))
                        .textCase(.uppercase)
                        .tracking(1.4)
                        .foregroundStyle(.white.opacity(0.76))

                    if let peakMonth = report.peakMonth {
                        Text(monthName(peakMonth))
                            .font(.system(size: 40, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                    } else {
                        Text(String(report.year))
                            .font(.system(size: 40, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                    }

                    Text("Your most active month of the year")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.8))
                }

                AnnualReviewGlassPanel {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Activity by Month")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.85))

                        Chart(report.monthlyVisits) { item in
                            BarMark(
                                x: .value("Month", shortMonthLabel(item.month)),
                                y: .value("Visits", item.visits)
                            )
                            .foregroundStyle(
                                item.month == report.peakMonth
                                    ? Color.mint
                                    : Color.white.opacity(0.68)
                            )
                            .cornerRadius(5)
                        }
                        .chartXAxis {
                            AxisMarks { _ in
                                AxisValueLabel()
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.72))
                            }
                        }
                        .chartYAxis(.hidden)
                        .frame(height: 170)
                    }
                }

                if let busiest = report.busiestDay {
                    AnnualReviewGlassPanel {
                        HStack(spacing: 14) {
                            Image(systemName: "sparkles")
                                .font(.title2)
                                .foregroundStyle(.mint)
                                .frame(width: 40, height: 40)
                                .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                            VStack(alignment: .leading, spacing: 4) {
                                Text("Busiest Day")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white.opacity(0.72))
                                Text(busiest.date, format: .dateTime.year().month().day())
                                    .font(.headline.bold())
                                    .foregroundStyle(.white)
                                Text("\(busiest.visits.formatted()) visits · \(busiest.savedRecords.formatted()) saved records")
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.white.opacity(0.82))
                            }
                            Spacer()
                        }
                    }
                }

                AnnualReviewGlassPanel {
                    HStack(spacing: 14) {
                        Image(systemName: "flame.fill")
                            .font(.title2)
                            .foregroundStyle(.orange)
                            .frame(width: 40, height: 40)
                            .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Longest Streak")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.72))
                            Text("\(report.longestStreakDays) consecutive days")
                                .font(.headline.bold())
                                .monospacedDigit()
                                .foregroundStyle(.white)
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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Top Sites")
                        .font(.subheadline.weight(.semibold))
                        .textCase(.uppercase)
                        .tracking(1.4)
                        .foregroundStyle(.white.opacity(0.76))

                    Text("Your most visited places")
                        .font(.title.bold())
                        .foregroundStyle(.white)

                    Text("Ranked by visits")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.72))
                }

                if let leader = report.topSites.first {
                    AnnualReviewGlassPanel {
                        HStack(spacing: 14) {
                            ReviewFaviconBadge(
                                urlString: leader.sampleURL,
                                host: leader.host,
                                size: 48,
                                cornerRadius: 14,
                                showSiteIcons: showSiteIcons,
                                darkSurface: true
                            )
                            VStack(alignment: .leading, spacing: 4) {
                                Text("#1")
                                    .font(.caption.weight(.heavy))
                                    .foregroundStyle(.yellow)
                                Text(leader.host)
                                    .font(.title3.bold())
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Text("\(leader.visits.formatted()) visits · \(leader.activeDays.formatted()) active days")
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.white.opacity(0.82))
                            }
                            Spacer()
                        }
                    }

                    let maxVisits = max(leader.visits, 1)
                    if report.topSites.count > 1 {
                        AnnualReviewGlassPanel {
                            VStack(spacing: 14) {
                                ForEach(Array(report.topSites.dropFirst().enumerated()), id: \.element.id) { offset, site in
                                    let rank = offset + 2
                                    let ratio = CGFloat(site.visits) / CGFloat(maxVisits)
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack(spacing: 10) {
                                            Text("#\(rank)")
                                                .font(.caption.weight(.bold))
                                                .monospacedDigit()
                                                .foregroundStyle(.white.opacity(0.7))
                                                .frame(width: 24, alignment: .leading)

                                            ReviewFaviconBadge(
                                                urlString: site.sampleURL,
                                                host: site.host,
                                                size: 26,
                                                cornerRadius: 7,
                                                showSiteIcons: showSiteIcons,
                                                darkSurface: true
                                            )

                                            Text(site.host)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.white)
                                                .lineLimit(1)

                                            Spacer()

                                            Text(site.visits.formatted())
                                                .font(.subheadline.weight(.semibold))
                                                .monospacedDigit()
                                                .foregroundStyle(.white.opacity(0.88))
                                        }

                                        GeometryReader { geo in
                                            ZStack(alignment: .leading) {
                                                Capsule()
                                                    .fill(Color.white.opacity(0.12))
                                                Capsule()
                                                    .fill(Color.white.opacity(0.78))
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
                    AnnualReviewGlassPanel {
                        Text("No site data.")
                            .foregroundStyle(.white.opacity(0.8))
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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Visits by Browser")
                        .font(.subheadline.weight(.semibold))
                        .textCase(.uppercase)
                        .tracking(1.4)
                        .foregroundStyle(.white.opacity(0.76))

                    Text("How you browsed")
                        .font(.title.bold())
                        .foregroundStyle(.white)

                    Text("Ranked by visits")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.72))
                }

                AnnualReviewGlassPanel {
                    VStack(spacing: 16) {
                        ForEach(report.browserBreakdown) { entry in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(entry.browser)
                                        .font(.headline)
                                        .foregroundStyle(.white)
                                    Spacer()
                                    Text("\(Int((entry.share * 100).rounded()))%")
                                        .font(.subheadline.weight(.bold))
                                        .monospacedDigit()
                                        .foregroundStyle(.white)
                                }

                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Capsule()
                                            .fill(Color.white.opacity(0.14))
                                        Capsule()
                                            .fill(Color.cyan.opacity(0.88))
                                            .frame(width: max(geo.size.width * entry.share, 8))
                                    }
                                }
                                .frame(height: 8)

                                Text("\(entry.visits.formatted()) visits")
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.white.opacity(0.74))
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
