# Decision records

Each record explains one decision behind VaultSync's code: the context it was made in, what was decided, and the alternatives that were rejected. Code, tests, and other documents cite records by number, so a record keeps its number for good.

A record that changes an earlier one says so in its status line ("Amends 001"), and the earlier one points forward ("Amended by 102"). Read an amended record together with the records that amend it.

To add a record, take the next free number and name the file `NNN-noun-phrase.md`. Title it as the decision, in sentence case and at most 70 characters, such as "Compare folder paths by resolved location". Write Status, Context, Decision, and Consequences in at most 400 words, with the issue and pull request linked at the end, and give the record its row in this index in the same change. Records before 103 keep their original form below the status line.

Numbers 032 to 034, 092, and 101 have no record.

## Architecture decisions

The rules every change keeps: data safety, protocols and formats, security contracts, and design rules that hold across the product.

| Record | Decision | Status | Area |
|---|---|---|---|
| [001](001-folder-overlap-three-layers.md) | Two Syncthing folders never overlap on disk (three enforcement layers) | Accepted. Amended by 082 and 102. | Folders and shares |
| [002](002-manual-recovery-doctrine.md) | Recovery from data damage is never automatic | Accepted. | Folders and shares |
| [003](003-never-repoint-live-folder.md) | Never re-point a live folder (`.stfolder` marker is ground truth) | Accepted. Amended by 063. | Folders and shares |
| [004](004-fork-changes-as-patches.md) | Fork changes live as regenerated patches, not a fork repository | Accepted. | Syncthing |
| [005](005-english-literal-l10n-keys.md) | The English literal string is the localization key | Accepted. | App |
| [006](006-no-auto-reaccept-manual-share-targets.md) | Never auto-accept a removed vault, and keep its manual share target | Accepted. Amended by 060 and 107. | Folders and shares |
| [007](007-no-implicit-merge-on-accept.md) | A share never merges into a non-empty folder without explicit consent | Accepted. Amended by 060 and 104. | Folders and shares |
| [008](008-accepts-only-on-settled-paths.md) | Accept decisions only run on settled paths | Accepted. | Folders and shares |
| [011](011-consent-dialogs-alert-not-confirmation-dialog.md) | Consent dialogs use `.alert`, never `.confirmationDialog` | Accepted. | App |
| [012](012-header-derives-from-issue-list.md) | The status header derives from the issue list | Accepted. | App |
| [021](021-capability-negotiated-helper-contract-for-correlated-roundtrip-proof.md) | Claim a roundtrip only through a negotiated helper contract | Accepted. Shipped as Controlled Diagnostics in VaultSync 2.0.0; the sections headed "Context and current truth" and "Result" describe the app before that release. | Diagnostics |
| [022](022-diagnostics-helper-credentials-and-mutual-pairing.md) | Diagnostics pairing is explicit, mutual, and bound to one installation | Accepted. Amended by 025. Shipped as Controlled Diagnostics in VaultSync 2.0.0; the text was written before that release. | Diagnostics |
| [023](023-diagnostics-namespace-and-least-privilege-access.md) | Diagnostics files stay in one visible, app-owned namespace | Accepted. Amended by 025. Shipped as Controlled Diagnostics in VaultSync 2.0.0; the text was written before that release. | Diagnostics |
| [024](024-canonical-correlated-roundtrip-contract-and-threat-model.md) | Roundtrip evidence follows one canonical, signed contract | Accepted. Amended by 025. Shipped as Controlled Diagnostics in VaultSync 2.0.0; the section headed "Scope and current truth" describes the app before that release. | Diagnostics |
| [026](026-device-identity-fail-closed.md) | Device identity loads fail closed, never regenerate | Accepted. | Syncthing |
| [030](030-security-scoped-lease-takeover.md) | Security-scoped access uses owned transactional leases | Accepted. | Folders and shares |
| [035](035-conflict-retention-follows-upstream-hub-keeps-history.md) | Keep durable conflict and version history on the Hub, not on devices | Accepted. | Conflicts |
| [036](036-hub-pairing-lan-code-pake.md) | Pair with a Hub by LAN discovery and a short code over SPAKE2 | Accepted. | Hub |
| [037](037-hub-storage-layout-and-config-rules.md) | Keep Hub data in plain bind mounts, and never move or remove a folder | Accepted. Amended by 094 and 099. | Hub |
| [039](039-bridge-reads-that-gate-decisions-fail-closed.md) | Bridge reads that gate a decision fail closed | Accepted. | Syncthing |
| [040](040-one-owner-of-the-engine-lifecycle.md) | Syncthing's lifecycle has one owner at a time | Accepted. Amends 009. | Syncthing |
| [044](044-one-token-set-and-one-status-per-vault.md) | Build screens from one token set, with one status per vault | Accepted. | App |
| [045](045-iphone-pairs-through-the-go-client.md) | The iPhone pairs with a Hub through the shared Go client | Accepted. | Hub |
| [046](046-desktop-agent-pinned-syncthing-child.md) | The desktop app runs its own pinned Syncthing and refuses cloud vaults | Accepted. Amended by 047 and 054. | Desktop |
| [048](048-tray-separate-process-fyne-systray.md) | The menu-bar app runs as a separate process on fyne.io/systray | Accepted. Amended by 074. | Desktop |
| [049](049-desktop-control-socket.md) | The background service is controlled over HTTP on a Unix socket | Accepted. | Desktop |
| [058](058-a-share-never-syncs-into-the-selected-folder.md) | A share syncs only into a subfolder of the folder VaultSync can access | Accepted. Amended by 102. | Folders and shares |
| [063](063-a-folders-directory-is-known-by-its-markers-file-number.md) | Identify a folder's directory by its marker's inode | Accepted. Amends 003. Amended by 084. | Folders and shares |
| [069](069-no-write-makes-a-folders-directory.md) | No write of a folder's filters makes its directory | Accepted. | Folders and shares |
| [070](070-the-plan-and-its-feature-are-named-apart-from-the-relay.md) | The plan and its feature are named apart from the relay | Accepted. | App |
| [071](071-the-viewers-window-is-a-program-of-its-own-on-the-system-web-view.md) | The viewer is its own program on the system web view, via Wails 3 | Proposed, not built. Amended by 112. | Viewer |
| [072](072-what-the-viewer-shows-and-writes.md) | The viewer opens any Markdown file and writes only the edited one | Proposed, not built. | Viewer |
| [073](073-the-viewer-saves-only-over-the-version-it-opened.md) | The viewer saves a note only over the version it opened | Proposed, not built. | Viewer |
| [074](074-windows-ships-as-one-msix-package-with-the-engine-inside.md) | VaultSync for Windows ships as one MSIX package with Syncthing inside | Proposed, not built. Amends 048. | Desktop |
| [082](082-the-path-repair-never-makes-two-folders-overlap.md) | The path repair never makes two folders overlap | Accepted. Amends 001. | Folders and shares |
| [084](084-the-engine-syncs-a-folder-only-in-the-directory-it-synced-in.md) | Syncthing syncs a folder only in the directory it synced in | Accepted. Amends 063. | Folders and shares |
| [087](087-a-folders-changes-are-named-after-its-index.md) | Name a folder's changes after its index ID, not the device | Accepted. Amended by 103. | Syncthing |
| [096](096-a-change-to-the-configuration-is-on-disk-when-the-bridge-answers.md) | A change to the configuration is on disk when the bridge answers | Accepted. Amends 075. | Syncthing |
| [102](102-compare-folder-paths-by-resolved-location.md) | Compare folder paths by resolved location, not only by text | Accepted. Amends 001 and 058. | Folders and shares |
| [104](104-a-merge-confirmation-holds-only-for-the-path-it-named.md) | A merge confirmation holds only for the path the question named | Accepted. Amends 007. Amended by 107. | Folders and shares |
| [107](107-check-a-queued-accept-again-when-syncthing-applies-it.md) | Check a queued accept again when Syncthing applies it | Accepted. Amends 006 and 104. | Folders and shares |
| [109](109-version-history-over-mutual-tls.md) | Read the Hub's versions over mutual TLS and restore them on the iPhone | Proposed, not built. | Hub |
| [110](110-run-syncthing-without-a-filesystem-watcher-on-ios.md) | Run Syncthing without a filesystem watcher on iOS | Accepted. | Syncthing |
| [111](111-pull-a-missing-files-newer-version-instead-of-a-deletion.md) | Pull a missing file's newer version instead of recording a deletion | Accepted. | Syncthing |
| [112](112-macos-13-minimum-for-mac-builds.md) | Require macOS 13 for every Mac build from Go 1.27 on | Accepted. Amends 052 and 071. | Desktop |
| [113](113-system-certificate-store-with-ssl-cert-file.md) | Keep the system certificate store when SSL_CERT_FILE is set | Accepted. | Relay and helper |
| [114](114-redesign-beside-the-released-look.md) | Build the redesign beside the released look, behind one switch | Accepted. | App |
| [115](115-redesign-palette-rules.md) | Draw the redesign in opaque sRGB colors with 4.8:1 for all text | Accepted. | App |

## Implementation notes

How one feature or one failure case is handled.

| Record | Decision | Status | Area |
|---|---|---|---|
| [009](009-engine-death-restart-once.md) | Restart Syncthing once after it dies, then stop and report the error | Accepted. Amended by 040. | Syncthing |
| [010](010-test-host-never-manages-engine.md) | The unit-test host never manages the Syncthing lifecycle | Accepted. | Syncthing |
| [013](013-background-widget-write-issue-floor.md) | The widget never shows a better status than the open issues allow | Accepted. | App |
| [014](014-vault-subfolders-override-stray-root-config.md) | Vault subfolders override a stray root-level `.obsidian` | Accepted. | Folders and shares |
| [015](015-single-shared-accept-pass.md) | Every share accept runs through one coordinator | Accepted. | Folders and shares |
| [016](016-first-sync-needs-peer-evidence.md) | A sync success needs peer-exchange evidence | Accepted. | App |
| [017](017-doctor-peer-state-warn-only.md) | Doctor peer-state checks are WARN-only and doctor-only | Accepted. | Relay and helper |
| [018](018-relay-reprovision-requires-verified-entitlement.md) | Relay re-provision requires a verified entitlement | Accepted. | Relay and helper |
| [019](019-relay-proof-hierarchy.md) | Relay evidence stays layered | Accepted. | Relay and helper |
| [020](020-sync-path-proof-requires-correlated-evidence.md) | Sync-path proof requires correlated evidence | Accepted. | Relay and helper |
| [025](025-diagnostics-design-choices-are-binding.md) | The design choices of 022 to 024 bind every implementation | Accepted. Amends 022, 023, and 024. | Diagnostics |
| [027](027-keep-both-never-replaces-existing-files.md) | Keep Both never replaces an existing file | Accepted. | Conflicts |
| [028](028-conflicts-require-manual-choice.md) | `.obsidian` conflicts require a manual choice | Accepted. | Conflicts |
| [029](029-continued-processing-success-requires-verified-idle.md) | Continued processing succeeds only on verified idle | Accepted. | App |
| [031](031-keychain-update-without-delete-first.md) | Keychain updates never delete the previous value | Accepted. | App |
| [038](038-engine-liveness-follows-supervisor-bounded-lifecycle-waits.md) | Track Syncthing's liveness through its supervisor, with bounded waits | Accepted. | Syncthing |
| [041](041-conflict-reads-bounded-in-both-layers.md) | Conflict reads are capped at 1 MiB in the app and the bridge | Accepted. | Conflicts |
| [042](042-one-connection-per-peer.md) | Allow exactly one connection per peer | Accepted. | Syncthing |
| [043](043-stun-discovery-race-fork-patch.md) | Fix the STUN and NAT-PMP cancel races with fork patches | Accepted. | Syncthing |
| [047](047-hub-proves-a-vault-empty.md) | The Hub reports a vault empty only after proving it | Accepted. Amends 046. | Hub |
| [050](050-tray-asks-through-the-desktops-dialogs.md) | The menu-bar app asks through the system's own dialogs | Accepted. | Desktop |
| [051](051-locks-in-vaultsyncs-folder.md) | Lock files are never opened through a link or created by a probe | Accepted. Amended by 086 and 098. | Desktop |
| [052](052-macos-signing-and-app-bundle.md) | Sign and notarize VaultSync for Mac on a Linux runner | Accepted. Amended by 112. | Desktop |
| [053](053-service-runs-from-vaultsync-for-mac.md) | On a Mac, the service runs from VaultSync for Mac in Applications | Accepted. | Desktop |
| [054](054-the-sync-engine-is-never-downgraded.md) | Never install an older Syncthing than the one already set up | Accepted. Amends 046. Amended by 091 and 093. | Desktop |
| [055](055-linux-dialogs-text-and-consent.md) | Linux dialogs escape text per program and take consent only from a row | Accepted. | Desktop |
| [056](056-socket-names-the-hubs-that-answered.md) | A pairing refusal names the Hubs that answered | Accepted. | Desktop |
| [057](057-menu-start-runs-what-the-service-runs.md) | The menu's Start runs the service's program in its own process group | Accepted. | Desktop |
| [059](059-the-first-folder-is-an-apps-own-folder-with-a-vault.md) | The first folder must be an app's own folder that holds a vault | Accepted. | Folders and shares |
| [060](060-a-vault-obsidian-cannot-show-gets-a-notice-not-a-move.md) | A vault Obsidian cannot show gets a notice, never a move | Accepted. Amends 006 and 007. | Folders and shares |
| [061](061-a-name-loses-what-hides-and-a-row-begins-with-the-address.md) | Names drop characters that can hide or reorder text | Accepted. Amended by 089. | Hub |
| [062](062-a-hubs-error-text-is-one-clean-short-line.md) | The pairing client cuts a Hub's error text to one clean line | Accepted. | Hub |
| [064](064-a-background-warning-is-retired-by-a-fresh-read.md) | Clear the background "no vaults" warning after a fresh folder read | Accepted. | App |
| [065](065-the-inherited-tint-is-the-text-token.md) | The inherited tint uses the text color token | Accepted. | App |
| [066](066-the-merge-question-never-recommends-an-earlier-copy.md) | The merge question never recommends combining with an earlier copy | Accepted. | Folders and shares |
| [067](067-the-rating-prompt-asks-only-when-sync-is-calm.md) | The rating prompt is the system's, and asks only when sync is calm | Accepted. | App |
| [068](068-a-new-hub-follows-syncthing-2-an-existing-one-stays.md) | Only a new Hub starts on Syncthing 2.x | Accepted. Amended by 090. | Hub |
| [075](075-a-stop-returns-with-the-configuration-on-disk.md) | A stop returns with the configuration on disk | Accepted. Amended by 096. | Syncthing |
| [076](076-an-existing-hubs-files-change-only-after-their-images-are-pulled.md) | An existing Hub's files change only after their images are pulled | Accepted. | Hub |
| [077](077-no-engine-over-data-no-record-names.md) | Never install or start Syncthing over data no record names | Accepted. | Desktop |
| [078](078-a-run-keeps-its-engine-when-the-pin-cannot-be-installed.md) | Keep the installed Syncthing when the pinned one cannot be installed | Accepted. | Desktop |
| [079](079-setup-chooses-the-engines-api-port-before-it-starts.md) | `setup` chooses Syncthing's API port before Syncthing starts | Accepted. | Desktop |
| [080](080-the-setup-link-never-replaces-a-newer-vaultsync-for-mac.md) | The setup link never replaces a newer VaultSync for Mac | Accepted. | Desktop |
| [081](081-setup-on-a-computer-that-syncs-pairs-only-when-asked.md) | `setup` on a computer that already syncs pairs only when asked | Accepted. | Desktop |
| [083](083-the-desktop-says-when-a-newer-release-is-out.md) | The desktop app reports a newer release and installs nothing | Accepted. | Desktop |
| [085](085-start-leaves-a-living-run-alone-and-says-running-on-an-answer.md) | `vaultsync start` never reloads a service that is running | Accepted. Amended by 093 and 098. | Desktop |
| [086](086-a-run-beside-an-engine-that-outlived-its-run.md) | A run starts no Syncthing while an orphaned one holds the lock | Accepted. Amends 051. | Desktop |
| [088](088-a-removed-folder-is-offered-again-from-the-last-announcement.md) | Offer a removed folder again without reconnecting to the device | Accepted. | Folders and shares |
| [089](089-a-vaults-label-is-cleaned-where-it-comes-in.md) | Clean a vault's label on input and never cut it | Accepted. Amends 061. | Hub |
| [090](090-an-existing-hub-moves-to-syncthing-2-only-after-a-copy-and-a-yes.md) | Move an existing Hub to Syncthing 2.x only on consent, after a backup | Accepted. Amends 068. | Hub |
| [091](091-an-older-build-pairs-and-removes-nothing.md) | An older build of the desktop app pairs, removes, and writes nothing | Accepted. Amends 054. Amended by 093. | Desktop |
| [093](093-start-and-status-ask-the-running-service-which-build-it-is.md) | `start` and `status` ask the running service which build it is | Accepted. Amends 054, 085, and 091. | Desktop |
| [094](094-the-hub-forgets-a-device-only-when-its-operator-names-it.md) | The Hub removes a device only when its operator names it | Accepted. Amends 037. | Hub |
| [095](095-the-conflict-list-and-actions-work-on-regular-files.md) | Conflict actions touch only regular files inside the vault's folder | Accepted. | Conflicts |
| [097](097-the-hubs-state-file-has-one-writer-at-a-time-and-keeps-its-owner.md) | The Hub's state file has one writer at a time and keeps its owner | Accepted. | Hub |
| [098](098-one-start-stop-or-removal-of-the-service-at-a-time.md) | Run one start, stop, or removal of the background service at a time | Accepted. Amends 051 and 085. | Desktop |
| [099](099-a-new-vaults-directory-on-the-hub-is-named-in-ascii-and-never-competes.md) | Name a new vault's directory on the Hub in ASCII, without collisions | Accepted. Amends 037. | Hub |
| [100](100-a-migration-answer-is-never-a-success.md) | A database-migration answer from Syncthing never counts as success | Accepted. | Hub |
| [103](103-label-a-conflicts-versions-by-role.md) | Label a conflict's versions by role, not by device | Accepted. Amends 087. | Conflicts |
| [105](105-the-app-names-no-helper-image.md) | The app names no helper image | Accepted. | Relay and helper |
| [106](106-restore-a-deleted-note-from-its-conflict-copy.md) | Restore a deleted note from its conflict copy | Accepted. | Conflicts |
| [108](108-anchor-and-escape-the-skips-filter-lines.md) | Anchor and escape a skip's filter lines and remove only ignored copies | Accepted. | Conflicts |
| [116](116-german-text-without-hyphens-before-ios-27.md) | Leave out the system's hyphens in German before iOS 27 | Accepted. | App |
