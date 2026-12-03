package bridge

import (
	"encoding/json"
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
}

func TestIssue329_AVaultAcceptedAgainIsNotHeldToItsRecordFromBeforeTheRemoval(t *testing.T) {
	for i, way := range issue329WaysBack {
		t.Run(way.name, func(t *testing.T) {
			folderID := "issue329-again-" + string(rune('a'+i))
			e, own, earlier, answers := issue329RemovedVault(t, folderID)
			way.configure(t, e, folderID, own, filepath.Dir(own))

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
