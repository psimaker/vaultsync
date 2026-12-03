package bridge

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"

	"github.com/syncthing/syncthing/lib/config"
)

// A vault removed on this iPhone and accepted again into the folder it synced
// in: the way every text that brings a vault back goes. The removal takes the
// folder's `.stfolder` away and keeps its record; the engine makes a new
// `.stfolder` when the folder is configured again. The record names the
// earlier one, for the index ID the folder had then. The folder configured
// again gets a new index ID, so that record says nothing about it (decisions
// 063 and 084), and the engine's check must not hold it to the earlier
// directory. It did: the check took the folder's index ID from the bridge's
// snapshot, which still held the removed folder's until the add took the new
// one, so the first scans of every such folder were refused as "not the
// directory this folder synced in".

// issue329CheckAnswers keeps what the engine's check answered for one folder.
type issue329CheckAnswers struct {
	mu       sync.Mutex
	folderID string
	asked    int
	refused  []string
}

func (a *issue329CheckAnswers) observe(folderID string, err error, _ time.Duration) {
	if folderID != a.folderID {
		return
	}
	a.mu.Lock()
	defer a.mu.Unlock()
	a.asked++
	if err != nil {
		a.refused = append(a.refused, err.Error())
	}
}

func (a *issue329CheckAnswers) reset() {
	a.mu.Lock()
	defer a.mu.Unlock()
	a.asked, a.refused = 0, nil
}

func (a *issue329CheckAnswers) read() (int, []string) {
	a.mu.Lock()
	defer a.mu.Unlock()
	return a.asked, append([]string(nil), a.refused...)
}

// issue329RemovedVault is a vault with its record, removed again: its
// directory and notes stay, its `.stfolder` and its configuration go, its
// record stays. It returns the engine, the vault's directory, the record, and
// what the engine's check answers for the folder from the removal on.
func issue329RemovedVault(t *testing.T, folderID string) (*issue315Engine, string, folderStorageRecord, *issue329CheckAnswers) {
	t.Helper()
	answers := &issue329CheckAnswers{folderID: folderID}
	// Read when the engine starts and installs its check.
	observeDirectoryCheck = answers.observe
	t.Cleanup(func() { observeDirectoryCheck = nil })
	e, own := newIssue315Engine(t, folderID)
	t.Cleanup(func() { StopSyncthing() })
	// The add writes the record only if the engine has made the marker by
	// then; the reconcile writes it otherwise.
	NoteFolderStorage()
	earlier := e.expectRecord(own)

	// Held open across the removal: the removal still takes the directory
	// away, but a file system cannot hand its number to the new `.stfolder`
	// while it is open, so the new one is another directory by its number on
	// every file system, as on the iPhone.
	held, err := os.Open(filepath.Join(own, config.DefaultMarkerName))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { held.Close() })

	if got := RemoveFolder(folderID); got != "" {
		t.Fatalf("RemoveFolder() = %q", got)
	}
	if _, err := os.Stat(filepath.Join(own, config.DefaultMarkerName)); !os.IsNotExist(err) {
		t.Fatalf("the removal left the folder's .stfolder (%v): the test no longer builds the reported state", err)
	}
	if record, found := issue315Record(t, folderID); !found || record != earlier {
		t.Fatalf("the removal changed the record to %+v (found %v): the test no longer builds the reported state", record, found)
	}
	answers.reset()
	return e, own, earlier, answers
}

func issue329ConfiguredPath(t *testing.T, folderID string) (string, bool) {
	t.Helper()
	mu.Lock()
	defer mu.Unlock()
	f, ok := stCfg.Folder(folderID)
	return f.Path, ok
}

// issue329ScannedAgain has the engine scan the folder until its check has
// been asked about it again.
func issue329ScannedAgain(t *testing.T, folderID string, answers *issue329CheckAnswers) {
	t.Helper()
	before, _ := answers.read()
	waitFor(t, "the engine to ask its check about the folder again", 30*time.Second, func() bool {
		RescanFolder(folderID)
		asked, _ := answers.read()
		return asked > before
	})
}

// issue329AddsFolder matches the change that configures folderID.
func issue329AddsFolder(folderID string) func(from, to config.Configuration) bool {
	return func(from, to config.Configuration) bool {
		_, _, had := from.Folder(folderID)
		_, _, has := to.Folder(folderID)
		return !had && has
	}
}

// issue329HoldTheAddUntilAsked holds the commit of the change that configures
// folderID until the engine's check has been asked about the folder. The
// engine starts the folder while that commit is held, and the bridge takes
// the folder's new index ID only once the commit is through, so every answer
// given while it is held is given with the index ID the bridge held before
// the add. The channel says whether such an answer came before the hold gave
// up; the hold gives up well inside the bridge's wait for the commit.
func issue329HoldTheAddUntilAsked(t *testing.T, folderID string, answers *issue329CheckAnswers) <-chan bool {
	t.Helper()
	held := newHeldCommitter(issue329AddsFolder(folderID))
	subscribeHeld(t, held)
	asked := make(chan bool, 1)
	go func() {
		defer held.let()
		limit := time.After(20 * time.Second)
		select {
		case <-held.entered:
		case <-limit:
			asked <- false
			return
		}
		for {
			if n, _ := answers.read(); n > 0 {
				asked <- true
				return
			}
			select {
			case <-limit:
				asked <- false
				return
			case <-time.After(10 * time.Millisecond):
			}
		}
	}()
	return asked
}

// issue329ConfiguredAgain is one way a removed folder is configured again,
// into dir under the selected folder root.
type issue329ConfiguredAgain struct {
	name      string
	configure func(t *testing.T, e *issue315Engine, folderID, dir, root string)
}

// issue329WaysBack are the ways a removed vault is configured again.
var issue329WaysBack = []issue329ConfiguredAgain{
	{"an accept the bridge confirms", func(t *testing.T, _ *issue315Engine, folderID, dir, root string) {
		t.Helper()
		if got := AcceptPendingFolder(folderID, "Vault", dir, root, true); got != "" {
			t.Fatalf("AcceptPendingFolder() = %q", got)
		}
	}},
	{"an add", func(t *testing.T, _ *issue315Engine, folderID, dir, _ string) {
		t.Helper()
		if got := AddFolder(folderID, "Vault", dir); got != "" {
			t.Fatalf("AddFolder() = %q", got)
		}
	}},
	{"an accept that lands after the bridge's wait", func(t *testing.T, e *issue315Engine, folderID, dir, root string) {
		t.Helper()
		// The change ahead of the accept is held in the engine's queue
		// past the bridge's wait, so the accept lands afterwards (#341).
		held := holdTheQueueWithARemoval(t, e.base)
		defer overrideLifecycleTimeouts(t)()
		lifecycleTimeouts.configCommit = 300 * time.Millisecond
		if got := AcceptPendingFolder(folderID, "Vault", dir, root, true); got != FolderAcceptNotConfirmedError() {
			t.Fatalf("AcceptPendingFolder() behind a held change = %q, want %q", got, FolderAcceptNotConfirmedError())
		}
		held.let()
		drainTheQueue(t)
	}},
}

func TestIssue329_AVaultAcceptedAgainIsNotHeldToItsRecordFromBeforeTheRemoval(t *testing.T) {
	for i, way := range issue329WaysBack {
		t.Run(way.name, func(t *testing.T) {
			folderID := "issue329-again-" + string(rune('a'+i))
			e, own, earlier, answers := issue329RemovedVault(t, folderID)
			// The add's commit is held until the engine has asked its check
			// about the vault, so a bridge that still holds the removed
			// folder's index ID then refuses for certain, not only when the
			// folder's runner wins a race with the bridge's note.
			askedWhileHeld := issue329HoldTheAddUntilAsked(t, folderID, answers)
			way.configure(t, e, folderID, own, filepath.Dir(own))
			if !<-askedWhileHeld {
				t.Fatal("the engine did not ask its check about the vault while its add was held: the test proves nothing")
			}

			if path, ok := issue329ConfiguredPath(t, folderID); !ok || path != own {
				t.Fatalf("the vault is configured at %q (%v), want %q", path, ok, own)
			}
			marker := folderMarkerPath(config.FolderConfiguration{ID: folderID}, own)
			waitFor(t, "the engine's new marker", 10*time.Second, func() bool {
				_, err := os.Stat(marker)
				return err == nil
			})
			reading, err := markerNumbers(marker)
			if err != nil || reading.markerErr != nil {
				t.Fatalf("read the new marker: %v, %v", err, reading.markerErr)
			}
			if reading.dir == earlier.Stfolder {
				t.Fatalf("the new .stfolder has the earlier one's file number (%d) although that one is held open: the test proves nothing", reading.dir)
			}

			// What the app does after an accept: the default filters, then
			// a scan. Neither is refused, and the folder is not in error.
			if got := SetFolderIgnores(folderID, `["*.tmp"]`); got != "" {
				t.Errorf("SetFolderIgnores() after the vault came back = %q", got)
			}
			issue329ScannedAgain(t, folderID, answers)
			if err := issue329CheckPath(t, folderID); err != nil {
				t.Errorf("the engine's CheckPath for the vault that came back = %v", err)
			}
			var st FolderStatus
			if err := json.Unmarshal([]byte(GetFolderStatusJSON(folderID)), &st); err != nil {
				t.Fatal(err)
			}
			if st.State == "error" {
				t.Errorf("the vault that came back is in error: %s (%s)", st.ErrorMessage, st.ErrorReason)
			}
			// Every answer since the removal, the first scans included.
			if asked, refused := answers.read(); len(refused) > 0 {
				t.Errorf("the engine's check refused the vault that came back %d of %d times: %q", len(refused), asked, refused)
			}

			// The record follows the folder's new life by the next
			// reconcile at the latest, and names the new .stfolder.
			NoteFolderStorage()
			now := e.expectRecord(own)
			if now.Stfolder != reading.dir || now.Index == earlier.Index {
				t.Errorf("the record after the reconcile is %+v, want the new .stfolder %d and an index other than the earlier %d", now, reading.dir, earlier.Index)
			}
		})
	}
}

// issue329SnapshotIndex is the index ID the engine's check holds for a folder.
func issue329SnapshotIndex(folderID string) (uint64, bool) {
	mu.Lock()
	indexes := stIndexes
	mu.Unlock()
	if indexes == nil {
		return 0, false
	}
	return indexes.get(folderID)
}

// The drop sits below every refusal: an accept or an add refused because a
// folder of the ID is configured takes nothing from that folder. Its index ID
// stays in the snapshot, and a copy put in its place afterwards is still
// refused.
func TestIssue329_AnAddRefusedForAConfiguredFolderLeavesItHeldToItsDirectory(t *testing.T) {
	refused := []struct {
		name string
		call func(folderID, dir, root string) string
	}{
		{"an accept", func(folderID, dir, root string) string {
			return AcceptPendingFolder(folderID, "Vault", dir, root, true)
		}},
		{"an add", func(folderID, dir, _ string) string {
			return AddFolder(folderID, "Vault", dir)
		}},
	}
	for i, way := range refused {
		t.Run(way.name, func(t *testing.T) {
			folderID := "issue329-refused-" + string(rune('a'+i))
			e, own := newIssue315Engine(t, folderID)
			t.Cleanup(func() { StopSyncthing() })
			NoteFolderStorage()
			record := e.expectRecord(own)
			if index, known := issue329SnapshotIndex(folderID); !known || index != record.Index {
				t.Fatalf("the snapshot holds %d (%v) for the folder, want its record's index %d", index, known, record.Index)
			}

			if got := way.call(folderID, own, filepath.Dir(own)); got != "folder already exists" {
				t.Fatalf("%s of the configured folder's ID = %q, want %q", way.name, got, "folder already exists")
			}
			if index, known := issue329SnapshotIndex(folderID); !known || index != record.Index {
				t.Errorf("after %s was refused the snapshot holds %d (%v) for the folder, want %d", way.name, index, known, record.Index)
			}
			copied := filepath.Join(e.base, "elsewhere", "Vault")
			issue315CopyTree(t, own, copied)
			issue329PutInPlace(t, folderID, own, copied)
			if err := issue329CheckPath(t, folderID); !errors.Is(err, errFolderNotItsDirectory) {
				t.Errorf("the engine's CheckPath over a copy in the folder's place after %s was refused = %v, want %q", way.name, err, folderNotItsDirectory)
			}
		})
	}
}
