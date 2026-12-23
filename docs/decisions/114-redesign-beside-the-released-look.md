# 114 — Build the redesign beside the released look, behind one switch

**Status.** Accepted.

**Context.** The iPhone app and its widget get a new look over several pull requests. Every screen draws with the same design tokens and components, so a change to one of them restyles the whole app at once. Meanwhile `main` has to stay releasable as the current app, because fix releases are built from it.

**Decision.**

1. Both looks are in the source until the redesign is complete. `DesignRevision` names them: `classic` is the released look, `next` the redesign. Views keep using the same tokens, and `VaultPalette` holds their values for each revision.
2. The revision is decided once per process. A Release build is compiled with `classic` and reads no request. A Debug build shows `next` when it is launched with `-design-revision next` or compiled with the condition `DESIGN_REVISION_NEXT`; the launch argument decides where both are given. Nothing is stored, and there is no setting.
3. A table in `ReleasedThemeColorsTests` pins every released color in light and dark, each with and without Increase Contrast.
4. One pull request switches over once the redesign is complete, and removes `classic` and the switch.

Rejected:

- Changing the tokens and components in place: a fix release built from `main` would ship a half-changed look.
- A long-lived branch: it ends in one large merge, and until then every fix on `main` has to be carried over.

**Consequences.**

- A change for the redesign leaves the released look as it is. A component that changes its shape branches on the revision.
- A new token needs a value in both revisions. `DesignRevisionTests` fails when the redesign keeps a released value.
- The widget runs in its own process, which a launch argument to the app does not reach. It shows the redesign only in a Debug build compiled with the condition.
- Colors that iOS reads from the asset catalog, such as the `AccentColor` of alert buttons, cannot follow the switch. They change with the switch-over, as does the app icon.
- Decisions 044 and 065 describe the released look and stay in force until the switch-over.

**Links.** PR #651; decisions 044, 065, 115; `ios/VaultSync/Resources/Theme.swift`.
