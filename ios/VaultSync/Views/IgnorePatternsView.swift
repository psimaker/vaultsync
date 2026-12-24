import SwiftUI

struct IgnorePatternsView: View {
    let folderID: String
    let syncthingManager: SyncthingManager

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var ignoredPatterns: Set<String> = []
    @State private var detected: [DetectedPattern] = []
    @State private var newPattern: String = ""
    @State private var alertMessage: String?
    @State private var hasLoadedScan = false
    @State private var filtersUnavailable = false

    var body: some View {
        VaultList {
            if filtersUnavailable {
                unavailableSection
            } else {
                recommendedSection
                if !detected.isEmpty {
                    foundSection
                }
                otherPresetsSection
                customSection
            }
            footerSection
        }
        .navigationTitle(L10n.tr("Sync Filters"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await initialLoad() }
        .alert(L10n.tr("Sync Filter Error"), isPresented: errorBinding) {
            Button(L10n.tr("OK")) { alertMessage = nil }
        } message: { Text(alertMessage ?? "") }
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })
    }

    /// The filter file could not be read (#182). Rendering every preset as
    /// "off" would claim there are no filters while filters may exist, and a
    /// toggle would then rewrite the file from that false picture — so the
    /// toggles stay hidden until a read succeeds.
    private var unavailableSection: some View {
        Section {
            VaultListStatus(text: L10n.tr("Sync filters are unavailable"), systemImage: "exclamationmark.triangle", tone: .attention)
            Text(L10n.tr("The filter file for this vault could not be read. Make sure the vault is still accessible, then try again."))
                .vaultListNote(released: .caption)
            Button(L10n.tr("Try Again")) { reloadPatterns() }
                .vaultListButton(.primary)
        }
    }

    private var recommendedSection: some View {
        Section(header: VaultListHeader(L10n.tr("Recommended"))) {
            ForEach(IgnorePreset.recommended) { preset in
                presetRow(preset)
            }
        }
    }

    private var foundSection: some View {
        Section(header: VaultListHeader(L10n.tr("Found in this vault"))) {
            ForEach(detected) { item in
                if let preset = IgnorePreset.preset(forDetectedPattern: item.pattern) {
                    presetRow(preset, sizeOverride: item)
                } else {
                    VaultListToggle(
                        title: L10n.tr(item.label), detail: formattedSize(item), isOn: detectedToggleBinding(for: item)
                    )
                }
            }
        }
    }

    private var otherPresetsSection: some View {
        let recommendedIDs = Set(IgnorePreset.recommended.map(\.id))
        let detectedIDs = Set(detected.compactMap {
            IgnorePreset.preset(forDetectedPattern: $0.pattern)?.id
        })
        let others = IgnorePreset.all.filter {
            !recommendedIDs.contains($0.id) && !detectedIDs.contains($0.id)
        }
        return Section(header: VaultListHeader(L10n.tr("Other presets"))) {
            ForEach(others) { preset in
                presetRow(preset)
            }
        }
    }

    private var customSection: some View {
        Section(header: VaultListHeader(L10n.tr("Custom patterns"))) {
            ForEach(customEntries, id: \.self) { entry in
                VaultListText(
                    title: entry.original,
                    detail: entry.hasConflictGlob ? L10n.tr("+ conflict copies") : nil,
                    isMonospaced: true
                )
            }
            .onDelete(perform: deleteCustom)

            switch DesignRevision.current {
            case .classic:
                HStack(alignment: .top) {
                    patternField
                    addButton
                }
            case .next:
                VStack(spacing: VaultSpacing.s) {
                    patternField
                        .vaultField()
                    addButton
                        .buttonStyle(.vault(.neutral, compact: true))
                }
                .listRowSeparator(.hidden)
            }
        }
    }

    private var patternField: some View {
        let placeholder = L10n.tr("Add pattern (e.g. *.tmp)")
        return TextField(placeholder, text: $newPattern, prompt: .vaultListPrompt(placeholder)?.font(.body), axis: .vertical)
            .font(.vaultMono(.body))
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            // An empty field is as tall as its lowest line count: the example
            // in it needs more than one line at the largest text sizes.
            .lineLimit((VaultRowRules.stacksValue(in: .current, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize) ? 3 : 1)...6)
    }

    private var addButton: some View {
        Button(L10n.tr("Add")) { addCustom() }
            .disabled(IgnorePatternInput.parse(newPattern).isEmpty)
    }

    private var footerSection: some View {
        Section {
            ExternalLinkButton(titleKey: "How filters work", url: DocURL.syncthingIgnoring)
        }
    }

    // MARK: - Derived state

    private var customEntries: [SkipFamilyEntry] {
        let presetPatterns = Set(IgnorePreset.all.flatMap(\.patterns))
        let lines = ignoredPatterns
            .filter { !presetPatterns.contains($0) }
            .sorted()
        return SkipFamilyGrouping.group(customLines: lines)
    }

    private func isActive(_ preset: IgnorePreset) -> Bool {
        preset.patterns.allSatisfy { ignoredPatterns.contains($0) }
    }

    // MARK: - Rows

    private func presetRow(_ preset: IgnorePreset, sizeOverride: DetectedPattern? = nil) -> some View {
        VaultListToggle(
            title: L10n.tr(preset.label),
            detail: sizeOverride.map(formattedSize) ?? L10n.tr(preset.description),
            isOn: bindingFor(preset)
        )
    }

    private func bindingFor(_ preset: IgnorePreset) -> Binding<Bool> {
        Binding(
            get: { isActive(preset) },
            set: { newValue in
                if let err = syncthingManager.togglePreset(preset, folderID: folderID, enabled: newValue) {
                    alertMessage = err.message
                }
                reloadPatterns()
            }
        )
    }

    private func detectedToggleBinding(for item: DetectedPattern) -> Binding<Bool> {
        Binding(
            get: { ignoredPatterns.contains(item.pattern) },
            set: { newValue in
                if newValue {
                    if let err = syncthingManager.addIgnorePattern(item.pattern, folderID: folderID) {
                        alertMessage = err.message
                    }
                } else {
                    if let err = syncthingManager.removeIgnorePatterns([item.pattern], folderID: folderID) {
                        alertMessage = err.message
                    }
                }
                reloadPatterns()
            }
        )
    }

    // MARK: - Mutations

    private func addCustom() {
        // Accept a multi-line / multi-pattern paste: one pattern per line, with
        // blank and `//` comment lines dropped. See IgnorePatternInput.parse.
        let patterns = IgnorePatternInput.parse(newPattern)
        guard !patterns.isEmpty else {
            newPattern = ""
            return
        }
        if let err = syncthingManager.addIgnorePatterns(patterns, folderID: folderID) {
            alertMessage = err.message
            return
        }
        newPattern = ""
        reloadPatterns()
    }

    private func deleteCustom(at offsets: IndexSet) {
        let visible = customEntries
        let toRemoveLines: [String] = offsets.flatMap { index -> [String] in
            guard index < visible.count else { return [] }
            return visible[index].underlyingLines
        }
        guard !toRemoveLines.isEmpty else { return }
        if let err = syncthingManager.removeIgnorePatterns(toRemoveLines, folderID: folderID) {
            alertMessage = err.message
            return
        }
        reloadPatterns()
    }

    // MARK: - Loading

    private func initialLoad() async {
        #if DEBUG
        if let preview = DesignPreviewFixture.syncFilters {
            ignoredPatterns = Set(preview.patterns ?? [])
            filtersUnavailable = preview.patterns == nil
            detected = preview.detected
            return
        }
        #endif
        reloadPatterns()
        if !hasLoadedScan {
            hasLoadedScan = true
            let id = folderID
            let scanResult = await Task.detached {
                SyncthingManager.scanFolderForKnownPatterns(folderID: id)
            }.value
            detected = scanResult
        }
    }

    private func reloadPatterns() {
        if let patterns = syncthingManager.ignorePatterns(folderID: folderID) {
            ignoredPatterns = Set(patterns)
            filtersUnavailable = false
        } else {
            ignoredPatterns = []
            filtersUnavailable = true
        }
    }

    // MARK: - Formatting

    private func formattedSize(_ item: DetectedPattern) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB, .useKB]
        formatter.countStyle = .file
        let size = formatter.string(fromByteCount: item.sizeBytes)
        return L10n.fmt("%@ — %d files", size, item.fileCount)
    }
}
