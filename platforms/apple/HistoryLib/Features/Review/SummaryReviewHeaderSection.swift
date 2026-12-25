import SwiftUI

struct SummaryReviewHeaderSection: View {
    @AppStorage("show_site_icons") private var showSiteIcons = true
    @AppStorage("minimal_review_style") private var minimalReviewStyle = false

    let availableYears: [Int]
    let defaultReviewYear: Int?
    let thisDaySnapshot: ThisDayInHistorySnapshot?
    var onOpenAnnualReview: () -> Void
    var onOpenThisDay: () -> Void

    private var showsAnnualReviewCard: Bool {
        HistoryReviewFeatureFlags.isAnnualReviewVisible() && defaultReviewYear != nil
    }

    private var showsThisDayCard: Bool {
        HistoryReviewFeatureFlags.thisDayInHistoryEnabled
            && thisDaySnapshot?.isEmpty == false
    }

    var body: some View {
        if showsAnnualReviewCard || showsThisDayCard {
            Section {
                if showsAnnualReviewCard, let defaultYear = defaultReviewYear {
                    if minimalReviewStyle {
                        Button {
                            onOpenAnnualReview()
                        } label: {
                            minimalAnnualReviewRow(year: defaultYear, yearCount: availableYears.count)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button {
                            onOpenAnnualReview()
                        } label: {
                            annualReviewBanner(year: defaultYear, yearCount: availableYears.count)
                        }
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                }

                if showsThisDayCard, let thisDaySnapshot {
                    if minimalReviewStyle {
                        Button {
                            onOpenThisDay()
                        } label: {
                            ThisDayInHistoryBannerCard(
                                snapshot: thisDaySnapshot,
                                showSiteIcons: showSiteIcons,
                                isMinimal: true
                            )
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button {
                            onOpenThisDay()
                        } label: {
                            ThisDayInHistoryBannerCard(
                                snapshot: thisDaySnapshot,
                                showSiteIcons: showSiteIcons,
                                isMinimal: false
                            )
                        }
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                }
            }
        }
    }

    private func minimalAnnualReviewRow(year: Int, yearCount: Int) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "calendar")
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 40, height: 40)
                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text("Annual Review")
                    .font(.headline)
                    .foregroundStyle(.primary)

                if yearCount > 1 {
                    Text("\(String(year)) in History · \(yearCount) years")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                } else {
                    Text("\(String(year)) in History")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            Spacer(minLength: 4)

            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private func annualReviewBanner(year: Int, yearCount: Int) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.yellow)
                    Text("Annual Review")
                        .font(.caption.weight(.bold))
                        .textCase(.uppercase)
                        .tracking(1.1)
                        .foregroundStyle(.white.opacity(0.82))
                }

                Text("\(String(year)) in History")
                    .font(.title2.bold())
                    .foregroundStyle(.white)

                if yearCount > 1 {
                    Text("Explore your browsing rhythm, peak days, and top sites across \(yearCount) years")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.82))
                        .lineLimit(2)
                } else {
                    Text("Explore your browsing rhythm, peak days, and top sites")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.82))
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 6)

            Image(systemName: "arrow.up.right")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(Color.white.opacity(0.18), in: Circle())
                .overlay(
                    Circle()
                        .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.75)
                )
        }
        .padding(18)
        .background {
            if #available(iOS 18.0, macOS 15.0, *) {
                MeshGradient(
                    width: 3,
                    height: 2,
                    points: [
                        [0.0, 0.0], [0.5, 0.0], [1.0, 0.0],
                        [0.0, 1.0], [0.5, 1.0], [1.0, 1.0]
                    ],
                    colors: [
                        Color(red: 0.14, green: 0.16, blue: 0.44),
                        Color(red: 0.34, green: 0.17, blue: 0.54),
                        Color(red: 0.12, green: 0.36, blue: 0.56),
                        Color(red: 0.10, green: 0.11, blue: 0.28),
                        Color(red: 0.24, green: 0.14, blue: 0.40),
                        Color(red: 0.09, green: 0.28, blue: 0.44)
                    ]
                )
            } else {
                LinearGradient(
                    colors: [
                        Color(red: 0.14, green: 0.16, blue: 0.44),
                        Color(red: 0.34, green: 0.17, blue: 0.54),
                        Color(red: 0.12, green: 0.36, blue: 0.56)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
        )
    }
}
