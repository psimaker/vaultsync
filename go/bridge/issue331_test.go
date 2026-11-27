package bridge

import (
	"encoding/json"
	"maps"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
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
	settled := func() bool {
		var st FolderStatus
		if err := json.Unmarshal([]byte(GetFolderStatusJSON(issue315FolderID)), &st); err != nil {
			return false
		}
		if st.State != "idle" || st.NeedFiles != 0 {
			return false
		}
		if peer := s.rig.peer.dbStatus(t, issue315FolderID); peer.State != "idle" || peer.NeedFiles != 0 {
			return false
		}
		var completion struct {
			Completion float64 `json:"completion"`
			NeedItems  int     `json:"needItems"`
		}
		if err := s.rig.peer.do(http.MethodGet, "/rest/db/completion?folder="+issue315FolderID+"&device="+bridgeID, nil, &completion); err != nil {
			return false
		}
		if completion.Completion != 100 || completion.NeedItems != 0 {
			return false
		}
		here, there := issue331Notes(t, dir), issue331Notes(t, s.rig.peerVault)
		if len(here) != len(there) {
			return false
		}
		for name, text := range here {
			if there[name] != text {
				return false
			}
		}
		return true
	}
	since := time.Time{}
	waitFor(t, "both devices to settle on the same notes", 150*time.Second, func() bool {
		if !settled() {
			since = time.Time{}
			return false
		}
		if since.IsZero() {
			since = time.Now()
		}
		return time.Since(since) >= 3*time.Second
	})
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

// The reported scenario and the cases beside it, against a real peer. Each
// subtest reads what the peer holds once both devices have settled; the
// directory on this device holds the same.
func TestIssue331_CombiningAShareWithAnEarlierCopy(t *testing.T) {
	if testing.Short() {
		t.Skip("real peer process; skipped in -short")
	}
	s := newIssue331Scenario(t)
	s.acceptIntoTheCopy(t)
	peer := issue331Notes(t, s.rig.peerVault)
	for _, name := range slices.Sorted(maps.Keys(peer)) {
		t.Logf("the peer holds %s: %q", name, peer[name])
	}

	// The reported case: the copy is older than what this device wrote later.
	t.Run("a note only this device changed keeps the text this device wrote after the copy", func(t *testing.T) {
		issue331Keeps(t, peer, issue331OnlyHereOlder, issue331HereLater)
	})
	t.Run("a note only this device changed, changed in the copy too, keeps both texts", func(t *testing.T) {
		issue331Keeps(t, peer, issue331OnlyHereBoth, issue331HereLater, issue331InCopy)
	})

	// Combined as the question says.
	t.Run("a note the other device changed keeps the text it wrote after the copy", func(t *testing.T) {
		issue331Keeps(t, peer, issue331OtherOlder, issue315NoteV2)
	})
	t.Run("a note the other device changed, changed in the copy too, keeps both texts", func(t *testing.T) {
		issue331Keeps(t, peer, issue331OtherBoth, issue331OtherLater, issue331InCopy)
	})
	t.Run("a note only in the copy arrives on the other device", func(t *testing.T) {
		issue331Keeps(t, peer, issue331CopyOnly, issue331InCopy)
	})
	t.Run("a note only this device wrote, changed in the copy alone, arrives with the copy's text", func(t *testing.T) {
		issue331Keeps(t, peer, issue331OnlyHereNewer, issue331InCopy)
	})
	t.Run("a note never changed stays as it is", func(t *testing.T) {
		issue331Keeps(t, peer, issue331Kept, "# Kept\n\nnever touched again\n")
	})

	// Not a loss, and not decided by #331: a note this device deleted after
	// the copy is in the copy, and combining brings it back.
	if text, ok := peer[issue331OnlyHereDeleted]; ok {
		t.Logf("%s, deleted on this device after the copy, is back on the peer with %q", issue331OnlyHereDeleted, text)
	}
}
