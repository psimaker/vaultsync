# 113 — Keep the system certificate store when SSL_CERT_FILE is set

**Status.** Accepted.

**Context.** Go 1.27 changes a default for every module whose `go.mod` names it: on macOS, Windows, and iOS, a set `SSL_CERT_FILE` or `SSL_CERT_DIR` now replaces the system certificate store. Go 1.26 ignored both variables there. The notification helper checks the relay's certificate against that store, and VaultSync for Mac the servers it downloads Syncthing from. A person or another program's installer can set these variables for the whole computer. If the file is missing or holds only some certificates, those connections would fail after an update.

**Decision.**

1. `desktop/go.mod`, `hub/go.mod`, and `notify/go.mod` set `godebug x509sslcertoverrideplatform=0`, so their programs use the system certificate store as before. The Hub's program does not use the store today; it gets the line so that all three behave the same.
2. A test in each module fails when its build lacks the setting.
3. `go/go.mod` does not get the line. The bridge runs inside the iPhone app, where nobody sets these variables, and gomobile builds the framework from a module it generates, which the line would not reach.

Rejected: taking Go's default together with the toolchain. An outdated or partial file would break a working installation at an update.

**Consequences.**

- On Linux, where the images run, both variables work as before.
- On macOS and Windows, a private certificate authority goes into the system store. `GODEBUG=x509sslcertoverrideplatform=1` in a program's environment turns Go's default on for that program.
- Syncthing's own program, which VaultSync for Mac runs, is built upstream and follows the default of the Go version it is built with.
- When Go removes the setting, the `go` command rejects the line, and the decision has to be made again.

**Links.** PR #648; [Go 1.27 release notes](https://go.dev/doc/go1.27#cryptox509pkgcryptox509); decision 112.
