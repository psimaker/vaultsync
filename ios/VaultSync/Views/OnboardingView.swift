import SwiftUI

struct OnboardingView: View {
    @Binding var hasCompletedOnboarding: Bool
    var syncthingManager: SyncthingManager
    var vaultManager: VaultManager
    var subscriptionManager: SubscriptionManager
    var shareAccept: ShareAcceptCoordinator
    var hubLinkRouter: HubLinkRouter

    // Live setup actions — each step launches the real task instead of describing it.
    @State private var showObsidianPicker = false
    @State private var showAddDevice = false
    /// The Add Hub sheet (#174), with the pairing link that opened it, if any.
    @State private var addHubRequest: AddHubRequest?
    @State private var alertMessage: String?
    @State private var showAlert = false
    /// Non-error notice (e.g. "you selected a single vault") — its own alert so
    /// it is not presented under the "Error" title.
    @State private var infoMessage: String?
    @State private var showInfoAlert = false
    /// The info alert's title when a note brings its own (#341).
    @State private var infoTitle: String?
    /// Set when AddDeviceSheet reports a successful add; presented from the
    /// sheet's onDismiss (#95).
    @State private var showDeviceAddedHint = false
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var obsidianConnected: Bool { vaultManager.isAccessible }
    private var deviceAdded: Bool { !syncthingManager.devices.isEmpty }
    private var vaultSyncing: Bool { !syncthingManager.folders.isEmpty }
    private var allStepsComplete: Bool { obsidianConnected && deviceAdded && vaultSyncing }
    /// The first unfinished step — its action is the screen's main action.
    private var nextStep: Int? {
        [obsidianConnected, deviceAdded, vaultSyncing].firstIndex(of: false).map { $0 + 1 }
    }

    var body: some View {
        NavigationStack {
            VaultPage {
                setupScreen
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                bottomBar
            }
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showObsidianPicker) {
                FolderPicker(initialDirectoryURL: ObsidianReconnectFlow.pickerStartURL(selectedFolder: vaultManager.obsidianDirectoryURL), onCancel: {
                    showObsidianPicker = false
                }) { url in
                    showObsidianPicker = false
                    Task {
                        // Same sequence as the home screen's reconnect flow
                        // (#53/#92): granting access produces no pendingFolders
                        // change event, so an offer that arrived before the
                        // grant would sit untouched. The accept pass runs only
                        // after the reconcile settled paths (#56, decision 008).
                        if let err = await ObsidianReconnectFlow.run(
                            grantAccess: { vaultManager.grantAccess(url: url, engineHasFolders: !syncthingManager.folders.isEmpty) },
                            onGrantSucceeded: {
                                shareAccept.clearRecordedFailures()
                                if let advisory = vaultManager.selectionAdvisory {
                                    infoMessage = advisory
                                    showInfoAlert = true
                                    vaultManager.clearSelectionAdvisory()
                                }
                            },
                            reconcile: {
                                await syncthingManager.reconcileFolderPaths(
                                    obsidianRoot: vaultManager.obsidianBasePath
                                ).value
                            },
                            retryPendingShares: {
                                shareAccept.runAutomaticPass()
                            }
                        ) {
                            alertMessage = ObsidianReconnectFlow.alertText(forRefusedGrant: err)
                            showAlert = true
                        }
                    }
                }
            }
            .sheet(isPresented: $showAddDevice, onDismiss: presentDeviceAddedHintIfNeeded) {
                AddDeviceSheet(
                    syncthingManager: syncthingManager,
                    onError: { message in
                        alertMessage = message
                        showAlert = true
                    },
                    onAdded: { showDeviceAddedHint = true },
                    // A Hub QR scanned here opens Add Hub once this sheet is gone.
                    onHubLink: { hubLinkRouter.queue($0) }
                )
            }
            .sheet(item: $addHubRequest) { request in
                // Onboarding shows the Hub's share on its own step 3, so
                // the hand-off has no "Review in Sync".
                AddHubSheet(
                    syncthingManager: syncthingManager,
                    vaultManager: vaultManager,
                    shareAccept: shareAccept,
                    link: request.link
                )
            }
            .alert(L10n.tr("Something Went Wrong"), isPresented: $showAlert) {
                Button("OK") { }
            } message: {
                Text(alertMessage ?? "")
            }
            .alert(infoTitle ?? L10n.tr("Note"), isPresented: $showInfoAlert) {
                Button("OK") { infoTitle = nil }
            } message: {
                Text(infoMessage ?? "")
            }
        }
        .onAppear {
            // The unit-test host must never manage the process-global engine
            // lifecycle — see TestHost.
            guard !TestHost.isActive else { return }
            #if DEBUG
            // A UI-audit fixture run seeds manager state directly and never
            // manages the engine — see UIAuditFixture.
            if UIAuditFixture.active == UIAuditFixture.designPreview {
                DesignPreviewFixture.seed(syncthingManager: syncthingManager, vaultManager: vaultManager)
                DesignPreviewFixture.seedOnboarding(syncthingManager: syncthingManager, vaultManager: vaultManager)
            }
            guard !UIAuditFixture.isActive else { return }
            #endif
            // Third consumer of the #60 state (#61): a background handler can
            // have started the engine before onboarding ever renders — a
            // direct start() here raced the scene handler and could flash
            // the Go floor's "already running" as an error mid-onboarding.
            EngineAttach.onForeground(
                syncthingManager: syncthingManager,
                vaultManager: vaultManager
            )
        }
        .onChange(of: syncthingManager.pendingFolders, initial: true) { _, _ in
            // The accept pass must not depend on ContentView being mounted
            // (#92): the same standing triggers ContentView carries, driving
            // the same coordinator with the identical gates (decision 015).
            shareAccept.runAutomaticPass()
        }
        .onChange(of: syncthingManager.pathSettlement.settled) { _, settled in
            if settled {
                shareAccept.runAutomaticPass()
            }
        }
        .onChange(of: syncthingManager.pendingFoldersUnreadable) { _, unreadable in
            // Same trigger as ContentView (decision 015, #464).
            if !unreadable {
                shareAccept.runAutomaticPass()
            }
        }
        .onChange(of: syncthingManager.selectedFolderHidesVaultsFromObsidian) { _, hides in
            // Same trigger as ContentView (decision 015): what waited only
            // for the selected folder goes on (#270).
            if !hides {
                shareAccept.runAutomaticPass()
            }
        }
        .onChange(of: shareAccept.alertMessage) { _, message in
            guard let message else { return }
            shareAccept.alertMessage = nil
            alertMessage = message
            showAlert = true
        }
        .onChange(of: shareAccept.noteAlert) { _, note in
            // A note, not a failure (#341): the info alert, under its title.
            guard let note else { return }
            shareAccept.noteAlert = nil
            infoTitle = note.title
            infoMessage = note.message
            showInfoAlert = true
        }
        .onChange(of: syncthingManager.acceptsAwaitingConfirmation) { _, _ in
            // Same trigger as ContentView (#341): a refused accept leaves the
            // share to the pass again.
            if syncthingManager.pathSettlement.settled {
                shareAccept.runAutomaticPass()
            }
        }
        // A pairing link from the Camera app (#174) opens the Add Hub sheet
        // here too — once no other sheet or alert is up.
        .task(id: hubLinkRouter.pending) {
            var gate = HubLinkGate()
            while hubLinkRouter.pending != nil, !Task.isCancelled {
                let blocked = !canPresentHubLink || HubLinkGate.somethingIsPresented()
                if gate.shouldPresent(blocked: blocked, now: Date()) {
                    presentPendingHubLink()
                    return
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        #if DEBUG
        .modifier(DesignPreviewSetupSheets(
            syncthingManager: syncthingManager, vaultManager: vaultManager,
            subscriptionManager: subscriptionManager, shareAccept: shareAccept
        ))
        #endif
    }

    private var canPresentHubLink: Bool {
        !showObsidianPicker && !showAddDevice && addHubRequest == nil && !showAlert && !showInfoAlert
            && !showDeviceAddedHint
    }

    private func presentPendingHubLink() {
        guard hubLinkRouter.pending != nil, canPresentHubLink else { return }
        switch hubLinkRouter.take() {
        case .pair(let link):
            addHubRequest = AddHubRequest(link: link)
        case .unusable(let problem):
            alertMessage = HubPairingCopy.scanProblem(problem)
            showAlert = true
        case nil:
            break
        }
    }

    // MARK: - Setup (live, actionable)

    /// The whole first run on one screen (#187 canvas): the three steps,
    /// each launching the real task instead of describing it, turning green
    /// as they complete.
    @ViewBuilder
    private var setupScreen: some View {
        VStack(alignment: .leading, spacing: DesignRevision.current == .classic ? VaultSpacing.s : VaultSpacing.l) {
            if DesignRevision.current == .classic {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Color.vaultAccent)
                    .frame(width: 56, height: 56)
                    .background(Color.vaultAccentFill, in: Circle())
                    .accessibilityHidden(true)
                    .padding(.bottom, VaultSpacing.xs)
            }

            SetupTitle(text: L10n.tr("Let’s get your vault synced"), released: .largeTitle)

            Text(L10n.tr("Three steps. They turn green as you go; you can finish later from the home screen."))
                .font(.body)
                .foregroundStyle(DesignRevision.current == .classic ? Color.vaultSecondaryLabel : .vaultLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, VaultSpacing.xl)
        .padding(.bottom, VaultSpacing.s)

        if let engineError {
            ActionCard(
                status: .error,
                title: engineError.title,
                message: engineError.message
            )
        }

        switch DesignRevision.current {
        case .classic: steps
        case .next: VaultCardGroup { steps }
        }

        if !vaultSyncing {
            // Nothing is accepted from the rows the last read left while the
            // offers cannot be read (#464): the notice alone, not a row that
            // says it is being accepted.
            if syncthingManager.pendingFoldersUnreadable {
                PendingSharesUnreadableNotice()
            } else {
                ForEach(syncthingManager.actionablePendingFolders) { folder in
                    offerStatusRow(folder)
                }
            }
        }

        SetupNotice(
            systemImage: "antenna.radiowaves.left.and.right",
            text: L10n.tr("Optional: get VaultSync Plus later for faster updates — you’ll find it on the Plus tab."),
            tone: .neutral
        )

        if noteScrolls { cloudNote }
    }

    @ViewBuilder
    private var steps: some View {
        stepCard(
            number: 1,
            isComplete: obsidianConnected,
            title: L10n.tr("Connect your Obsidian folder"),
            description: L10n.tr("Give VaultSync one-time access to your Obsidian folder so it can sync your notes. In the picker, tap Browse at the bottom, then \"On My iPhone\" → \"Obsidian\". That folder appears once Obsidian holds a vault on this iPhone: if you have none, create one in Obsidian first, with \"Store in iCloud\" turned off. If two folders there are named \"Obsidian\", Obsidian's own is the one that holds the vault you created in Obsidian on this iPhone."),
            actionTitle: L10n.tr("Connect Obsidian Folder"),
            action: { showObsidianPicker = true }
        )

        stepCard(
            number: 2,
            isComplete: deviceAdded,
            title: L10n.tr("Add your Hub or computer"),
            description: L10n.tr("Type the code your Hub printed, or scan its QR code. Using Syncthing on a computer instead? Add it by its Device ID."),
            actionTitle: L10n.tr("Add Hub"),
            action: { addHubRequest = AddHubRequest() },
            secondaryActionTitle: L10n.tr("Add Device"),
            secondaryAction: { showAddDevice = true }
        )

        stepCard(
            number: 3,
            isComplete: vaultSyncing,
            title: L10n.tr("Sync your first vault"),
            description: L10n.tr("Pick a vault when you add your Hub, or share one from Syncthing on your computer. VaultSync accepts it automatically — this turns green the moment it arrives."),
            actionTitle: nil,
            action: nil,
            // The only step that happens on ANOTHER machine — without a
            // pointer to the desktop-side steps it is a dead end (#69).
            linkTitleKey: "How to share from your computer",
            linkURL: DocURL.desktopShareHelp
        )
    }

    @ViewBuilder
    private func stepCard(
        number: Int,
        isComplete: Bool,
        title: String,
        description: String,
        actionTitle: String?,
        action: (() -> Void)?,
        secondaryActionTitle: String? = nil,
        secondaryAction: (() -> Void)? = nil,
        linkTitleKey: LocalizedStringKey? = nil,
        linkURL: URL? = nil
    ) -> some View {
        let text = stepText(title: title, description: description, isComplete: isComplete)
        let actions = stepActions(
            number: number, isComplete: isComplete, actionTitle: actionTitle, action: action,
            secondaryActionTitle: secondaryActionTitle, secondaryAction: secondaryAction,
            linkTitleKey: linkTitleKey, linkURL: linkURL
        )
        switch DesignRevision.current {
        case .classic:
            HStack(alignment: .top, spacing: 14) {
                stepIndicator(number: number, isComplete: isComplete)

                VStack(alignment: .leading, spacing: 6) {
                    text
                    actions
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(VaultSpacing.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .vaultCard()
        case .next:
            // The next step's buttons are as wide as the page's other buttons,
            // and any other step's links stay in the column of its text.
            VStack(alignment: .leading, spacing: VaultSpacing.m) {
                SetupMarkedText {
                    stepMark(number: number, isComplete: isComplete)
                } content: {
                    text
                    if number != nextStep { actions }
                }
                if number == nextStep { actions }
            }
            .padding(.vertical, VaultSpacing.l)
        }
    }

    private func stepText(title: String, description: String, isComplete: Bool) -> some View {
        // Group only the text into one VoiceOver element (so title +
        // description are read together with the completion status) while
        // leaving the action as its own focusable, activatable element —
        // combining the whole card would swallow it.
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.body.weight(.semibold))
                .foregroundStyle(isComplete ? Color.vaultSecondaryLabel : Color.vaultLabel)
            // A finished step needs no explanation any more: the check and
            // the title say it, and the open steps move up (#187).
            if !isComplete {
                Text(description)
                    .font(.subheadline)
                    .foregroundStyle(Color.vaultSecondaryLabel)
            }
        }
        // Without this the title truncates ("Deinen Obsidian-O…")
        // instead of wrapping at accessibility Dynamic Type (#67).
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityValue(isComplete ? L10n.tr("Done") : "")
    }

    @ViewBuilder
    private func stepActions(
        number: Int,
        isComplete: Bool,
        actionTitle: String?,
        action: (() -> Void)?,
        secondaryActionTitle: String?,
        secondaryAction: (() -> Void)?,
        linkTitleKey: LocalizedStringKey?,
        linkURL: URL?
    ) -> some View {
        let isCompact = DesignRevision.current == .classic
        if !isComplete, let linkTitleKey, let linkURL {
            if number == nextStep {
                // The step that happens on the other machine: its guide is
                // the main action while it is next.
                Button {
                    openURL(linkURL)
                } label: {
                    HStack(spacing: VaultSpacing.xs) {
                        Text(linkTitleKey)
                        Image(systemName: "arrow.up.right")
                            .imageScale(.small)
                            .accessibilityHidden(true)
                    }
                }
                .buttonStyle(.vault(.primary, compact: isCompact))
                .padding(.top, VaultSpacing.xs)
            } else {
                ExternalLinkButton(titleKey: linkTitleKey, url: linkURL)
                    .font(isCompact ? .subheadline.weight(.semibold) : .body.weight(.medium))
            }
        }

        if !isComplete, let actionTitle, let action {
            if number == nextStep {
                // The next unfinished step carries the screen's main action;
                // leaving setup is the quieter choice below.
                VaultButtonRow {
                    Button(actionTitle, action: action)
                        .buttonStyle(.vault(.primary, compact: isCompact))
                    if let secondaryActionTitle, let secondaryAction {
                        Button(secondaryActionTitle, action: secondaryAction)
                            .buttonStyle(.vault(.neutral, compact: isCompact))
                    }
                }
                .padding(.top, VaultSpacing.xs)
            } else {
                VaultFlowLayout(spacing: VaultSpacing.l) {
                    stepLink(actionTitle, action: action)
                    if let secondaryActionTitle, let secondaryAction {
                        stepLink(secondaryActionTitle, action: secondaryAction)
                    }
                }
            }
        }
    }

    /// The step marker of the redesign: the number in a ring, the check mark
    /// once done. Decorative like the released one.
    @ViewBuilder
    private func stepMark(number: Int, isComplete: Bool) -> some View {
        if isComplete {
            VaultMarkView(.check)
                .foregroundStyle(Color.statusSuccess)
        } else {
            SetupRing(number: number)
        }
    }

    private func stepLink(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: VaultSpacing.xs) {
                Text(title)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(.vaultLink)
    }

    /// The canvas's step marker: the step number in an outlined circle, a
    /// filled green check once done. Decorative — the text group carries
    /// "Done" for VoiceOver.
    private func stepIndicator(number: Int, isComplete: Bool) -> some View {
        ZStack {
            if isComplete {
                Circle()
                    .fill(Color.statusSuccess)
                Image(systemName: "checkmark")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(Color.vaultOnAccent)
            } else {
                Circle()
                    .strokeBorder(Color.vaultHairline, lineWidth: 2)
                Text(number.formatted())
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.vaultSecondaryLabel)
            }
        }
        .frame(width: 28, height: 28)
        .accessibilityHidden(true)
    }

    /// Live status for a share offer that arrives during onboarding (#92):
    /// the accept pass runs right here with the home screen's gates, and this
    /// row keeps step 3 honest while it does — including the cases the pass
    /// deliberately parks (no Obsidian access yet; a decision only the full
    /// pending-shares UI can take, e.g. a non-empty target — #54).
    @ViewBuilder
    private func offerStatusRow(_ folder: SyncthingManager.PendingFolderInfo) -> some View {
        let name = folder.label.isEmpty ? folder.id : folder.label
        // An accept already queued in the engine is on its way, not a
        // decision waiting for the user (#341).
        let awaiting = syncthingManager.acceptsAwaitingConfirmation[folder.id] != nil
        let needsAttention = !awaiting && (shareAccept.pendingShareFailures[folder.id] != nil
            || !syncthingManager.autoAcceptEligiblePendingFolders.contains(where: { $0.id == folder.id }))
        let text = needsAttention
            ? L10n.fmt("Offer “%@” needs your attention. Tap “Finish Setup Later” below to review it on the home screen.", name)
            : !obsidianConnected && !awaiting
                ? L10n.fmt("Offer “%@” received — connect your Obsidian folder first.", name)
                : L10n.fmt("Offer “%@” received — accepting…", name)
        switch DesignRevision.current {
        case .classic:
            offerCard(text: text, needsAttention: needsAttention, awaiting: awaiting)
        case .next where needsAttention:
            VaultNotice(systemImage: "exclamationmark.triangle", text: text, tone: .attention)
        case .next where !obsidianConnected && !awaiting:
            VaultNotice(systemImage: "folder.badge.questionmark", text: text, tone: .attention)
        case .next:
            StatusLine(glyph: .spinner, text: text, tone: .info)
        }
    }

    private func offerCard(text: String, needsAttention: Bool, awaiting: Bool) -> some View {
        HStack(alignment: .top, spacing: VaultSpacing.m) {
            if needsAttention {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.statusAttention)
                    .accessibilityHidden(true)
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(Color.vaultLabel)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !obsidianConnected && !awaiting {
                Image(systemName: "folder.badge.questionmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.statusAttention)
                    .accessibilityHidden(true)
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(Color.vaultLabel)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityHidden(true)
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(Color.vaultLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(VaultSpacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .vaultCard(tone: needsAttention || !obsidianConnected ? .attention : .info)
        .accessibilityElement(children: .combine)
    }

    /// Post-add guidance (#95) — same hint as the main app's device flow.
    private func presentDeviceAddedHintIfNeeded() {
        guard showDeviceAddedHint else { return }
        showDeviceAddedHint = false
        infoMessage = L10n.tr("Device added. Now confirm this iPhone in Syncthing on your computer — a confirmation prompt appears there. Then share your vault to start syncing.")
        showInfoAlert = true
    }

    /// Engine start failure was invisible during onboarding (#95): userError
    /// renders only on the ContentView dashboard, so a failed start left the
    /// "Sync your first vault" step waiting forever with no explanation.
    private var engineError: SyncUserError? {
        if let userError = syncthingManager.userError { return userError }
        return syncthingManager.error.map {
            SyncUserError.from(rawMessage: $0, fallbackTitle: L10n.tr("Could Not Start Sync"))
        }
    }

    // MARK: - Bottom bar

    /// The exit stays honest (#69): "Open VaultSync" only once every step is
    /// actually done — otherwise the button says what really happens (setup
    /// continues later from the home screen). Until then it is the quiet
    /// choice: the next step's own action is the main one (#187 review).
    private var bottomBar: some View {
        VStack(spacing: VaultSpacing.s) {
            Button {
                hasCompletedOnboarding = true
            } label: {
                Text(allStepsComplete
                    ? L10n.tr("onboarding.cta.openVaultSync")
                    : L10n.tr("onboarding.cta.finishLater"))
            }
            .buttonStyle(.vault(allStepsComplete ? .primary : .neutral))

            if !noteScrolls {
                cloudNote
                    .multilineTextAlignment(DesignRevision.current == .classic ? .leading : .center)
            }
        }
        .padding(.horizontal, VaultSpacing.gutter)
        .padding(.top, VaultSpacing.m)
        .padding(.bottom, VaultSpacing.s)
        .frame(maxWidth: ConflictBarGround.maxWidth(in: .current))
        .frame(maxWidth: .infinity)
        .modifier(BottomBarGround())
    }

    private var cloudNote: some View {
        Text(L10n.tr("onboarding.welcome.benefit.noCloud"))
            .font(.footnote)
            .foregroundStyle(Color.vaultSecondaryLabel)
    }

    private var noteScrolls: Bool {
        Self.noteScrolls(in: .current, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)
    }

    /// At the largest text size the note took a quarter of an iPhone SE's screen
    /// from the page, so in the redesign it is the page's last line there.
    nonisolated static func noteScrolls(in revision: DesignRevision, isAccessibilitySize: Bool) -> Bool {
        revision == .next && isAccessibilitySize
    }

    /// The redesign gives the buttons at the bottom of every page one ground.
    private struct BottomBarGround: ViewModifier {
        func body(content: Content) -> some View {
            switch DesignRevision.current {
            case .classic: content.background(Color.vaultBackground.ignoresSafeArea(edges: .bottom))
            case .next: content.modifier(ConflictBarGround())
            }
        }
    }
}
