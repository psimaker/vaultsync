package bridge

import (
	"encoding/json"
	"maps"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/syncthing/syncthing/lib/config"
)

// Accepting a share into a directory that already holds files asks first
// (decision 007), and the question says that the two sides are combined. The
// engine scans such a directory as a new folder: every file gets a version
// from this device, and a device's counter in a version is the time of the
// change (Vector.Update), so that version is newer than anything this device
// sent before. Where the directory holds an older text of a note that only
// this device ever changed — an earlier copy of the vault — the older text
// counts as this device's latest change and replaces the newer one on every
// device, without a conflict copy (#331).
//
// The notes of the scenario, each one case the issue names:
const (
	// Written on this device and changed only here; the copy holds the first
	// text, this device wrote a second one after the copy.
	issue331OnlyHereOlder = "only-here-older.md"
	// Written on this device; changed in the copy and, after the copy, on
	// this device too.
	issue331OnlyHereBoth = "only-here-both.md"
	// Written on this device; changed in the copy, not here since.
	issue331OnlyHereNewer = "only-here-newer.md"
	// Written on this device and deleted here after the copy.
	issue331OnlyHereDeleted = "only-here-deleted.md"
	// Written on the other device; changed in the copy and there after it.
	issue331OtherBoth = "other-both.md"
	// Written only in the copy, after it was made.
	issue331CopyOnly = "copy-only.md"
	// From the rig: written on the other device, changed there after the copy.
	issue331OtherOlder = "edited.md"
	// From the rig: never changed.
	issue331Kept = "kept.md"
)

const (
	issue331First      = "# Note\n\nfirst text\n"
	issue331HereLater  = "# Note\n\nwritten on this device after the copy was made\n"
	issue331InCopy     = "# Note\n\nwritten in the copy after it was made\n"
	issue331OtherLater = "# Note\n\nwritten on the other device after the copy was made\n"
)

// issue331Scenario is a vault a real peer shares, removed on this device and
// accepted again into an earlier copy of itself, with the merge confirmed.
type issue331Scenario struct {
	rig  *issue315Rig
	copy string
}

// newIssue331Scenario builds everything up to the accept: the notes, the
// copy made by hand under a second selected folder, what changed on both
// sides after it, and the vault removed and offered again.
func newIssue331Scenario(t *testing.T) *issue331Scenario {
	t.Helper()
	rig := newIssue315Rig(t)
	s := &issue331Scenario{rig: rig, copy: filepath.Join(rig.configDir, "selected-2", "Vault")}

	// Written on this device before the copy.
	for _, name := range []string{issue331OnlyHereOlder, issue331OnlyHereBoth, issue331OnlyHereNewer, issue331OnlyHereDeleted} {
		issue331Write(t, rig.own, name, issue331First)
	}
	RescanFolder(issue315FolderID)
	// Written on the other device before the copy.
	rig.writePeer(t, issue331OtherBoth, issue331First)
	rig.peer.scanAndSettle(t, issue315FolderID)
	s.waitBothHold(t, rig.own, map[string]string{
		issue331OnlyHereOlder:   issue331First,
		issue331OnlyHereBoth:    issue331First,
		issue331OnlyHereNewer:   issue331First,
		issue331OnlyHereDeleted: issue331First,
		issue331OtherBoth:       issue331First,
	})

	// The copy, made by hand while the vault syncs.
	issue315CopyTree(t, rig.own, s.copy)

	// Changed in the copy after it was made. The second's pause keeps every
	// later text's modification time apart from the one before it.
	time.Sleep(1100 * time.Millisecond)
	for _, name := range []string{issue331OnlyHereBoth, issue331OnlyHereNewer, issue331OtherBoth, issue331CopyOnly} {
		issue331Write(t, s.copy, name, issue331InCopy)
	}
	time.Sleep(1100 * time.Millisecond)

	// Sync goes on in the folder's own directory.
	issue331Write(t, rig.own, issue331OnlyHereOlder, issue331HereLater)
	issue331Write(t, rig.own, issue331OnlyHereBoth, issue331HereLater)
	if err := os.Remove(filepath.Join(rig.own, issue331OnlyHereDeleted)); err != nil {
		t.Fatal(err)
	}
	RescanFolder(issue315FolderID)
	rig.writePeer(t, issue331OtherBoth, issue331OtherLater)
	rig.writePeer(t, issue331OtherOlder, issue315NoteV2)
	rig.peer.scanAndSettle(t, issue315FolderID)
	s.waitBothHold(t, rig.own, map[string]string{
		issue331OnlyHereOlder: issue331HereLater,
		issue331OnlyHereBoth:  issue331HereLater,
		issue331OnlyHereNewer: issue331First,
		issue331OtherBoth:     issue331OtherLater,
		issue331OtherOlder:    issue315NoteV2,
	})
	waitFor(t, "the deletion to reach the peer", 60*time.Second, func() bool {
		_, ok := rig.peerFile(t, issue331OnlyHereDeleted)
		return !ok
	})

	// The vault is removed on this device and its share offered again.
	if errMsg := RemoveFolder(issue315FolderID); errMsg != "" {
		t.Fatalf("RemoveFolder() = %q", errMsg)
	}
	s.reoffer(t)
	return s
}

// acceptIntoTheCopy accepts the share into the copy with the merge
// confirmed — the consent decision 007 asks for — and waits until both
// devices hold the same notes and neither needs anything.
func (s *issue331Scenario) acceptIntoTheCopy(t *testing.T) {
	t.Helper()
	if errMsg := acceptAsDirectChild(issue315FolderID, "Vault", s.copy, true); errMsg != "" {
		t.Fatalf("accept into the copy with the merge confirmed = %q", errMsg)
	}
	s.waitSettled(t, s.copy)
}

// reoffer makes the peer offer the folder again: a new connection carries
// its folder list, which the bridge records as a pending share.
func (s *issue331Scenario) reoffer(t *testing.T) {
	t.Helper()
	bridgeID := DeviceID()
	s.rig.peer.mustDo(t, http.MethodPost, "/rest/system/pause?device="+bridgeID, nil, nil)
	time.Sleep(2 * time.Second)
	s.rig.peer.mustDo(t, http.MethodPost, "/rest/system/resume?device="+bridgeID, nil, nil)
	waitFor(t, "the share offered again after the removal", 90*time.Second, func() bool {
		var pending []PendingFolderInfo
		if err := json.Unmarshal([]byte(GetPendingFoldersJSON()), &pending); err != nil {
			return false
		}
		return slices.ContainsFunc(pending, func(p PendingFolderInfo) bool { return p.ID == issue315FolderID })
	})
}

// waitBothHold waits until this device's directory and the peer's hold each
// named note with its text.
func (s *issue331Scenario) waitBothHold(t *testing.T, dir string, notes map[string]string) {
	t.Helper()
	waitFor(t, "both devices to hold the notes", 120*time.Second, func() bool {
		here, there := issue331Notes(t, dir), issue331Notes(t, s.rig.peerVault)
		for name, want := range notes {
			if here[name] != want || there[name] != want {
				return false
			}
		}
		return true
	})
}

// waitSettled waits until this device's directory and the peer's hold the
// same notes, both folders are idle with nothing needed, the peer sees this
// device complete, and that has held for three seconds.
func (s *issue331Scenario) waitSettled(t *testing.T, dir string) {
	t.Helper()
	bridgeID := DeviceID()
	// why says what the last look found unsettled.
	why := ""
	settled := func() bool {
		var st FolderStatus
		if err := json.Unmarshal([]byte(GetFolderStatusJSON(issue315FolderID)), &st); err != nil {
			why = "this device's folder status: " + err.Error()
			return false
		}
		if st.State != "idle" || st.NeedFiles != 0 {
			why = "this device's folder is " + st.State + ", needing " + strconv.Itoa(st.NeedFiles) + " " + st.ErrorMessage
			return false
		}
		if peer := s.rig.peer.dbStatus(t, issue315FolderID); peer.State != "idle" || peer.NeedFiles != 0 {
			why = "the peer's folder is " + peer.State + ", needing " + strconv.Itoa(peer.NeedFiles)
			return false
		}
		var completion struct {
			Completion float64 `json:"completion"`
			NeedItems  int     `json:"needItems"`
		}
		if err := s.rig.peer.do(http.MethodGet, "/rest/db/completion?folder="+issue315FolderID+"&device="+bridgeID, nil, &completion); err != nil {
			why = "the peer's view of this device: " + err.Error()
			return false
		}
		if completion.Completion != 100 || completion.NeedItems != 0 {
			why = "the peer sees this device " + strconv.FormatFloat(completion.Completion, 'f', 1, 64) + "% complete, needing " + strconv.Itoa(completion.NeedItems)
			return false
		}
		if here, there := issue331Notes(t, dir), issue331Notes(t, s.rig.peerVault); !maps.Equal(here, there) {
			why = "the devices hold different notes"
			return false
		}
		return true
	}
	since := time.Time{}
	ok := waitForCondition(150*time.Second, func() bool {
		if !settled() {
			since = time.Time{}
			return false
		}
		if since.IsZero() {
			since = time.Now()
		}
		return time.Since(since) >= 3*time.Second
	})
	if !ok {
		t.Logf("this device holds %q", issue331Notes(t, dir))
		t.Logf("the peer holds %q", issue331Notes(t, s.rig.peerVault))
		var remote struct {
			Files []struct {
				Name string `json:"name"`
			} `json:"files"`
		}
		if err := s.rig.peer.do(http.MethodGet, "/rest/db/remoteneed?folder="+issue315FolderID+"&device="+bridgeID, nil, &remote); err == nil {
			for _, f := range remote.Files {
				var entry map[string]any
				if err := s.rig.peer.do(http.MethodGet, "/rest/db/file?folder="+issue315FolderID+"&file="+f.Name, nil, &entry); err == nil {
					data, _ := json.Marshal(entry)
					t.Logf("the peer counts %s as still needed here; its entry: %s", f.Name, data)
				}
				if internals := getInternals(); internals != nil {
					if fi, ok, err := internals.GlobalFileInfo(issue315FolderID, f.Name); err == nil && ok {
						t.Logf("this device's global entry for %s: deleted %v, version %v, by %v", f.Name, fi.IsDeleted(), fi.Version, fi.ModifiedBy)
					}
				}
			}
		}
		t.Fatalf("both devices did not settle on the same notes: %s", why)
	}
}

// issue331Write writes a note's text into dir.
func issue331Write(t *testing.T, dir, name, text string) {
	t.Helper()
	if err := os.WriteFile(filepath.Join(dir, name), []byte(text), 0o600); err != nil {
		t.Fatal(err)
	}
}

// issue331Notes returns the text of every note in dir, by name: the regular
// files at its top, hidden entries left out.
func issue331Notes(t *testing.T, dir string) map[string]string {
	t.Helper()
	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Fatalf("read %s: %v", dir, err)
	}
	notes := map[string]string{}
	for _, entry := range entries {
		if strings.HasPrefix(entry.Name(), ".") || !entry.Type().IsRegular() {
			continue
		}
		data, err := os.ReadFile(filepath.Join(dir, entry.Name()))
		if err != nil {
			// A file the engine is replacing in this moment.
			continue
		}
		notes[entry.Name()] = string(data)
	}
	return notes
}

// issue331Conflicts returns the texts of a note's conflict copies.
func issue331Conflicts(notes map[string]string, name string) []string {
	stem := strings.TrimSuffix(name, filepath.Ext(name)) + ".sync-conflict-"
	var texts []string
	for other, text := range notes {
		if strings.HasPrefix(other, stem) {
			texts = append(texts, text)
		}
	}
	slices.Sort(texts)
	return texts
}

// issue331Keeps reports, on the peer, whether a note holds want and whether
// every other text in keepAlso is there too, as the note or as one of its
// conflict copies.
func issue331Keeps(t *testing.T, notes map[string]string, name, want string, keepAlso ...string) {
	t.Helper()
	got, ok := notes[name]
	conflicts := issue331Conflicts(notes, name)
	if !ok || got != want {
		t.Errorf("%s holds %q (exists: %v), want %q; its conflict copies: %q", name, got, ok, want, conflicts)
	}
	for _, text := range keepAlso {
		if got != text && !slices.Contains(conflicts, text) {
			t.Errorf("%s lost %q: the note holds %q, its conflict copies %q", name, text, got, conflicts)
		}
	}
}

// issue331AssessCombined checks, case by case, what a device holds once a
// share was combined with the earlier copy and every device has settled.
func issue331AssessCombined(t *testing.T, notes map[string]string) {
	t.Helper()
	for _, name := range slices.Sorted(maps.Keys(notes)) {
		t.Logf("the peer holds %s: %q", name, notes[name])
	}

	// The reported case: the copy is older than what this device wrote later.
	t.Run("a note only this device changed keeps the text this device wrote after the copy", func(t *testing.T) {
		issue331Keeps(t, notes, issue331OnlyHereOlder, issue331HereLater)
	})
	t.Run("a note only this device changed, changed in the copy too, keeps both texts", func(t *testing.T) {
		issue331Keeps(t, notes, issue331OnlyHereBoth, issue331HereLater, issue331InCopy)
	})

	// Combined as the question says.
	t.Run("a note the other device changed keeps the text it wrote after the copy", func(t *testing.T) {
		issue331Keeps(t, notes, issue331OtherOlder, issue315NoteV2)
	})
	t.Run("a note the other device changed, changed in the copy too, keeps both texts", func(t *testing.T) {
		issue331Keeps(t, notes, issue331OtherBoth, issue331OtherLater, issue331InCopy)
	})
	t.Run("a note only in the copy arrives on the other device", func(t *testing.T) {
		issue331Keeps(t, notes, issue331CopyOnly, issue331InCopy)
	})
	t.Run("a note only this device wrote, changed in the copy alone, arrives with the copy's text", func(t *testing.T) {
		issue331Keeps(t, notes, issue331OnlyHereNewer, issue331InCopy)
	})
	t.Run("a note never changed stays as it is", func(t *testing.T) {
		issue331Keeps(t, notes, issue331Kept, "# Kept\n\nnever touched again\n")
	})

	// Not a loss: a note this device deleted after the copy is in the copy,
	// and combining can bring it back.
	if text, ok := notes[issue331OnlyHereDeleted]; ok {
		t.Logf("%s, deleted on this device after the copy, is back with %q", issue331OnlyHereDeleted, text)
	}
	if copies := issue331Conflicts(notes, issue331OnlyHereDeleted); len(copies) > 0 {
		t.Logf("%s, deleted on this device after the copy, is back as conflict copies %q", issue331OnlyHereDeleted, copies)
	}
}

// The reported scenario and the cases beside it, against a real peer. The
// subtests read what the peer holds once both devices have settled; the
// directory on this device holds the same.
func TestIssue331_CombiningAShareWithAnEarlierCopy(t *testing.T) {
	if testing.Short() {
		t.Skip("real peer process; skipped in -short")
	}
	s := newIssue331Scenario(t)
	s.acceptIntoTheCopy(t)
	issue331AssessCombined(t, issue331Notes(t, s.rig.peerVault))

	// The conflict copy of the peer's older text was caused by a change of
	// this device's: it is named after the folder's index, and the conflict
	// list reports it as this device's.
	t.Run("a conflict copy caused by this device's change is reported as this device's", func(t *testing.T) {
		index := issue331IndexName(t, issue315FolderID).String()
		var conflicts []ConflictFile
		if err := json.Unmarshal([]byte(GetConflictFilesJSON(issue315FolderID)), &conflicts); err != nil {
			t.Fatal(err)
		}
		found := false
		for _, c := range conflicts {
			t.Logf("conflict copy %s: named %s, this device's: %v", c.ConflictPath, c.DeviceShortID, c.ThisDevice)
			switch c.OriginalPath {
			case issue331OnlyHereNewer:
				found = true
				if c.DeviceShortID != index || !c.ThisDevice {
					t.Errorf("the conflict copy of %s is named %s (this device's: %v); want the folder's index %s, reported as this device's", issue331OnlyHereNewer, c.DeviceShortID, c.ThisDevice, index)
				}
			case issue331OtherBoth:
				if c.ThisDevice {
					t.Errorf("the conflict copy of %s, caused by the other device's change, is reported as this device's", issue331OtherBoth)
				}
			}
		}
		if !found {
			t.Errorf("no conflict copy of %s, whose older text on the peer the copy's newer one replaced", issue331OnlyHereNewer)
		}
	})
}

// The same copy with fresh modification times, as a copy unzipped from an
// archive or copied without its times has them. The engine keeps the newer
// modification time under a note's name, so where the copy and the other
// device hold different texts the copy's text keeps the name, also where it
// is the older text, and the other device's text becomes the conflict copy.
// Both texts are kept; nothing is lost.
func TestIssue331_ACopyWithFreshModificationTimesKeepsBothTexts(t *testing.T) {
	if testing.Short() {
		t.Skip("real peer process; skipped in -short")
	}
	s := newIssue331Scenario(t)
	// Every note of the copy gets a time later than any change the scenario
	// made; the second's pause keeps it apart from the last of them.
	time.Sleep(1100 * time.Millisecond)
	fresh := time.Now()
	for name := range issue331Notes(t, s.copy) {
		if err := os.Chtimes(filepath.Join(s.copy, name), fresh, fresh); err != nil {
			t.Fatal(err)
		}
	}
	s.acceptIntoTheCopy(t)
	notes := issue331Notes(t, s.rig.peerVault)
	for _, name := range slices.Sorted(maps.Keys(notes)) {
		t.Logf("the peer holds %s: %q", name, notes[name])
	}

	// The copy's text keeps the name and the other device's becomes the
	// conflict copy, whichever of the two was written later.
	for _, c := range []struct{ name, copyText, otherText string }{
		{issue331OnlyHereOlder, issue331First, issue331HereLater},
		{issue331OnlyHereBoth, issue331InCopy, issue331HereLater},
		{issue331OnlyHereNewer, issue331InCopy, issue331First},
		{issue331OtherBoth, issue331InCopy, issue331OtherLater},
		{issue331OtherOlder, issue315NoteV1, issue315NoteV2},
	} {
		t.Run(c.name+" keeps both texts, the copy's under its name", func(t *testing.T) {
			issue331Keeps(t, notes, c.name, c.copyText, c.otherText)
		})
	}
	t.Run("a note only in the copy arrives on the other device", func(t *testing.T) {
		issue331Keeps(t, notes, issue331CopyOnly, issue331InCopy)
	})
	t.Run("a note never changed stays as it is, with no conflict copy", func(t *testing.T) {
		issue331Keeps(t, notes, issue331Kept, "# Kept\n\nnever touched again\n")
		if copies := issue331Conflicts(notes, issue331Kept); len(copies) > 0 {
			t.Errorf("%s, the same text on both sides, got conflict copies %q", issue331Kept, copies)
		}
	})
	// A note this device deleted after the copy, newer in the copy than the
	// deletion: it comes back.
	if text, ok := notes[issue331OnlyHereDeleted]; ok {
		t.Logf("%s, deleted on this device after the copy, is back with %q", issue331OnlyHereDeleted, text)
	}
	if copies := issue331Conflicts(notes, issue331OnlyHereDeleted); len(copies) > 0 {
		t.Logf("%s, deleted on this device after the copy, is back as conflict copies %q", issue331OnlyHereDeleted, copies)
	}
}

// What the engine does with the same copy where no version carries the name
// the combining device counts its changes under: a second engine, with an
// identity of its own, combines it. Nothing is lost, and both texts of a note
// are kept where both sides changed it. Decision 087 rests on this; the test
// fails if a Syncthing version orders it otherwise.
func TestIssue331_ADeviceThatNeverWroteTheVaultCombinesWithoutLoss(t *testing.T) {
	if testing.Short() {
		t.Skip("real peer process; skipped in -short")
	}
	s := newIssue331Scenario(t)
	if errMsg := StopSyncthing(); errMsg != "" {
		t.Fatalf("StopSyncthing() = %q", errMsg)
	}
	fresh := testConfigDir(t)
	if errMsg := StartSyncthing(fresh); errMsg != "" {
		t.Fatalf("StartSyncthing() for a second identity = %q", errMsg)
	}
	captureBridgeLog(t, filepath.Join(fresh, "bridge-engine.log"))
	issue331Join(t, s.rig.peer, issue315FolderID)
	issue331WaitOffered(t, issue315FolderID)
	s.acceptIntoTheCopy(t)
	issue331AssessCombined(t, issue331Notes(t, s.rig.peerVault))
}

// issue331Join pins this engine to loopback and connects it to peer: each
// knows the other's address, and the peer shares folderID with it.
func issue331Join(t *testing.T, peer *peerInstance, folderID string) {
	t.Helper()
	listen := "tcp://127.0.0.1:" + strconv.Itoa(freePort(t))
	mu.Lock()
	err := commitConfigLocked(func(cfg *config.Configuration) {
		cfg.Options.RawListenAddresses = []string{listen}
		cfg.Options.GlobalAnnEnabled = false
		cfg.Options.LocalAnnEnabled = false
		cfg.Options.RelaysEnabled = false
		cfg.Options.NATEnabled = false
	})
	mu.Unlock()
	if err != nil {
		t.Fatalf("pin this engine to loopback: %v", err)
	}
	if errMsg := AddDevice(peer.id, "Peer"); errMsg != "" {
		t.Fatalf("AddDevice(peer) = %q", errMsg)
	}
	mu.Lock()
	err = commitConfigLocked(func(cfg *config.Configuration) {
		for i := range cfg.Devices {
			if cfg.Devices[i].DeviceID.String() == peer.id {
				cfg.Devices[i].Addresses = []string{peer.listen}
			}
		}
	})
	mu.Unlock()
	if err != nil {
		t.Fatalf("set the peer's address: %v", err)
	}
	here := DeviceID()
	peer.mustDo(t, http.MethodPost, "/rest/config/devices", map[string]any{
		"deviceID": here, "name": "This device", "addresses": []string{listen},
	}, nil)
	issue331ShareWith(t, peer, folderID, here)
	waitFor(t, "this engine connected to the peer", 60*time.Second, func() bool {
		return bridgeConnected(peer.id)
	})
}

// issue331ShareWith adds device to the devices peer shares folderID with.
func issue331ShareWith(t *testing.T, peer *peerInstance, folderID, device string) {
	t.Helper()
	var folderCfg map[string]any
	peer.mustDo(t, http.MethodGet, "/rest/config/folders/"+folderID, nil, &folderCfg)
	devices, _ := folderCfg["devices"].([]any)
	devices = append(devices, map[string]any{"deviceID": device})
	folderCfg["devices"] = devices
	peer.mustDo(t, http.MethodPut, "/rest/config/folders/"+folderID, folderCfg, nil)
}

// issue331WaitOffered waits until folderID is a pending share here.
func issue331WaitOffered(t *testing.T, folderID string) {
	t.Helper()
	waitFor(t, "the share offered", 90*time.Second, func() bool {
		var pending []PendingFolderInfo
		if err := json.Unmarshal([]byte(GetPendingFoldersJSON()), &pending); err != nil {
			return false
		}
		return slices.ContainsFunc(pending, func(p PendingFolderInfo) bool { return p.ID == folderID })
	})
}
