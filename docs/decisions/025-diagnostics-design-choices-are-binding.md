# 025 — The design choices of 022 to 024 bind every implementation

**Status.** Accepted. Amends 022, 023, and 024.

**Context.** Decisions 022, 023, and 024 each end with a list of design choices for the diagnostics capability: the cryptographic suite and pairing bootstrap (022), the namespace and its access model (023), and the canonical contract with its test matrices (024).

**Decision.**

- Every listed choice is accepted as written. No implementation changes or works around one; changing one takes a new record that amends the record holding it.
- The bootstrap and recovery rules of 022 apply to the diagnostics capability only and set no precedent for another capability. Replacing or restoring a device requires pairing for diagnostics again.
- `VaultSync Diagnostics` stays a name that is not localized. Before the capability is enabled, the consent text in all four languages must explain, without ambiguity, where the folder is visible: Obsidian, Files, peers, backups, versions, and tombstones.
- Docker with an explicit host bind mount is the first supported deployment. Named-volume Docker, NAS, macOS, Windows, and other deployments stay unsupported until their isolation and rollback are shown.
- Copies kept by backups, `.stversions`, remote history, and tombstones beyond the live TTL are accepted, and must be disclosed before enablement and in `PRIVACY.md`.
- The compatibility, failure, privacy, property, fuzz, model, local end-to-end, rollout, and downgrade matrices of 024 are release gates; skipping one takes a new record.

**Consequences.** The lists in 022, 023, and 024 read as decided, and each opens with a pointer to this record.

**Links.** [Decision 022](022-diagnostics-helper-credentials-and-mutual-pairing.md) · [Decision 023](023-diagnostics-namespace-and-least-privilege-access.md) · [Decision 024](024-canonical-correlated-roundtrip-contract-and-threat-model.md)
