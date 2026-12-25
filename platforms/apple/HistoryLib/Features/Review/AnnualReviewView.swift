import SwiftData
import SwiftUI

struct AnnualReviewView: View {
    enum Slide: Int, Hashable, Identifiable {
        case cover
        case rhythm
        case peaks
        case topSites
        case browsers
        case poster

        var id: Int { rawValue }
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("show_site_icons") private var showSiteIcons = true
    @AppStorage("minimal_review_style") private var minimalReviewStyle = false

    let initialYear: Int
    let availableYears: [Int]

    @State private var selectedYear: Int
    @State private var report: AnnualReviewReport?
    @State private var isLoading = true
    @State private var currentSlideIndex = 0

    init(initialYear: Int, availableYears: [Int]) {
        self.initialYear = initialYear
        self.availableYears = availableYears
        _selectedYear = State(initialValue: initialYear)
    }

    private var palette: AnnualReviewPalette { AnnualReviewPalette(isMinimal: minimalReviewStyle) }

    private var slides: [Slide] {
        guard let report else { return [.cover] }
        var list: [Slide] = [.cover, .rhythm, .peaks, .topSites]
        if report.showsBrowserSlide {
            list.append(.browsers)
        }
        list.append(.poster)
        return list
    }

    private var activeSlide: Slide {
        let clamped = min(max(currentSlideIndex, 0), max(slides.count - 1, 0))
        return slides[clamped]
    }

    var body: some View {
        ZStack {
            slideBackground(for: activeSlide)
                .ignoresSafeArea()
                .animation(reduceMotion || minimalReviewStyle ? nil : .easeInOut(duration: 0.55), value: activeSlide)

            VStack(spacing: 0) {
                topChrome
                    .padding(.horizontal, 20)
                    .padding(.top, 14)
                    .padding(.bottom, 10)

                if isLoading {
                    Spacer()
                    ProgressView()
                        .tint(palette.primaryText)
                        .scaleEffect(1.2)
                    Text("Building your \(String(selectedYear)) review...")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryText)
                        .padding(.top, 12)
                    Spacer()
                } else if let report, !report.isEmpty {
                    slidePager(for: report)
                        .frame(maxWidth: 680)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    bottomNavigationBar
                        .frame(maxWidth: 680)
                        .padding(.horizontal, 24)
                        .padding(.top, 8)
                        .padding(.bottom, 18)
                } else {
                    Spacer()
                    ContentUnavailableView {
                        Label("No History for \(String(selectedYear))", systemImage: "calendar.badge.exclamationmark")
                            .foregroundStyle(palette.primaryText)
                    } description: {
                        Text("Choose another year or import more browsing history.")
                            .foregroundStyle(palette.secondaryText)
                    }
                    Spacer()
                }
            }
        }
        .preferredColorScheme(minimalReviewStyle ? nil : .dark)
#if os(macOS)
        .frame(minWidth: 560, idealWidth: 660, minHeight: 680, idealHeight: 760)
#endif
        .onKeyPress(.leftArrow) {
            goToPreviousSlide()
            return .handled
        }
        .onKeyPress(.rightArrow) {
            goToNextSlide()
            return .handled
        }
        .onKeyPress(.escape) {
            dismiss()
            return .handled
        }
        .task(id: selectedYear) {
            await loadReport(for: selectedYear)
        }
    }

    private var topChrome: some View {
        VStack(spacing: 14) {
            // Segmented story progress bar
            HStack(spacing: 5) {
                ForEach(Array(slides.enumerated()), id: \.offset) { index, _ in
                    Capsule()
                        .fill(
                            index <= currentSlideIndex
                                ? (minimalReviewStyle ? Color.primary : Color.white)
                                : (minimalReviewStyle ? Color.secondary.opacity(0.24) : Color.white.opacity(0.28))
                        )
                        .frame(height: 3.5)
                        .onTapGesture {
                            selectSlide(index)
                        }
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: currentSlideIndex)

            HStack {
                if availableYears.count > 1 {
                    Menu {
                        ForEach(availableYears, id: \.self) { year in
                            Button {
                                selectedYear = year
                            } label: {
                                if year == selectedYear {
                                    Label(String(year), systemImage: "checkmark")
                                } else {
                                    Text(String(year))
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(String(selectedYear))
                                .font(.subheadline.weight(.bold))
                                .monospacedDigit()
                            Image(systemName: "chevron.down")
                                .font(.caption2.weight(.bold))
                        }
                        .foregroundStyle(palette.primaryText)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(palette.badgeFill, in: Capsule())
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(String(selectedYear))
                        .font(.subheadline.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(palette.primaryText)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(palette.badgeFill, in: Capsule())
                }

                Spacer()

                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(palette.primaryText)
                        .frame(width: 34, height: 34)
                        .background(palette.badgeFill, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
        }
    }

    @ViewBuilder
    private func slidePager(for report: AnnualReviewReport) -> some View {
#if os(iOS)
        TabView(selection: $currentSlideIndex) {
            ForEach(Array(slides.enumerated()), id: \.offset) { index, slide in
                slideView(slide, report: report)
                    .tag(index)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
#else
        ZStack {
            slideView(activeSlide, report: report)
                .id(activeSlide)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98)))
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: activeSlide)
#endif
    }

    @ViewBuilder
    private func slideView(_ slide: Slide, report: AnnualReviewReport) -> some View {
        switch slide {
        case .cover:
            AnnualReviewCoverCard(report: report, isMinimal: minimalReviewStyle)
        case .rhythm:
            AnnualReviewRhythmCard(report: report, isMinimal: minimalReviewStyle)
        case .peaks:
            AnnualReviewPeaksCard(report: report, isMinimal: minimalReviewStyle)
        case .topSites:
            AnnualReviewTopSitesCard(report: report, showSiteIcons: showSiteIcons, isMinimal: minimalReviewStyle)
        case .browsers:
            AnnualReviewBrowsersCard(report: report, isMinimal: minimalReviewStyle)
        case .poster:
            AnnualReviewPosterSlide(report: report, isMinimal: minimalReviewStyle)
        }
    }

    private var bottomNavigationBar: some View {
        HStack {
            Button {
                goToPreviousSlide()
            } label: {
                Label("Previous", systemImage: "chevron.left")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(
                        currentSlideIndex > 0 ? palette.badgeFill : palette.badgeFill.opacity(0.45),
                        in: Capsule()
                    )
            }
            .buttonStyle(.plain)
            .disabled(currentSlideIndex <= 0)
            .opacity(currentSlideIndex > 0 ? 1 : 0.4)

            Spacer()

            Text("\(currentSlideIndex + 1) / \(slides.count)")
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(palette.secondaryText)

            Spacer()

            if currentSlideIndex < slides.count - 1 {
                Button {
                    goToNextSlide()
                } label: {
                    HStack(spacing: 6) {
                        Text("Next")
                        Image(systemName: "chevron.right")
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(minimalReviewStyle ? Color.white : Color.black)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(minimalReviewStyle ? Color.accentColor : Color.white, in: Capsule())
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    dismiss()
                } label: {
                    Text("Done")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(minimalReviewStyle ? Color.white : Color.black)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                        .background(minimalReviewStyle ? Color.accentColor : Color.white, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func selectSlide(_ index: Int) {
        let clamped = min(max(index, 0), max(slides.count - 1, 0))
        if reduceMotion {
            currentSlideIndex = clamped
        } else {
            withAnimation(.easeInOut(duration: 0.25)) {
                currentSlideIndex = clamped
            }
        }
    }

    private func goToPreviousSlide() {
        guard currentSlideIndex > 0 else { return }
        selectSlide(currentSlideIndex - 1)
    }

    private func goToNextSlide() {
        guard currentSlideIndex < slides.count - 1 else { return }
        selectSlide(currentSlideIndex + 1)
    }

    @MainActor
    private func loadReport(for year: Int) async {
        isLoading = true
        currentSlideIndex = 0
        let builder = AnnualReviewBuilder(modelContainer: modelContext.container)
        do {
            let built = try await builder.buildReport(for: year, availableYears: availableYears)
            guard !Task.isCancelled else { return }
            report = built
            isLoading = false
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            report = nil
            isLoading = false
        }
    }

    @ViewBuilder
    private func slideBackground(for slide: Slide) -> some View {
        if minimalReviewStyle {
#if os(macOS)
            Color(nsColor: .windowBackgroundColor)
#else
            Color(uiColor: .systemGroupedBackground)
#endif
        } else {
            let palette = meshColors(for: slide)
            if #available(iOS 18.0, macOS 15.0, *) {
                MeshGradient(
                    width: 3,
                    height: 3,
                    points: [
                        [0.0, 0.0], [0.5, 0.0], [1.0, 0.0],
                        [0.0, 0.5], [0.5, 0.5], [1.0, 0.5],
                        [0.0, 1.0], [0.5, 1.0], [1.0, 1.0]
                    ],
                    colors: palette
                )
            } else {
                LinearGradient(
                    colors: [palette[0], palette[4], palette[8]],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        }
    }

    private func meshColors(for slide: Slide) -> [Color] {
        switch slide {
        case .cover:
            return [
                Color(red: 0.09, green: 0.11, blue: 0.28), Color(red: 0.18, green: 0.14, blue: 0.42), Color(red: 0.09, green: 0.25, blue: 0.44),
                Color(red: 0.14, green: 0.10, blue: 0.34), Color(red: 0.27, green: 0.17, blue: 0.48), Color(red: 0.10, green: 0.30, blue: 0.48),
                Color(red: 0.06, green: 0.08, blue: 0.18), Color(red: 0.12, green: 0.14, blue: 0.30), Color(red: 0.07, green: 0.20, blue: 0.32)
            ]
        case .rhythm:
            return [
                Color(red: 0.18, green: 0.11, blue: 0.28), Color(red: 0.42, green: 0.18, blue: 0.30), Color(red: 0.52, green: 0.25, blue: 0.20),
                Color(red: 0.16, green: 0.12, blue: 0.32), Color(red: 0.36, green: 0.17, blue: 0.34), Color(red: 0.45, green: 0.24, blue: 0.24),
                Color(red: 0.08, green: 0.08, blue: 0.20), Color(red: 0.19, green: 0.12, blue: 0.26), Color(red: 0.26, green: 0.15, blue: 0.22)
            ]
        case .peaks:
            return [
                Color(red: 0.06, green: 0.20, blue: 0.26), Color(red: 0.09, green: 0.33, blue: 0.36), Color(red: 0.10, green: 0.26, blue: 0.42),
                Color(red: 0.07, green: 0.26, blue: 0.30), Color(red: 0.11, green: 0.38, blue: 0.38), Color(red: 0.09, green: 0.24, blue: 0.38),
                Color(red: 0.05, green: 0.12, blue: 0.18), Color(red: 0.08, green: 0.20, blue: 0.24), Color(red: 0.07, green: 0.15, blue: 0.26)
            ]
        case .topSites:
            return [
                Color(red: 0.22, green: 0.10, blue: 0.36), Color(red: 0.42, green: 0.14, blue: 0.42), Color(red: 0.34, green: 0.18, blue: 0.48),
                Color(red: 0.18, green: 0.10, blue: 0.32), Color(red: 0.36, green: 0.16, blue: 0.38), Color(red: 0.26, green: 0.18, blue: 0.46),
                Color(red: 0.09, green: 0.07, blue: 0.18), Color(red: 0.18, green: 0.10, blue: 0.28), Color(red: 0.14, green: 0.12, blue: 0.30)
            ]
        case .browsers:
            return [
                Color(red: 0.08, green: 0.18, blue: 0.36), Color(red: 0.10, green: 0.30, blue: 0.48), Color(red: 0.12, green: 0.36, blue: 0.44),
                Color(red: 0.07, green: 0.20, blue: 0.38), Color(red: 0.12, green: 0.32, blue: 0.50), Color(red: 0.10, green: 0.28, blue: 0.42),
                Color(red: 0.05, green: 0.10, blue: 0.22), Color(red: 0.08, green: 0.18, blue: 0.30), Color(red: 0.08, green: 0.22, blue: 0.30)
            ]
        case .poster:
            return [
                Color(red: 0.07, green: 0.09, blue: 0.20), Color(red: 0.16, green: 0.11, blue: 0.30), Color(red: 0.08, green: 0.20, blue: 0.30),
                Color(red: 0.10, green: 0.09, blue: 0.24), Color(red: 0.20, green: 0.12, blue: 0.32), Color(red: 0.09, green: 0.22, blue: 0.30),
                Color(red: 0.05, green: 0.06, blue: 0.14), Color(red: 0.10, green: 0.09, blue: 0.20), Color(red: 0.06, green: 0.14, blue: 0.20)
            ]
        }
    }
}
