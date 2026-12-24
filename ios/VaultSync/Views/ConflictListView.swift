import SwiftUI

struct ConflictListView: View {
    let folderID: String
    /// When this folder syncs the whole Obsidian directory, scope the list to a
    /// single vault's subdirectory (e.g. "brain"); nil shows the folder's
    /// conflicts as a whole.
    var pathPrefix: String? = nil
    let syncthingManager: SyncthingManager

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// Read live from the manager so a conflict resolved in the detail view
    /// disappears immediately. The view previously held a by-value snapshot
    /// captured at push time, which left resolved files as tappable dead rows.
    private var conflicts: [SyncthingManager.ConflictInfo] {
        let all = syncthingManager.conflictFiles[folderID] ?? []
        guard let prefix = pathPrefix else { return all }
        return all.filter { $0.belongs(toVault: prefix) }
    }

    var body: some View {
        VaultPage {
            if !conflicts.isEmpty {
                count
            }
            doctrine

            if conflicts.isEmpty {
                VaultEmptyState(
                    systemImage: "checkmark",
                    title: L10n.tr("All conflicts resolved")
                )
            } else {
                VaultSectionHeader(L10n.tr("Conflicted Files"))
                VaultCardGroup {
                    ForEach(conflicts) { conflict in
                        NavigationLink(value: SyncRoute.conflict(folderID: folderID, conflict: conflict)) {
                            VaultRow(
                                conflict.originalPath,
                                subtitle: ConflictLabels(conflict: conflict, devices: syncthingManager.devices)
                                    .listSubtitle(date: conflict.formattedConflictDate),
                                systemImage: rowSymbol,
                                iconTint: DesignRevision.current == .classic ? .statusAttention : nil
                            ) {
                                VaultChevron()
                            }
                        }
                        .buttonStyle(.vaultRow)
                    }
                }
            }
        }
        .navigationTitle(L10n.tr("Conflicts"))
        .navigationBarTitleDisplayMode(.large)
    }

    @ViewBuilder
    private var count: some View {
        let text = VaultStatusModel.Label.conflicts(Set(conflicts.map(\.originalPath)).count).text
        switch DesignRevision.current {
        case .classic:
            StatusChip(text: text, tone: .attention, systemImage: "exclamationmark.triangle.fill")
        case .next:
            StatusLine(mark: SyncStatus.attention.mark, text: text, tone: .attention)
        }
    }

    /// The doctrine in one sentence (decisions 027/028): no automatic choice,
    /// and Keep Both never replaces a file.
    @ViewBuilder
    private var doctrine: some View {
        let text = L10n.tr("Each of these notes was changed in two places that were out of sync. Nothing is deleted until you choose, and “Keep Both” never overwrites a copy.")
        switch DesignRevision.current {
        case .classic:
            Text(text)
                .font(.subheadline)
                .foregroundStyle(Color.vaultSecondaryLabel)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, VaultSpacing.xs)
        case .next:
            SetupHint(text)
        }
    }

    /// In the redesign the glyph gives its width to the path at the
    /// accessibility sizes, like the glyphs of the vault rows.
    private var rowSymbol: String? {
        DesignRevision.current == .next && dynamicTypeSize.isAccessibilitySize ? nil : "doc.text"
    }
}

extension SyncthingManager.ConflictInfo {
    /// True when this conflict's folder-relative path lives inside the named vault
    /// subdirectory (exact `vault/…` match, tolerating a stray leading slash).
    /// Used to attribute conflicts to a single vault when one Syncthing folder
    /// covers the whole Obsidian directory.
    func belongs(toVault vault: String) -> Bool {
        let path = originalPath.hasPrefix("/") ? String(originalPath.dropFirst()) : originalPath
        return path == vault || path.hasPrefix(vault + "/")
    }

    private static let conflictDateParser: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private static let conflictDateDisplay: DateFormatter = {
        let f = DateFormatter()
        // Localized styles (not a fixed pattern) so the displayed date follows
        // the user's locale and 12/24-hour preference.
        f.locale = .autoupdatingCurrent
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    /// Parses the Syncthing conflict-filename timestamp (e.g. "20260530-143000")
    /// into a locale-aware display string, shared by the list and the diff view.
    var formattedConflictDate: String {
        guard let date = Self.conflictDateParser.date(from: conflictDate) else { return conflictDate }
        return Self.conflictDateDisplay.string(from: date)
    }
}
