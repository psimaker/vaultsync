# VaultSync Hub

The Hub is the simplest way to run VaultSync: one server or NAS keeps every
vault, computers and iPhones pair with a short code (or the iPhone scans its QR
code), and nobody has to see a Syncthing Web UI. "Bring your own Syncthing" keeps working exactly as before — the Hub is
an addition, not a replacement.

## Set up a Hub (once)

On a Linux server or NAS with Docker:

```sh
curl -fsSL https://vaultsync.eu/setup.sh | sh
```

Choose **2) Hub**. The setup

1. checks Docker (with the compose plugin) — it prints the install one-liner if missing,
2. creates `/srv/vaultsync/` (override with `VAULTSYNC_HUB_DIR`) with three
   plain directories: `vaults/` (your notes), `syncthing/` (identity, config,
   database), `hub/` (pairing state),
3. starts three containers — the Hub's own Syncthing (2.x for a new Hub; see
   [Which Syncthing your Hub runs](#which-syncthing-your-hub-runs)), the `hub`
   coordinator and the `notify` wake-up helper for VaultSync on iPhone,
4. prints the Hub's **Device ID** and a **pairing code**.

Everything lives under that one directory as plain files. Back it up like any
other directory; move it, and the Hub moves with it.

Skeptical of `curl | sh`? Append `-s -- --dry-run` to see every step first, or
read `hub/scripts/setup.sh`.

### Ports

| Port | Purpose | Exposure |
|---|---|---|
| 22000 tcp+udp | sync protocol | forward on your router if devices should sync from outside the home network (optional — Syncthing relays work without it) |
| 21027 udp | Syncthing local discovery | LAN |
| 8390 tcp+udp | pairing and Hub discovery | listens on all interfaces, answers only private/loopback/link-local source addresses — **never forward it** |
| 8384 | Syncthing Web UI | loopback only (`ssh -L 8384:127.0.0.1:8384 hub`) |

If port 22000 is already taken (an existing Syncthing on the same machine), the
setup uses 22001 and says so.

## Pair a device

A pairing code looks like `TULIP-ANCHOR-42`. It is valid for 24 hours, on the
same network as the Hub, and is locked after five wrong attempts. Get a fresh
one any time:

```sh
cd /srv/vaultsync && docker compose exec hub vaultsync-hub code
```

Next to the code, `code` prints a QR code for VaultSync on iPhone and the same
pairing link as text: `vaultsync://pair?code=TULIP-ANCHOR-42&hub=192.168.1.20%3A8390`.
`hub=` is the Hub's address on your network and lets the iPhone skip the
search. It is there only when the Hub knows that address — the address of its
default route, when that is a private one — or when you name it: pass
`--address 192.168.1.20` when the link has no `hub=` or the wrong one (a VPN,
say), or `--no-qr` when your terminal cannot draw the QR code.

**Mac or Linux computer** — run the same link and choose **1) Obsidian
device**. It installs VaultSync for Mac and Linux, the desktop app that
brings its own Syncthing ([details below](#vaultsync-for-mac-and-linux)),
from its newest release — checked against the release's `SHA256SUMS` — and runs its setup,
which asks for the code and the vault. On a Mac — from `desktop-v0.2.0`
on — it installs the app **VaultSync for Mac** into Applications (into
`~/Applications` when your account cannot write to Applications or another
account's copy is there) and runs the setup from there; an app of that name
that is not VaultSync for Mac is never replaced — the setup stops and says
so. Nor is a VaultSync for Mac newer than the release the link offers, or
one that does not say which release it is (a development build): the setup
stops, changes nothing, and says so and how to go on. With an older release
(no app in it) it installs the bare agent, as before. VaultSync for Mac and the agent need macOS 12 or newer; on an
older Mac the setup stops before it downloads anything. Nothing else needs
to be installed; a Syncthing you already run is never touched. Run the same
link again to update VaultSync: on a computer that already syncs a vault
with your Hub, it brings VaultSync up to date and ends without asking for a
code. To sync another vault, or to pair this computer with another Hub, run
`vaultsync pair`. Scripts pass everything after `--` to the agent:

```sh
# the first computer: start Notes as a new vault on the Hub from this folder
curl -fsSL https://vaultsync.eu/setup.sh | sh -s -- --device --code TULIP-ANCHOR-42 \
  -- --vault Notes --create --path ~/Vaults/Notes --yes
# another computer: download the Hub's Notes (no --create, into a new folder)
curl -fsSL https://vaultsync.eu/setup.sh | sh -s -- --device --code TULIP-ANCHOR-42 \
  -- --vault Notes --path ~/Vaults/Notes
```

**Your own Syncthing instead** — to pair a Syncthing you already run with the
Hub (no second engine), use `vaultsync-hub pair` from the newest `hub-v*`
release (`vaultsync-hub_<os>_<arch>`, checked against its `SHA256SUMS`). It
finds the Hub on your network, asks which vault to join (or creates a new one)
and either accepts the share into a directory you name (`--path`) or leaves it
for you to accept in Syncthing. Non-interactive:

```sh
vaultsync-hub pair --code TULIP-ANCHOR-42 --vault "Notes" --create --path ~/Obsidian/Notes
```

**iPhone** — in VaultSync, open Devices → + → **Add Hub** (or **Add Hub** in
setup). Type the code, or tap **Scan QR instead** — scanning the QR code with
the iPhone's Camera app opens the same screen, already filled in. The app finds
the Hub on your network (the iPhone must be on the same network; allow
VaultSync under Settings → Privacy & Security → Local Network), asks which
vault to sync, and the Hub shares it. The vault is then accepted like every
other share: into its own folder inside your Obsidian folder, and never into a
folder that already holds files without asking you — that decision waits under
**Pending Shares** on the Sync tab. A link or QR code only fills in the screen;
pairing always takes your tap, and only with an address on your local network.
Your Hub's vault list is offered as it is: to start a new vault from the
iPhone's notes, create it on the Hub first (`vaultsync-hub vault create NAME`)
and choose it — the iPhone asks before it combines its folder of the same name
with the Hub's. When every vault on the Hub is already on the iPhone, Add Hub
offers **Reconnect with Hub** instead (it re-adds the Hub as a device if it was
removed). The Device ID way (Add Device) keeps working; a Hub's QR code scanned
there offers **Add Hub** instead.

<a id="desktop-agent-macos-and-linux"></a>

## VaultSync for Mac and Linux

`vaultsync` is one program that turns a Mac or a Linux computer into a
VaultSync device: it installs its own Syncthing, pairs with your Hub by code
and keeps your Obsidian vaults in sync in the background. It and VaultSync
for Mac need macOS 12 or newer. Windows follows.

The setup link does all of this (**1) Obsidian device** above). By hand: get
it from the newest `desktop-v*` release on GitHub (`vaultsync_darwin_arm64`,
`vaultsync_linux_amd64`, …), check it against the release's `SHA256SUMS`,
make it executable and run it in a terminal:

```sh
curl -fLO https://github.com/psimaker/vaultsync/releases/download/desktop-vX.Y.Z/vaultsync_darwin_arm64
curl -fLO https://github.com/psimaker/vaultsync/releases/download/desktop-vX.Y.Z/SHA256SUMS
shasum -a 256 -c --ignore-missing SHA256SUMS
chmod +x vaultsync_darwin_arm64 && ./vaultsync_darwin_arm64 setup
```

From `desktop-v0.2.0` on, everything for macOS is signed with a Developer ID
and notarized by Apple: a copy a web browser downloaded runs too, and a
permission you give VaultSync (access to Documents, the local network)
carries over to later releases. macOS asks once more when you move from an
older, unsigned release, and may ask once more when the background service
moves into VaultSync for Mac (the first setup from the app; see **On a
Mac** below). `desktop-v0.1.0` is not notarized:
download it in a terminal as above; if macOS blocked a browser download,
allow it once under System Settings → Privacy & Security.

`setup`

1. downloads the Syncthing release it was built with from github.com and
   installs it only if it matches the checksum built into VaultSync —
   never over a newer one a newer VaultSync installed: an older
   `vaultsync` (an old download, an older VaultSync for Mac) stops and
   says to run the setup link. A background service whose newer Syncthing
   cannot be downloaded keeps running the one it has, where that is the
   one VaultSync installed and recorded, unchanged, not older than
   Syncthing 2.1.6, with its configuration; `vaultsync status` says which
   is installed,
2. installs a background service — a LaunchAgent on macOS, a systemd user
   service on Linux; no administrator rights — which runs that Syncthing with
   its own settings, next to (and never touching) a Syncthing you may run
   yourself; on a Mac, run from VaultSync for Mac in Applications, the
   service runs from the app and the menu-bar icon opens at every login,
3. finds your Hub on the network (several answer: it asks which one printed
   your code — the code only ever goes to that one) and asks for the code,
4. shows **Choose a vault to sync**: the vaults Obsidian lists on this
   computer, newest first, and the vaults on your Hub. A vault from your Hub
   goes into a new, empty folder (default `~/Vaults/<name>`); a vault from
   this computer becomes a new vault on your Hub — when its folder already
   holds files, only after you agree to sync that very folder, and only with
   a vault your Hub reports as new, empty and shared with this computer
   alone. Everything is checked again right before the folder starts
   syncing.

Run again on a computer that already syncs a vault with a Hub, as the setup
link does when it updates VaultSync, `setup` stops after step 2. It says
what this computer syncs and asks for no code. `vaultsync pair` syncs another
vault or pairs with another Hub. `setup`'s pairing flags (`--code`, `--hub`,
`--vault`, `--create`, `--path`, `--yes`, `--name`) pair as before. Ctrl-C
ends any question.

VaultSync keeps its sync engine, settings and pairing identity in one folder —
`~/Library/Application Support/VaultSync` on macOS,
`~/.local/state/vaultsync` on Linux (`$XDG_STATE_HOME/vaultsync` where
`XDG_STATE_HOME` is set) — plus the service file where the system
expects it (`~/Library/LaunchAgents`, `~/.config/systemd/user`; on a Mac set
up from VaultSync for Mac a second one starts the menu-bar icon) and, on a
Mac, the logs in `~/Library/Logs/VaultSync`. Your vaults stay where they are. The
sync engine's own log (in `syncthing/` in VaultSync's folder) names your vaults and
their paths; it never leaves this computer. The background service's own
log (`~/Library/Logs/VaultSync` on a Mac, the journal on Linux) names no
vault and no path; when the service ends with an error, `last-error.txt` in
VaultSync's folder holds the reason, and keeps it until the next one. `setup` also links the command
as `~/.local/bin/vaultsync` (unless that name is taken) and says how to call
it if that folder is not on your `PATH`.

```sh
vaultsync status       # what syncs where, and whether your Hub is connected
vaultsync pair         # another vault, or another Hub
vaultsync pause        # pause syncing until vaultsync resume (the service keeps running)
vaultsync stop         # stop the background service until vaultsync start
vaultsync uninstall    # remove the background service; vaults stay
                       # (--remove-data also removes the settings, the pairing
                       #  identity, the sync database and the command link —
                       #  never vault files)
```

`vaultsync start`, `stop` and `uninstall` given at the same time, from the
menu and a terminal for instance, take turns on the background service: each
waits for the one before it, then acts on what that one left. In a terminal
it says that it waits, and Ctrl-C ends that wait without changing anything.

`vaultsync uninstall --remove-data` takes the sync engine's program and data
first, and VaultSync's own copy and its record (`agent.json`) last: a removal
that stops midway — a file it cannot remove — says so and names the command
that runs it again, which finishes it once that is fixed. Until then the
background service starts no engine there, and `vaultsync setup` changes
nothing while the engine's data is left. The same holds wherever the engine's
data is there without a record of its engine; only setup takes back the very
engine this VaultSync installs, where none is recorded. Each says how to go
on: finish the removal (where `agent.json` is there; the removal refuses a
folder without it), move the engine's folder aside, or, with nothing of the
engine left, set VaultSync up anew. The computer then pairs with your Hub
again, and vault files stay where they are.

`vaultsync uninstall --remove-data` refuses while a `vaultsync run`, `pair`
or `setup` is in progress or a menu-bar app you opened yourself runs — stop
or quit them first; the icon VaultSync opened at login it quits itself. It
also refuses for the moment a `vaultsync start`, `stop` or another removal is
at work on the background service; run it again once that is done. It
refuses before it touches the background service or VaultSync's files (only
an app you opened in the very moment the one at login was starting is found
after that one's start at login is removed). On a Mac, run it from your own session: it must be
able to ask the service manager. `vaultsync uninstall` also quits the
menu-bar icon VaultSync opened at login and stops it from opening at login;
it leaves the app VaultSync for Mac itself alone — move it to the Trash
afterwards. Afterwards it lists what it removed; a folder
it could not remove is an error (exit status 1, for scripts); a folder that
holds files VaultSync did not make, or in which VaultSync started again
meanwhile, stays and is named; a folder that something other than
VaultSync moved or removed meanwhile is said as gone, so you know to look
for it if you kept files in it.

Scripts and remote shells pass everything as flags; anything that would need
a decision is refused with the flag to add:

```sh
# the first computer: Notes starts as a new vault on the Hub from this folder
vaultsync setup --code TULIP-ANCHOR-42 --hub 192.168.1.20 \
  --vault Notes --create --path ~/Vaults/Notes --yes
# another computer: the Hub's Notes is downloaded (no --create)
vaultsync setup --code TULIP-ANCHOR-42 --hub 192.168.1.20 \
  --vault Notes --path ~/Vaults/Notes
```

While it runs, the agent answers `vaultsync status`, `pause` and `resume`
over a socket in VaultSync's folder (`agent.sock`, readable by your account
alone); the menu-bar app reads the same socket, so both show one truth.
`vaultsync pause` pauses every connection to your Hub: nothing new arrives
or leaves, the engine keeps running, and your vaults and their settings
stay as they are. Changes the engine had already received before the pause
may still be applied for a moment; `status` shows what is still in
progress, and says `paused on this computer` for the rest until
`vaultsync resume`. Without a running agent,
`status` asks the engine's own API, and reads its config file when the
engine does not answer either.

**Menu-bar icon.** `vaultsync-tray` puts VaultSync in the menu bar (macOS)
or the system tray (Linux). On a Mac it is **VaultSync for Mac** — no Dock
icon, just the one in the menu bar — which the setup link installs: the icon
opens at every login, opens again by itself should it crash, and stays closed
after **Quit** until the next login (open VaultSync for Mac to bring it back
sooner). An entry for VaultSync for Mac you added to Login Items yourself is
no longer needed (a second copy ends at once); you may remove it. By hand:
`VaultSync_darwin_arm64.zip` (Apple silicon) or `VaultSync_darwin_amd64.zip`
(Intel) in the same release — unzip it, move it to Applications, then run
`"/Applications/VaultSync for Mac.app/Contents/MacOS/vaultsync" setup` in
Terminal. On Linux it is a second program, `vaultsync-tray_linux_amd64` (or
`_arm64`; check it against `SHA256SUMS` like the agent), which you start
yourself: from a terminal, or as an autostart entry of your desktop. It shows
what the agent does, so set VaultSync up with the setup link first. The icon is a summary of `vaultsync status`: a check mark
when every vault is up to date, a ring while syncing, two bars while paused,
an exclamation mark when a vault needs attention, a crossed ring when nothing
syncs (not running, no Hub connected). The menu shows the Hub and each vault
with the same words `vaultsync status` prints (click a vault to open its
folder), **Pause Syncing** / **Resume Syncing** (the same as `vaultsync pause`
and `resume`), **Pair a Vault…**, **Open Log** (on a Mac) and **Quit**, which
quits the icon only — syncing continues in the background. The menu asks the
running agent for everything over the same socket as the terminal and
decides nothing itself; without a running agent it says so and offers only
Open Log and Quit — and, from `desktop-v0.3.0` on, **Start VaultSync** (the
same as `vaultsync start`; what that says shows in the menu). It offers no
start when the service has recorded that it could not open its socket, or for
about 15 seconds after a start from the menu; where no program of VaultSync's
can be started for the service, it says so and points to the setup link.
**Pair a Vault…** asks for the
code, then which Hub if several answered (from `desktop-v0.3.0` on from a
list; before, by its address), then which vault, then — for a folder on this
computer that already holds files — the same consent `vaultsync pair` asks
for, through the desktop's own dialogs (on Linux this needs `zenity` or, from
`desktop-v0.3.0` on, KDE's `kdialog`; without them the item says to use
`vaultsync pair` in a terminal). A vault from your Hub goes into
`~/Vaults/<name>`; to put it elsewhere, or to name this computer's vault
differently on your Hub, use `vaultsync pair` in a terminal. On GNOME, tray
icons need the “AppIndicator and KStatusNotifierItem Support” extension;
`vaultsync-tray` says so when it starts without one and shows the icon as
soon as the extension is there.

`--yes` is consent to sync a `--path` that already holds files with the new
vault named by `--vault`; it never chooses a Hub and never overrides a
refusal. `--create` asks for a new vault on your Hub: a name your Hub already
has is refused (leave out `--create` to download that vault, or choose
another name) unless it is the vault already set up on this computer, which
a setup run again with the same flags simply finds. Run the same command again and it changes nothing: the vault is
already set up to sync there, setup says so and succeeds — no second share
request reaches your Hub.

**What the agent refuses — and why.** A vault inside iCloud Drive, OneDrive,
Dropbox, Google Drive or Nextcloud (or one that contains such a folder):
those services replace files they have not downloaded with placeholders, and
a vanished placeholder looks like a deletion that would reach every device.
Make a fully downloaded copy outside, for example in `~/Vaults`, and open
that copy in Obsidian. A folder that overlaps one VaultSync — or the
Syncthing you run yourself — already syncs. A folder with files for a vault
your Hub already has: VaultSync does not combine two vaults on its own;
download your Hub's vault into a new folder, or give this computer's vault a
different name on your Hub. Decision 046 records the rules. Your Hub
reports a vault as empty only when its index knows of no file, folder or
link anywhere, the vault's directory on the Hub is empty at that moment
(reached without a link) and the folder is running; otherwise it reports
the content it knows of, or no count at all, and the agent treats both as
"not empty" (decision 047). That is an observation at that instant, not a
reservation: what lands on the Hub or is announced after the agent's last
look is the gap that remains, and #206 closes it.

**One sync service per vault.** If Obsidian Sync or a sync plugin also syncs
a vault, turn that off for the vault before VaultSync syncs it — two services
syncing the same notes work against each other. VaultSync names Remotely Save,
Self-hosted LiveSync and Obsidian Git when they are enabled in a vault; it
cannot tell from the vault whether Obsidian Sync is connected, because
Obsidian keeps that outside the vault.

**On a Mac.** The setup link puts VaultSync for Mac into Applications, and
the background service runs from it: keep the app there while VaultSync is
set up — moved or put in the Trash, the background service stops syncing
within seconds, neither it nor the menu-bar icon starts again (an icon still
open shows that nothing syncs) until the app is back where it was, and the
`vaultsync` command goes with the app; VaultSync's own copy then says what
happened and the way back (put the app back, or run the setup link again): `~/Library/Application\ Support/VaultSync/bin/vaultsync
status` (`… uninstall` removes VaultSync, `… setup` goes on without the
app). To remove VaultSync, run `vaultsync uninstall` first — the `vaultsync`
command then runs VaultSync's own copy — and move the app to the Trash
afterwards; a `vaultsync setup` before that, with the app still there, puts
the service back into the app. Set up without the app — the bare
`vaultsync` download — the service runs VaultSync's own copy instead, as
before; so it does when setup runs from a VaultSync for Mac outside
Applications, or another account's — setup then says so, and that app's
trip to the Trash does not stop the service. With VaultSync for Mac installed, a `vaultsync` of another
build (a bare download of another release, from `desktop-v0.2.0` on) does
not move the service: it stops and says to update the app with the setup
link. And from `desktop-v0.2.0` on, VaultSync's own copy does not sync
beside an installed VaultSync for Mac: a service on the copy stops syncing
within seconds of the app's arrival — also when you put the app back after
going on without it — and stays so, also if the app goes again, until you
run the setup link (into the app) or `… setup` with VaultSync's own copy
(on without the app); `vaultsync status` says so and names both. To stop
VaultSync without the app's trip to the Trash, use `vaultsync stop` or
`vaultsync uninstall`. `desktop-v0.1.0`'s download knows nothing of the
app — do not run it once the app is installed; if you did, the app's own
`vaultsync status` says so, and the setup link puts the service back into
the app. Run the setup link as
yourself, not with `sudo`. If you put VaultSync for Mac into an
Applications folder only an administrator may change, the setup link cannot
update it there: move it to `~/Applications` once in the Finder (it asks for
an administrator's password). A VaultSync for Mac you locked in the Finder
(Get Info → Locked) keeps running VaultSync; unlock it before the setup link
updates it. When the background service starts, macOS asks whether VaultSync
may find devices on your local network, and notes that VaultSync can run in
the background. The names macOS shows depend on its version and on how
VaultSync was set up: “VaultSync for Mac” or “vaultsync” in the prompts and
under Privacy & Security, and under Login Items (Allow in the Background)
“VaultSync for Mac” — or, for a service on VaultSync's own copy, the name on
VaultSync's signing certificate, its developer “Umut Erdem” (“vaultsync” for
`desktop-v0.1.0`).
Look for the name macOS shows. Keep that item on: switched off, the
background service and the menu-bar icon no longer start and your vaults
stop syncing. To keep only the menu-bar icon from opening at login, run
`launchctl disable gui/$(id -u)/eu.vaultsync.tray` once — the setup leaves
that so (`launchctl enable …` undoes it). For a vault in Documents, Desktop or Downloads it
also asks twice for that folder: once for Terminal (where `setup` reads it),
once for the background service (“vaultsync” or “VaultSync for Mac”) — and
once more for “VaultSync for Mac” the first time you open such a vault from
the menu-bar icon (while that question waits, the menu says so: answer it,
then click the vault again).
Allow all of them. Without
local network access, `vaultsync setup` and `pair` cannot reach your Hub —
the decision belongs to the program, also when it runs in Terminal; without
folder access the vault does not sync; the menu-bar icon opens it in the
Finder either way. Chose “Don’t Allow”? Turn it on under System Settings → Privacy &
Security → Local Network or Files & Folders (for “vaultsync” or
“VaultSync for Mac”), then run `vaultsync stop` and `vaultsync start`; `vaultsync status` and `pair`
name the setting when they see macOS refusing. Keeping vaults in `~/Vaults`
avoids the folder prompts. From `desktop-v0.2.0` on, VaultSync is signed
with a Developer ID, and macOS keeps a permission across updates — it asks
once more when you move from an older, unsigned release, where every
version was a different program to macOS, and may ask once more when the
background service moves into VaultSync for Mac — the first setup from the
app, which the setup link runs. Asked again
after any other update between two signed releases? Please report it. The
service runs in your desktop session: over SSH before you
log in at the screen, `vaultsync status` says it waits for your login; it
starts with the login unless you stopped it with `vaultsync stop`.

**On Linux.** The service runs while you are logged in — while your systemd
user manager is not running, `vaultsync status` says it waits for your
login. To keep syncing after you log out, allow it once:
`loginctl enable-linger` (setup never does this for you). Without a systemd user session (some containers, WSL), run
`vaultsync setup --no-service` and keep `vaultsync run` running yourself.
The service logs to the journal: `journalctl --user -u vaultsync`. Systems
that keep the journal only in memory — Raspberry Pi OS does — have no journal
per user, so that shows nothing; read the system journal instead:
`sudo journalctl _UID=$(id -u) _SYSTEMD_USER_UNIT=vaultsync.service`
(members of the `adm` or `systemd-journal` group can leave out `sudo`).

**The menu-bar app's folder on Linux.** `vaultsync-tray` looks for
VaultSync's folder where `vaultsync` itself does, with the
`XDG_STATE_HOME` of its own environment: `$XDG_STATE_HOME/vaultsync`, or
`~/.local/state/vaultsync` when the variable is not set or not an absolute
path. The background service does not depend on that variable: setup wrote
the folder it used into the service, and `systemctl --user cat vaultsync`
shows it after `--state-dir` in the `ExecStart=` line. The menu-bar app
does. When setup ran in a shell that has `XDG_STATE_HOME` and your desktop
session does not, for example because only your shell profile sets it,
the menu reads another folder: it says “VaultSync is not set up on this
computer yet” while `vaultsync status` in such a shell answers. Start the
menu-bar app with the folder the service names, an absolute path:

```sh
vaultsync-tray --state-dir /home/you/.state/vaultsync
```

To start it with your desktop, put that line into an autostart entry, such
as `~/.config/autostart/vaultsync-tray.desktop`, with the full path of the
`vaultsync-tray` you downloaded (`Exec=` expands neither `~` nor `$HOME`):

```ini
[Desktop Entry]
Type=Application
Name=VaultSync
Exec=/home/you/bin/vaultsync-tray --state-dir /home/you/.state/vaultsync
```

Without a background service (`setup --no-service`) the folder is
`$XDG_STATE_HOME/vaultsync` as the shell you ran setup in had it.

## What the Hub guarantees

- **Nothing is ever merged automatically.** A vault is created only in a fresh,
  empty directory under `vaults/`. A directory that already holds files becomes
  a vault only when you say so on the Hub's own shell: `vaultsync-hub vault adopt NAME`.
  On a device, `--path` must be empty unless the Hub's vault is brand new.
- **The Hub never deletes or moves your files.** It never changes a folder's
  path, never removes a folder, never repoints anything. Conflict copies are
  kept without limit. When another device overwrites or deletes a file, the
  Hub keeps the earlier version in `.stversions` inside the vault for up to
  30 days. Syncthing's staggered versioning thins these versions: where
  versions lie close together it keeps only the oldest, within 30 seconds of
  each other during the first hour, within an hour during the first day, and
  within a day after that. A file deleted soon after a change can therefore
  leave the version from before that change, not its last one. A change made
  directly on the Hub's disk is not versioned.
- **Two vaults never overlap on disk.** Same rule as in the app.
- **Pairing is local and authenticated.** The code is turned into a session key
  with a password-authenticated key exchange (SPAKE2). Someone listening on the
  network learns nothing that lets them guess the code offline, and someone
  without the code cannot impersonate the Hub or a device. Requests from
  non-private addresses are refused outright, but that is a backstop, not a
  reason to forward the port.

## Everyday commands

```sh
cd /srv/vaultsync
docker compose exec hub vaultsync-hub status          # ID, vaults, devices, pairing state
docker compose exec hub vaultsync-hub code            # new pairing code
docker compose exec hub vaultsync-hub vault list
docker compose exec hub vaultsync-hub vault create "Work"
docker compose exec hub vaultsync-hub vault adopt "Old Notes"   # existing dir in vaults/
docker compose exec hub vaultsync-hub device remove P56IOI7    # by the short ID status shows
docker compose pull && docker compose up -d           # refresh the images the stack names
```

`vaultsync-hub status` starts each device's row with its short ID, the first
seven characters of its device ID, and ends it with `connected`,
`offline, never seen`, or `offline, last seen` followed by the date, the time,
and the time zone. In the Hub's container that is UTC: its image holds no
time-zone data. A row ends with `offline` alone when Syncthing does not
report the device's last-seen time within three seconds.

## Remove a device

`vaultsync-hub device remove` takes a device the Hub no longer needs off the
Hub: out of the Hub's Syncthing, out of every vault it had, and out of the
Hub's list of paired devices. No file is touched, on the Hub or on the device,
and a vault that is then shared with no device stays on the Hub with all its
files. The command, and the short ID `status` shows for each device, need
Hub 0.4.0 or later; [Update the Hub](#update-the-hub) moves an older one. Name
the device by its short ID or its full device ID, not by its name:

```sh
cd /srv/vaultsync
docker compose exec hub vaultsync-hub device remove P56IOI7
```

It shows the device, its full device ID, when it was last seen, and its
vaults, says what the removal does and the ways back, then asks
`Type P56IOI7 to remove it; anything else keeps it:`. Anything but the short
ID keeps the device. Without a terminal, as in a script, it removes only with
`--confirm` and the device's full device ID:

```sh
docker compose exec -T hub vaultsync-hub device remove P56IOI7 --confirm <its full device ID>
```

It refuses, and says `Nothing was removed`, in these cases:

- the Hub itself;
- a device that is connected: stop VaultSync on that device first. A lost
  device that still connects: pause it in the Hub's Syncthing Web UI, then
  remove it;
- any device while a device is marked as an introducer in the Hub's Syncthing,
  since an introducer could add a removed device back. VaultSync never sets
  that; turn it off in the Hub's Syncthing Web UI first;
- a name instead of an ID, or an ID no device of this Hub has;
- a short ID that several devices have: name the device by its full device ID;
- any device while Syncthing migrates its database.

One case is not refused: a device the Hub's Syncthing no longer has, but the
Hub's list of paired devices still records, as after going back to Syncthing
1.x with the copy (see
[Move your Hub to Syncthing 2.x](#move-your-hub-to-syncthing-2x)). Named by
its full device ID, the command drops that record without the question,
changes nothing in Syncthing, and says `Its record in the Hub's state file
(…, paired …) is dropped now.` Named by its short ID, it refuses and shows
the full device ID to use.

A removed device does not sync with the Hub again by itself: the Hub's
Syncthing refuses its connection and lists it as a pending device. With a new
pairing code it can pair again, and then it gets only the vaults that pairing
names. The ways back to its vaults, which the command also prints:

- **Any device**, in the Hub's Syncthing Web UI (see [Ports](#ports) for how
  to reach it): add the device from the notice that it wants to connect, then
  share each of its vaults with it again.
- **An iPhone**: remove the vault in VaultSync (its files stay), then add the
  Hub with a new code. VaultSync asks before it syncs the vault into a folder
  that still holds files.
- **A computer with VaultSync for Mac and Linux**:
  `vaultsync uninstall --remove-data`, then set it up again into an empty
  folder, and copy notes written in the old folder meanwhile over by hand.
- **A computer that runs its own Syncthing**: `vaultsync-hub pair` with a new
  code and `--vault` for each vault.

Through the Web UI or `vaultsync-hub pair`, what changed on either side
meanwhile then syncs, deletions too: a note deleted on the device is deleted
on the Hub, which keeps it in the vault's `.stversions` folder for up to 30
days, and a note deleted on the Hub is deleted on the device. A note changed
on both sides stays as two versions, one of them a conflict copy.

## Update the Hub

`docker compose pull` fetches the images at the tags the stack names: the
Hub's Syncthing follows the line its `.env` names (see below), and the Hub
itself stays on the version in `.env` (`VAULTSYNC_HUB_IMAGE`) — re-running the
setup keeps `.env` too. To
move a Hub to 0.4.0 (the release that adds `vaultsync-hub device remove` and
waits while Syncthing migrates its database; 0.3.1 keeps line breaks, direction
marks, and control characters out of the names of devices that pair with it,
0.3.0 proves a vault empty before a device may join it with files, 0.2.0
brought the QR code):

```sh
cd /srv/vaultsync
sed -i 's|^VAULTSYNC_HUB_IMAGE=.*|VAULTSYNC_HUB_IMAGE=ghcr.io/psimaker/vaultsync-hub:0.4.0|' .env
docker compose pull && docker compose up -d
```

The one-liner is for the `.env` setup wrote (one `NAME=value` per line, no
quotes). If you reshaped `.env` by hand, change the `VAULTSYNC_HUB_IMAGE`
line in an editor instead — a blind substitution would also hit a matching
line inside a quoted value. What each Hub release changed is in
[hub/CHANGELOG.md](../hub/CHANGELOG.md).

Vaults, paired devices and an open pairing code carry over unchanged.
Running the setup link again on the Hub (**2) Hub**) offers this move when
it ships a newer release than your `.env` names — it asks first, changes
only that one line of an `.env` in the plain shape it writes itself (no
quoted values), reads the line again after your yes and writes the file
in one piece, so `.env` is never half-written and never moved backwards
by setup (another program editing `.env` at that very moment is outside
its control); it keeps your ports and names and never touches a custom
image. It changes `.env` and `docker-compose.yml` only after the images they
name are downloaded: when the download fails or is interrupted, both stay as
they were, the Hub keeps the containers it runs, and setup says so — run it
again once the registry can be reached. Moving by hand as above changes only
the Hub's own image; the helper and the rest of the stack come with the next
run of the setup link. If `COMPOSE_FILE`, `COMPOSE_ENV_FILES` or
`COMPOSE_DISABLE_ENV_FILE` decides which files Compose reads, or another
compose file or more than one override lies beside `docker-compose.yml`,
setup cannot tell which files Compose reads and writes `docker-compose.yml`
first, as it always did; with `COMPOSE_ENV_FILES` or
`COMPOSE_DISABLE_ENV_FILE` it also does not offer the image move, since
Compose does not read `.env` there. A run cut off during the download in a way it cannot catch (power loss,
`kill -9`) leaves its lock `.env.setup-lock` behind; the next run says so, and
removing that directory clears it.
Without a terminal, or on an `.env` you reshaped by hand, it tells you to
change the line yourself instead. As on every run, it prints a new
pairing code at the end.

### Which Syncthing your Hub runs

A Hub set up with the setup link today has
`VAULTSYNC_HUB_SYNCTHING_IMAGE=syncthing/syncthing:2` in its `.env` and
follows Syncthing's 2.x line. An `.env` without that line follows the 1.x line,
whose last release is 1.30.0 of July 2025. That applies to every Hub set up
before the setup link moved to 2.x. To see which one yours runs:

```sh
cd /srv/vaultsync
docker compose exec syncthing syncthing --version
```

Re-running the setup never adds or changes that line. The reason: Syncthing 2.x
converts a 1.x Hub's database on its first start, and 1.x does not start on it
again, so the move is one way unless you keep a copy. A Hub on 1.x keeps
working as it does. To move yours, follow
[Move your Hub to Syncthing 2.x](#move-your-hub-to-syncthing-2x).

If you already moved your Hub's Syncthing to 2.x by hand in
`docker-compose.yml`, add `VAULTSYNC_HUB_SYNCTHING_IMAGE=syncthing/syncthing:2`
to `.env`. The setup writes `docker-compose.yml` anew on every run, and without
that line it would start 1.x again. 1.x refuses a 2.x database: the Hub's
Syncthing stops with "config file version … is newer than supported", and
nothing is lost.

### Keep your Hub's Syncthing current

Your Hub's Syncthing runs the image its `.env` names, such as
`syncthing/syncthing:2`. That tag stands for a release line and points to the
line's newest release, but Docker keeps the release it downloaded until you
fetch the image again. `docker compose pull && docker compose up -d` in the
Hub's directory, the last command under [Update the Hub](#update-the-hub),
fetches the newest release of the line. When only Syncthing has a newer
release, Compose recreates its container alone: the Hub's service and the
notification helper keep running, and devices connect again by themselves
after some seconds. The command in
[Which Syncthing your Hub runs](#which-syncthing-your-hub-runs) shows the
release afterwards. Do this regularly, for example whenever you update the
Hub. Running the setup link again on the Hub (**2) Hub**) fetches the newest
release of the line too.

Syncthing 2.2.0 fixes a security issue: in earlier versions, a device you
share a vault with could get data Syncthing had recently sent from another
vault ([release notes](https://github.com/syncthing/syncthing/releases/tag/v2.2.0)).
No 1.x release has the fix. A Hub on 1.x gets it when you
[move it to Syncthing 2.x](#move-your-hub-to-syncthing-2x).

### Move your Hub to Syncthing 2.x

This is for a Hub that follows the 1.x line (see
[Which Syncthing your Hub runs](#which-syncthing-your-hub-runs)). Syncthing 2.x converts
the Hub's database on its first start, and 1.x cannot open the converted one,
so the step copies the Hub's Syncthing first: that copy is your way back.
Vaults, their folder settings and ignore patterns, devices, ports, the
device ID and an open pairing code carry over, and devices connect again by
themselves. Run the commands on the Hub, in its directory. Where your user is
not in the `docker` group, put `sudo` in front of each `docker`.

1. Check that the step is for your Hub:

   ```sh
   cd /srv/vaultsync
   docker compose exec syncthing syncthing --version     # syncthing v1.30.0 …
   grep VAULTSYNC_HUB_SYNCTHING_IMAGE .env                # prints nothing
   grep VAULTSYNC_HUB_SYNCTHING_IMAGE docker-compose.yml  # prints the image line
   ```

   If the last command prints nothing, your `docker-compose.yml` was written
   before new Hubs moved to 2.x: it names `syncthing/syncthing:1` itself, and
   the line the step adds to `.env` would change nothing. Run the setup link
   once first (**2) Hub**): it writes the current file and keeps your Hub on
   1.x. When it ships a newer Hub release than your `.env` names, it first
   asks `Move it to … now?`. Either answer writes the current file and brings
   the notification helper to the version the setup link ships; yes also moves
   the Hub to that release, as in [Update the Hub](#update-the-hub). Then start
   again at this step.

2. Check that the disk has room for a copy of `syncthing/` and for a new
   database up to three times the size of the old one (for a vault of 50,000
   notes the old database took 20 MB and the new one 50 MB):

   ```sh
   sudo du -sh syncthing
   df -h .
   ```

3. Download Syncthing 2.x. Nothing on the Hub changes yet, so if this fails
   you can stop here:

   ```sh
   docker pull syncthing/syncthing:2
   ```

4. Stop the Hub, copy its Syncthing, and name 2.x in `.env`:

   ```sh
   test ! -e syncthing-1.x-backup &&
     docker compose stop &&
     sudo cp -a syncthing syncthing-1.x-backup &&
     printf '\nVAULTSYNC_HUB_SYNCTHING_IMAGE=syncthing/syncthing:2\n' >> .env
   ```

   The Hub must be stopped for the copy: a copy taken while Syncthing writes
   may not be whole. The setting starts with a newline, so it gets a line of
   its own even when `.env` does not end in one (a blank line in `.env` is
   harmless). Each command runs only when the one before it worked, so a
   copy that fails never leads to the move. If `syncthing-1.x-backup` already
   exists from an earlier try, nothing runs: if the Hub still runs 1.x, that
   copy may be incomplete, so remove it (`sudo rm -rf syncthing-1.x-backup`)
   and run the commands again; if it runs 2.x, that copy is your way back,
   so keep it.

5. Start the Hub and watch the conversion:

   ```sh
   docker compose up -d
   docker compose logs -f syncthing
   ```

   Syncthing logs `Migrating old-style database to SQLite`, then, for a
   conversion that takes longer than 10 seconds,
   `Still migrating folder … files=…` every 10 seconds, and
   `Migration complete` at the end. Press Ctrl-C then; closing the log does
   not stop the conversion.

6. Check that the Hub runs 2.x and answers:

   ```sh
   docker compose exec syncthing syncthing --version     # syncthing v2.…
   docker compose exec hub vaultsync-hub status
   ```

   Right after the conversion, `status` can list a device as `offline` for
   some seconds, until it connects again by itself. When it does, Syncthing
   logs the warning `Peer has mismatching index ID for us`: the conversion
   gave the Hub a new index ID, so both sides send their index once more,
   without sending any file again.

**How long it takes.** Measured with Syncthing 2.1.7, one vault: 309 files
converted in under a tenth of a second, and 50,204 files in 9 to 14
seconds on a 16-core server. The same 50,204 files took 1 minute 49 seconds
with Syncthing held to a tenth of a CPU, and 11 minutes 51 seconds held to a
fiftieth. A small board, or a disk slower than the server's, takes longer,
and several vaults convert one after another. While Syncthing converts:

- `docker compose up -d` returns within seconds and calls Syncthing healthy:
  until the conversion ends, Syncthing answers on its port with
  `*** Database migration in progress ***`, and its health check accepts that.
- `vaultsync-hub status`, `vault list`, and `vault create` stop with
  `error: syncthing is migrating its database after an update and does not
  answer yet (from 1.x this can take long on a large vault); try again once
  it answers` and change nothing. `device remove` says the same and adds
  `Nothing was removed`.
- The Hub's own service waits for Syncthing. It logs
  `Syncthing is migrating its database after an update and does not answer
  yet; …`, every five minutes a line such as
  `The Hub has waited 5 min for Syncthing to migrate its database.`, and at
  the end `Syncthing answers again: its database migration is done.` It
  answers seconds after the conversion ends. In a run with Syncthing 2.2.0
  held to a twentieth of a CPU, 50,059 files took 5 minutes 47 seconds to
  convert, and Docker did not restart the service once. If Syncthing still
  answers that it migrates an hour after its first such answer, the service
  ends with
  `error: syncthing still answered that it migrates its database 1h0m0s after
  its first such answer; the Hub stops waiting, and started again it waits
  once more (Syncthing's own log shows whether the migration goes on)`, and
  Docker starts it again.
- The Hub cannot pair a device until the conversion is done, and creates no
  vault and adds no device meanwhile. A Hub whose service started during the
  conversion, as in steps 4 and 5, answers no device yet: `vaultsync-hub pair`
  finds no Hub and ends with `error: no Hub answered. Device and Hub must be
  on the same network for pairing; if they are, pass --hub HOST:PORT`, and
  with `--hub` it ends with `connect: connection refused`. A Hub whose
  service was already running answers `error: could not read vaults: …
  syncthing is migrating its database after an update and does not answer yet
  (from 1.x this can take long); try again once it answers`. In every case,
  the same pairing code works once the conversion is done.
- Devices show the Hub as disconnected, and connect again by themselves once
  it is done. The device of the 50,204-file vault was in sync again about 20
  seconds after the conversion ended.
- Run while Syncthing converts, the setup link changes nothing on the Hub,
  so that the conversion does not start over, and waits until it is done.
  From time to time it says how many files Syncthing has converted so
  far. It stops waiting and shows Syncthing's log when Syncthing's
  container stops or starts again, or when Syncthing's engine ends inside
  it and the conversion starts over. After an hour it stops waiting,
  without the log, and says how to see where the conversion stands. Ctrl-C
  ends the wait, not the conversion. Run the setup link again later for a
  pairing code.
- A Hub older than 0.4.0 says less while Syncthing converts:
  `vaultsync-hub status` fails with `syncthing not reachable after 10s:
  decode /rest/system/ping: invalid character '*' …`, and the Hub's service
  waits two minutes for Syncthing, stops, and is started again by Docker, as
  often as it takes. It answers seconds after the conversion ends all the
  same. [Update the Hub](#update-the-hub) moves it to 0.4.0.

**If the conversion stops halfway** (the Hub was stopped, the power went, the
disk filled up), the 1.x database stays as it was. Make room if the log says
`database or disk is full` (Docker restarts Syncthing until there is room, and
calls it healthy meanwhile), then run `docker compose up -d` again: the
conversion starts over from the beginning. 1.x alone no longer starts on that
directory, because the configuration is already 2.x's; to go back, use the
copy.

**The copy** is only your way back. Remove it (`sudo rm -rf
syncthing-1.x-backup`) once every device syncs with the Hub on 2.x and you no
longer want to go back.

**Back to 1.x with the copy.** Notes added, changed or deleted since the move
stay as they are on the Hub and on your devices: Syncthing 1.x scans the
vaults again and keeps them. A device you paired since the move is not in the
copy, so the Hub's Syncthing no longer knows it and refuses its connection,
as after a removal; only the Hub's list of paired devices still records it.
Pairing it again in VaultSync or VaultSync for Mac and Linux does not bring
back a vault that is still on the device; [Remove a device](#remove-a-device)
gives the ways that do, and how to drop that record.

```sh
cd /srv/vaultsync
test -d syncthing-1.x-backup && test ! -e syncthing-2.x &&
  docker compose stop &&
  sudo mv syncthing syncthing-2.x &&
  sudo mv syncthing-1.x-backup syncthing &&
  sed -i '/^VAULTSYNC_HUB_SYNCTHING_IMAGE=/d' .env &&
  docker compose up -d
```

Each command runs only when the one before it worked. Without a
`syncthing-1.x-backup`, or with a `syncthing-2.x` left from an earlier way
back, nothing runs and the Hub keeps running as it is; run a second time,
the commands do nothing. Remove `syncthing-2.x` once the Hub syncs again.

**Back to 1.x without a copy**, if you moved without one. Syncthing 2.x keeps
the 1.x database as `syncthing/config/index-v0.14.0.db-migrated` and the 1.x
configuration as `syncthing/config/config.xml.v37`. When it starts, it deletes
the database once it is more than 14 days old, counted from when 1.x last
wrote to it, which can be before the move, and the configuration after 30
days: go back soon, or not this way. The commands put both back and move the
2.x database aside. Do not forget the third move if you do it by hand: left in
place, the 2.x database is what Syncthing takes up again at a later move to
2.x, as it was on the day of this one.

```sh
cd /srv/vaultsync
sudo test -e syncthing/config/index-v0.14.0.db-migrated &&
  sudo test -e syncthing/config/config.xml.v37 &&
  docker compose stop &&
  sudo mv syncthing/config/index-v0.14.0.db-migrated syncthing/config/index-v0.14.0.db &&
  sudo cp -p syncthing/config/config.xml.v37 syncthing/config/config.xml &&
  sudo mv syncthing/config/index-v2 syncthing/config/index-v2.moved-aside &&
  sed -i '/^VAULTSYNC_HUB_SYNCTHING_IMAGE=/d' .env &&
  docker compose up -d
```

The two `test` lines are the check: when either leftover is gone, nothing
runs, this way back is closed, and the Hub stays on 2.x. Each command runs
only when the one before it worked; run a second time, the commands do
nothing.

## Troubleshooting

- **"no Hub answered"** on a device: device and Hub must be on the same network
  for pairing (afterwards they sync from anywhere), and a Hub started while its
  Syncthing migrates its database after an update answers no device until the
  migration ends (see
  [Move your Hub to Syncthing 2.x](#move-your-hub-to-syncthing-2x)). Pass
  `--hub HOST:8390` to skip discovery. On iPhone, also check Settings →
  Privacy & Security → Local Network → VaultSync, or scan the QR code — it
  carries the Hub's address when the printed link has `hub=`; if it has none,
  print a new code with `vaultsync-hub code --address <the Hub's LAN IP>`.
- **"The Hub address from the QR code did not answer"** on iPhone: the address
  `code` put into the QR code is not reachable from the iPhone (a VPN or a
  second network on the Hub). Tap **Search the Network Instead**, or print a
  new code with `vaultsync-hub code --address <the Hub's LAN IP>`. The `hub` container runs with host networking on purpose —
  Docker Desktop on macOS/Windows cannot do that, which is why the Hub targets
  Linux.
- **"the pairing code was locked"**: issue a new one with `vaultsync-hub code`.
- **"directory already holds files"**: that is the merge guard. Use
  `vault adopt` on the Hub, or an empty directory on the device.
- **"the Hub could not confirm that its vault is empty"** on a device: the
  Hub's vault is paused or stopped, holds content its index has not seen
  yet, sits behind a link, or its status could not be read —
  `vaultsync-hub status` shows "unknown" for it. Check the vault on the
  Hub, then retry, or use an empty directory.
- **Existing Syncthing on the same machine**: the Hub runs its own instance side
  by side (port 22001). Adopting the existing instance is intentionally not
  automated; see the FAQ in the README.
