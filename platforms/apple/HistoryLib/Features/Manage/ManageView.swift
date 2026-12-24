import SwiftUI
import CloudKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct ManageView: View {
    @AppStorage("show_site_icons") var showSiteIcons = true
    @Environment(\.scenePhase) var scenePhase
    @State var diagnostics = ManageDiagnostics()
    let syncActivity = HistorySyncActivity.shared
    @State var isVisible = false
    @State private var accountGeneration = 0
    @State var showingICloudGuide = false
    @State var showingClearCacheConfirmation = false
    @State var showingCacheResult = false
    @State var cacheResultMessage = ""

    let isPreparingExport: Bool
    let enableDelete: Bool
    let isActive: Bool
    let isImporting: Bool
    let storageModeMessage: String
    let canMutateHistoryData: Bool
    let oldestRecordDate: Date?
    let newestRecordDate: Date?
    let onImport: () -> Void
    let onCountLocalRecords: () throws -> Int
    let onExport: (HistoryExportFormat, HistoryExportSplit, String?) -> Void
    let onMeasureStorageUsage: () async -> ClearCacheStorageUsage
    let onClearCache: () async -> DatabaseJournalMaintenance.Outcome
    let onBatchDelete: (ClosedRange<Date>) async -> Int
    let onCountRecordsInRange: (ClosedRange<Date>) async -> Int
    let onCountRecordsForDomain: (String, Bool) async -> Int
    let onDeleteDomain: (String, Bool) async -> Int

    @State private var selectedExportFormat: HistoryExportFormat = .historyLib
    @State private var selectedExportSplit: HistoryExportSplit = .single
    @State private var isShowingBatchDeleteSheet = false
    @State private var isShowingDomainDeleteSheet = false
    @State private var startDate = Date()
    @State private var endDate = Date()
    @State private var isShowingDeleteConfirmation = false
    @State private var isDeletingRange = false
    @State private var confirmedDeleteRange: ClosedRange<Date>?
    @State private var confirmedDeleteCount = 0
    @State private var matchingDeleteCount = 0
    @State private var domainInput = ""
    @State private var includeSubdomains = false
    @State private var matchingDomainCount = 0
    @State private var isCountingDomainRecords = false
    @State private var isDeletingDomain = false
    @State private var isShowingDomainDeleteConfirmation = false
    @State private var confirmedDomain = ""
    @State private var confirmedIncludeSubdomains = false
    @State private var exportPassword = ""
    @State private var exportPasswordConfirmation = ""
    @State private var isShowingWeakPasswordAlert = false

    var body: some View {
        List {
            if !canMutateHistoryData {
                Section {
                    Label(storageModeMessage, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }

            Section("Import") {
                Button {
                    onImport()
                } label: {
                    Label("Import", systemImage: "square.and.arrow.down")
                }
                .foregroundStyle(importButtonColor)
                .disabled(!canMutateHistoryData || diagnostics.isClearing)
            }

            Section("Export") {
                Picker("Format", selection: $selectedExportFormat) {
                    ForEach(HistoryExportFormat.allCases) { format in
                        Text(format.title).tag(format)
                    }
                }
                .pickerStyle(.menu)

                if selectedExportFormat == .safari {
                    Picker("Layout", selection: $selectedExportSplit) {
                        ForEach(HistoryExportSplit.allCases) { split in
                            Text(split.title).tag(split)
                        }
                    }
                    .pickerStyle(.menu)
                } else if selectedExportFormat == .historyLib {
                    passwordField("Password (Optional)", text: $exportPassword)

                    if !normalizedExportPassword.isEmpty {
                        passwordField("Confirm Password", text: $exportPasswordConfirmation)

                        if !passwordsMatch {
                            Text("Passwords do not match.")
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                    }
                } else if selectedExportFormat == .csv {
                    Text("CSV is for analysis and portability, not backup or sync.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Button {
                    prepareExport()
                } label: {
                    if isPreparingExport {
                        Label("Preparing Export...", systemImage: "hourglass")
                    } else {
                        Label("Export", systemImage: "square.and.arrow.up")
                    }
                }
                .disabled(isPreparingExport || !passwordsMatch || diagnostics.isClearing)
            }

            if AppVersionGate.usesLocalOnlyStorage {
                LocalOnlyRecoverySection()
            } else {
                syncSection
            }
            cacheSection

            if enableDelete && canMutateHistoryData {
                Section("Data") {
                    Button(role: .destructive) {
                        prepareBatchDeleteDefaults()
                        isShowingBatchDeleteSheet = true
                    } label: {
                        Text("Batch Delete")
                    }
                    .disabled(diagnostics.isClearing)

                    Button(role: .destructive) {
                        prepareDomainDeleteDefaults()
                        isShowingDomainDeleteSheet = true
                    } label: {
                        Text("Delete by Domain")
                    }
                    .disabled(diagnostics.isClearing)
                }
            }

            Section {
                NavigationLink {
                    HistoryLibHelperHelpView()
                } label: {
                    Label("Help", systemImage: "questionmark.circle")
                }

                NavigationLink {
                    TipSupportView()
                } label: {
                    Label("Support Us", systemImage: "heart.circle")
                }
            }
        }
        .sheet(isPresented: $isShowingBatchDeleteSheet) {
            batchDeleteSheet
        }
        .sheet(isPresented: $isShowingDomainDeleteSheet) {
            domainDeleteSheet
        }
        .alert("Change iCloud Settings", isPresented: $showingICloudGuide) {
            Button("OK", action: openSystemSettings)
        } message: {
            Text(iCloudSettingsGuide)
        }
        .alert("Clear Cache", isPresented: $showingClearCacheConfirmation) {
            Button("Cancel", role: .cancel) { }
            Button("Clear Cache", role: .destructive, action: beginClearCache)
        } message: {
            Text(clearCacheConfirmationMessage)
        }
        .alert("Clear Cache Result", isPresented: $showingCacheResult) {
            Button("OK") { }
        } message: {
            Text(cacheResultMessage)
        }
        .alert("Weak Password", isPresented: $isShowingWeakPasswordAlert) {
            Button("Cancel", role: .cancel) { }
            Button("Export Anyway", action: performExport)
        } message: {
            Text("This password is shorter than 12 characters and may be easier to guess.")
        }
        .onChange(of: selectedExportFormat) { _, format in
            if format != .historyLib {
                clearExportPassword()
            }
        }
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false; clearExportPassword() }
        .task(id: monitoringEnabled) {
            guard monitoringEnabled else { return }
            await diagnostics.monitorLocal(count: onCountLocalRecords, measure: onMeasureStorageUsage)
        }
        .task(id: "\(monitoringEnabled)-\(accountGeneration)") {
            guard monitoringEnabled else { return }
            await diagnostics.monitorCloud()
        }
        .onReceive(NotificationCenter.default.publisher(for: .CKAccountChanged)) { _ in
            accountGeneration += 1
        }
    }

    private var batchDeleteSheet: some View {
        NavigationStack {
            Form {
                Section("Delete Time Range") {
                    DatePicker(
                        "Start",
                        selection: $startDate,
                        displayedComponents: [.date, .hourAndMinute]
                    )
#if os(iOS)
                    .datePickerStyle(.compact)
#endif

                    DatePicker(
                        "End",
                        selection: $endDate,
                        displayedComponents: [.date, .hourAndMinute]
                    )
#if os(iOS)
                    .datePickerStyle(.compact)
#endif
                }
            }
            .navigationTitle("Batch Delete")
            .task(id: deleteRangeKey) {
                // Debounce rapid date-picker changes, then recompute once.
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled else { return }
                await recomputeMatchingDeleteCount()
            }
            .onChange(of: startDate) { _, newValue in
                if endDate < newValue {
                    endDate = newValue
                }
            }
            .onChange(of: endDate) { _, newValue in
                if newValue < startDate {
                    startDate = newValue
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        isShowingBatchDeleteSheet = false
                    }
                }

                ToolbarItem(placement: .destructiveAction) {
                    Button(deleteButtonTitle, role: .destructive) {
                        guard let validRange else { return }
                        confirmedDeleteRange = validRange
                        confirmedDeleteCount = matchingDeleteCount
                        isShowingDeleteConfirmation = true
                    }
                    .disabled(validRange == nil || isDeletingRange)
                }
            }
            .alert("Confirm Batch Delete", isPresented: $isShowingDeleteConfirmation) {
                Button("Cancel", role: .cancel) { }
                Button("Delete \(confirmedDeleteCount) Records", role: .destructive) {
                    guard let confirmedDeleteRange, !isDeletingRange else { return }
                    isDeletingRange = true
                    Task {
                        _ = await onBatchDelete(confirmedDeleteRange)
                        isDeletingRange = false
                        isShowingBatchDeleteSheet = false
                    }
                }
            } message: {
                Text("This action cannot be undone.")
            }
        }
    }

    private var domainDeleteSheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Domain", text: $domainInput)
#if os(iOS)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
#endif
                        .clearableTextInput($domainInput)

                    Toggle("Include Subdomains", isOn: $includeSubdomains)

                    if let validationError = domainValidationError {
                        Text(validationError)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    } else if isCountingDomainRecords {
                        ProgressView()
                    }
                }
            }
            .navigationTitle("Delete by Domain")
            .task(id: "\(normalizedDomain ?? "")-\(includeSubdomains)") {
                guard let domain = normalizedDomain else {
                    matchingDomainCount = 0
                    isCountingDomainRecords = false
                    return
                }
                isCountingDomainRecords = true
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled else {
                    isCountingDomainRecords = false
                    return
                }
                let count = await onCountRecordsForDomain(domain, includeSubdomains)
                guard !Task.isCancelled else { return }
                matchingDomainCount = count
                isCountingDomainRecords = false
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        isShowingDomainDeleteSheet = false
                    }
                }

                ToolbarItem(placement: .destructiveAction) {
                    Button(domainDeleteButtonTitle, role: .destructive) {
                        guard let domain = normalizedDomain else { return }
                        confirmedDomain = domain
                        confirmedIncludeSubdomains = includeSubdomains
                        isShowingDomainDeleteConfirmation = true
                    }
                    .disabled(normalizedDomain == nil || matchingDomainCount == 0 || isCountingDomainRecords || isDeletingDomain)
                }
            }
            .alert("Confirm Domain Delete", isPresented: $isShowingDomainDeleteConfirmation) {
                Button("Cancel", role: .cancel) { }
                Button("Delete \(matchingDomainCount) Records", role: .destructive) {
                    guard !confirmedDomain.isEmpty, !isDeletingDomain else { return }
                    isDeletingDomain = true
                    let target = confirmedDomain
                    let withSubs = confirmedIncludeSubdomains
                    Task {
                        _ = await onDeleteDomain(target, withSubs)
                        isDeletingDomain = false
                        isShowingDomainDeleteSheet = false
                    }
                }
            } message: {
                if confirmedIncludeSubdomains {
                    Text("Delete all records matching \(confirmedDomain) and its subdomains? This action cannot be undone.")
                } else {
                    Text("Delete all records matching \(confirmedDomain)? This action cannot be undone.")
                }
            }
        }
    }

    // Accent when actionable; a dimmed gray when disabled so the buttons clearly
    // read as non-tappable instead of just losing their tint.
    private var importButtonColor: Color {
        canMutateHistoryData ? Color.accentColor : Color.secondary
    }

    private var normalizedExportPassword: String {
        HistoryLibEncryptedArchive.normalizedPassword(exportPassword)
    }

    private var passwordsMatch: Bool {
        guard selectedExportFormat == .historyLib, !normalizedExportPassword.isEmpty else {
            return true
        }
        return normalizedExportPassword
            == HistoryLibEncryptedArchive.normalizedPassword(exportPasswordConfirmation)
    }

    private func passwordField(_ title: LocalizedStringKey, text: Binding<String>) -> some View {
        SecureField(title, text: text)
            .textContentType(.newPassword)
            .clearableTextInput(text)
    }

    private func prepareExport() {
        guard passwordsMatch else { return }
        if selectedExportFormat == .historyLib,
           !normalizedExportPassword.isEmpty,
           normalizedExportPassword.count < HistoryLibEncryptedArchive.weakPasswordLength {
            isShowingWeakPasswordAlert = true
            return
        }
        performExport()
    }

    private func performExport() {
        let password = selectedExportFormat == .historyLib && !normalizedExportPassword.isEmpty
            ? normalizedExportPassword
            : nil
        clearExportPassword()
        onExport(selectedExportFormat, selectedExportSplit, password)
    }

    private func clearExportPassword() {
        exportPassword = ""
        exportPasswordConfirmation = ""
    }

    private var deleteButtonTitle: String {
        String(localized: "Delete \(matchingDeleteCount) Records")
    }

    private var domainDeleteButtonTitle: String {
        String(localized: "Delete \(matchingDomainCount) Records")
    }

    private var normalizedDomain: String? {
        HistoryDomainTarget.normalize(domainInput)
    }

    private var domainValidationError: String? {
        let trimmed = domainInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, normalizedDomain == nil else { return nil }
        return String(localized: "Enter a domain such as example.com, without a path or scheme.")
    }

    private func prepareDomainDeleteDefaults() {
        domainInput = ""
        includeSubdomains = false
        matchingDomainCount = 0
        isCountingDomainRecords = false
        isDeletingDomain = false
        confirmedDomain = ""
        confirmedIncludeSubdomains = false
        isShowingDomainDeleteConfirmation = false
    }

    // Keyed identity for the current range so the count is recomputed only when
    // the range actually changes, never on every view-body evaluation.
    private var deleteRangeKey: String {
        "\(startDate.timeIntervalSince1970)-\(endDate.timeIntervalSince1970)"
    }

    private func recomputeMatchingDeleteCount() async {
        if let validRange {
            let count = await onCountRecordsInRange(validRange)
            if !Task.isCancelled {
                matchingDeleteCount = count
            }
        } else {
            matchingDeleteCount = 0
        }
    }

    private var validRange: ClosedRange<Date>? {
        guard startDate <= endDate else {
            return nil
        }
        return startDate...endDate
    }

    private func prepareBatchDeleteDefaults() {
        if let oldestRecordDate, let newestRecordDate {
            startDate = oldestRecordDate
            endDate = newestRecordDate
        } else {
            let now = Date()
            startDate = now
            endDate = now
        }
        confirmedDeleteRange = nil
        confirmedDeleteCount = 0
        matchingDeleteCount = 0
        isShowingDeleteConfirmation = false
    }

}
