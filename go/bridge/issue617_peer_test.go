package bridge

import (
	"net/http"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// issue617Read returns the file's text, or the error in angle brackets.
func issue617Read(path string) string {
	data, err := os.ReadFile(path)
	if err != nil {
		return "<" + err.Error() + ">"
	}
	return string(data)
}

// issue617Poll waits up to timeout for cond and reports whether it held.
func issue617Poll(timeout time.Duration, cond func() bool) bool {
	deadline := time.Now().Add(timeout)
	for !cond() {
		if time.Now().After(deadline) {
			return false
		}
		time.Sleep(250 * time.Millisecond)
	}
	return true
}

// The reported case against a real peer: the skip of a note whose name holds
// pattern characters removed its copy here, the filters did not ignore the
// copy, and the deletion reached the peer. Now the peer keeps both notes'
// copies, a later edit of a note with a similar name or in a subfolder still
// arrives, the skipped notes' edits do not, a copy comes back once its note's
// lines are taken out, and the skip of a root note named like a directive
// leaves the folder syncing (#617).
func TestIssue617_TheSkipRemovesNoCopyOnTheOtherDevice(t *testing.T) {
	began := time.Now()
	defer func() { t.Logf("duration %s", time.Since(began).Round(time.Millisecond)) }()
	rig := newIssue315Rig(t)
	bridgeID := DeviceID()

	const (
		base   = "# Plan\n\nwritten before the two devices were apart\n"
		mine   = "# Plan\n\nedited on this device while the two were apart\n"
		theirs = "# Plan\n\nedited on the peer while the two were apart\n"
		later  = "# Plan\n\nedited on the peer after the skip\n"
	)
	skipped := []string{"Plan.md", "Plan [1].md"}
	bystanders := []string{"Plan 1.md", "Projects/Plan.md", "Other.md"}
	all := append(append([]string{}, skipped...), bystanders...)
	writePeer := func(name, text string) {
		path := filepath.Join(rig.peerVault, filepath.FromSlash(name))
		if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(text), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	here := func(name string) string { return issue617Read(filepath.Join(rig.own, filepath.FromSlash(name))) }
	settle := func(what string) {
		time.Sleep(3 * time.Second)
		if !issue617Poll(60*time.Second, func() bool {
			return issue604FolderIdle() && rig.peer.dbStatus(t, issue315FolderID).State == "idle"
		}) {
			t.Fatalf("the two devices did not settle %s", what)
		}
	}

	for _, n := range all {
		writePeer(n, base)
	}
	rig.peer.scanAndSettle(t, issue315FolderID)
	waitFor(t, "every note on this device", 120*time.Second, func() bool {
		for _, n := range all {
			if here(n) != base {
				return false
			}
		}
		return true
	})

	// Apart: this device edits the two notes first, the peer two seconds
	// later, so the peer's edit wins and this device keeps its own as a copy.
	rig.peer.mustDo(t, http.MethodPost, "/rest/system/pause?device="+bridgeID, nil, nil)
	waitFor(t, "the two apart", 60*time.Second, func() bool { return !bridgeConnected(rig.peer.id) })
	for _, n := range skipped {
		if err := os.WriteFile(filepath.Join(rig.own, n), []byte(mine), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	if msg := RescanFolder(issue315FolderID); msg != "" {
		t.Fatalf("RescanFolder = %q", msg)
	}
	time.Sleep(500 * time.Millisecond)
	waitFor(t, "this device's scan", 60*time.Second, issue604FolderIdle)
	time.Sleep(2 * time.Second)
	for _, n := range skipped {
		writePeer(n, theirs)
	}
	rig.peer.scanAndSettle(t, issue315FolderID)
	rig.peer.mustDo(t, http.MethodPost, "/rest/system/resume?device="+bridgeID, nil, nil)
	waitFor(t, "the two together", 60*time.Second, func() bool { return bridgeConnected(rig.peer.id) })
	copies := map[string]string{}
	waitFor(t, "a conflict copy of each edited note, here and on the peer", 120*time.Second, func() bool {
		for _, n := range skipped {
			c := issue604CopyOf(t, rig.own, n)
			if c == "" {
				return false
			}
			if _, ok := rig.peerFile(t, c); !ok {
				return false
			}
			copies[n] = c
		}
		return true
	})

	for _, n := range skipped {
		if got := issue617Skip(t, issue315FolderID, n); got.Error != "" || got.Removed != 1 {
			t.Fatalf("skip %+q = %+v, want its copy removed here", n, got)
		}
	}
	if msg := RescanFolder(issue315FolderID); msg != "" {
		t.Fatalf("RescanFolder after the skips = %q", msg)
	}
	settle("after the skips")

	// A later edit on the peer: the bystanders' edits arrive, the skipped
	// notes' do not.
	for _, n := range all {
		writePeer(n, later)
	}
	rig.peer.scanAndSettle(t, issue315FolderID)
	waitFor(t, "the peer's later edits of the notes not skipped", 120*time.Second, func() bool {
		for _, n := range bystanders {
			if here(n) != later {
				return false
			}
		}
		return true
	})
	settle("after the peer's later edit")
	for _, n := range skipped {
		if here(n) == later {
			t.Errorf("the peer's later edit of the skipped %+q arrived here", n)
		}
		if _, ok := rig.peerFile(t, copies[n]); !ok {
			t.Errorf("the copy of %+q is gone from the peer: %s", n, issue604PeerEntry(t, rig, copies[n]))
		}
		issue144AssertPathMissing(t, filepath.Join(rig.own, copies[n]))
	}

	// The skip's lines taken out again, as the skip itself does when the note
	// goes (decision 106): the peer still has the copy, and it comes back.
	restored := skipped[0]
	noteLine, copiesLine, _ := skipFilterLines(restored)
	var kept []string
	for _, line := range issue604Filters(t, issue315FolderID) {
		if line != noteLine && line != copiesLine {
			kept = append(kept, line)
		}
	}
	issue604SetFilters(t, issue315FolderID, kept...)
	if msg := RescanFolder(issue315FolderID); msg != "" {
		t.Fatalf("RescanFolder after the lines were taken out = %q", msg)
	}
	if !issue617Poll(120*time.Second, func() bool {
		_, err := os.Lstat(filepath.Join(rig.own, copies[restored]))
		return err == nil
	}) {
		t.Errorf("the copy of %+q did not come back: the peer's entry %s", restored, issue604PeerEntry(t, rig, copies[restored]))
	}
	settle("after the lines were taken out")
	if _, ok := rig.peerFile(t, copies[restored]); !ok {
		t.Fatalf("the peer lost the copy of %+q once the lines were taken out: %s", restored, issue604PeerEntry(t, rig, copies[restored]))
	}

	// A root note named like a directive: the folder goes on syncing.
	const include = "#include notes.md"
	writePeer(include, base)
	rig.peer.scanAndSettle(t, issue315FolderID)
	waitFor(t, "the note named like a directive here", 120*time.Second, func() bool { return here(include) == base })
	if got := issue617Skip(t, issue315FolderID, include); got.Error != "" {
		t.Fatalf("skip %+q = %+v", include, got)
	}
	if msg := RescanFolder(issue315FolderID); msg != "" {
		t.Fatalf("RescanFolder after the skip of %+q = %q", include, msg)
	}
	const afterInclude = "# Other\n\nedited on the peer after the skip of the note named like a directive\n"
	writePeer("Other.md", afterInclude)
	rig.peer.scanAndSettle(t, issue315FolderID)
	waitFor(t, "the peer's edit after the skip of the note named like a directive", 120*time.Second, func() bool {
		return here("Other.md") == afterInclude
	})
}
