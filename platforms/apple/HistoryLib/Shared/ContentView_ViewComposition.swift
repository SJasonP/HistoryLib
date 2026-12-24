import SwiftUI
import SwiftData

#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension ContentView {
    var canMutateHistoryData: Bool {
        HistoryStoragePolicy.canMutate(backend: persistenceBackend)
    }

    var storageModeAlertTitle: String {
        String(localized: "Storage Unavailable")
    }

    var storageModeMessage: String {
        String(localized: "History storage could not be opened. Changes are paused. Restart the app after resolving the storage problem.")
    }

    var storageModeBannerText: String {
        String(localized: "History storage unavailable. Changes are paused.")
    }

    var storageModeBanner: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
            Text(storageModeBannerText)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.thinMaterial)
    }

    var defaultExpandLevel: HistoryDefaultExpandLevel {
        HistoryDefaultExpandLevel(rawValue: defaultExpandLevelRaw) ?? .day
    }

    var visibleDayKeys: [Date] {
        activeDayStarts
    }

    var isSearching: Bool {
        effectiveSearchFilter.isActive
    }

    var isAdvancedSearchEnabled: Bool {
        advancedSearchEnabled
    }

    var showsKeywordSearchField: Bool {
        !isAdvancedSearchEnabled || !HistorySearchFeatureFlags.appleIntelligenceAndSiriEnabled
    }

    var normalizedSearchText: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var shouldShowDirectSearchResults: Bool {
        // This is an existing phone-specific user preference, not a layout
        // decision. Keep the result presentation unchanged while folding,
        // regardless of whether advanced filters are enabled.
        isIPhone && isSearching && showDirectSearchResultsOnIPhone
    }

    var libraryBackgroundColor: Color {
#if os(macOS)
        Color(nsColor: .windowBackgroundColor)
#else
        Color(uiColor: .systemGroupedBackground)
#endif
    }

    var groupedSearchDayItems: [Date: [Item]] {
        cachedGroupedSearchDayItems
    }

    var activeDayStarts: [Date] {
        if isSearching, !shouldShowDirectSearchResults {
            return cachedSearchDayStarts
        }
        return directoryDayStarts
    }

    var yearGroups: [HistoryYearGroup] {
        if isSearching, !shouldShowDirectSearchResults {
            return cachedSearchYearGroups
        }
        return cachedDirectoryYearGroups
    }

    func rebuildCachedDirectoryYearGroups() {
        cachedDirectoryYearGroups = buildYearGroups(from: directoryDayStarts)
    }

    func rebuildCachedSearchGroups() {
        guard isSearching, !shouldShowDirectSearchResults, !searchResults.isEmpty else {
            cachedGroupedSearchDayItems = [:]
            cachedSearchDayStarts = []
            cachedSearchYearGroups = []
            return
        }

        var grouped = Dictionary(grouping: searchResults) { item in
            calendar.startOfDay(for: item.visitedAt)
        }
        for key in grouped.keys {
            grouped[key]?.sort { $0.visitedAt > $1.visitedAt }
        }
        let sortedDays = grouped.keys.sorted(by: >)
        cachedGroupedSearchDayItems = grouped
        cachedSearchDayStarts = sortedDays
        cachedSearchYearGroups = buildYearGroups(from: sortedDays)
    }

    private func buildYearGroups(from dayStarts: [Date]) -> [HistoryYearGroup] {
        let dayGroups = dayStarts.map { dayStart in
            HistoryDayGroup(
                dayStart: dayStart,
                title: dayHeaderTitle(for: dayStart)
            )
        }

        let monthDictionary = Dictionary(grouping: dayGroups) { group in
            monthStart(for: group.dayStart)
        }

        let monthGroups = monthDictionary
            .map { monthStart, days in
                HistoryMonthGroup(
                    monthStart: monthStart,
                    title: monthHeaderTitle(for: monthStart),
                    dayGroups: days.sorted { $0.dayStart > $1.dayStart }
                )
            }

        let yearDictionary = Dictionary(grouping: monthGroups) { group in
            calendar.component(.year, from: group.monthStart)
        }

        return yearDictionary
            .map { year, months in
                HistoryYearGroup(
                    year: year,
                    title: String(year),
                    monthGroups: months.sorted { $0.monthStart > $1.monthStart }
                )
            }
            .sorted { $0.year > $1.year }
    }

    func navigationContainer<Content: View>(
        title: LocalizedStringKey,
        @ViewBuilder content: () -> Content
    ) -> some View {
        NavigationStack {
            content()
                .navigationTitle(title)
                .toolbar { topToolbar }
        }
    }

    var mainTabView: some View {
#if os(macOS)
        TabView(selection: $selectedTab) {
            summaryContainer
                .tabItem { Text("Summary") }
                .tag(AppTab.summary)

            libraryContainer
                .tabItem { Text("Library") }
                .tag(AppTab.library)

            manageContainer
                .tabItem { Text("Manage") }
                .tag(AppTab.manage)
        }
        .background {
            macKeyboardShortcuts
        }
#else
        // Keep one tab/navigation tree as the window changes size. The system
        // moves the same controls between tab bar, vertical bar, and sidebar.
        TabView(selection: $selectedTab) {
            Tab("Summary", systemImage: "square.grid.2x2.fill", value: AppTab.summary) {
                summaryContainer
            }

            Tab("Library", systemImage: "clock.arrow.circlepath", value: AppTab.library) {
                libraryContainer
            }

            Tab("Manage", systemImage: "slider.horizontal.3", value: AppTab.manage) {
                manageContainer
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .historySidebarPlacement()
#endif
    }

    var summaryContainer: some View {
        navigationContainer(title: "Summary") {
            SummaryView(
                snapshot: latestSummarySnapshot,
                onSearchHost: { host in
                    applySearchFilter(HistorySearchFilter(domain: host))
                },
                onCopyURL: { url in
                    copyFullURLWithFeedback(url)
                }
            )
        }
    }

    var libraryContainer: some View {
        libraryNavigationStack
    }

    var libraryNavigationStack: some View {
        NavigationStack(path: $libraryNavigationPath) {
            VStack(spacing: 0) {
                if showsKeywordSearchField {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField("Search keywords", text: $searchText)
                            .textFieldStyle(.plain)
                            .focused($isSearchFieldFocused)
                            .onSubmit {
                                submitSearch()
                            }
                            .clearableTextInput($searchText)
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .searchFieldSurface()
                    .padding(.horizontal)
                    .padding(.top, 8)
                    .padding(.bottom, 4)
                }
                if isAdvancedSearchEnabled, searchFilter.isActive {
                    HStack {
                        Button("Review Filters") {
                            naturalSearchRequest = ""
                            showingSearchFilters = true
                        }
                        Spacer()
                        Button("Clear Filters") { searchFilter = HistorySearchFilter() }
                    }
                    .font(.footnote)
                    .padding()
                }
                libraryContent
            }
            .background(libraryBackgroundColor.ignoresSafeArea())
            .navigationTitle("Library")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    if isAdvancedSearchEnabled {
                        Button {
                            naturalSearchRequest = ""
                            showingSearchFilters = true
                        } label: {
                            Label("Search", systemImage: "magnifyingglass")
                        }
                        .disabled(isImporting || isPreparingExport)
                    }
                }
#if os(iOS)
                if isAdvancedSearchEnabled {
                    ToolbarSpacer(.fixed, placement: .primaryAction)
                }
#endif
#if os(macOS)
                ToolbarSpacer(.fixed, placement: .primaryAction)
#endif
                topToolbar
            }
#if os(iOS)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarBackground(libraryBackgroundColor, for: .navigationBar)
#endif
        }
    }

    var libraryContent: some View {
        HistoryListView(
            yearGroups: yearGroups,
            flatSearchItems: searchResults,
            isSearching: isSearching,
            showDirectSearchResults: shouldShowDirectSearchResults,
            isDirectoryLoading: isDirectoryLoading,
            expandedYears: $expandedYears,
            expandedMonths: $expandedMonths,
            expandedDays: $expandedDays,
            showTime: showHistoryTime,
            showSiteIcons: showSiteIcons,
            enableDelete: enableDelete && canMutateHistoryData,
            openTapCount: openTapCount,
            canLoadMoreSearchResults: hasMoreSearchResults,
            isLoadingSearchResults: isLoadingSearchResults,
            dayCountProvider: dayCount(for:),
            dayItemsProvider: dayItems(for:),
            dayHasMoreProvider: dayHasMoreItems(for:),
            dayIsLoadingProvider: isDayItemsLoading(for:),
            onOpenItem: openRecordInBrowserIfNeeded,
            onDeleteItem: deleteSingleRecord,
            onRequestDeleteSiteForDay: requestDeleteSiteForDay,
            onCopyURL: copyFullURLWithFeedback,
            onEnsureDayCount: ensureDayCountLoaded,
            onEnsureDayItems: ensureDayItemsLoaded,
            onLoadMoreDayItems: loadMoreDayItems,
            onReleaseDayItems: releaseDayItems,
            onLoadMoreSearchResults: loadNextSearchPage
        )
    }

    var manageContainer: some View {
        navigationContainer(title: "Manage") {
            ManageView(
                isPreparingExport: isPreparingExport,
                enableDelete: enableDelete,
                isActive: selectedTab == .manage,
                isImporting: isImporting || isFileImporterPresented || isFileExporterPresented || showingImportPasswordPrompt,
                storageModeMessage: storageModeMessage,
                canMutateHistoryData: canMutateHistoryData,
                oldestRecordDate: oldestRecordDate,
                newestRecordDate: newestRecordDate,
                onImport: startImport,
                onCountLocalRecords: { try modelContext.fetchCount(FetchDescriptor<Item>()) },
                onExport: exportHistory,
                onMeasureStorageUsage: measureClearCacheStorageUsage,
                onClearCache: clearCaches,
                onBatchDelete: deleteRecordsInRange,
                onCountRecordsInRange: countRecords,
                onCountRecordsForDomain: countRecords,
                onDeleteDomain: deleteRecords
            )
        }
    }

    var exportProgressOverlay: some View {
        TransferProgressOverlay {
            exportProgressPanel
        }
    }

    var exportProgressPanel: some View {
        VStack(spacing: 16) {
            ProgressView(value: exportProgressFraction)
                .progressViewStyle(.linear)

            Text(exportProgressMessage)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Button(role: .destructive) {
                cancelExportPreparation()
            } label: {
                if isCancellingExport {
                    Label("Cancelling...", systemImage: "hourglass")
                } else {
                    Label("Cancel Export", systemImage: "xmark.circle")
                }
            }
            .disabled(isCancellingExport)
        }
        .padding(20)
        .frame(maxWidth: 420)
        .exportProgressSurface()
    }

    var importProgressOverlay: some View {
        TransferProgressOverlay {
            importProgressPanel
        }
    }

    var importProgressPanel: some View {
        VStack(spacing: 16) {
            if let fraction = importProgressFraction {
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
            }

            Text(importProgressMessage)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Button(role: .destructive) {
                cancelImport()
            } label: {
                if isCancellingImport {
                    Label("Cancelling...", systemImage: "hourglass")
                } else {
                    Label("Cancel Import", systemImage: "xmark.circle")
                }
            }
            .disabled(isCancellingImport)
        }
        .padding(20)
        .frame(maxWidth: 420)
        .exportProgressSurface()
    }

    @ToolbarContentBuilder
    var topToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                startImport()
            } label: {
                Label("Import", systemImage: "square.and.arrow.down")
            }
            .disabled(!canMutateHistoryData)
#if os(macOS)
            .keyboardShortcut("i", modifiers: .command)
#endif

#if os(macOS)
            Button {
                openSettings()
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
#else
            Button {
                openSystemAppSettings()
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
#endif
        }
    }

    var openTapCount: Int {
        return 1
    }

    var isIPhone: Bool {
#if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
#else
        false
#endif
    }

    func restoredTab(from rawValue: String) -> AppTab {
        if rawValue == "historySearch" {
            return .library
        }
        return AppTab(rawValue: rawValue) ?? .summary
    }

#if os(macOS)
    private var macKeyboardShortcuts: some View {
        Group {
            Button("") {
                selectedTab = .library
                if showsKeywordSearchField {
                    isSearchFieldFocused = true
                } else if isAdvancedSearchEnabled {
                    naturalSearchRequest = ""
                    showingSearchFilters = true
                }
            }
            .keyboardShortcut("f", modifiers: .command)

            Button("") { selectedTab = .summary }
                .keyboardShortcut("1", modifiers: .command)

            Button("") { selectedTab = .library }
                .keyboardShortcut("2", modifiers: .command)

            Button("") { selectedTab = .manage }
                .keyboardShortcut("3", modifiers: .command)
        }
        .labelsHidden()
        .frame(width: 0, height: 0)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
#endif
}
