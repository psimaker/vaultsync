# Troubleshooting

Find your symptom, jump to the fix. After each fix, retry from the app to confirm.

| Symptom | Go to |
|---|---|
| "Sync Engine Not Running", empty Device ID | [Syncthing Not Running](#syncthing-not-running) |
| `vaultsync-notify` logs `401`/`403`/permission denied | [Wrong Syncthing API Key in notify](#wrong-syncthing-api-key-in-notify) |
| "Relay Unreachable", health check fails | [Relay Unreachable](#relay-unreachable) |
| Stuck on "Confirm your first share" | [No Pending Shares Appear](#no-pending-shares-appear) |
| Subscribed, but no wake-ups arrive | [APNs Not Registered](#apns-not-registered) |
| Subscribed, but per-device provisioning says "Failed" | [APNs Not Registered](#apns-not-registered) |
| Ran the server installer, app still says "Not active yet" | [Relay quick triage](#relay-quick-triage) |
| Vault list empty, "folder not connected" | [Obsidian Folder Not Found](#obsidian-folder-not-found) |
| The vault syncs, but Obsidian does not show it | [Vault Syncs but Never Appears in Obsidian](#vault-syncs-but-never-appears-in-obsidian) |
| "Vault Folder Was Moved or Deleted" on a vault | [Vault Folder Was Moved or Deleted](#vault-folder-was-moved-or-deleted) |
| A vault's card says the folder that was found is a copy | [The Folder Found Is a Copy](#the-folder-found-is-a-copy) |
| A vault's card says a different folder is in the vault's place | [A Different Folder Is in the Vault's Place](#a-different-folder-is-in-the-vaults-place) |
| "Folder Could Not Be Checked" on a vault | [Folder Could Not Be Checked](#folder-could-not-be-checked) |
| A vault's card says its folder is another vault's folder too, or lies inside or around one | [The Folder Found Overlaps Another Vault](#the-folder-found-overlaps-another-vault) |
| "Cannot access this folder" / reconnect needed | [Bookmark Access Expired](#bookmark-access-expired) |
| A note you never skipped stopped syncing after "Always skip on this iPhone" | [Filters Written by VaultSync 3.0.1 or Older](#filters-written-by-vaultsync-301-or-older) |
| Syncs in foreground but not when closed | [Background Sync Not Working](#background-sync-not-working) |
| "Required device disconnected" | [Required Device Disconnected](#required-device-disconnected) |

## Relay quick triage

On your homeserver. The one-line installer sets the helper up as a `docker run` container (Linux with Docker), a systemd service (Linux without Docker), or a launchd agent (macOS); the Compose stack is a separate topology. Use the block that matches your install:

*Docker (one-line installer):*

```bash
docker logs --tail=200 vaultsync-notify
docker exec vaultsync-notify vaultsync-notify --doctor
```

*systemd (one-line installer without Docker):*

```bash
journalctl -u vaultsync-notify -n 200 --no-pager
systemctl status vaultsync-notify
# the unit carries the right env; simplest full doctor: re-run the installer,
# it ends with --doctor (and upgrades the helper as a side effect)
```

*launchd (macOS — agent installs log to `/tmp/vaultsync-notify.log`, LaunchDaemon installs via `sudo` to `/Library/Logs/vaultsync-notify.log`):*

```bash
tail -200 /tmp/vaultsync-notify.log /Library/Logs/vaultsync-notify.log 2>/dev/null
# agent install (no sudo):
SYNCTHING_CONFIG="$HOME/Library/Application Support/Syncthing/config.xml" \
  RELAY_URL=https://relay.vaultsync.eu ~/.local/bin/vaultsync-notify --doctor
# LaunchDaemon install (sudo, binary in /usr/local/bin, runs as the config owner):
sudo SYNCTHING_CONFIG="/Users/<config-owner>/Library/Application Support/Syncthing/config.xml" \
  RELAY_URL=https://relay.vaultsync.eu /usr/local/bin/vaultsync-notify --doctor
```

*Docker Compose stack:*

```bash
docker compose logs --tail=200 vaultsync-notify
docker compose run --rm vaultsync-notify --doctor
```

*Windows (one-step `install.ps1`):*

```powershell
Get-Content "$env:LOCALAPPDATA\VaultSync\vaultsync-notify.log" -Tail 200
$env:SYNCTHING_CONFIG = "$env:LOCALAPPDATA\Syncthing\config.xml"
$env:RELAY_URL = 'https://relay.vaultsync.eu'
& "$env:LOCALAPPDATA\VaultSync\vaultsync-notify.exe" --doctor
```

How to read `--doctor`: a relay rate-limit (HTTP 429) counts as **success** — it proves the trigger endpoint is reachable (the relay allows ~10 triggers/min/device). An inactive subscription prints a `WARN` for the trigger check (`WARN Relay trigger endpoint response sanity`, followed by `relay reports no active subscription for this device — …`) **without failing** — the helper reached the relay, but app↔relay provisioning is not active; reinstalling or changing the helper cannot repair that state. Every install also ships `vaultsync-notify --healthcheck`: the setup checks minus the trigger probe and minus the peer-state diagnostics below, silent, exit-code only — this is what the Docker `HEALTHCHECK` runs, and it works for scripts and monitoring on every flavor.

The doctor also reports **peer state**, always as a `WARN` (the check name, then an indented reason) and never as a failure — a device that is off or away is everyday life, not a setup error, so the exit code stays 0. `WARN Syncthing remote device connected` means no remote device is connected right now (or none is paired at all): open the Syncthing Web UI and check the device is added, resumed, and online on both sides. `WARN Syncthing folders shared with connected devices` means devices are connected but no folder is shared with any of them, so changes on the server cannot reach them: open the Syncthing Web UI, folder → Edit → Sharing, tick the device, then accept the share on the other device. If the doctor cannot read peer state at all (an older Syncthing, a momentary API error), the same checks print a `could not evaluate` WARN instead of failing. `--healthcheck` deliberately skips peer state — a legitimately offline peer never makes the container unhealthy.

In the app: **Plus** tab (**Relay** before 3.0.1) → **Relay health & diagnostics** → **Check Relay Status**. A green health check means the relay is *reachable*. **Last signal observed by Relay** confirms that the relay accepted a server signal; only **Last Wake-up Received** confirms delivery to this iPhone.

---

## Syncthing Not Running

**Looks like:** dashboard shows "Sync Engine Not Running", Device ID stays empty, sync actions fail instantly. Usually the bridge didn't finish starting (app backgrounded too soon, or a hiccup after update/reboot).

**Fix:**
1. Close VaultSync in the app switcher and open it again.
2. Keep it in the foreground 20–30 seconds.
3. Confirm your Device ID appears in onboarding or settings.
4. Tap **Rescan Vault** from the vault detail page.
5. Still failing? Reboot the device and retry.

---

## Wrong Syncthing API Key in notify

`vaultsync-notify` reads the Syncthing API key straight from `config.xml` — there is **no key to paste**. So a `401`/`403` or a `permission denied` reading `config.xml` is almost always a *read-permission* or *wrong-file* problem, not a typo.

**Looks like:** logs show `401`, `403`, `unauthorized`, or `permission denied`; `--doctor` fails the Syncthing API check; no triggers are sent.

**Fix:**
1. **Run as the right user.** `config.xml` is mode `0600`, so the helper must run as the uid that owns it — the permission error names the file's actual owner and the exact `-u <uid>:<gid>` to use (helper 1.6.1+). The [one-line installer](../notify/README.md#-one-step-setup) gets this right automatically; manually: in Compose set `PUID`/`PGID` (official image `1000`, linuxserver `911`, Unraid `99:100`), with `docker run` add `-u <uid>:<gid>`.
2. **Point at the real config.** Set `SYNCTHING_CONFIG=/path/to/config.xml` if it isn't auto-detected (rare — standard, container, and Synology/QNAP/Unraid host layouts are all probed automatically).
3. **Clear a bad override.** If you set `SYNCTHING_API_KEY` yourself, it wins over auto-detect — remove it to fall back to `config.xml`, or update it to match Syncthing's current key.
4. **Recreate and re-check.** One-line install (Docker or systemd): simply re-run the installer — it re-resolves the reviewed version tag or replaces the checksum-verified binary, restarts the service, and ends with `--doctor`. Compose stack:
   ```bash
   docker compose up -d --force-recreate vaultsync-notify
   docker compose run --rm vaultsync-notify --doctor
   ```

---

## Relay Unreachable

**Looks like:** VaultSync shows "Relay Unreachable"; the diagnostics health check fails; `vaultsync-notify` logs show timeout, DNS, or connection-refused errors. Usually a network/firewall block or a wrong `RELAY_URL`.

**Fix:**
1. Confirm internet access on both the iOS device and the homeserver.
2. Check `RELAY_URL` (cloud value: `https://relay.vaultsync.eu`) where your install keeps it — one-line Docker install: `docker inspect vaultsync-notify | grep RELAY_URL`; systemd: `systemctl cat vaultsync-notify`; launchd: `~/Library/LaunchAgents/eu.vaultsync.notify.plist`; Compose stack: `notify/.env`.
3. Review homeserver egress rules (firewall, VPN, proxy).
4. Test relay health from the homeserver:
   ```bash
   curl -fsSL https://relay.vaultsync.eu/api/v1/health
   ```
5. In the app: **Plus** tab (**Relay** before 3.0.1) → **Relay health & diagnostics** → **Check Relay Status**.
6. Once reachable, trigger a file change and confirm **Last signal observed by Relay** updates, then check **Last Wake-up Received** separately for delivery to this iPhone.

---

## No Pending Shares Appear

**Looks like:** onboarding stays on "Confirm your first share"; nothing under **Pending Shares**; no vault activates. Usually the desktop never offered the folder to this device, or the Device IDs don't match.

**Fix:**
1. If you removed the vault on this iPhone, its share shows under **Pending Shares** again as soon as the device that shares the vault is connected. On VaultSync 3.0.1 or older, the share shows only after you wait ten seconds, close VaultSync in the app switcher and open it again. Switching to another app and back does not reliably bring it.
2. On desktop Syncthing, open the folder → **Sharing**, and confirm the iOS Device ID is listed.
3. Confirm that Device ID matches the one VaultSync shows.
4. Ensure desktop Syncthing is online and the folder isn't paused.
5. In VaultSync, pull to refresh (or close VaultSync in the app switcher and open it again) and check **Pending Shares**; accept manually if shown. If it says that VaultSync could not read the shares offered to this iPhone, wait a moment: it reads them again by itself, and a share you set aside with **Ignore for Now** stays set aside meanwhile. If VaultSync then says that the sync engine has not confirmed the accept yet, keep VaultSync open: the vault shows in the list once the engine has taken the accept, and accepting the share again meanwhile changes nothing. If it still waits after a minute, close VaultSync in the app switcher and open it again: the vault is then listed, or the share shows again under **Pending Shares**, where you can accept it.
6. Still empty? Unshare and re-share the folder from the desktop.

---

## APNs Not Registered

Silent push wake-ups use a background push that **does not need notification permission** — but they do need a valid APNs token and a provisioned device.

**Looks like:** diagnostics show the APNs token missing or registration failed;
you're subscribed but wake-ups never arrive; or per-device provisioning says
**Failed** while the helper reports an inactive subscription.

**Fix:**
1. On the server, run `--doctor` (see the quick-triage block above). A `WARN`
   on the trigger check saying `relay reports no active subscription for this
   device` means the helper reached the relay and the problem is in app↔relay
   provisioning — not on your homeserver. Reinstalling or changing the helper
   cannot repair this state.
2. Record **Settings → About → VaultSync version & build**, then record the
   hosted relay version without sending any private data:
   ```bash
   curl -fsSL https://relay.vaultsync.eu/api/v1/health
   ```
   Install any available VaultSync App Store update before retrying. If the app
   is already current but provisioning still fails, include both versions in a
   bug report: a relay/app provisioning-contract mismatch needs an app or hosted
   relay fix, not a homeserver change.
3. Open **Plus** tab (**Relay** before 3.0.1) → **Relay health & diagnostics**.
4. Tap **Retry APNs Registration** and confirm an **APNs Token** appears.
5. Tap **Retry Provisioning** to rebind the token to your device IDs (shown while subscribed).
6. Trigger a file change on your server and verify **Last signal observed by Relay** updates, then check **Last Wake-up Received** separately.

---

## Obsidian Folder Not Found

**Looks like:** setup says the Obsidian folder isn't connected; the picker shows no "Obsidian" under "On My iPhone", or two of them; or VaultSync declines the folder you picked. The Obsidian folder only shows up there once Obsidian holds a vault on the iPhone, and only that folder works: Obsidian opens vaults from its own folder and from nowhere else.

**Fix:**
1. Open Obsidian and create a vault with **Store in iCloud** turned off. Any name will do.
2. In VaultSync tap **Connect Obsidian Folder**.
3. In the picker tap **Browse** at the bottom, then **On My iPhone → Obsidian**, and tap **Open** there, without going into one of your vaults. During setup the picker opens where it was last left — after a declined folder, inside that folder — and **Browse** leads back to the list of locations from anywhere.
4. Return to VaultSync and confirm it lists detected vaults or pending shares.

Do not create a folder named "Obsidian" yourself. A vault synced into such a folder arrives in full, but Obsidian never shows it.

**Two folders named "Obsidian"?** If you made one yourself, "On My iPhone" shows two once Obsidian holds a vault: Obsidian's own folder and yours. They can look the same. Obsidian's own is the one that holds the vault you created in Obsidian on this iPhone in step 1 (open a folder to look inside; **Open** applies to the folder you are in), and it may carry Obsidian's icon. The other was made by hand, and during setup VaultSync declines it. If no "Obsidian" there holds a vault you created in Obsidian on this iPhone, go back to step 1.

These steps are for the first setup. If vaults already sync on this iPhone and VaultSync asks you to reconnect, select the folder they sync in again, whatever it is called — see [Bookmark Access Expired](#bookmark-access-expired). Another folder would cut those vaults off from their files.

---

## Vault Syncs but Never Appears in Obsidian

**Looks like:** VaultSync shows the vault as synced and the file count is right, but Obsidian does not list it. Obsidian lists the folders directly inside its own folder as vaults and nothing else. Earlier versions could set a vault up outside that: in a folder you made yourself, in a folder inside Obsidian's folder, or straight in Obsidian's folder instead of in a folder of its own.

**These steps belong to a notice.** VaultSync shows it under **Sync Issues**: "Obsidian Cannot Show This Vault" or "Obsidian Cannot Show Vaults From This Folder". **If your VaultSync shows no such notice, update it first and do not follow the steps:** in a version without the notice, a vault you remove and accept again goes back to the same place, and the files you would then be looking at are the vault itself, not an old copy.

Syncing continues either way, and VaultSync never moves a vault on its own. Before you remove a vault, make sure another device has everything you changed on this iPhone: open a note you edited here on that device. "Up to Date" in VaultSync only says that this iPhone has what the others sent.

**Fix — "Obsidian Cannot Show This Vault"** (the vault syncs straight into the folder you selected):
1. Open the vault in VaultSync and remove it. This only stops syncing it on this iPhone.
2. The vault is offered again under **Pending Shares** as soon as the device that shares it is connected. If VaultSync says that the sync engine has not confirmed the removal yet, keep VaultSync open until the vault is gone from the list: closing it earlier can lose the removal. If the vault is still listed a minute later, remove it again. On VaultSync 3.0.1 or older, the share shows only after you wait ten seconds, close VaultSync in the app switcher and open it again.
3. Under **Pending Shares**, accept the vault again. It now gets a folder of its own, and Obsidian lists it once the notes have arrived. If the share says that its folder already holds files, that folder is most likely part of the earlier copy: do not combine them — tap **Choose Vault…** and give the vault another folder name.

**Fix — "Obsidian Cannot Show Vaults From This Folder"** (VaultSync is connected to a folder that is not Obsidian's own):
1. Open Obsidian and create a vault with **Store in iCloud** turned off, if there is none on the iPhone yet. Without one, Obsidian's own folder does not appear under "On My iPhone", and a vault you create in Obsidian on this iPhone is how you recognize that folder in step 3.
2. In VaultSync, remove the vaults that sync in this folder. This only stops syncing them on this iPhone.
3. The notice now offers **Select Obsidian's Folder**. Tap it, tap **Browse** at the bottom of the picker, then **On My iPhone → Obsidian**, and tap **Open** there, without going into one of your vaults. If two folders there are named "Obsidian", Obsidian's own is the one that holds the vault you created in Obsidian on this iPhone, and it may carry Obsidian's icon; the other was made by hand — most likely the one VaultSync was connected to, which still holds the copies that arrived earlier.
4. The vaults are offered again under **Pending Shares** while the devices that share them are connected. If VaultSync said that the sync engine has not confirmed a removal yet, wait first until that vault is gone from the list, as in the step above. On VaultSync 3.0.1 or older, the shares show only after you wait ten seconds, close VaultSync in the app switcher and open it again.
5. Under **Pending Shares**, accept the vaults again. They arrive in Obsidian's folder, and Obsidian lists them.

The button appears only once no vault syncs in the old folder: selecting another folder earlier would cut those vaults off from the folder they live in.

**Afterwards:**
- The copy that arrived earlier stays where it was. VaultSync no longer syncs it, but it may hold notes that never reached another device: new ones, or a text that differs from the one your other devices have. Keep it until you have copied those over in the Files app, into the folder the vault syncs into now. If Files asks whether to replace a note or a folder, choose **Keep Both**, never **Replace**.
  1. Wait until the vault's notes have arrived in its folder and VaultSync shows the vault as **Up to Date**. Then copy over every note that folder does not have.
  2. Open each note you wrote or changed on this iPhone in both places, and copy over every one whose text differs. The Files app cannot compare two folders, so this goes note by note.
  3. Delete the earlier copy only once you are sure you have checked every note you changed. If you are not sure, keep it.

  Delete only the earlier copy — never the folder the vault syncs into now. Its place is shown under **Location** on the vault's page: Obsidian's folder reads "On My iPhone › App Folder" there, a folder you made yourself reads by its own name, and the full path is below. For a vault that synced straight into Obsidian's folder, the earlier copy is what lies loose in that folder, right beside the vault's new folder: delete those files and folders one by one, never everything in the folder.
- Sync Filters belong to the vault's folder and start fresh in the new one. Set them again on the vault's page before large folders you had excluded start to sync.
- If the share on your computer is a folder that holds several vaults, it arrives as one folder, and Obsidian shows it as a single vault with yours as folders inside. Share each vault on its own from the computer instead.

If you keep things where they are on purpose, tap **Keep It This Way**: the notice goes away for that vault, or for that folder while vaults sync in it, and nothing else changes. Under a folder that is not Obsidian's own, new shares then arrive there again, including one that was waiting; without it, a new share waits under **Pending Shares** until you accept it yourself. A vault that syncs straight into the folder you selected leaves no room beside it either way: VaultSync declines a new share there until that vault has a folder of its own.

---

## Vault Folder Was Moved or Deleted

**Looks like:** a vault shows "Vault Folder Was Moved or Deleted", or "Folder Path Missing" with the message that the folder path no longer exists, and its syncing has stopped. (If the message says instead that VaultSync cannot access the folder, see [Bookmark Access Expired](#bookmark-access-expired). If the vault's card says that a different folder is in the vault's place, see [A Different Folder Is in the Vault's Place](#a-different-folder-is-in-the-vaults-place).) The vault's folder was moved, renamed, replaced, or deleted outside VaultSync (in the Files app, by Obsidian, or by another app), so VaultSync can no longer verify that the folder still holds this vault's data.

**Fix:**
1. If you moved or renamed the folder: move it back to its original place and name — syncing resumes on its own. The original place is shown under **Location** on the vault's page: Obsidian's folder reads "On My iPhone › App Folder" there, a folder you made yourself reads by its own name, and the full path is below. If a folder of the vault's name that looks empty is in that place — an earlier version of VaultSync could make one after the vault's folder was gone — move that folder out of the way first, for example to the top of "On My iPhone", then move the vault's folder back. Delete the moved-aside folder only once you have checked that it holds nothing you need.
2. If the folder is gone or was replaced: remove the vault in VaultSync on this iPhone, then accept its share again under **Pending Shares** once it shows there — it syncs into a fresh folder. On VaultSync 3.0.1 or older, the share shows only after you wait ten seconds, close VaultSync in the app switcher and open it again. If the share says that its folder already holds files, that is the folder now in the vault's place: do not combine them. Tap **Choose Vault…** and give the vault another folder name.
3. If notes are missing on this iPhone, those that had synced are still on your other devices — re-accepting the share in step 2 brings them back. Notes written on this iPhone and never synced may exist only in the vault's old folder or in the folder now in its place: keep both until you have copied those notes into the vault's new folder, as described under [A Different Folder Is in the Vault's Place](#a-different-folder-is-in-the-vaults-place).

VaultSync never moves, recreates, or deletes folders on its own, and a rescan cannot fix this — recovery here is always your manual decision.

---

## The Folder Found Is a Copy

**Looks like:** under **Sync Issues**, a vault's card says that a folder with the vault's name is in the folder you selected, but that it is a copy and not the folder this vault synced in. The vault's own folder is gone — deleted, or in a folder VaultSync is no longer connected to — and what lies under the vault's name in the folder you selected is a copy of it, made in the Files app or by another app on this iPhone. For a vault that syncs the selected folder itself, the card says that the folder you selected is the copy.

**These steps belong to that card.** If your VaultSync shows no such card, update it first: a version without it goes on in a copy as if it were the vault, and what the copy lacks is then deleted on your other devices.

VaultSync does not go on in a copy. A copy holds what the vault held when it was made, and VaultSync would take every difference since then for a change you made and send it to your other devices: a note the copy lacks as a deletion, an older note as the current version. A vault you moved to another folder under "On My iPhone" is not a copy: syncing goes on in it, with whatever you changed in it while VaultSync was not running. A vault moved between storage locations — out of iCloud Drive, or off an external drive — can arrive as newly created files; VaultSync then takes it for a copy, and step 2 is the way on.

**Fix:**
1. If the vault's own folder still exists in another place, tap **Reconnect to Obsidian** and select the folder that contains it — or the vault's folder itself, if the card says that the folder you selected is the copy. The card offers it only while no other vault is set up in the folder you selected — syncing, paused or stopped: another folder would cut those vaults off from the folder they live in, and VaultSync refuses it then. While other vaults are set up there, or while VaultSync cannot tell yet, the card says so, and step 2 is the way on — unless the folder you selected is itself the copy: then the card offers the selection once no other vault is set up there.
2. Otherwise tap **Remove This Vault** and accept the vault again under **Pending Shares** once it shows there. On VaultSync 3.0.1 or older, the share shows only after you wait ten seconds, close VaultSync in the app switcher and open it again. If the share says that its folder already holds files, that folder is the copy: do not combine them — tap **Choose Vault…** and give the vault another folder name. The vault then arrives in a folder of its own, complete, from your other devices.

**Afterwards:**
- The copy stays where it is, untouched. It may hold notes that exist nowhere else, and notes whose text differs from the vault's: written in the copy, or written on this iPhone and never synced before the vault's folder went away. Keep it until you have copied those over in the Files app, into the vault's folder. If Files asks whether to replace a note or a folder, choose **Keep Both**, never **Replace**: the one in the vault's folder is the one your other devices have.
  1. Wait until the vault's notes have arrived in its folder and VaultSync shows the vault as **Up to Date**. Then copy over every note the vault's folder does not have.
  2. Open in both folders each note that was written or changed in the copy, or written on this iPhone and never synced. Copy over every one whose text differs from the note of the same name there. The Files app cannot compare two folders, so this goes note by note.
  3. Delete the copy only once you are sure you have checked every one of those notes. If you are not sure, keep it, and add "old copy" to its name in the Files app so that you do not mistake it for the vault.
- If the vault's own folder still exists in another place and you took step 2, that folder stays untouched too, and it may hold notes written on this iPhone that never synced: new ones, or a newer text of a note. Copy them over from it in the same way, and delete it only after that.
- Sync Filters belong to the vault's folder and start fresh in the new one. Set them again on the vault's page before large folders you had excluded start to sync.
- Never put a copy in a vault's place yourself, under the vault's name in the folder it syncs in. VaultSync stops a vault when it finds another folder in its place ([A Different Folder Is in the Vault's Place](#a-different-folder-is-in-the-vaults-place)), but it cannot tell every copy from the vault, and what a copy it takes for the vault lacks would be deleted on your other devices.

---

## A Different Folder Is in the Vault's Place

**Looks like:** under **Sync Issues**, a vault's card says that the folder now in the vault's place is not the folder this vault synced in, and that it may be a copy put there. The vault's page says the same.

VaultSync knows the folder a vault synced in by the hidden `.stfolder` folder in it, and before every sync it checks that the folder in the vault's place still holds that one. Here it holds another. Most often the vault's own folder was deleted or moved away, in the Files app or by another app, and another folder — an earlier copy of the vault, for one — was put under its name in its place; nothing was selected for this. But it is not always a copy: a vault moved to another storage location — out of iCloud Drive, for one — and back into its place can arrive as newly created files, and then looks the same. While this stands, VaultSync syncs nothing into that folder or out of it, and the notes in it stay as they are.

**These steps belong to that card.** If your VaultSync shows no such card, update it first: a version without it can go on in a copy as if it were the vault, and what the copy lacks is then deleted on your other devices.

**Fix:**
1. If the vault's own folder still exists, move the folder now in the vault's place somewhere else — for example to the top of "On My iPhone", never into another vault's folder — and move the vault's own folder back into its place, under its name. That place is shown under **Location** on the vault's page. While VaultSync is open, it checks again before the next sync and goes on once the folder is the vault's own; there is nothing to tap. If the card is still there afterwards — as for a vault's own folder that came back from another storage location — take the second way.
2. Otherwise tap **Remove Vault** on the vault's page and accept the vault again under **Pending Shares** once it shows there. If the share says that its folder already holds files, do not combine them — tap **Choose Vault…** and give the vault another folder name. The vault then arrives in a folder of its own, complete, from your other devices.

**Afterwards:**
- Keep the folder that was in the vault's place until you have copied from it, into the vault's folder, every note the vault's folder does not have and every note whose text differs: written in it, or written on this iPhone and never synced before the vault's folder went away. Copy them over in the Files app. If Files asks whether to replace a note or a folder, choose **Keep Both**, never **Replace**: the one in the vault's folder is the one your other devices have.
  1. Wait until the vault's notes have arrived in its folder and VaultSync shows the vault as **Up to Date**. Then copy over every note the vault's folder does not have.
  2. Open in both folders each note that was written or changed in the other folder, or written on this iPhone and never synced. Copy over every one whose text differs from the note of the same name there. The Files app cannot compare two folders, so this goes note by note.
  3. Delete the other folder only once you are sure you have checked every one of those notes. If you are not sure, keep it, and add "old copy" to its name in the Files app so that you do not mistake it for the vault.
- After the second way, Sync Filters start fresh in the vault's new folder. Set them again on the vault's page before large folders you had excluded start to sync.

---

## Folder Could Not Be Checked

**Looks like:** a vault's page shows "Folder Could Not Be Checked", and under **Sync Issues** the vault's card says that VaultSync could not check that the vault's folder is the folder it synced in. Before it syncs a vault, VaultSync checks that the folder in the vault's place is the one the vault synced in. Here something that check reads could not be read, so it could not tell either way. That says nothing about the folder itself.

**Fix:** in most cases none. VaultSync does not sync the vault until the check works, checks again before the next sync, and goes on by itself once it can. Until then nothing in the folder is changed or sent to your other devices.
1. If the card stays, close VaultSync in the app switcher and open it again.
2. If it is still there, leave the vault and its folder as they are and see [Still stuck?](#still-stuck).

---

## The Folder Found Overlaps Another Vault

**Looks like:** under **Sync Issues**, a vault's card says that the vault's folder was found, but that it is another vault's folder too, or lies inside or around another vault's folder. The vault's folder is no longer where VaultSync had it — iOS moves an app's storage after a restore or a move to another iPhone, for one — and where it is now, it overlaps another vault's folder. That happens to a vault whose folder another vault was set up in while VaultSync could not reach it. And it happens to two vaults an early version of VaultSync (before 1.7.2) put into one folder or one inside the other: then both get this card, and "Two Vaults Are Sharing One Folder" or "One Vault Is Nested Inside Another" shows beside them.

VaultSync never lets two vaults sync in one place: the outer vault would send the inner vault's notes to its own devices as its own, and deleting that stray copy on any of them would delete those notes from the inner vault everywhere. So VaultSync leaves this vault where it is — and the other one too, if its folder moved with it. When one of the two is removed, the other goes on in its folder the next time VaultSync opens. Nothing was moved or deleted.

**Fix:** tap **Remove This Vault** on the card — if both vaults of a pair have it and one lies inside the other, on the inner one's — and accept the removed vault again under **Pending Shares** once it shows there. If the share says that its folder already holds files, do not combine them — tap **Choose Vault…** and give the vault another folder name. The vault then arrives in a folder of its own, complete, from your other devices, and the vault you kept goes on where it is.

**Afterwards:**
- The vault's old folder stays where it is, untouched. Notes written on this iPhone and never synced before its storage moved may exist only there: new ones, or a text that differs from the one your other devices have. Copy them over in the Files app, into the vault's new folder. If Files asks whether to replace a note or a folder, choose **Keep Both**, never **Replace**.
  1. Wait until the vault's notes have arrived in its folder and VaultSync shows the vault as **Up to Date**. Then copy over every note the vault's new folder does not have. Leave out the other vault's folder if it lies inside.
  2. Open each note you wrote or changed on this iPhone in both folders, and copy over every one whose text differs. The Files app cannot compare two folders, so this goes note by note.
- If the old folder lies inside the other vault's folder, the other vault has synced its notes as its own. Delete that stray copy from the other vault only once this vault is back in a folder of its own and you are sure you have checked every note you changed, as above. If you are not sure, keep it. The deletion reaches every device the other vault syncs with.
- Sync Filters belong to the vault's folder and start fresh in the new one. Set them again on the vault's page before large folders you had excluded start to sync.

---

## Bookmark Access Expired

VaultSync re-derives every vault's location from your Obsidian folder on launch, so most storage moves self-heal. When a vault still can't be reached, the security-scoped bookmark needs renewing.

**Looks like:** "VaultSync cannot access this folder" / reconnect required; background sync can't access Obsidian; a previously working vault stops.

**Fix:**
1. Tap **Reconnect Obsidian Folder** on the card "Obsidian access expired" and select the same Obsidian folder again in the Files picker. VaultSync notices lost access when you return to it or pull down on the Sync tab; until then, a vault's own card offers **Reconnect to Obsidian** only while no other vault is set up in the folder you selected.
2. Keep VaultSync in the foreground and run a rescan.
3. If a vault points at storage that's truly gone, use **Remove this vault** (it only stops syncing on this iPhone — your other devices keep their notes).

---

## Filters Written by VaultSync 3.0.1 or Older

**Looks like:** you used "Always skip on this iPhone" in VaultSync 3.0.1 or older, and another note stopped syncing, the skipped note still syncs, or the vault stopped syncing. "Always skip on this iPhone" in 3.1.0 filters only the note and its conflict copies, but VaultSync leaves filters written earlier as they are.

**Why:** 3.0.1 and older wrote the note's path as it is and `<path without extension>.sync-conflict-*`. Syncthing also matches both inside every subfolder, so the pair for `Plan.md` also filters `Archive/Plan.md`. A name with brackets, braces, `*`, `?`, a backslash, a leading `!`, `(?d)` or `(?i)`, or a leading or trailing space can filter other notes and not the note itself. A top-level name starting with `#include` or `#escape` can stop the vault from syncing.

**Fix:**
1. Open the vault and tap **Sync Filters**. The old pair is one row with the note's path and "+ conflict copies". For a name with `*`, `?`, `[`, `]`, `{`, `}` or `!`, each line is a row of its own.
2. Swipe the row, or both rows, to delete the old filters.
3. If the note should stay skipped, add two custom patterns: `/` and the note's path; and `/`, the path without its extension, `.sync-conflict-*` and the extension. For `Projects/Plan.md` they are `/Projects/Plan.md` and `/Projects/Plan.sync-conflict-*.md`.
4. In both, put a backslash before each `\`, `*`, `?`, `[`, `]`, `{` and `}` of the path, and write whitespace at the end of a line as a class of that one character, such as `[ ]` for a space. For `Projects/Plan [1].md` they are `/Projects/Plan \[1\].md` and `/Projects/Plan \[1\].sync-conflict-*.md`; for `Plan.md ` with a space at the end, `/Plan.md[ ]` and `/Plan.sync-conflict-*.md[ ]`.

---

## Background Sync Not Working

iOS controls background time and may delay or skip it. With VaultSync Plus, Background Sync wakes VaultSync after a change on the server, usually within moments, but iOS still decides when. `iPhone → server` is reliable only when VaultSync is open.

**Looks like:** last sync goes stale; sync works in the foreground but not when the app is closed.

**Fix:**
1. Open VaultSync and run a manual rescan.
2. Clear any **Sync Issues** first (folder errors, pending shares, disconnected peers).
3. Reconnect the Obsidian folder if access warnings appear.
4. For relay users, confirm `vaultsync-notify --doctor` is green and **Last Wake-up Received** is recent.
5. Re-check the **Last sync** timestamp after the next background window.

> For `iPhone → server`, open VaultSync and let it sync in the foreground. iOS background time is system-controlled and not guaranteed. A one-time Shortcuts automation can do the opening for you every time you leave Obsidian — see [instant-upload.md](instant-upload.md).

---

## Required Device Disconnected

**Looks like:** Sync Issues reports a required device disconnected; vaults stop receiving desktop updates. Usually the desktop is offline or the network path is blocked.

**Fix:**
1. Ensure desktop Syncthing is running and online.
2. Confirm both devices can reach each other (LAN, VPN, or relay).
3. In VaultSync, check the device still exists under **Devices**.
4. Remove/re-add the device if its ID changed, then rescan.

---

## Still stuck?

Capture these before filing an issue:

1. VaultSync version + iOS version.
2. Screenshots of **Sync Issues** and **Relay health & diagnostics**.
3. `vaultsync-notify --doctor` output (if using the relay — per-flavor commands in the quick-triage block above).
4. Relevant `vaultsync-notify` log lines around the failure (`docker logs vaultsync-notify`, `journalctl -u vaultsync-notify`, or `/tmp/vaultsync-notify.log` depending on flavor).
