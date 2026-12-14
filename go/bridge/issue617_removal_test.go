package bridge

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"reflect"
	"runtime"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/syncthing/syncthing/lib/config"
	"github.com/syncthing/syncthing/lib/protocol"
)

// The skip wrote its lines and removed the copies at once, so a scan that had
// loaded the old filters took a removed copy for a deleted one. Now a copy goes
// only after a scan that loaded the lines, while they stay as checked (#617).

// issue617Quiet turns the folder's watcher and its timed scans off, so that
// only the scans a test asks for run.
func issue617Quiet(t *testing.T, folderID string) {
	t.Helper()
	waiter, err := stCfg.Modify(func(cfg *config.Configuration) {
		for i := range cfg.Folders {
			if cfg.Folders[i].ID == folderID {
				cfg.Folders[i].FSWatcherEnabled = false
				cfg.Folders[i].RescanIntervalS = 3600
			}
		}
	})
	if err != nil {
		t.Fatalf("turn the folder's watcher off: %v", err)
	}
	waiter.Wait()
}

// issue617Idle waits until the folder is idle.
func issue617Idle(t *testing.T, folderID string) {
	t.Helper()
	waitFor(t, "folder "+folderID+" idle", 60*time.Second, func() bool {
		return issue465FolderState(t, folderID) == "idle"
	})
}

// issue617LocalEntry reads this device's index entry for a folder-relative
// name, which is what the other devices are sent.
func issue617LocalEntry(t *testing.T, folderID, name string) (protocol.FileInfo, bool) {
	t.Helper()
	db, ok := issue315Store(t).(interface {
		GetDeviceFile(folder string, device protocol.DeviceID, file string) (protocol.FileInfo, bool, error)
	})
	if !ok {
		t.Fatal("the engine's database reads no single entry")
	}
	fi, found, err := db.GetDeviceFile(folderID, protocol.LocalDeviceID, name)
	if err != nil {
		t.Fatalf("read the index entry: %v", err)
	}
	return fi, found
}

// issue617HoldScan holds the first scan of folderID that commits what it
// walked once armed: it has loaded its filters, and its pass over deleted
// files is still to come. release lets it go on.
func issue617HoldScan(t *testing.T, folderID string) (held <-chan struct{}, release func()) {
	t.Helper()
	heldCh, releaseCh := make(chan struct{}), make(chan struct{})
	var taken atomic.Bool
	var once sync.Once
	release = func() { once.Do(func() { close(releaseCh) }) }
	previous := config.DirectoryCheck.Load()
	check := func(cfg config.FolderConfiguration) error {
		if cfg.ID == folderID && issue617InScanCommit() && taken.CompareAndSwap(false, true) {
			close(heldCh)
			<-releaseCh
		}
		if previous == nil {
			return nil
		}
		return (*previous)(cfg)
	}
	config.DirectoryCheck.Store(&check)
	t.Cleanup(func() {
		release()
		config.DirectoryCheck.CompareAndSwap(&check, previous)
	})
	return heldCh, release
}

// issue617InScanCommit reports whether the caller is a scan committing what
// it walked, before its pass over deleted files.
func issue617InScanCommit() bool {
	buf := make([]byte, 64<<10)
	stack := string(buf[:runtime.Stack(buf, false)])
	return strings.Contains(stack, ").newScanBatch.") && !strings.Contains(stack, ").scanSubdirsDeletedAndIgnored(")
}

// issue617Removal runs the skip's first step for note and returns the live
// second step.
func issue617Removal(t *testing.T, folderID, note string) skipRemoval {
	t.Helper()
	var write issue617WriteResult
	raw := SkipFileWriteFilters(folderID, note)
	if err := json.Unmarshal([]byte(raw), &write); err != nil || write.Error != "" {
		t.Fatalf("the skip's first step = %q", raw)
	}
	r, done := skipRemovalFor(folderID, note, write.Added)
	t.Cleanup(done)
	return r
}

// The reported order: a scan has loaded the old filters and walked the vault
// when the skip writes its lines, and its pass over deleted files comes later.
// The copy goes only after that scan, so this device never records a deletion.
func TestIssue617_AScanThatLoadedTheOldFiltersSendsNoDeletion(t *testing.T) {
	began := time.Now()
	defer func() { t.Logf("duration %s", time.Since(began).Round(time.Millisecond)) }()
	base := issue151Engine(t)
	defer StopSyncthing()
	const folderID = "issue617held"
	folder := issue151Folder(t, base, folderID)
	issue617Quiet(t, folderID)
	const note = "Note.md"
	copyName := issue617Copy(note, "ABCDEFG")
	for _, name := range []string{note, copyName} {
		issue151Write(t, filepath.Join(folder, name), name)
	}
	issue604SetFilters(t, folderID, "kept-rule")
	if msg := RescanFolder(folderID); msg != "" {
		t.Fatalf("RescanFolder = %q", msg)
	}
	issue617Idle(t, folderID)
	if fi, found := issue617LocalEntry(t, folderID, copyName); !found || fi.IsDeleted() || fi.IsIgnored() {
		t.Fatalf("the copy's entry before the skip = %v, found %v; want a file", fi, found)
	}

	// A new file gives the held scan something to commit.
	issue151Write(t, filepath.Join(folder, "Trigger.md"), "trigger")
	held, release := issue617HoldScan(t, folderID)
	scanned := make(chan string, 1)
	go func() { scanned <- RescanFolder(folderID) }()
	select {
	case <-held:
	case <-time.After(30 * time.Second):
		t.Fatal("no scan reached its commit")
	}

	r := issue617Removal(t, folderID, note)
	live := r.scan
	reached := make(chan struct{})
	r.scan = func(subs []string) error {
		close(reached)
		return live(subs)
	}
	type answer struct {
		removed int
		text    string
	}
	removal := make(chan answer, 1)
	go func() {
		removed, text := runSkipRemoval(r)
		removal <- answer{removed, text}
	}()
	select {
	case <-reached:
		t.Log("the removal waits for its scan behind the held one")
	case got := <-removal:
		t.Log("the removal answered while the scan was held")
		removal <- got
	case <-time.After(30 * time.Second):
		t.Fatal("the removal neither scanned nor answered")
	}
	release()

	var got answer
	select {
	case got = <-removal:
	case <-time.After(60 * time.Second):
		t.Fatal("the removal did not answer")
	}
	select {
	case msg := <-scanned:
		if msg != "" {
			t.Errorf("the held scan = %q", msg)
		}
	case <-time.After(60 * time.Second):
		t.Fatal("the held scan did not end")
	}
	if got.text != "" || got.removed != 1 {
		t.Fatalf("removal = %d, %q; want the copy removed", got.removed, got.text)
	}
	issue144AssertPathMissing(t, filepath.Join(folder, copyName))
	fi, found := issue617LocalEntry(t, folderID, copyName)
	if !found || fi.IsDeleted() {
		t.Fatalf("the copy's entry after the skip = %v, found %v; want no deletion", fi, found)
	}
	if msg := RescanFolder(folderID); msg != "" {
		t.Fatalf("RescanFolder after the skip = %q", msg)
	}
	issue617Idle(t, folderID)
	if fi, found := issue617LocalEntry(t, folderID, copyName); !found || fi.IsDeleted() || !fi.IsIgnored() {
		t.Errorf("the copy's entry after a later scan = %v, found %v; want it ignored, not deleted", fi, found)
	}
}

// Each failed gate removes nothing, takes the skip's lines out again, and
// answers the one refusal.
func TestIssue617_TheRemovalNeedsTheLinesInForce(t *testing.T) {
	base := issue151Engine(t)
	const note = "Note.md"
	copyName := issue617Copy(note, "ABCDEFG")
	setUp := func(t *testing.T, folderID string) (string, skipRemoval) {
		t.Helper()
		folder := issue151Folder(t, base, folderID)
		for _, name := range []string{note, copyName} {
			issue151Write(t, filepath.Join(folder, name), name)
		}
		issue604SetFilters(t, folderID, "kept-rule")
		return folder, issue617Removal(t, folderID, note)
	}
	refused := func(t *testing.T, folderID, folder string, r skipRemoval, want []string) {
		t.Helper()
		if removed, answer := runSkipRemoval(r); removed != 0 || answer != skipFilterNotInForceRefusal {
			t.Errorf("removal = %d, %q; want the refusal %q with nothing removed", removed, answer, skipFilterNotInForceRefusal)
		}
		issue144AssertFileBytes(t, filepath.Join(folder, copyName), []byte(copyName))
		issue144AssertFileBytes(t, filepath.Join(folder, note), []byte(note))
		if got := issue604Filters(t, folderID); !reflect.DeepEqual(got, want) {
			t.Errorf("filters = %q, want %q", got, want)
		}
	}

	t.Run("a filter write of the bridge during the scan", func(t *testing.T) {
		const folderID = "issue617gatewrite"
		folder, r := setUp(t, folderID)
		live := r.scan
		r.scan = func(subs []string) error {
			err := live(subs)
			if msg := EnsureDefaultIgnores(folderID, `["added-rule"]`); msg != "" {
				t.Errorf("EnsureDefaultIgnores = %q", msg)
			}
			return err
		}
		refused(t, folderID, folder, r, []string{"kept-rule", "added-rule"})
	})
	t.Run("a write of the same lines during the scan", func(t *testing.T) {
		// The lines and the patterns are as checked; only the count of the
		// bridge's writes tells.
		const folderID = "issue617gatesame"
		folder, r := setUp(t, folderID)
		live := r.scan
		r.scan = func(subs []string) error {
			err := live(subs)
			issue604SetFilters(t, folderID, issue604Filters(t, folderID)...)
			return err
		}
		refused(t, folderID, folder, r, []string{"kept-rule"})
	})
	t.Run("a change of the filters outside the bridge during the scan", func(t *testing.T) {
		const folderID = "issue617gateoutside"
		folder, r := setUp(t, folderID)
		live := r.scan
		r.scan = func(subs []string) error {
			err := live(subs)
			path := filepath.Join(folder, ".stignore")
			data, readErr := os.ReadFile(path)
			if readErr != nil {
				t.Fatal(readErr)
			}
			if writeErr := os.WriteFile(path, append(data, []byte("outside-rule\n")...), 0o600); writeErr != nil {
				t.Fatal(writeErr)
			}
			return err
		}
		refused(t, folderID, folder, r, []string{"kept-rule", "outside-rule"})
	})
	t.Run("engine patterns that differ", func(t *testing.T) {
		const folderID = "issue617gatepatterns"
		folder, r := setUp(t, folderID)
		live := r.patterns
		r.patterns = func() ([]string, error) {
			patterns, err := live()
			return append(patterns, "(?d)/other"), err
		}
		refused(t, folderID, folder, r, []string{"kept-rule"})
	})
	t.Run("a scan that fails", func(t *testing.T) {
		const folderID = "issue617gatescan"
		folder, r := setUp(t, folderID)
		r.scan = func([]string) error { return errors.New("the scan failed") }
		refused(t, folderID, folder, r, []string{"kept-rule"})
	})
	t.Run("a vault paused between the two steps", func(t *testing.T) {
		const folderID = "issue617gatepaused"
		folder, r := setUp(t, folderID)
		if msg := SetFolderPaused(folderID, true); msg != "" {
			t.Fatalf("SetFolderPaused = %q", msg)
		}
		refused(t, folderID, folder, r, []string{"kept-rule"})
	})
	t.Run("the note's directory moved during the scan", func(t *testing.T) {
		// The first look's handle would reach the copy at its new place, which
		// the anchored lines do not cover.
		const folderID = "issue617gatemoved"
		const nested = "Projects/Note.md"
		nestedCopy := issue617Copy(nested, "ABCDEFG")
		folder := issue151Folder(t, base, folderID)
		for _, name := range []string{nested, nestedCopy} {
			issue151Write(t, filepath.Join(folder, filepath.FromSlash(name)), name)
		}
		issue604SetFilters(t, folderID, "kept-rule")
		r := issue617Removal(t, folderID, nested)
		moved := filepath.Join(folder, "Moved")
		live := r.scan
		r.scan = func(subs []string) error {
			err := live(subs)
			if moveErr := os.Rename(filepath.Join(folder, "Projects"), moved); moveErr != nil {
				t.Errorf("move the note's directory: %v", moveErr)
			}
			return err
		}
		if removed, answer := runSkipRemoval(r); removed != 0 || answer != skipFilterNotInForceRefusal {
			t.Errorf("removal = %d, %q; want the refusal %q with nothing removed", removed, answer, skipFilterNotInForceRefusal)
		}
		issue144AssertFileBytes(t, filepath.Join(moved, filepath.Base(nestedCopy)), []byte(nestedCopy))
		issue144AssertFileBytes(t, filepath.Join(moved, "Note.md"), []byte(nested))
		if got := issue604Filters(t, folderID); !reflect.DeepEqual(got, []string{"kept-rule"}) {
			t.Errorf("filters = %q, want the skip's lines out", got)
		}
	})

	t.Run("a copy that comes after the first look stays", func(t *testing.T) {
		const folderID = "issue617gatelate"
		folder, r := setUp(t, folderID)
		late := issue617Copy(note, "HIJKLMN")
		live := r.scan
		r.scan = func(subs []string) error {
			issue151Write(t, filepath.Join(folder, late), late)
			return live(subs)
		}
		if removed, answer := runSkipRemoval(r); removed != 1 || answer != "" {
			t.Fatalf("removal = %d, %q; want the listed copy removed", removed, answer)
		}
		issue144AssertPathMissing(t, filepath.Join(folder, copyName))
		issue144AssertFileBytes(t, filepath.Join(folder, late), []byte(late))
		noteLine, copiesLine, _ := skipFilterLines(note)
		if got, want := issue604Filters(t, folderID), []string{"kept-rule", noteLine, copiesLine}; !reflect.DeepEqual(got, want) {
			t.Errorf("filters = %q, want %q", got, want)
		}
	})
}

// Once the first look knows the note's path, its every answer takes the skip's
// lines out again, here for a directory that became a file (#617).
func TestIssue617_AFailedFirstLookTakesTheLinesOut(t *testing.T) {
	base := issue151Engine(t)
	const folderID = "issue617lookfails"
	folder := issue151Folder(t, base, folderID)
	const note = "Projects/Note.md"
	copyName := issue617Copy(note, "ABCDEFG")
	for _, name := range []string{note, copyName} {
		issue151Write(t, filepath.Join(folder, filepath.FromSlash(name)), name)
	}
	issue604SetFilters(t, folderID, "kept-rule")
	r := issue617Removal(t, folderID, note)
	moved := filepath.Join(folder, "Moved")
	if err := os.Rename(filepath.Join(folder, "Projects"), moved); err != nil {
		t.Fatal(err)
	}
	issue151Write(t, filepath.Join(folder, "Projects"), "a file now")
	const want = "the original's directory is not a directory"
	if removed, answer := runSkipRemoval(r); removed != 0 || answer != want {
		t.Errorf("removal = %d, %q; want %q with nothing removed", removed, answer, want)
	}
	if got := issue604Filters(t, folderID); !reflect.DeepEqual(got, []string{"kept-rule"}) {
		t.Errorf("filters = %q, want the skip's lines out", got)
	}
	issue144AssertFileBytes(t, filepath.Join(moved, filepath.Base(copyName)), []byte(copyName))
}

// A paused vault scans nothing, so the skip could not confirm its lines in
// force: it writes nothing and keeps the copies.
func TestIssue617_APausedVaultIsNotSkipped(t *testing.T) {
	base := issue151Engine(t)
	const folderID = "issue617paused"
	folder := issue151Folder(t, base, folderID)
	const note = "Note.md"
	copyName := issue617Copy(note, "ABCDEFG")
	for _, name := range []string{note, copyName} {
		issue151Write(t, filepath.Join(folder, name), name)
	}
	issue604SetFilters(t, folderID, "kept-rule")
	if msg := SetFolderPaused(folderID, true); msg != "" {
		t.Fatalf("SetFolderPaused = %q", msg)
	}
	before := issue604FilterFile(t, folder)
	if got := issue617Skip(t, folderID, note); got.Error != skipFilterNotInForceRefusal || got.Removed != 0 {
		t.Errorf("skip = %+v, want the refusal %q with nothing removed", got, skipFilterNotInForceRefusal)
	}
	if !os.SameFile(before, issue604FilterFile(t, folder)) {
		t.Errorf("the filters were written")
	}
	if got := issue604Filters(t, folderID); !reflect.DeepEqual(got, []string{"kept-rule"}) {
		t.Errorf("filters = %q, want them as they were", got)
	}
	issue144AssertFileBytes(t, filepath.Join(folder, copyName), []byte(copyName))
}
