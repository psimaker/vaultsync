# 112 — Require macOS 13 for every Mac build from Go 1.27 on

**Status.** Accepted. Amends 052 and 071.

**Context.** Go 1.27 supports macOS 13 and later only, and its linker writes that minimum into every macOS binary (`minos 13.0`). Decision 052 set `LSMinimumSystemVersion` to 12.0 for VaultSync for Mac, and decision 071 plans the viewer's window for macOS 12 and later. The notification helper and the Hub publish macOS binaries too. Go 1.26 gets security fixes only until Go 1.28 is released.

**Decision.**

1. macOS 13 is the minimum for everything this repository builds for the Mac, from the first release built with Go 1.27: VaultSync for Mac, the agent, the menu-bar app, and the macOS binaries of the notification helper and the Hub. The viewer's window takes the same minimum.
2. `LSMinimumSystemVersion` and the `-mmacosx-version-min` of the menu-bar app's build are 13.0. The release build still fails when a binary in the app asks for another version than `Info.plist` (decision 052).

Rejected:

- Keeping `desktop/` on Go 1.26: it gets no security fixes once Go 1.28 is released, and `hub/` would have to stay on it too, because `desktop/` links it.
- Labeling the binaries 12.0 with the linker's `-macos` flag: the flag changes only the label, and Go's runtime is not supported on macOS 12.

**Consequences.**

- The last releases that run on macOS 12 are VaultSync for Mac and Linux 0.4.0, the notification helper 2.0.3, and the Hub 0.4.0.
- A Mac on macOS 12 keeps the build it has, because nothing updates itself.
- Before a release built with Go 1.27 is published, the setup link and the notification helper's installer check the Mac's version against the release they install. Without that check they would put a program on macOS 12 that is not supported there.
- The documentation says macOS 12 until the first of these releases is published.
- A later Go version that drops another macOS version raises the minimum in the same places.

**Links.** PR #648; [Go 1.27 release notes](https://go.dev/doc/go1.27#darwin); decisions 052, 071.
