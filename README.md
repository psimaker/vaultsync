<div align="center">

<img src="https://raw.githubusercontent.com/psimaker/vaultsync/main/ios/VaultSync/Resources/AppIcon.svg" width="96" height="96" alt="">

# VaultSync

**Self-hosted sync for Obsidian.**

An open-source alternative to Obsidian Sync that keeps your vaults on hardware you control:<br>
an app for iPhone and iPad, a Hub for your server, and apps for Mac and Linux.

<a href="https://apps.apple.com/app/vaultsync-for-obsidian/id6761845197">
  <img src="https://developer.apple.com/assets/elements/badges/download-on-the-app-store.svg" height="44" alt="Download on the App Store">
</a>

[Website](https://vaultsync.eu) · [Hub guide](docs/hub.md) · [Roadmap](ROADMAP.md) · [Changelog](CHANGELOG.md)

[![License: MPL-2.0](https://img.shields.io/badge/License-MPL_2.0-blue.svg?style=flat-square)](LICENSE)
[![iOS 18+](https://img.shields.io/badge/iOS-18%2B-007AFF?style=flat-square&logo=apple&logoColor=white)](https://apps.apple.com/app/vaultsync-for-obsidian/id6761845197)
[![Build](https://img.shields.io/github/actions/workflow/status/psimaker/vaultsync/ci.yml?style=flat-square&label=Build)](https://github.com/psimaker/vaultsync/actions/workflows/ci.yml)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/screenshot-home-dark.png">
  <img src="docs/images/screenshot-home-light.png" width="30%" alt="VaultSync home screen: one status card, the vaults below it">
</picture>
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/screenshot-add-hub-dark.png">
  <img src="docs/images/screenshot-add-hub-light.png" width="30%" alt="Add Hub: type the code your Hub printed, or scan its QR code">
</picture>
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/screenshot-conflict-dark.png">
  <img src="docs/images/screenshot-conflict-light.png" width="30%" alt="Resolve Conflict: the current note above its conflict copy, with Keep Both and a button to keep each version">
</picture>

</div>

## Why VaultSync

- **Your notes stay on hardware you control.** Vaults sync between your own devices and your Hub, encrypted in transit. There is no account, and no server of ours stores a note.
- **No limits.** Any number of vaults, any file size, and as much storage as your disk holds. Syncing is free.
- **Made for Obsidian on iPhone and iPad.** Notes sync into Obsidian's own folder, so Obsidian opens them like any local vault.
- **Pair with a code.** One command sets up the Hub and prints a short pairing code. There are no device IDs to copy and no web interface to configure.
- **Conflicts you can see.** When a note changed on two devices, VaultSync keeps both versions and shows them on one screen. You choose which to keep. The Hub keeps overwritten and deleted versions for up to 30 days.
- **Background Sync.** With the optional VaultSync Plus subscription, your server wakes your iPhone when notes change, and VaultSync syncs in the background.
- **Open and compatible.** The source is published under MPL-2.0. VaultSync is built on [Syncthing](https://syncthing.net/), so any Syncthing device can sync the same vaults, including computers running Windows and phones running Android.

VaultSync supports VoiceOver and Dynamic Type, and is available in English, German, Spanish, and Simplified Chinese.

## Get started

You need an iPhone or iPad with Obsidian, and a Linux server or NAS with Docker.

**1. Set up the Hub.** On the server, run:

```sh
curl -fsSL https://vaultsync.eu/setup.sh | sh
```

Choose **2) Hub**. The script starts the Hub with Docker Compose and prints a pairing code:

```text
✓ Hub is running.

  Pairing code (valid 24 hours, on this network only):

      TULIP-ANCHOR-42
```

To preview every step without changing anything, append `-s -- --dry-run`, or read [the script](hub/scripts/setup.sh) first.

**2. Add your computers.** On a Mac or Linux computer, run the same command and choose **1) Obsidian device**. It installs VaultSync for Mac and Linux, asks for the pairing code, and syncs the vault you choose. The first computer can start a vault on the Hub from a folder it already has. VaultSync for Mac and Linux is a preview; on a Mac it needs macOS 12 or later.

**3. Add your iPhone or iPad.** Install [VaultSync from the App Store](https://apps.apple.com/app/vaultsync-for-obsidian/id6761845197), tap **Add Hub**, and enter the pairing code or scan its QR code. Choose a vault, then open Obsidian: your notes are there.

Pairing works on the same network as the Hub. After that, devices sync wherever they have a connection.

Already running Syncthing? VaultSync also pairs with any Syncthing device by its device ID. The [Hub guide](docs/hub.md) covers ports, updates, backups, and every command.

## How it works

<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/vaultsync-architecture-dark.svg">
  <img alt="VaultSync architecture: iPhone, iPad, Mac and Linux devices sync with the VaultSync Hub on your server. Optionally, the Hub asks the VaultSync relay to send the iPhone a wake-up through Apple's push service." src="docs/images/vaultsync-architecture-light.svg" width="100%">
</picture>

</div>

The Hub is a Docker Compose stack that runs Syncthing, a pairing service, and the notification helper. It keeps every vault as plain files in one directory on your server. Each device runs Syncthing too: embedded in the app on iPhone and iPad, and installed by VaultSync for Mac and Linux on a computer.

Devices connect to the Hub over TLS, on your network or across the internet. Outside your network they find the Hub through Syncthing's discovery service and can connect through its relays. Note content stays encrypted between your devices.

iOS does not let an app sync continuously in the background. Without VaultSync Plus, VaultSync syncs when you open it. Changes you make on the iPhone upload when VaultSync runs; a [Shortcuts automation](docs/instant-upload.md) can open it each time you leave Obsidian.

## VaultSync Plus

Syncing is free. VaultSync Plus is an optional subscription that adds Background Sync on iPhone and iPad: when a vault changes on your server, the notification helper asks the VaultSync relay to send your iPhone a silent push, and VaultSync syncs in the background once iOS delivers it. This usually takes moments, and iOS decides when.

The relay receives your server's device ID, your iPhone's push token, and your App Store subscription record. It never receives notes, file or folder names, or the structure of a vault. The [privacy policy](PRIVACY.md) has the details.

Subscribe on the **Plus** tab in the app. A Hub already runs the notification helper. If you sync with your own Syncthing instead, install the helper on that machine:

```sh
curl -fsSL https://vaultsync.eu/notify.sh | sh
```

The [helper guide](notify/README.md) covers Docker Compose, prebuilt binaries, NAS systems, and `--dry-run`.

## Requirements

| | |
|---|---|
| iPhone or iPad | iOS or iPadOS 18 or later, with Obsidian installed |
| Hub | A Linux server or NAS with Docker and the Compose plugin |
| Mac or Linux computer (optional) | macOS 12 or later, or Linux. VaultSync for Mac and Linux is a preview. |
| Instead of a Hub | Any computer that runs Syncthing and stays on |

## Documentation

| Guide | Covers |
|---|---|
| [Hub guide](docs/hub.md) | Setting up and updating the Hub, pairing devices, VaultSync for Mac and Linux, what the Hub guarantees |
| [Troubleshooting](docs/troubleshooting.md) | Common problems and how to fix them |
| [Faster uploads from iPhone](docs/instant-upload.md) | A Shortcuts automation that syncs each time you leave Obsidian |
| [Notification helper](notify/README.md) | Installing and checking `vaultsync-notify` |
| [Architecture](docs/architecture.md) | How the app, the Hub, and the relay fit together |
| [Relay protocol](docs/relay-spec.md) | The protocol between the helper, the relay, and the app |
| [Decision records](docs/decisions/README.md) | Why the code is built the way it is: data safety, protocols, and design rules |
| [Building from source](docs/setup.md) | Toolchain, signing, and tests |
| [Roadmap](ROADMAP.md) · [Changelog](CHANGELOG.md) | What is planned and what has shipped |
| [Privacy](PRIVACY.md) · [Terms](TERMS.md) · [Security](SECURITY.md) | Policies and how to report a vulnerability |

## Build from source

The app is written in Swift 6 with SwiftUI. Syncthing 2.x is embedded through a Go bridge built with gomobile. Building requires Xcode 26 or later, Go 1.26 or later, gomobile, XcodeGen, and Make.

```sh
git clone https://github.com/psimaker/vaultsync.git && cd vaultsync
cd go && make patch && make xcframework && cd ..
cd ios && xcodegen generate && open VaultSync.xcodeproj
```

[Building from source](docs/setup.md) has the full steps. The [Hub](hub/README.md), [VaultSync for Mac and Linux](desktop/README.md), and the [notification helper](notify/README.md) are separate Go modules with their own guides.

## Contributing

Bug reports and feature requests are welcome in the [issue tracker](https://github.com/psimaker/vaultsync/issues). [CONTRIBUTING.md](CONTRIBUTING.md) explains the development setup, the tests, and the conventions for pull requests. To report a security issue, follow [SECURITY.md](SECURITY.md).

## License

VaultSync is published under the [Mozilla Public License 2.0](LICENSE).

It is built on [Syncthing](https://syncthing.net/) and [gomobile](https://github.com/golang/mobile), for [Obsidian](https://obsidian.md). VaultSync is an independent project and is not affiliated with, endorsed by, or sponsored by Obsidian or Syncthing.
