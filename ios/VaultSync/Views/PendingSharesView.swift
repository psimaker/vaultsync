import SwiftUI

struct PendingSharesView: View {
    let pendingFolders: [SyncthingManager.PendingFolderInfo]
    let ignoredFolders: [SyncthingManager.PendingFolderInfo]
    let failureByFolderID: [String: SyncUserError]
    /// Where each share would arrive if it were accepted now (#270).
    var destinationByFolderID: [String: PendingShareDestination.Line] = [:]
    let inFlightFolderIDs: Set<String>
    /// Shares whose accept the engine has not confirmed yet (#341).
    var awaitingFolderIDs: Set<String> = []
    let obsidianAccessible: Bool
    /// The offered shares could not be read (#464): the rows below are the
    /// last ones read, and an empty list is not "nothing is offered".
    var listUnreadable: Bool = false
    /// The home screen's one filled button in the redesign.
    var filledAction: HomeAction?
    var onAccept: (SyncthingManager.PendingFolderInfo) -> Void
    var onRetry: (SyncthingManager.PendingFolderInfo) -> Void
    var onIgnore: (SyncthingManager.PendingFolderInfo) -> Void
    var onRestoreIgnored: (SyncthingManager.PendingFolderInfo) -> Void
    var onChooseTarget: (SyncthingManager.PendingFolderInfo) -> Void
    var onReconnectObsidian: () -> Void

    var body: some View {
        switch DesignRevision.current {
        case .classic: classic
        case .next: next
        }
    }

    /// Flat, one share below the other. The card on the missing access carries
    /// its button as text: the home screen already fills the same action.
    private var next: some View {
        VStack(alignment: .leading, spacing: VaultSpacing.m) {
            if !obsidianAccessible {
                ActionCard(
                    status: .attention,
                    title: L10n.tr("Connect Obsidian to accept shares"),
                    message: L10n.tr("Share requests are shown below, but Accept and Retry are disabled until your Obsidian folder is connected."),
                    secondary: {
                        AnyView(
                            Button(L10n.tr("Reconnect Obsidian Folder"), action: onReconnectObsidian)
                                .buttonStyle(.vault(.tinted, compact: true))
                        )
                    }
                )
            }
            if listUnreadable {
                PendingSharesUnreadableNotice()
            } else if pendingFolders.isEmpty {
                Label(L10n.tr("No active pending shares"), systemImage: "checkmark.circle")
                    .font(.callout)
                    .foregroundStyle(Color.vaultSecondaryLabel)
            }
            VaultCardGroup {
                ForEach(pendingFolders) { folder in
                    pendingNotice(folder)
                        .padding(.vertical, 14)
                }
                if !ignoredFolders.isEmpty {
                    ignoredShares
                }
            }
        }
    }

    private func pendingNotice(_ folder: SyncthingManager.PendingFolderInfo) -> some View {
        let awaiting = awaitingFolderIDs.contains(folder.id)
        let failure = awaiting ? nil : failureByFolderID[folder.id]
        return NoticeBlock(
            glyph: Self.glyph(awaiting: awaiting, needsDecision: failure != nil),
            title: displayName(for: folder),
            tone: failure == nil ? .neutral : .attention
        ) {
            statusChip(awaiting: awaiting, needsDecision: failure != nil)
            Text(offeredByDescription(for: folder))
                .font(.subheadline)
                .foregroundStyle(Color.vaultSecondaryLabel)
            if let destination = destinationByFolderID[folder.id] {
                Text(destination.text)
                    .font(.subheadline)
                    .foregroundStyle(destination.isCaution ? Color.statusAttentionText : Color.vaultSecondaryLabel)
            }
            if awaiting {
                Text(SyncthingManager.acceptNotConfirmedNote)
                    .font(.callout)
                    .foregroundStyle(Color.vaultSecondaryLabel)
            }
            if let failure {
                Text(failure.message)
                    .font(.callout)
                    .foregroundStyle(Color.statusAttentionText)
                if !failure.remediation.isEmpty {
                    Text(failure.remediation)
                        .font(.callout)
                        .foregroundStyle(Color.vaultSecondaryLabel)
                }
            }
        } actions: {
            VStack(spacing: VaultSpacing.s) {
                pendingActions(folder, awaiting: awaiting, needsDecision: failure != nil)
            }
            .padding(.top, VaultSpacing.s)
        }
    }

    static func glyph(awaiting: Bool, needsDecision: Bool) -> StatusLine.Glyph {
        if needsDecision { return .mark(.triangle) }
        return awaiting ? .mark(.hourglass) : .symbol("tray.and.arrow.down")
    }

    private var ignoredShares: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: VaultSpacing.l) {
                ForEach(ignoredFolders) { folder in
                    VStack(alignment: .leading, spacing: VaultSpacing.s) {
                        VStack(alignment: .leading, spacing: VaultSpacing.xs) {
                            Text(displayName(for: folder))
                                .font(.body.weight(.medium))
                                .foregroundStyle(Color.vaultLabel)
                            Text(offeredByDescription(for: folder))
                                .font(.subheadline)
                                .foregroundStyle(Color.vaultSecondaryLabel)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityElement(children: .combine)
                        ignoredActions(folder)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, VaultSpacing.m)
        } label: {
            Text(L10n.fmt("Ignored shares (%d)", ignoredFolders.count))
                .font(.body.weight(.medium))
                .foregroundStyle(Color.vaultAccentText)
                .multilineTextAlignment(.leading)
                .frame(minHeight: VaultMetrics.rowMinHeight)
        }
        .tint(Color.vaultAccentText)
    }

    private var classic: some View {
        VStack(alignment: .leading, spacing: VaultSpacing.m) {
            if !obsidianAccessible {
                ActionCard(
                    status: .attention,
                    title: L10n.tr("Connect Obsidian to accept shares"),
                    message: L10n.tr("Share requests are shown below, but Accept and Retry are disabled until your Obsidian folder is connected."),
                    actionTitle: L10n.tr("Reconnect Obsidian Folder"),
                    action: onReconnectObsidian
                )
            }

            if listUnreadable {
                PendingSharesUnreadableNotice()
            } else if pendingFolders.isEmpty {
                Label(L10n.tr("No active pending shares"), systemImage: "checkmark.circle")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.vaultSecondaryLabel)
                    .padding(.horizontal, VaultSpacing.xs)
            }

            ForEach(pendingFolders) { folder in
                pendingCard(folder)
            }

            if !ignoredFolders.isEmpty {
                ignoredSharesCard
            }
        }
    }

    /// One offer on the info wash (#187) — the attention wash once the
    /// automatic pass parked it, so a share waiting on a decision reads
    /// differently from one that is simply ready.
    private func pendingCard(_ folder: SyncthingManager.PendingFolderInfo) -> some View {
        // A share whose accept is queued in the engine waits for it: no
        // failure, and nothing a failure shows (#341).
        let awaiting = awaitingFolderIDs.contains(folder.id)
        let failure = awaiting ? nil : failureByFolderID[folder.id]
        let hasFailure = failure != nil
        return VStack(alignment: .leading, spacing: VaultSpacing.m) {
            HStack(alignment: .top, spacing: VaultSpacing.m) {
                Image(systemName: hasFailure ? "exclamationmark.circle.fill" : (awaiting ? "hourglass" : "tray.and.arrow.down.fill"))
                    .font(.title3)
                    .foregroundStyle(hasFailure ? Color.statusAttention : Color.statusInfo)
                    .vaultLeadingSlot()
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: VaultSpacing.xs) {
                    Text(displayName(for: folder))
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.vaultLabel)
                    statusChip(awaiting: awaiting, needsDecision: hasFailure)
                    Text(offeredByDescription(for: folder))
                        .font(.footnote)
                        .foregroundStyle(Color.vaultSecondaryLabel)

                    // Before the tap, not after: where the vault will be,
                    // and whether Obsidian shows vaults from there (#270).
                    if let destination = destinationByFolderID[folder.id] {
                        Text(destination.text)
                            .font(.footnote)
                            .foregroundStyle(destination.isCaution ? Color.statusAttentionText : Color.vaultSecondaryLabel)
                    }

                    if awaiting {
                        Text(SyncthingManager.acceptNotConfirmedNote)
                            .font(.subheadline)
                            .foregroundStyle(Color.vaultSecondaryLabel)
                    }

                    if let failure {
                        Text(failure.message)
                            .font(.subheadline)
                            .foregroundStyle(Color.statusAttentionText)
                        if !failure.remediation.isEmpty {
                            Text(failure.remediation)
                                .font(.footnote)
                                .foregroundStyle(Color.vaultSecondaryLabel)
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .combine)

            pendingActions(folder, awaiting: awaiting, needsDecision: hasFailure)
        }
        .padding(VaultSpacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .vaultCard(tone: hasFailure ? .attention : .info)
    }

    private func statusChip(awaiting: Bool, needsDecision: Bool) -> StatusChip {
        StatusChip(
            text: needsDecision
                ? L10n.tr("Needs Attention")
                : (awaiting ? SyncthingManager.acceptNotConfirmedTitle : L10n.tr("Ready")),
            tone: needsDecision ? .attention : .info
        )
    }

    @ViewBuilder
    private func pendingActions(
        _ folder: SyncthingManager.PendingFolderInfo, awaiting: Bool, needsDecision: Bool
    ) -> some View {
        let inFlight = inFlightFolderIDs.contains(folder.id)
        let acceptKind = HomeAction.acceptShare(id: folder.id).buttonKind(filled: filledAction)
        VaultButtonRow {
            if inFlight {
                HStack(spacing: VaultSpacing.s) {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityHidden(true)
                    Text(L10n.tr("Applying…"))
                        .font(.noticeHint)
                        .foregroundStyle(Color.vaultSecondaryLabel)
                }
                .frame(maxWidth: .infinity, minHeight: VaultMetrics.compactButtonHeight)
            } else if !needsDecision {
                Button(L10n.tr("Accept Share")) {
                    onAccept(folder)
                }
                .buttonStyle(.vault(acceptKind, compact: true))
                .disabled(!obsidianAccessible)
            } else {
                // Not "Retry": most parks come from the AUTOMATIC pass
                // (e.g. a merge waiting for consent) — "Retry" falsely
                // implied a prior attempt by the user (#71).
                Button(L10n.tr("Review and Accept")) {
                    onRetry(folder)
                }
                .buttonStyle(.vault(acceptKind, compact: true))
                .disabled(!obsidianAccessible)
            }

            if Self.offersIgnoreAndChooseVault(awaiting: awaiting) {
                Button(L10n.tr("Ignore for Now")) {
                    onIgnore(folder)
                }
                .buttonStyle(.vault(.neutral, compact: true))
                .disabled(inFlight)
            }
        }

        // The per-share manual path (#52): pick an existing empty vault or
        // create a custom-named folder instead of the share-label default.
        if !inFlight && Self.offersIgnoreAndChooseVault(awaiting: awaiting) {
            Button(L10n.tr("Choose Vault…")) {
                onChooseTarget(folder)
            }
            .buttonStyle(.vault(.neutral, compact: true))
            .disabled(!obsidianAccessible)
        }
    }

    /// The accepts that can be the home screen's filled button. A share keeps
    /// its claim while its accept runs, so that no other button turns filled
    /// for that moment. Accepting one that is not confirmed yet changes nothing.
    static func acceptActions(
        for folders: [SyncthingManager.PendingFolderInfo], awaiting: Set<String>
    ) -> [HomeAction] {
        folders.filter { !awaiting.contains($0.id) }.map { .acceptShare(id: $0.id) }
    }

    /// Whether a row offers "Ignore for Now" and "Choose Vault…". Not while
    /// its accept is queued in the engine (#341): ignoring the share does not
    /// withdraw that accept, and another folder cannot replace the one it
    /// asked for, so neither button may look as if it could.
    static func offersIgnoreAndChooseVault(awaiting: Bool) -> Bool {
        !awaiting
    }

    private var ignoredSharesCard: some View {
        DisclosureGroup(L10n.fmt("Ignored shares (%d)", ignoredFolders.count)) {
            VStack(alignment: .leading, spacing: VaultSpacing.l) {
                ForEach(ignoredFolders) { folder in
                    VStack(alignment: .leading, spacing: VaultSpacing.s) {
                        VStack(alignment: .leading, spacing: VaultSpacing.xxs) {
                            Text(displayName(for: folder))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.vaultLabel)
                            Text(offeredByDescription(for: folder))
                                .font(.footnote)
                                .foregroundStyle(Color.vaultSecondaryLabel)
                        }
                        .accessibilityElement(children: .combine)
                        ignoredActions(folder)
                    }
                }
            }
            .padding(.top, VaultSpacing.m)
        }
        .font(.subheadline)
        .tint(Color.vaultAccentText)
        .padding(VaultSpacing.l)
        .vaultCard()
    }

    /// Restoring hands the share back to auto-accept; "Choose Vault…" accepts
    /// it directly into a picked target instead (#52).
    private func ignoredActions(_ folder: SyncthingManager.PendingFolderInfo) -> some View {
        VaultButtonRow {
            Button(L10n.tr("Restore Share")) {
                onRestoreIgnored(folder)
            }
            .buttonStyle(.vault(.neutral, compact: true))
            Button(L10n.tr("Choose Vault…")) {
                onChooseTarget(folder)
            }
            .buttonStyle(.vault(.neutral, compact: true))
            .disabled(!obsidianAccessible)
        }
    }

    private func displayName(for folder: SyncthingManager.PendingFolderInfo) -> String {
        folder.label.isEmpty ? folder.id : folder.label
    }

    private func offeredByDescription(for folder: SyncthingManager.PendingFolderInfo) -> String {
        let names = folder.offeredBy.map { offeredDevice in
            offeredDevice.name.isEmpty ? offeredDevice.deviceID : offeredDevice.name
        }
        if names.isEmpty {
            return L10n.tr("Shared by an unknown device")
        }
        return L10n.fmt("Shared by: %@", names.joined(separator: ", "))
    }
}

/// What every place that lists the offered shares shows while they could not
/// be read (#464): the Sync tab's Pending Shares and the onboarding's offers.
struct PendingSharesUnreadableNotice: View {
    var body: some View {
        VaultNotice(
            systemImage: "exclamationmark.triangle",
            text: SyncthingManager.pendingFoldersUnreadableNote,
            tone: .attention
        )
    }
}
