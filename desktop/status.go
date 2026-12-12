package main

import (
	"context"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"net"
	"net/url"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/psimaker/vaultsync/desktop/internal/control"
	"github.com/psimaker/vaultsync/desktop/internal/lock"
	"github.com/psimaker/vaultsync/hub/syncthing"
)

// status says what syncs where — also when the engine is stopped, from the
// engine's own config file. "Up to date" is said only while the Hub is
// connected.

type folderSummary struct {
	State       string `json:"state"`
	Error       string `json:"error"`
	Errors      int    `json:"errors"`
	GlobalBytes int64  `json:"globalBytes"`
	InSyncBytes int64  `json:"inSyncBytes"`
	NeedBytes   int64  `json:"needBytes"`
	NeedTotal   int    `json:"needTotalItems"`
	WatchError  string `json:"watchError"`
}

// remoteCompletion is how far a Hub has this folder (/rest/db/completion).
type remoteCompletion struct {
	Completion  float64 `json:"completion"`
	NeedItems   int     `json:"needItems"`
	NeedDeletes int     `json:"needDeletes"`
	RemoteState string  `json:"remoteState"` // unknown, notSharing, paused, valid
}

type systemStatusView struct {
	MyID           string `json:"myID"`
	LastDialStatus map[string]struct {
		Error *string `json:"error"`
	} `json:"lastDialStatus"`
}

type connectionsView struct {
	Connections map[string]struct {
		Connected bool   `json:"connected"`
		Type      string `json:"type"`
	} `json:"connections"`
}

// copyBesideAppNote says when the background service runs VaultSync's own
// copy while a VaultSync for Mac that counts is installed — an older
// vaultsync (desktop-v0.1.0 knows no app) set it up so, or the app came
// after the setup: the app's trip to the Trash will not stop it, which the
// person may believe (decision 053). "" otherwise.
func (a *app) copyBesideAppNote(gone bool) string {
	if gone || !a.svc.installed() {
		return ""
	}
	prog := a.svc.program()
	if prog == "" || isAppAgent(prog) {
		return ""
	}
	apps := installedApps(a.appEnv)
	if len(apps) == 0 {
		return ""
	}
	return fmt.Sprintf("  It runs VaultSync's own copy, not VaultSync for Mac in %s — moving the app to the Trash will not stop it. To run it from the app, run the setup link, or %s setup.", tildePath(a.home, filepath.Dir(apps[0].Path)), shellPath(a.home, apps[0].Agent))
}

// parkedNote says, for a background service on VaultSync's own copy that
// parked beside VaultSync for Mac (decision 053 (8)), why it does not sync
// and the way out; "" for any other service.
func (a *app) parkedNote() string {
	prog := a.svc.program()
	if prog == "" || isAppAgent(prog) {
		return ""
	}
	st, err := loadState(a.lay.State)
	if err != nil || st.ParkedBesideApp == "" {
		return ""
	}
	if apps := installedApps(a.appEnv); len(apps) > 0 {
		return fmt.Sprintf("it runs VaultSync's own copy, and VaultSync for Mac is installed in %s. Run the setup link, or %s setup, to sync from the app.", tildePath(a.home, filepath.Dir(apps[0].Path)), shellPath(a.home, apps[0].Agent))
	}
	return fmt.Sprintf("it stopped when it found VaultSync for Mac installed. Run %s setup to go on without the app, or the setup link to use the app again.", shellPath(a.home, a.lay.Agent))
}

func (a *app) status(ctx context.Context) error {
	w := a.out
	rec, recErr := loadState(a.lay.State)
	// The engine named is the one that runs: an older one recorded, its
	// program and config there, is what a run keeps where this build's pin
	// could not be installed, and what runs until the next start does
	// (#267, decision 078).
	installed := strings.TrimPrefix(syncthingVersion, "v")
	if recErr == nil && a.engineToKeep(rec) {
		installed = strings.TrimPrefix(rec.Syncthing.Version, "v")
		fmt.Fprintf(w, "VaultSync %s — sync engine Syncthing %s\n", version, installed)
		// What installs the pin depends on what the service runs: this
		// build tries it at its next start; anything else needs setup with
		// this one. Which build runs is what the service's agent says, not
		// the files at the programs' paths (#416, decision 093); without
		// an answer, setup is what is sure to install it.
		if a.svc.installed() && a.serviceSaysThisBuild(ctx) {
			fmt.Fprintf(w, "Note: this VaultSync brings Syncthing %s, which its background service tries to install at its next start — vaultsync stop, then vaultsync start.\n", strings.TrimPrefix(syncthingVersion, "v"))
		} else {
			fmt.Fprintf(w, "Note: this VaultSync brings Syncthing %s, which vaultsync setup installs.\n", strings.TrimPrefix(syncthingVersion, "v"))
		}
	} else {
		fmt.Fprintf(w, "VaultSync %s — sync engine Syncthing %s\n", version, strings.TrimPrefix(syncthingVersion, "v"))
	}
	eng := a.engine()
	// This program is older than the VaultSync set up here (#264): it would
	// not run the engine, and its service parks. Said first — with no
	// engine config either, "run vaultsync setup" would point to a setup
	// that refuses.
	older := olderThanSetUp(rec, recErr)
	if older {
		fmt.Fprintln(w, "Note: "+a.olderNote(rec, recErr))
	}
	// VaultSync's folder holds its engine's data without the engine, or a
	// record whose engine is gone (#276): status says what setup and the
	// service will do, then the service's state as a plain fact — the
	// remedies of the lines below would contradict the note, and a parked
	// service counts as running to the service manager.
	if !older && recErr == nil {
		if state := engineDataStateOf(a.lay, rec); state != engineDataOK {
			fmt.Fprintln(w, "Note: "+a.unrecordedEngineStatus(state))
			switch {
			case !a.svc.installed():
				fmt.Fprintln(w, "Background service: not installed")
			case a.backgroundEngine() && engineLockHeld(a.lay):
				// Its engine started before this state arose — a program
				// removed under it — and runs on.
				fmt.Fprintln(w, "Background service: running, and a sync engine still runs here — stop VaultSync with vaultsync stop before you follow the note")
			case a.backgroundEngine():
				fmt.Fprintln(w, "Background service: running, but it starts no sync engine here (see the note)")
			default:
				fmt.Fprintln(w, "Background service: stopped")
			}
			return nil
		}
	}
	if !eng.prepared() {
		if !older {
			fmt.Fprintln(w, "VaultSync is not set up on this computer yet. Run vaultsync setup.")
		}
		return nil
	}
	background := a.backgroundEngine()
	prog, gone := a.svc.programGone()
	switch {
	case !a.svc.installed():
		fmt.Fprintln(w, "Background service: not installed (vaultsync setup installs it; vaultsync run runs the engine in this terminal)")
	case gone && background:
		// It runs from a program no longer there: fine until it ends, and
		// it does not start again — said before that happens.
		fmt.Fprintln(w, "Background service: running, but it will not start again — "+a.programGoneNote(prog))
	case gone:
		fmt.Fprintln(w, "Background service: cannot start — "+a.programGoneNote(prog))
	case background:
		fmt.Fprintln(w, "Background service: running")
	default:
		// Not running: stopped, or no session to run in yet (#232) — only
		// the service manager can tell the two apart.
		switch state, why := a.svc.session(); state {
		case sessionAbsent:
			fmt.Fprintln(w, "Background service: "+a.svc.waitsForLoginNote())
		case sessionUnknown:
			fmt.Fprintln(w, "Background service: unknown — the service manager could not be asked from here ("+why+"); try vaultsync status from a login shell")
		default:
			fmt.Fprintln(w, "Background service: stopped — vaultsync start resumes it")
		}
	}
	// An older build's service on the copy parks and notes nothing (054):
	// "will not stop it" would say it syncs. The older note says what is
	// (#281).
	if note := a.parkedNote(); note != "" && !gone {
		fmt.Fprintln(w, "  It does not sync: "+note)
	} else if note := a.copyBesideAppNote(gone); note != "" && !older {
		fmt.Fprintln(w, note)
	}
	st, err := loadState(a.lay.State)
	newer := errors.Is(err, errStateNewer)
	if err != nil && !newer {
		return err
	}
	// The running agent answers first (control.go): one truth for the
	// terminal and the menu-bar app. Without one — an older agent, no agent
	// — the engine is asked directly.
	actx, cancel := context.WithTimeout(ctx, 10*time.Second)
	cs, aerr := a.controlClient(st).Status(actx)
	cancel()
	switch {
	case aerr == nil && cs.EarlierRun:
		// The run waits for an engine an earlier run left behind (#419,
		// decision 086): said as the agent knows it, with nothing asked of
		// that engine and no report on the vaults.
		fmt.Fprintln(w, earlierEngineLine)
		fmt.Fprintf(w, earlierEngineRemedy+"\n", engineHomeArg(a.lay))
		return nil
	case aerr == nil && cs.Engine != "running":
		fmt.Fprintln(w, startingLine)
		_, err := io.WriteString(w, cs.Text)
		return err
	case aerr == nil:
		// The agent runs another Syncthing than agent.json names as
		// installed — a service not started again since setup installed its
		// pin (#267): what runs is said by the agent that runs it, held
		// against the record, never this build's pin, which may be the
		// older one (#264). What a next start runs depends on the build the
		// service runs, so nothing is promised of it.
		if recorded := strings.TrimPrefix(st.Syncthing.Version, "v"); recorded != "" && cs.Syncthing != "" && cs.Syncthing != recorded {
			fmt.Fprintf(w, "Sync engine: running Syncthing %s — the installed one is Syncthing %s\n", cs.Syncthing, recorded)
		} else {
			fmt.Fprintln(w, "Sync engine: running")
		}
		_, err := io.WriteString(w, cs.Text)
		return err
	case !errors.Is(aerr, errNoAgent):
		// An agent answered and failed: that is the news, not whatever a
		// look at the engine would say.
		return fmt.Errorf("the running VaultSync agent could not report: %w", aerr)
	}
	if newer {
		// Said above: this build is older than the VaultSync set up here,
		// and reads nothing of the engine from its agent.json.
		return nil
	}
	client, err := eng.client(st)
	if err != nil {
		return err
	}
	// The engine's port is asked only while a lock says an engine of
	// VaultSync's may run, and then the one agent.json records now, both
	// read under state.lock (#413, #419). A record that cannot be read, or
	// names no port, leaves nothing to ask: never the port read before.
	look, err := lookAtTheEngine(ctx, a.lay)
	var lookErr *lockLookError
	switch {
	case errors.As(err, &lookErr):
		// Not known either way: the vaults are listed, not called stopped.
		fmt.Fprintf(w, "Sync engine: not known — %s; once that is fixed, run vaultsync status again\n", a.lockLookNote(err))
		_, err := io.WriteString(w, a.notKnownReport().Text)
		return err
	case err != nil:
		return err
	case !look.may:
		fmt.Fprintln(w, "Sync engine: not running — nothing syncs right now")
		_, err := io.WriteString(w, a.offlineReport().Text)
		return err
	case look.starting:
		// A run holds the engine lock and its agent does not answer yet: it
		// is on its way up, its engine perhaps not started — a pin to
		// install, or an engine an earlier run left behind to wait for. No
		// port is asked (#419, decision 086); the vaults are listed from the
		// engine's config, not called stopped.
		fmt.Fprintln(w, startingLine)
		_, err := io.WriteString(w, a.notKnownReport().Text)
		return err
	}
	if client, err = eng.client(look.st); err != nil {
		return err
	}
	pctx, cancel := context.WithTimeout(ctx, 3*time.Second)
	up := client.Ping(pctx) == nil
	cancel()
	if !up {
		fmt.Fprintln(w, "Sync engine: not running — nothing syncs right now")
		_, err := io.WriteString(w, a.offlineReport().Text)
		return err
	}
	fmt.Fprintln(w, "Sync engine: running")
	return a.onlineStatus(ctx, w, client, background)
}

// backgroundEngine says whether the engine belongs to the background service.
// An installed service that is stopped (vaultsync stop, or a setup that fell
// back to --no-service) leaves the engine to a `vaultsync run` in a terminal,
// whose remedies differ: the terminal app needs the access, and that run
// the restart.
func (a *app) backgroundEngine() bool {
	return a.svc.installed() && a.svc.running()
}

// statusReport, hubStatus, vaultStatus, waitingStatus and attemptStatus
// are the shared socket types (internal/control/wire.go; aliases in
// control.go): the lines vaultsync status prints below the engine line,
// and the facts behind them for the menu-bar app (#176).

func (a *app) onlineStatus(ctx context.Context, w io.Writer, c *syncthing.Client, background bool) error {
	r, err := a.report(ctx, c, background)
	if err != nil {
		return err
	}
	_, err = io.WriteString(w, r.Text)
	return err
}

// report gathers the status from the engine and renders it.
func (a *app) report(ctx context.Context, c *syncthing.Client, background bool) (statusReport, error) {
	r := emptyReport()
	var sys systemStatusView
	if err := c.Get(ctx, "/rest/system/status", &sys); err != nil {
		return r, err
	}
	devices, err := c.Devices(ctx)
	if err != nil {
		return r, err
	}
	var conns connectionsView
	_ = c.Get(ctx, "/rest/system/connections", &conns)
	var text strings.Builder
	w := &text
	anyConnected := false
	pausedHubs := 0
	fmt.Fprintln(w)
	fmt.Fprintln(w, "Hub")
	for _, d := range devices {
		if d.DeviceID == sys.MyID {
			continue
		}
		name := d.Name
		if name == "" {
			name = "(unnamed Hub)"
		}
		state, kind, remedy := "not connected", control.KindWaiting, ""
		switch cn, ok := conns.Connections[d.DeviceID]; {
		case d.Paused:
			pausedHubs++
			state, kind, remedy = "paused on this computer", control.KindPaused, "vaultsync resume starts syncing again"
		case ok && cn.Connected:
			anyConnected = true
			state, kind = "connected", control.KindOK
			if strings.HasPrefix(cn.Type, "relay") {
				state = "connected through a relay (slower; a direct connection is not possible right now)"
			}
		}
		r.Hubs = append(r.Hubs, hubStatus{ID: d.DeviceID, Name: name, State: state, Kind: kind, Remedy: remedy})
		line := state
		if remedy != "" {
			line += " — " + remedy
		}
		fmt.Fprintf(w, "  %-22s %s\n", name, line)
	}
	if len(r.Hubs) == 0 {
		fmt.Fprintln(w, "  none yet — run vaultsync pair")
	}
	r.Paused = len(r.Hubs) > 0 && pausedHubs == len(r.Hubs)
	if len(r.Hubs) > 0 && !anyConnected && !r.Paused && a.goos == "darwin" && localNetworkRefused(sys) {
		fmt.Fprintln(w, "  "+localNetworkHint(background))
	}

	folders, err := c.Folders(ctx)
	if err != nil {
		return r, err
	}
	fmt.Fprintln(w)
	fmt.Fprintln(w, "Vaults")
	if len(folders) == 0 {
		fmt.Fprintln(w, "  none yet — run vaultsync pair")
	}
	sort.Slice(folders, func(i, j int) bool { return strings.ToLower(folders[i].Label) < strings.ToLower(folders[j].Label) })
	for _, f := range folders {
		state, kind := "unknown", control.KindUnknown
		var sum folderSummary
		if err := c.Get(ctx, "/rest/db/status?folder="+url.QueryEscape(f.ID), &sum); err == nil {
			remote := map[string]remoteCompletion{}
			for _, d := range f.Devices {
				if d.DeviceID == sys.MyID {
					continue
				}
				var rc remoteCompletion
				if err := c.Get(ctx, "/rest/db/completion?folder="+url.QueryEscape(f.ID)+"&device="+url.QueryEscape(d.DeviceID), &rc); err == nil {
					remote[d.DeviceID] = rc
				}
			}
			state, kind = describeFolder(f, sum, conns, remote, sys.MyID, background)
		}
		// Paused here: the connections are, so a state that only says what
		// the connection would say reads "paused on this computer" — while
		// everything else stays as it is: an error with its remedy, the
		// folder's own pause, files that could not sync, work the engine is
		// still doing on what it had already taken in.
		if r.Paused && connectionState(state) {
			state, kind = "paused on this computer", control.KindPaused
		}
		r.Vaults = append(r.Vaults, vaultStatus{ID: f.ID, Label: f.Label, Path: f.Path, State: state, Kind: kind})
		fmt.Fprintf(w, "  %-14s %-28s %s\n", f.Label, tildePath(a.home, f.Path), state)
	}
	if waiting, err := pendingFromHubs(ctx, c, sys.MyID); err == nil && len(waiting) > 0 {
		fmt.Fprintln(w)
		fmt.Fprintln(w, "Waiting to be set up")
		for _, p := range waiting {
			r.Waiting = append(r.Waiting, waitingStatus{Label: p.label, Hub: p.hub})
			fmt.Fprintf(w, "  %-14s shared by %s — run vaultsync pair to finish setup\n", p.label, p.hub)
		}
	}
	configured := map[string]bool{}
	for _, f := range folders {
		configured[f.ID] = true
	}
	r.Attempts = append(r.Attempts, a.printAttempts(w, configured)...)
	r.Text = text.String()
	return r, nil
}

// connectionState: a folder state that says nothing but what the
// connection to the Hub is doing — the ones a pause of that connection
// replaces. Anything else (an error, the folder's own pause, files that
// could not sync, scanning, syncing or items still to sync, no answer)
// stays visible while paused.
func connectionState(state string) bool {
	return state == "up to date" || state == "paused on your Hub" || strings.HasPrefix(state, "waiting for your Hub") || strings.HasPrefix(state, "uploading to your Hub")
}

// earlierEngineLine is what status says while the run waits for an engine
// an earlier run left behind (#419, decision 086).
const earlierEngineLine = "Sync engine: starting — an engine an earlier vaultsync run left behind still holds the engine's folder and may still sync; VaultSync starts its own once that one has ended"

// earlierEngineRemedy is what a person can do about that wait: that engine
// may run on for long, and ends at a quit like any Syncthing; the run looks
// again every second. %s is engineHomeArg, for the person's own terminal
// only, never a log.
const earlierEngineRemedy = "  To end the wait now, quit that engine: the syncthing process that runs with %s. VaultSync starts its own a moment later."

// engineHomeArg is the --home argument an engine of VaultSync's runs with
// (runOnce), quoted: the folder absolute, as the process has it, and on a
// Mac with a space in it, so that the text between the quotes is what a
// search of the running processes finds (for a folder with no quote or
// backslash in its name, which the quoting escapes).
func engineHomeArg(lay layout) string {
	return strconv.Quote("--home=" + lay.Home)
}

// startingLine is what status says while the run has not started its
// engine yet: its agent says so, or no agent answers yet while a run holds
// the engine lock (#419, decision 086).
const startingLine = "Sync engine: starting — VaultSync is bringing it up"

// emptyReport is a report with every list present (never null in JSON).
func emptyReport() statusReport {
	return statusReport{Hubs: []hubStatus{}, Vaults: []vaultStatus{}, Waiting: []waitingStatus{}, Attempts: []attemptStatus{}}
}

// describeFolder says where a vault stands. "Up to date" needs both sides:
// nothing left to pull here, and every connected Hub reporting the folder
// active and complete — a Hub that is still receiving this computer's files
// is "uploading".
// background says whether the engine runs as the background service (the
// remedies differ from a `vaultsync run` in a terminal).
func describeFolder(f syncthing.FolderConfig, s folderSummary, conns connectionsView, remote map[string]remoteCompletion, myID string, background bool) (state, kind string) {
	if f.Paused {
		return "paused", control.KindPaused
	}
	if s.State == "error" || s.Error != "" {
		msg := s.Error
		if strings.Contains(msg, "operation not permitted") || strings.Contains(msg, "permission denied") {
			// The engine looks at a folder it could not open again only at its
			// next full scan, an hour later by default: a restart applies the
			// new permission now. Files & Folders covers Documents, Desktop,
			// Downloads and other volumes; Full Disk Access would be more than
			// a vault needs.
			if background {
				msg += " — allow access to this folder (on a Mac: allow " + macPrivacyName + " in System Settings → Privacy & Security → Files & Folders), then run vaultsync stop and vaultsync start"
			} else {
				msg += " — allow access to this folder (on a Mac: allow the app you run vaultsync in, Terminal for example, in System Settings → Privacy & Security → Files & Folders), then restart vaultsync run"
			}
		}
		return "error: " + msg, control.KindProblem
	}
	switch s.State {
	case "scanning", "scan-waiting":
		return "scanning the folder", control.KindBusy
	case "syncing", "sync-preparing", "sync-waiting":
		if s.GlobalBytes > 0 {
			return fmt.Sprintf("syncing — %d %%", s.InSyncBytes*100/s.GlobalBytes), control.KindBusy
		}
		return "syncing", control.KindBusy
	}
	if s.Errors > 0 {
		return fmt.Sprintf("%d files could not sync — see the engine's log", s.Errors), control.KindProblem
	}
	connected := 0
	lowest := 100.0
	outstanding := 0
	for _, d := range f.Devices {
		if d.DeviceID == myID {
			continue
		}
		if cn, ok := conns.Connections[d.DeviceID]; !ok || !cn.Connected {
			continue
		}
		connected++
		rc, ok := remote[d.DeviceID]
		switch {
		case !ok || rc.RemoteState == "unknown" || rc.RemoteState == "notSharing":
			return "waiting for your Hub to take it", control.KindWaiting
		case rc.RemoteState == "paused":
			return "paused on your Hub", control.KindPaused
		case rc.RemoteState != "valid":
			return "waiting for your Hub to take it", control.KindWaiting
		}
		if rc.Completion < lowest {
			lowest = rc.Completion
		}
		// The percentage counts bytes: an empty note or a deletion still
		// outstanding leaves it at 100.
		outstanding += rc.NeedItems + rc.NeedDeletes
	}
	// What is still to pull is said before the connection's state: it is
	// this computer's work, and it stays in sight while the connection is
	// paused.
	if s.NeedTotal > 0 {
		return fmt.Sprintf("%d items left to sync", s.NeedTotal), control.KindBusy
	}
	if connected == 0 {
		return "waiting for your Hub", control.KindWaiting
	}
	if lowest < 100 {
		return fmt.Sprintf("uploading to your Hub — %d %%", int(lowest)), control.KindBusy
	}
	if outstanding == 1 {
		return "uploading to your Hub — 1 item left", control.KindBusy
	}
	if outstanding > 1 {
		return fmt.Sprintf("uploading to your Hub — %d items left", outstanding), control.KindBusy
	}
	return "up to date", control.KindOK
}

// localNetworkSetting is where macOS lists the programs that may use the
// local network.
const localNetworkSetting = "System Settings → Privacy & Security → Local Network"

// macPrivacyName is how macOS names the agent in its privacy settings: by
// its file name, “vaultsync”, or — the service run from VaultSync for Mac,
// which its LaunchAgent names as its app — by the app's (decision 053).
const macPrivacyName = "“VaultSync for Mac” (or “vaultsync”)"

// localNetworkHint is status's remedy when macOS refuses the engine's
// connections on the local network.
func localNetworkHint(background bool) string {
	restart := "then run vaultsync stop and vaultsync start."
	if !background {
		restart = "then restart vaultsync run."
	}
	return "macOS refused the connection on your local network. Allow " + macPrivacyName + " in " + localNetworkSetting + ", " + restart
}

// localNetworkRefused: the engine's last dials to local addresses failed
// with "no route to host" — how macOS Local Network privacy shows to a
// background process that was not allowed.
func localNetworkRefused(sys systemStatusView) bool {
	for addr, st := range sys.LastDialStatus {
		if st.Error == nil || !strings.Contains(*st.Error, "no route to host") {
			continue
		}
		u, err := url.Parse(addr)
		if err != nil {
			continue
		}
		host, _, err := net.SplitHostPort(u.Host)
		if err != nil {
			continue
		}
		if ip := net.ParseIP(host); ip != nil && (ip.IsPrivate() || ip.IsLinkLocalUnicast()) {
			return true
		}
	}
	return false
}

// offlineReport is the status while the engine does not answer: the vaults
// from the engine's config file, and the pairings that did not finish —
// the same for the terminal and the control socket.
func (a *app) offlineReport() statusReport {
	return a.configuredReport("Vaults (not syncing while the engine is stopped)", "not syncing — the engine is stopped")
}

// notKnownReport is the vaults of the engine's config, with whether they
// sync not known: no engine was asked (#413, #419).
func (a *app) notKnownReport() statusReport {
	return a.configuredReport("Vaults (whether they sync right now is not known)", "not known whether it syncs")
}

// configuredReport is that report under heading, each vault in state: for
// an engine that is stopped, and one that may run or not (#413).
func (a *app) configuredReport(heading, state string) statusReport {
	r := emptyReport()
	var text strings.Builder
	w := &text
	configured := map[string]bool{}
	if f, err := os.Open(a.engine().configPath()); err == nil {
		defer f.Close()
		var cfg struct {
			Folders []struct {
				ID    string `xml:"id,attr"`
				Label string `xml:"label,attr"`
				Path  string `xml:"path,attr"`
			} `xml:"folder"`
		}
		if xml.NewDecoder(io.LimitReader(f, 16<<20)).Decode(&cfg) == nil {
			fmt.Fprintln(w)
			fmt.Fprintln(w, heading)
			if len(cfg.Folders) == 0 {
				fmt.Fprintln(w, "  none yet")
			}
			for _, fo := range cfg.Folders {
				configured[fo.ID] = true
				r.Vaults = append(r.Vaults, vaultStatus{ID: fo.ID, Label: fo.Label, Path: fo.Path, State: state, Kind: control.KindOffline})
				fmt.Fprintf(w, "  %-14s %s\n", fo.Label, tildePath(a.home, fo.Path))
			}
		}
	}
	r.Attempts = append(r.Attempts, a.printAttempts(w, configured)...)
	r.Text = text.String()
	return r
}

// printAttempts shows pairings that did not finish, unless the vault was set
// up after all (configured, or a later attempt was accepted), and returns
// them.
func (a *app) printAttempts(w io.Writer, configured map[string]bool) []attemptStatus {
	all, err := loadAttempts(a.lay)
	if err != nil {
		fmt.Fprintln(w)
		fmt.Fprintln(w, err)
		return nil
	}
	done := map[string]bool{}
	for _, at := range all {
		if at.State == "accepted" && at.VaultID != "" {
			done[at.VaultID] = true
		}
	}
	var open []pairAttempt
	for _, at := range all {
		if at.State != "unknown" && at.State != "shared" && at.State != "sending" {
			continue
		}
		if at.VaultID != "" && (done[at.VaultID] || configured[at.VaultID]) {
			continue
		}
		open = append(open, at)
	}
	if len(open) == 0 {
		return nil
	}
	fmt.Fprintln(w)
	fmt.Fprintln(w, "Unfinished pairings")
	var out []attemptStatus
	for _, at := range open {
		what := "your Hub is sharing it; run vaultsync pair to finish setup"
		if at.State != "shared" {
			what = "VaultSync couldn’t confirm whether your Hub shared it; check on the Hub with vaultsync-hub status before pairing again"
		}
		when := at.At.Local().Format("Jan 2 15:04")
		out = append(out, attemptStatus{Vault: at.Vault, What: what, At: when})
		fmt.Fprintf(w, "  %-14s %s (%s)\n", at.Vault, what, when)
	}
	return out
}

// engineLockHeld: a vaultsync run holds the engine lock, so its engine
// runs or is starting (#276).
func engineLockHeld(lay layout) bool {
	held, err := lock.Probe(lay.Lock)
	return err == nil && held
}
