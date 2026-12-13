package bridge

import (
	"encoding/json"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// The reported case against a real peer (#604): restoring the note brings it
// back on the peer with the copy's text and no copy; keeping the note deletes
// nothing. VAULTSYNC_BRIDGE_PEER_BIN runs it against another Syncthing.

const (
	issue604PeerBase = "# Note\n\nwritten before the two devices were apart\n"
	issue604PeerEdit = "# Note\n\nedited on this device while the two were apart\n"
)

// issue604CopyOf returns the name of note's conflict copy in dir, or "".
func issue604CopyOf(t *testing.T, dir, note string) string {
	t.Helper()
	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Fatalf("read %s: %v", filepath.Base(dir), err)
	}
	prefix := strings.TrimSuffix(note, ".md") + ".sync-conflict-"
	for _, entry := range entries {
		if strings.HasPrefix(entry.Name(), prefix) {
			return entry.Name()
		}
	}
	return ""
}

func TestIssue604_ARestoredNoteReachesThePeer(t *testing.T) {
	began := time.Now()
	defer func() { t.Logf("duration %s", time.Since(began).Round(time.Millisecond)) }()
	rig := newIssue315Rig(t)
	bridgeID := DeviceID()
	const restored, kept = "restore.md", "keep-note.md"

	for _, note := range []string{restored, kept} {
		rig.writePeer(t, note, issue604PeerBase)
	}
	rig.peer.scanAndSettle(t, issue315FolderID)
	waitFor(t, "the notes on this device", 120*time.Second, func() bool {
		for _, note := range []string{restored, kept} {
			if got, err := os.ReadFile(filepath.Join(rig.own, note)); err != nil || string(got) != issue604PeerBase {
				return false
			}
		}
		return true
	})

	// Apart: this device edits both notes; two seconds later the peer
	// deletes them, so its deletion is the later change and wins.
	rig.peer.mustDo(t, http.MethodPost, "/rest/system/pause?device="+bridgeID, nil, nil)
	waitFor(t, "the two apart", 60*time.Second, func() bool { return !bridgeConnected(rig.peer.id) })
	for _, note := range []string{restored, kept} {
		if err := os.WriteFile(filepath.Join(rig.own, note), []byte(issue604PeerEdit), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	if msg := RescanFolder(issue315FolderID); msg != "" {
		t.Fatalf("RescanFolder = %q", msg)
	}
	time.Sleep(500 * time.Millisecond)
	waitFor(t, "this device's scan", 60*time.Second, func() bool {
		return issue604FolderIdle()
	})
	time.Sleep(2 * time.Second)
	for _, note := range []string{restored, kept} {
		if err := os.Remove(filepath.Join(rig.peerVault, note)); err != nil {
			t.Fatal(err)
		}
	}
	rig.peer.scanAndSettle(t, issue315FolderID)

	// Together: this device moves its edits aside as conflict copies.
	rig.peer.mustDo(t, http.MethodPost, "/rest/system/resume?device="+bridgeID, nil, nil)
	waitFor(t, "the two together", 60*time.Second, func() bool { return bridgeConnected(rig.peer.id) })
	waitFor(t, "a conflict copy without its note for each note", 120*time.Second, func() bool {
		for _, note := range []string{restored, kept} {
			if _, err := os.Lstat(filepath.Join(rig.own, note)); !os.IsNotExist(err) {
				return false
			}
			if issue604CopyOf(t, rig.own, note) == "" {
				return false
			}
		}
		return true
	})
	restoredCopy := issue604CopyOf(t, rig.own, restored)
	keptCopy := issue604CopyOf(t, rig.own, kept)
	// This device made the copies; they reach the peer too, so the restore's
	// removal of one is seen there.
	waitFor(t, "the copies on the peer", 60*time.Second, func() bool {
		_, restoredThere := rig.peerFile(t, restoredCopy)
		_, keptThere := rig.peerFile(t, keptCopy)
		return restoredThere && keptThere
	})
	_, noteOnPeer := rig.peerFile(t, restored)
	t.Logf("before the restore the peer holds the note: %v; its entry: %s", noteOnPeer, issue604PeerEntry(t, rig, restored))
	if got := ReadFileContent(issue315FolderID, restored); got != "error:not found" {
		t.Errorf("ReadFileContent(the deleted note) = %q, want %q", got, "error:not found")
	}

	if got := ResolveConflict(issue315FolderID, keptCopy, false); got != originalMissingError {
		t.Errorf("keep the note = %q, want %q", got, originalMissingError)
	}
	if got := RestoreNoteFromConflictCopy(issue315FolderID, restoredCopy); got != "" {
		t.Fatalf("RestoreNoteFromConflictCopy = %q, want success", got)
	}
	if msg := RescanFolder(issue315FolderID); msg != "" {
		t.Fatalf("RescanFolder = %q", msg)
	}

	waitFor(t, "the restored note on the peer, and no copy of it there", 120*time.Second, func() bool {
		text, ok := rig.peerFile(t, restored)
		return ok && text == issue604PeerEdit && issue604CopyOf(t, rig.peerVault, restored) == ""
	})
	if got, err := os.ReadFile(filepath.Join(rig.own, restored)); err != nil || string(got) != issue604PeerEdit {
		t.Errorf("the restored note here = %q (%v), want the copy's text", got, err)
	}
	if c := issue604CopyOf(t, rig.own, restored); c != "" {
		t.Errorf("a copy of the restored note is here: %q", c)
	}
	t.Logf("after the restore the peer's entry: %s", issue604PeerEntry(t, rig, restored))
	issue144AssertFileBytes(t, filepath.Join(rig.own, keptCopy), []byte(issue604PeerEdit))
	waitFor(t, "the kept copy on the peer", 60*time.Second, func() bool {
		text, ok := rig.peerFile(t, keptCopy)
		return ok && text == issue604PeerEdit
	})
}

// issue604PeerEntry returns the peer's global entry for name: deleted or not,
// and its version.
func issue604PeerEntry(t *testing.T, rig *issue315Rig, name string) string {
	t.Helper()
	var entry struct {
		Global struct {
			Deleted bool `json:"deleted"`
			Version any  `json:"version"`
		} `json:"global"`
	}
	if err := rig.peer.do(http.MethodGet, "/rest/db/file?folder="+issue315FolderID+"&file="+url.QueryEscape(name), nil, &entry); err != nil {
		return err.Error()
	}
	data, _ := json.Marshal(entry.Global)
	return string(data)
}

func issue604FolderIdle() bool {
	var status FolderStatus
	return json.Unmarshal([]byte(GetFolderStatusJSON(issue315FolderID)), &status) == nil && status.State == "idle"
}
