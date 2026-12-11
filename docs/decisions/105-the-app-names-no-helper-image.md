# 105 — The app names no helper image

**Status.** Accepted.

**Context.** "Set Up Your Server" offered a `docker run` command for `ghcr.io/psimaker/vaultsync-notify:latest` without `-u`. A helper release publishes its version tag once and never moves `latest`, so `latest` is still a development build from before 2.0.0, which runs as uid 1000. Helper 2.0 and later run as uid 65534 and cannot read a `config.xml` that Syncthing wrote with mode 0600 unless `-u` names its owner. An installed build shows a command written into the app unchanged until the next app release, while the helper is released on its own schedule.

**Decision.** No app file names a helper image. The manual path in "Set Up Your Server" shows the installer's preview, `curl -fsSL https://vaultsync.eu/notify.sh | sh -s -- --dry-run`, and links the setup guide, `notify/README.md`. The preview changes nothing and prints every step for that server, with the image or release it would install and the user the helper would run as. The installer is served from `main`, its default image is a published version tag that a required CI check verifies, and its binary path installs the newest helper release, so the preview is current for every app build. The guide's `docker run` command names the current version tag and sets `-u` from the owner of `config.xml`. A test fails when a Swift file or string table of the app names the helper image.

Rejected:

- A version tag in the app: installed builds fall behind at the next helper release, a security release included.
- A moving tag, `latest` or a major version tag moved by each release: publication writes each version tag once and moves no other tag, `docker run` starts a cached copy of a tag without pulling it, and `latest` moved to 2.x stops containers started without `-u` the next time they are re-created.
- Reading the current version at run time: a network request from the app, or a change to the relay's contract, for what the installer already prints.

**Consequences.** Installed builds show the installer's `--dry-run` form, so the installer keeps that flag and its meaning: it prints the steps and changes nothing. The guide's `docker run` command is a version mirror that each helper release updates. Builds up to 3.0.1 still show `:latest` without `-u`.

**Links.** #588; `ios/VaultSync/Views/RelayServerSetupView.swift`, `Issue588ServerSetupCommandTests`; `notify/scripts/install.sh`, `notify/README.md`.
