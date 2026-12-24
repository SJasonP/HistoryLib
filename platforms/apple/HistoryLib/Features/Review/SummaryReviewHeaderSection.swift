import SwiftData
import SwiftUI

struct SummaryReviewHeaderSection: View {
    @Environment(\.modelContext) private var modelContext
    @AppStorage("show_site_icons") private var showSiteIcons = true

    let refreshKey: String
    var onCopyURL: (String) -> Void = { _ in }

    @State private var availableYears: [Int] = []
    @State private var thisDaySnapshot: ThisDayInHistorySnapshot?
    @State private var showingAnnualReview = false

    private var showsAnnualReviewCard: Bool {
        HistoryReviewFeatureFlags.annualReviewEnabled && !availableYears.isEmpty
    }

    private var showsThisDayCard: Bool {
        HistoryReviewFeatureFlags.thisDayInHistoryEnabled
            && thisDaySnapshot?.isEmpty == false
    }

    var body: some View {
        Group {
            if showsAnnualReviewCard || showsThisDayCard {
                Section {
                    VStack(spacing: 12) {
                        if showsAnnualReviewCard, let defaultYear = availableYears.first {
                            Button {
                                showingAnnualReview = true
                            } label: {
                                annualReviewBanner(year: defaultYear, yearCount: availableYears.count)
                            }
                            .buttonStyle(.plain)
                        }

                        if showsThisDayCard, let thisDaySnapshot {
                            NavigationLink {
                                ThisDayInHistoryView(
                                    snapshot: thisDaySnapshot,
                                    onCopyURL: onCopyURL
                                )
                            } label: {
                                ThisDayInHistoryBannerCard(
                                    snapshot: thisDaySnapshot,
                                    showSiteIcons: showSiteIcons
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }
        }
        .task(id: refreshKey) {
            await loadReviewPreviews()
        }
#if os(iOS)
        .fullScreenCover(isPresented: $showingAnnualReview) {
            if let defaultYear = availableYears.first {
                AnnualReviewView(initialYear: defaultYear, availableYears: availableYears)
            }
        }
#else
        .sheet(isPresented: $showingAnnualReview) {
            if let defaultYear = availableYears.first {
                AnnualReviewView(initialYear: defaultYear, availableYears: availableYears)
            }
        }
#endif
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

            Image(systemName: "play.circle.fill")
                .font(.system(size: 36))
                .foregroundStyle(.white.opacity(0.92))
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

    @MainActor
    private func loadReviewPreviews() async {
        guard HistoryReviewFeatureFlags.anyReviewFeatureEnabled else {
            availableYears = []
            thisDaySnapshot = nil
            return
        }

        let container = modelContext.container
        async let yearsTask: [Int] = {
            guard HistoryReviewFeatureFlags.annualReviewEnabled else { return [] }
            let builder = AnnualReviewBuilder(modelContainer: container)
            return (try? await builder.availableYears()) ?? []
        }()

        async let thisDayTask: ThisDayInHistorySnapshot? = {
            guard HistoryReviewFeatureFlags.thisDayInHistoryEnabled else { return nil }
            let loader = ThisDayInHistoryLoader(modelContainer: container)
            return try? await loader.load()
        }()

        let (years, thisDay) = await (yearsTask, thisDayTask)
        guard !Task.isCancelled else { return }
        availableYears = years
        thisDaySnapshot = thisDay
    }
}
