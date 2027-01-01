import SwiftUI

struct ConflictDiffView: View {
    let folderID: String
    let conflict: SyncthingManager.ConflictInfo
    let syncthingManager: SyncthingManager

    /// What the two reads gave, and with it the choices and the menu (#604).
    @State private var page: ConflictPage = .loading
    @State private var alertMessage: String?
    @State private var showAlert = false
    @State private var showLineDiff = false
    
    // Action confirmation flow
    @State private var actionToConfirm: ConflictLabels.Choice?
    @State private var showConfirmAlert = false
    
    // Result summary flow
    @State private var resultSummaryMessage = ""
    @State private var showResultSummary = false

    // Always-skip flow
    @State private var showSkipConfirmation = false
    @State private var skipMessage = ""
    @State private var skipErrorMessage: String?
    @State private var showSkipError = false

    // A refusal: one alert, then the page reloads or closes (#604)
    @State private var refusal: ConflictLabels.AlertText?
    @State private var showRefusal = false
    @State private var closesAfterRefusal = false
    // Only the newest load sets the page (#604)
    @State private var pageLoad = 0

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// At the accessibility text sizes a pinned three-button bar would take
    /// half the screen and leave the two versions a sliver to scroll in —
    /// the actions move to the end of the page instead.
    private var actionsInline: Bool { dynamicTypeSize.isAccessibilitySize }

    private var labels: ConflictLabels {
        ConflictLabels(conflict: conflict, devices: syncthingManager.devices)
    }

    var body: some View {
        pageContent
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.vaultBackground.ignoresSafeArea())
        .navigationTitle("Resolve Conflict")
        .navigationBarTitleDisplayMode(.inline)
        #if DEBUG
        .onAppear {
            // LAB: present the resolve consent immediately for the UI-audit
            // fixture run (#64); reachable only via launch argument.
            if UIAuditFixture.active == UIAuditFixture.conflictResolveConsent {
                actionToConfirm = .keepNote
                showConfirmAlert = true
            }
        }
        #endif
        .toolbar {
            // The skip removes the copies without showing them: offered only
            // beside the three ordinary choices (#604).
            if page.offersSkip {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            skipThisFile()
                        } label: {
                            Label(L10n.tr("Always skip on this iPhone"),
                                  systemImage: "line.3.horizontal.decrease.circle")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .accessibilityLabel(L10n.tr("More actions"))
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !page.choices.isEmpty && !actionsInline {
                resolutionBar
            }
        }
        .alert("Error", isPresented: $showAlert) {
            Button("OK") { }
        } message: {
            Text(alertMessage ?? "")
        }
        // Same iOS-26 rendering defect as the consent dialogs: a
        // .confirmationDialog hides its cancel-role button there, and one of
        // these actions discards a version of a note — .alert keeps Cancel
        // visible on every OS version (#64, decision 011).
        .alert(
            "Resolve Conflict",
            isPresented: $showConfirmAlert,
            presenting: actionToConfirm
        ) { action in
            Button(ConflictLabels.buttonTitle(action), role: ConflictLabels.isDestructive(action) ? .destructive : nil) {
                executeAction(action)
            }
            Button("Cancel", role: .cancel) { }
        } message: { action in
            Text(ConflictLabels.confirmation(action))
        }
        .alert(refusal?.title ?? "", isPresented: $showRefusal, presenting: refusal) { _ in
            Button("OK") {
                if closesAfterRefusal { dismiss() }
            }
        } message: { refusal in
            Text(refusal.message)
        }
        .alert("Conflict Resolved", isPresented: $showResultSummary) {
            Button("Done") {
                dismiss()
            }
        } message: {
            Text(resultSummaryMessage)
        }
        .alert(L10n.tr("Skipping enabled"), isPresented: $showSkipConfirmation) {
            Button("OK") {
                showSkipConfirmation = false
                dismiss()
            }
        } message: {
            Text(skipMessage)
        }
        .alert(L10n.tr("Could not add filter"), isPresented: $showSkipError) {
            Button("OK") { showSkipError = false }
        } message: {
            Text(skipErrorMessage ?? "")
        }
        .task {
            await loadContent()
        }
    }

    /// The bottom resolution bar: full-width, ≥44pt buttons (replacing the tiny
    /// caption2 tab-bar-style icons). Every action routes through confirmAction so
    /// all three confirm before mutating files — including Keep Both, which used
    /// to mutate with no confirmation.
    private var resolutionBar: some View {
        resolutionButtons
            .padding(.horizontal, VaultSpacing.gutter)
            .padding(.vertical, VaultSpacing.m)
            .frame(maxWidth: ConflictBarGround.maxWidth(in: .current))
            .frame(maxWidth: .infinity)
            .modifier(ConflictBarGround())
    }

    /// The page for what the reads gave. The two pages without a comparison
    /// keep their choices at the end of the page at the accessibility sizes.
    @ViewBuilder
    private var pageContent: some View {
        switch page {
        case .loading:
            switch DesignRevision.current {
            case .classic: ProgressView(L10n.tr("Loading files…"))
            case .next: ConflictProgress(text: L10n.tr("Loading files…"))
            }
        case .failed(let message):
            switch DesignRevision.current {
            case .classic:
                ContentUnavailableView(
                    L10n.tr("Cannot Load Files"),
                    systemImage: "exclamationmark.triangle",
                    description: Text(message)
                )
            case .next:
                VaultPage {
                    notice(.mark(.triangle), tone: .attention, title: L10n.tr("Cannot Load Files"), message: message)
                }
            }
        case .tooLarge(let bytes):
            unavailablePage(tooLargeContent(bytes: bytes))
        case .noteMissingCopyTooLarge(let bytes):
            unavailablePage(copyTooLargeToShowContent(bytes: bytes))
        case .comparison(let note, let copy):
            VaultPage {
                conflictHeader
                lineDiffSwitch
                comparisonContent(note: note, copy: copy)

                if actionsInline {
                    resolutionButtons
                        .padding(.top, VaultSpacing.s)
                }
            }
        case .noteMissing(let copy):
            // No line diff: there is nothing to compare the copy with.
            VaultPage {
                conflictHeader
                versions {
                    pane(.note) {
                        Text(ConflictLabels.noteMissing)
                            .font(ConflictText.values(in: .current).missingNote)
                            .foregroundStyle(Color.vaultSecondaryLabel)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    fileSection(.copy, content: copy)
                }

                if actionsInline {
                    resolutionButtons
                        .padding(.top, VaultSpacing.s)
                }
            }
        }
    }

    @ViewBuilder
    private func unavailablePage(_ content: some View) -> some View {
        switch DesignRevision.current {
        case .classic where actionsInline:
            VaultPage {
                content
                resolutionButtons
            }
        case .classic:
            content
        case .next:
            VaultPage {
                content
                if actionsInline {
                    resolutionButtons
                        .padding(.top, VaultSpacing.s)
                }
            }
        }
    }

    /// Keep Both, which discards nothing, leads; the two single-version choices
    /// share a row so neither looks safer (decisions 027/028). For a note that no
    /// longer exists Restore Note leads (#604). Each choice confirms with Cancel.
    @ViewBuilder
    private var resolutionButtons: some View {
        let choices = page.choices
        if choices.contains(.keepBoth) {
            VStack(spacing: VaultSpacing.s) {
                Button {
                    confirmAction(.keepBoth)
                } label: {
                    Text(ConflictLabels.buttonTitle(.keepBoth))
                }
                .buttonStyle(.vault(ConflictButtons.kind(of: .keepBoth, among: choices), compact: true))
                .accessibilityHint(ConflictLabels.hint(.keepBoth))

                ConflictVersionChoices {
                    Button {
                        confirmAction(.keepNote)
                    } label: {
                        Label(ConflictLabels.buttonTitle(.keepNote), systemImage: ConflictLabels.systemImage(.note))
                    }
                    .buttonStyle(.vault(ConflictButtons.kind(of: .keepNote, among: choices), compact: true))
                    .accessibilityHint(ConflictLabels.hint(.keepNote))

                    Button {
                        confirmAction(.keepCopy)
                    } label: {
                        Label(ConflictLabels.buttonTitle(.keepCopy), systemImage: ConflictLabels.systemImage(.copy))
                    }
                    .buttonStyle(.vault(ConflictButtons.kind(of: .keepCopy, among: choices), compact: true))
                    .accessibilityHint(ConflictLabels.hint(.keepCopy))
                }
            }
        } else {
            VStack(spacing: VaultSpacing.s) {
                ForEach(choices, id: \.self) { choice in
                    Button {
                        confirmAction(choice)
                    } label: {
                        Label(ConflictLabels.buttonTitle(choice), systemImage: ConflictLabels.systemImage(choice))
                    }
                    .buttonStyle(.vault(ConflictButtons.kind(of: choice, among: choices), compact: true))
                    .accessibilityHint(ConflictLabels.hint(choice))
                }
            }
        }
    }

    @ViewBuilder
    private var conflictHeader: some View {
        switch DesignRevision.current {
        case .classic:
            headerCard
        case .next:
            ConflictHeading(
                fileName: (conflict.originalPath as NSString).lastPathComponent,
                folder: (conflict.originalPath as NSString).deletingLastPathComponent,
                date: conflict.formattedConflictDate,
                attribution: labels.attribution
            )
        }
    }

    /// File name, its folder, the conflict time and whose change won. At the
    /// accessibility sizes the glyph moves above the text, so the file name
    /// gets the card's full width instead of breaking mid-word (#187 review).
    private var headerCard: some View {
        let fileName = (conflict.originalPath as NSString).lastPathComponent
        let folder = (conflict.originalPath as NSString).deletingLastPathComponent
        let layout = actionsInline
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: VaultSpacing.s))
            : AnyLayout(HStackLayout(alignment: .top, spacing: VaultSpacing.m))
        return layout {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title3)
                .foregroundStyle(Color.statusAttention)
                .frame(minWidth: 28, alignment: .leading)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: VaultSpacing.xs) {
                Text(fileName)
                    .font(.headline)
                    .foregroundStyle(Color.vaultLabel)
                    .fixedSize(horizontal: false, vertical: true)
                // Wraps label by label at large text sizes instead of
                // breaking the folder or the date mid-word.
                VaultFlowLayout(spacing: VaultSpacing.s) {
                    if !folder.isEmpty {
                        Label(folder, systemImage: "folder")
                    }
                    Label(conflict.formattedConflictDate, systemImage: "clock")
                    Label(labels.attribution, systemImage: "arrow.triangle.branch")
                }
                .font(.footnote)
                .foregroundStyle(Color.vaultSecondaryLabel)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(VaultSpacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .vaultCard()
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var lineDiffSwitch: some View {
        switch DesignRevision.current {
        case .classic:
            Toggle(L10n.tr("Show Line-by-Line Diff"), isOn: $showLineDiff)
                .font(.subheadline)
                .foregroundStyle(Color.vaultLabel)
                .tint(Color.vaultAccent)
                .padding(.horizontal, VaultSpacing.l)
                .frame(minHeight: VaultMetrics.compactButtonHeight)
                .vaultCard()
        case .next:
            Toggle(isOn: $showLineDiff) {
                VaultRow(L10n.tr("Show Line-by-Line Diff"))
            }
            .tint(Color.vaultAccent)
            .modifier(VaultToggleLayout())
        }
    }

    /// The body of the comparison — line-by-line diff (with a colour/sign legend)
    /// or the two side-by-side file panes. Extracted from `body` to keep each
    /// view expression small enough for the Swift type-checker.
    @ViewBuilder
    private func comparisonContent(note: String, copy: String) -> some View {
        if showLineDiff {
            switch DesignRevision.current {
            case .classic:
                VStack(alignment: .leading, spacing: VaultSpacing.s) {
                    Text(L10n.tr("Differences"))
                        .font(.subheadline.bold())
                        .foregroundStyle(Color.vaultLabel)
                    diffLegend
                    LineDiffView(original: note, conflict: copy)
                }
                .padding(VaultSpacing.l)
                .frame(maxWidth: .infinity, alignment: .leading)
                .vaultCard()
            case .next:
                VStack(alignment: .leading, spacing: VaultSpacing.m) {
                    ConflictPartTitle(text: L10n.tr("Differences"))
                    diffLegend
                    LineDiffView(original: note, conflict: copy)
                }
                .padding(.vertical, VaultSpacing.m)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            versions {
                fileSection(.note, content: note)
                fileSection(.copy, content: copy)
            }
        }
    }

    /// The two versions: each on a card of its own in the released look, on
    /// the page with a hairline between them in the redesign.
    @ViewBuilder
    private func versions(@ViewBuilder _ panes: () -> some View) -> some View {
        switch DesignRevision.current {
        case .classic: panes()
        case .next: VaultCardGroup(content: panes)
        }
    }

    /// Legend so the +/green and -/red mapping is explicit (colour is never the
    /// only signal — the +/- symbols carry the same meaning for colourblind and
    /// VoiceOver users).
    private var diffLegend: some View {
        let layout = AnyLayout(ConflictText.legendLayout(in: .current))
        return layout {
            Label(ConflictLabels.title(.copy), systemImage: "plus")
                .foregroundStyle(Color.statusSuccessText)
            Label(ConflictLabels.title(.note), systemImage: "minus")
                .foregroundStyle(Color.statusErrorText)
        }
        .font(ConflictText.values(in: .current).legend)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ConflictLabels.legendAccessibilityLabel)
    }

    private func skipThisFile() {
        // The button handler returns immediately; the ignore write, the
        // conflict-copy cleanup and the rescan run off the main actor inside
        // the manager (#184), and only the alert state comes back here.
        Task { @MainActor in
            let outcome = await syncthingManager.skipFileAndCleanupConflicts(
                folderID: folderID,
                originalPath: conflict.originalPath
            )
            switch ConflictLabels.skipOutcome(
                error: outcome.error,
                refusal: outcome.refusal,
                removed: outcome.removedConflicts,
                originalPath: conflict.originalPath
            ) {
            case .skipped(let message):
                skipMessage = message
                showSkipConfirmation = true
            case .refused(let text, let next):
                showRefused(text, then: next)
            case .failed(let message):
                skipErrorMessage = message
                showSkipError = true
            }
        }
    }

    /// One version of the note. Both versions look alike, so neither reads
    /// as the one to keep (#187 review). Long lines scroll sideways with a
    /// visible indicator; at the accessibility sizes they wrap instead, where
    /// a sideways scroller would show only a sliver of each line.
    private func fileSection(_ side: ConflictLabels.Side, content: String) -> some View {
        let text = Self.version(content)
        return pane(side) {
            if ConflictText.wraps(in: .current, isAccessibilitySize: actionsInline) {
                text
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ScrollView(.horizontal) {
                    text
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    /// Its words, the same ones for the eye and for a screen reader.
    static func version(_ content: String, in revision: DesignRevision = .current) -> some View {
        let text = content.isEmpty ? L10n.tr("(empty or unreadable)") : content
        let isExact = !content.isEmpty && ExactText.keepsLetters(of: content, in: revision)
        return Text(text)
            .accessibilityLabel(Text(spoken: text), isEnabled: isExact)
            .font(ConflictText.values(in: revision).version)
            .foregroundStyle(Color.vaultLabel)
            .unhyphenated(isExact)
            .systemTypesetting(!content.isEmpty && ExactText.staysWithSystem(content, in: revision))
    }

    /// The frame of one side: its title over its content.
    @ViewBuilder
    private func pane<Content: View>(_ side: ConflictLabels.Side, @ViewBuilder content: () -> Content) -> some View {
        switch DesignRevision.current {
        case .classic:
            VStack(alignment: .leading, spacing: VaultSpacing.s) {
                Label(ConflictLabels.title(side), systemImage: ConflictLabels.systemImage(side))
                    .font(.subheadline.bold())
                    .foregroundStyle(Color.vaultLabel)

                content()
            }
            .padding(VaultSpacing.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.vaultSurface, in: RoundedRectangle(cornerRadius: VaultRadius.control, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: VaultRadius.control, style: .continuous)
                    .strokeBorder(Color.vaultHairline, lineWidth: 1)
            )
        case .next:
            VStack(alignment: .leading, spacing: VaultSpacing.s) {
                ConflictPartTitle(text: ConflictLabels.title(side), systemImage: ConflictLabels.systemImage(side))
                content()
            }
            .padding(.vertical, VaultSpacing.l)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Says in the redesign why the page shows no version: at the top of the
    /// page, like every other text.
    private func notice(_ glyph: StatusLine.Glyph, tone: VaultTone = .neutral, title: String, message: String) -> some View {
        NoticeBlock(glyph: glyph, title: title, tone: tone) {
            Text(message)
                .font(.callout)
                .foregroundStyle(Color.vaultSecondaryLabel)
        } actions: {
            EmptyView()
        }
    }

    /// The note exceeds the bridge's read bound (#184, decision 041): nothing
    /// was loaded, so nothing is rendered or diffed here. The resolution bar
    /// stays — the choice remains manual (decision 028); only the comparison
    /// moves to Obsidian.
    private func tooLargeContent(bytes: Int64) -> some View {
        unreadContent(
            title: L10n.tr("Too Large to Compare"),
            message: L10n.fmt(
                "This note is %@ — above the %@ VaultSync loads for a comparison. Compare the versions in Obsidian, then choose which one to keep below.",
                Self.formattedBytes(bytes),
                Self.formattedBytes(SyncBridgeService.maxReadFileBytes())
            )
        )
    }

    /// The note no longer exists and its copy is over the read bound: the
    /// copy is read in Obsidian, and only Restore Note is offered (#604).
    private func copyTooLargeToShowContent(bytes: Int64) -> some View {
        unreadContent(
            title: ConflictLabels.copyTooLargeToShowTitle,
            message: ConflictLabels.copyTooLargeToShow(
                copySize: Self.formattedBytes(bytes),
                bound: Self.formattedBytes(SyncBridgeService.maxReadFileBytes())
            )
        )
    }

    @ViewBuilder
    private func unreadContent(title: String, message: String) -> some View {
        switch DesignRevision.current {
        case .classic:
            ContentUnavailableView {
                Label(title, systemImage: "doc.text.magnifyingglass")
            } description: {
                Text(message)
            }
        case .next:
            notice(.symbol("doc.text.magnifyingglass"), title: title, message: message)
        }
    }

    private static func formattedBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    private func loadContent() async {
        pageLoad += 1
        let load = pageLoad
        page = .loading
        #if DEBUG
        // LAB: the design-preview fixture runs without an engine, so there
        // is nothing to read — show its fictional note bodies (#187, #604).
        if UIAuditFixture.active == UIAuditFixture.designPreview {
            page = DesignPreviewFixture.conflictPage
            showLineDiff = DesignPreviewFixture.showsLineDiff
            if let choice = DesignPreviewFixture.conflictConfirmation {
                confirmAction(choice)
            }
            return
        }
        #endif
        let capturedFolderID = folderID
        let capturedConflict = conflict
        let read = await Task.detached {
            Self.readPage(folderID: capturedFolderID, conflict: capturedConflict)
        }.value
        // A load started earlier and ending later would show an older page.
        guard load == pageLoad else { return }
        page = read
    }

    /// Both bounded reads, and the page they give.
    nonisolated static func readPage(folderID: String, conflict: SyncthingManager.ConflictInfo) -> ConflictPage {
        let limit = SyncBridgeService.maxReadFileBytes()
        let note = boundedRead(folderID: folderID, relPath: ConflictLabels.relativePath(.note, of: conflict), limit: limit)
        let copy = boundedRead(folderID: folderID, relPath: ConflictLabels.relativePath(.copy, of: conflict), limit: limit)
        return ConflictPage.from(note: note, copy: copy)
    }

    /// The bridge enforces the bound; this side re-checks the bytes it got,
    /// so a stale bridge can never hand the diff a note above the limit
    /// (same bound in both layers, decision 041).
    private nonisolated static func boundedRead(folderID: String, relPath: String, limit: Int64) -> SyncBridgeService.ConflictFileRead {
        let read = SyncBridgeService.readFileContent(folderID: folderID, relPath: relPath)
        if case .content(let text) = read, Int64(text.utf8.count) > limit {
            return .tooLarge(bytes: Int64(text.utf8.count))
        }
        return read
    }

    private func confirmAction(_ action: ConflictLabels.Choice) {
        actionToConfirm = action
        showConfirmAlert = true
    }

    private func executeAction(_ action: ConflictLabels.Choice) {
        let noteName = (conflict.originalPath as NSString).lastPathComponent
        var renamedTo = ""
        let answer: String?
        switch ConflictLabels.bridgeCall(action) {
        case .resolve(let keepConflict):
            answer = syncthingManager.resolveConflict(
                folderID: folderID,
                conflictFileName: conflict.conflictPath,
                keepConflict: keepConflict
            )
        case .keepBoth:
            let (err, newPath) = syncthingManager.keepBothConflict(folderID: folderID, conflict: conflict)
            answer = err
            renamedTo = newPath.map { ($0 as NSString).lastPathComponent } ?? L10n.tr("a new name")
        case .restoreNote:
            answer = syncthingManager.restoreNoteFromConflictCopy(folderID: folderID, conflictFileName: conflict.conflictPath)
        case .deleteCopyOfMissingNote:
            answer = syncthingManager.deleteConflictCopyOfMissingNote(folderID: folderID, conflictFileName: conflict.conflictPath)
        }
        switch ConflictLabels.outcome(of: action, bridgeAnswer: answer, noteName: noteName, renamedTo: renamedTo) {
        case .done(let message):
            resultSummaryMessage = message
            showResultSummary = true
        case .refused(let text):
            showRefused(text, then: .reload)
        case .failed(let message):
            alertMessage = message
            showAlert = true
        }
    }

    /// The bridge found the note in another state than the page showed: one
    /// alert, then the page shows what is there now, or closes (#604).
    private func showRefused(_ text: ConflictLabels.AlertText, then next: ConflictLabels.AfterRefusal) {
        refusal = text
        closesAfterRefusal = next == .close
        showRefusal = true
        if next == .reload {
            Task { await loadContent() }
        }
    }
}
