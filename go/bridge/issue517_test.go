package bridge

import (
	"bytes"
	"io/fs"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/syncthing/syncthing/lib/config"
)

// An accept still queued in Syncthing used to land without a second look:
// files put into its target, or another directory in its place, were synced
// with the share (#517). Syncthing now runs the accept's checks again.

// issue517Refused is the answer to an accept refused when Syncthing takes it.
const issue517Refused = "the target folder changed before the accept was applied"

// issue517QueueAnAccept is queueAnAccept with a merge consent.
func issue517QueueAnAccept(t *testing.T, id, path, root, consentedPath string) {
	t.Helper()
	saved := lifecycleTimeouts.configCommit
	lifecycleTimeouts.configCommit = 300 * time.Millisecond
	answer := AcceptPendingFolder(id, "Vault", path, root, consentedPath)
	lifecycleTimeouts.configCommit = saved
	if answer != FolderAcceptNotConfirmedError() {
		t.Fatalf("AcceptPendingFolder(%s, consent %q) = %q for an accept still queued, want %q", id, consentedPath, answer, FolderAcceptNotConfirmedError())
	}
	if !AcceptInFlight(id) {
		t.Fatalf("AcceptInFlight(%s) = false for an accept still queued", id)
	}
}

// issue517Taken waits until Syncthing has taken the accept from its queue.
func issue517Taken(t *testing.T, id string) {
	t.Helper()
	waitFor(t, "Syncthing to take the accept of "+id, 10*time.Second, func() bool {
		return !AcceptInFlight(id)
	})
}

// issue517Listing lists everything below dir with each file's content; a
// directory that is not there lists as nil.
func issue517Listing(t *testing.T, dir string) map[string]string {
	t.Helper()
	if _, err := os.Lstat(dir); os.IsNotExist(err) {
		return nil
	}
	out := map[string]string{}
	err := filepath.WalkDir(dir, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, _ := filepath.Rel(dir, path)
		if d.IsDir() {
			out[rel+"/"] = ""
			return nil
		}
		raw, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		out[rel] = string(raw)
		return nil
	})
	if err != nil {
		t.Fatalf("list %s: %v", dir, err)
	}
	return out
}

// issue517State is what a refusal must leave as it was.
type issue517State struct {
	configXML []byte
	folders   map[string]string
	dirs      map[string]map[string]string
}

func issue517Snapshot(t *testing.T, configDir string, dirs ...string) issue517State {
	t.Helper()
	raw, err := os.ReadFile(filepath.Join(configDir, "config.xml"))
	if err != nil {
		t.Fatal(err)
	}
	s := issue517State{configXML: raw, folders: map[string]string{}, dirs: map[string]map[string]string{}}
	mu.Lock()
	for _, f := range stCfg.RawCopy().Folders {
		s.folders[f.ID] = f.Path
	}
	mu.Unlock()
	for _, dir := range dirs {
		s.dirs[dir] = issue517Listing(t, dir)
	}
	return s
}

// issue517ExpectNothingChanged holds the state after a refusal against the
// one before it: the configuration, config.xml and every listed directory.
func issue517ExpectNothingChanged(t *testing.T, configDir, id string, before issue517State) {
	t.Helper()
	dirs := make([]string, 0, len(before.dirs))
	for dir := range before.dirs {
		dirs = append(dirs, dir)
	}
	after := issue517Snapshot(t, configDir, dirs...)
	if _, ok := after.folders[id]; ok {
		t.Errorf("the refused accept is configured at %q", after.folders[id])
	}
	if AcceptInFlight(id) {
		t.Error("the refused accept still counts as queued")
	}
	if !reflect.DeepEqual(after.folders, before.folders) {
		t.Errorf("the refusal changed the configured folders: %v -> %v", before.folders, after.folders)
	}
	if !bytes.Equal(after.configXML, before.configXML) {
		t.Error("the refusal changed config.xml")
	}
	for _, dir := range dirs {
		if !reflect.DeepEqual(after.dirs[dir], before.dirs[dir]) {
			t.Errorf("the refusal changed %s: %v -> %v", dir, before.dirs[dir], after.dirs[dir])
		}
	}
}

// Files put into a queued accept's empty target: the accept is refused when
// Syncthing takes it, and the configuration, config.xml and the folder with
// its note stay as they were, without a marker.
func TestIssue517_AQueuedAcceptIntoAFolderThatGotFilesChangesNothing(t *testing.T) {
	const id = "issue517-files"
	configDir, root := startEngineForAccepts(t)
	held := holdTheQueueWithARemoval(t, configDir)
	defer overrideLifecycleTimeouts(t)()

	target := filepath.Join(root, "Vault")
	queueAnAccept(t, id, target, root)
	if err := os.WriteFile(filepath.Join(target, "someone-elses.md"), []byte("# Not the share's\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	before := issue517Snapshot(t, configDir, target)

	held.let()
	issue517Taken(t, id)
	issue517ExpectNothingChanged(t, configDir, id, before)
	drainTheQueue(t)
	if !issue302PersistedWithout(configDir, id) {
		t.Error("config.xml names the refused accept")
	}
	if got := issue517Listing(t, target); !reflect.DeepEqual(got, before.dirs[target]) {
		t.Errorf("the target changed once the queue drained: %v", got)
	}
}

// A target that is gone when Syncthing takes the accept is not the
// directory that was checked: the accept is refused, and nothing is made at
// its path or in the directory it was renamed to.
func TestIssue517_AQueuedAcceptWhoseFolderIsGoneIsRefused(t *testing.T) {
	cases := []struct {
		name string
		gone func(t *testing.T, target, elsewhere string)
	}{
		{"removed", func(t *testing.T, target, _ string) {
			if err := os.RemoveAll(target); err != nil {
				t.Fatal(err)
			}
		}},
		{"renamed away", func(t *testing.T, target, elsewhere string) {
			if err := os.Rename(target, elsewhere); err != nil {
				t.Fatal(err)
			}
		}},
	}
	for _, c := range cases {
		for _, consented := range []bool{false, true} {
			name := c.name
			if consented {
				name += ", with a merge consent"
			}
			t.Run(name, func(t *testing.T) {
				const id = "issue517-gone"
				configDir, root := startEngineForAccepts(t)
				target := filepath.Join(root, "Vault")
				elsewhere := filepath.Join(root, "Elsewhere")
				consent := ""
				if consented {
					issue552FolderWithANote(t, target)
					consent = target
				}
				held := holdTheQueueWithARemoval(t, configDir)
				defer overrideLifecycleTimeouts(t)()
				issue517QueueAnAccept(t, id, target, root, consent)
				c.gone(t, target, elsewhere)
				before := issue517Snapshot(t, configDir, elsewhere)

				held.let()
				issue517Taken(t, id)
				issue517ExpectNothingChanged(t, configDir, id, before)
				if issue552Exists(target) {
					t.Errorf("something was made at the gone target's path: %v", issue517Listing(t, target))
				}
			})
		}
	}
}

// A merge consent holds for the directory the bridge checked, not for what
// lies in it: more notes in that directory land; another directory under the
// same name, or a link pointed elsewhere, is refused and gets no marker.
func TestIssue517_AConsentHoldsForTheDirectoryNotItsContent(t *testing.T) {
	const id = "issue517-consent"
	t.Run("more notes in the same directory", func(t *testing.T) {
		configDir, root := startEngineForAccepts(t)
		target := filepath.Join(root, "Vault")
		issue552FolderWithANote(t, target)
		held := holdTheQueueWithARemoval(t, configDir)
		defer overrideLifecycleTimeouts(t)()
		issue517QueueAnAccept(t, id, target, root, target)
		if err := os.WriteFile(filepath.Join(target, "another.md"), []byte("# Another\n"), 0o600); err != nil {
			t.Fatal(err)
		}
		held.let()
		issue517Taken(t, id)
		if path, ok := configuredPath(t, id); !ok || path != target {
			t.Fatalf("the consented accept is configured at %q (%v), want %q", path, ok, target)
		}
	})

	t.Run("a directory replaced under the same name", func(t *testing.T) {
		configDir, root := startEngineForAccepts(t)
		target := filepath.Join(root, "Vault")
		issue552FolderWithANote(t, target)
		held := holdTheQueueWithARemoval(t, configDir)
		defer overrideLifecycleTimeouts(t)()
		issue517QueueAnAccept(t, id, target, root, target)
		old := filepath.Join(root, "Vault old")
		if err := os.Rename(target, old); err != nil {
			t.Fatal(err)
		}
		other := filepath.Join(root, "Other")
		issue552FolderWithANote(t, other)
		if err := os.Rename(other, target); err != nil {
			t.Fatal(err)
		}
		before := issue517Snapshot(t, configDir, target, old)

		held.let()
		issue517Taken(t, id)
		issue517ExpectNothingChanged(t, configDir, id, before)
	})

	t.Run("a link pointed elsewhere", func(t *testing.T) {
		configDir, root := startEngineForAccepts(t)
		first, other := filepath.Join(root, "First"), filepath.Join(root, "Other")
		issue552FolderWithANote(t, first)
		issue552FolderWithANote(t, other)
		link := filepath.Join(root, "Vault")
		issue441Link(t, first, link)
		held := holdTheQueueWithARemoval(t, configDir)
		defer overrideLifecycleTimeouts(t)()
		issue517QueueAnAccept(t, id, link, root, link)
		if err := os.Remove(link); err != nil {
			t.Fatal(err)
		}
		issue441Link(t, other, link)
		before := issue517Snapshot(t, configDir, first, other)

		held.let()
		issue517Taken(t, id)
		issue517ExpectNothingChanged(t, configDir, id, before)
	})

	// Without a consent, what the emptiness check allows may still arrive.
	t.Run("only .obsidian added, without a consent", func(t *testing.T) {
		configDir, root := startEngineForAccepts(t)
		target := filepath.Join(root, "Vault")
		held := holdTheQueueWithARemoval(t, configDir)
		defer overrideLifecycleTimeouts(t)()
		queueAnAccept(t, id, target, root)
		issue441Mkdir(t, filepath.Join(target, ".obsidian"))
		held.let()
		issue517Taken(t, id)
		if path, ok := configuredPath(t, id); !ok || path != target {
			t.Fatalf("the accept is configured at %q (%v), want %q", path, ok, target)
		}
	})
}

// A refusal of an accept Syncthing takes before the bridge's wait ends is the
// accept's answer: one fixed text that names no path. Nothing is configured.
func TestIssue517_ARefusalInTimeIsAnsweredWithoutAPath(t *testing.T) {
	cases := []struct {
		name    string
		consent bool
		change  func(t *testing.T, root, target string)
	}{
		{"files put in", false, func(t *testing.T, _, target string) {
			if err := os.WriteFile(filepath.Join(target, "late.md"), []byte("# Late\n"), 0o600); err != nil {
				t.Error(err)
			}
		}},
		{"the directory replaced", true, func(t *testing.T, root, target string) {
			if err := os.Rename(target, filepath.Join(root, "Vault old")); err != nil {
				t.Error(err)
			}
			if err := os.Mkdir(target, 0o700); err != nil {
				t.Error(err)
			}
		}},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			const id = "issue517-in-time"
			configDir, root := startEngineForAccepts(t)
			target := filepath.Join(root, "Vault")
			consent := ""
			if c.consent {
				issue552FolderWithANote(t, target)
				consent = target
			}
			before := issue517Snapshot(t, configDir)
			saved := acceptMarkedInFlight
			t.Cleanup(func() { acceptMarkedInFlight = saved })
			// After every check and right before Syncthing is asked.
			acceptMarkedInFlight = func(string) { c.change(t, root, target) }

			got := AcceptPendingFolder(id, "Vault", target, root, consent)
			acceptMarkedInFlight = saved
			if got != issue517Refused {
				t.Fatalf("AcceptPendingFolder() = %q for a target changed before Syncthing took it, want %q", got, issue517Refused)
			}
			if strings.Contains(got, root) || strings.ContainsRune(got, filepath.Separator) {
				t.Errorf("the answer names a path: %q", got)
			}
			issue517ExpectNothingChanged(t, configDir, id, before)
		})
	}
}

// The check runs on Syncthing's configuration loop, so it must not wait for
// the bridge's lock: a bridge call can hold that lock while it waits for a
// change queued behind the accept.
func TestIssue517_TheCheckTakesNoBridgeLock(t *testing.T) {
	for _, refused := range []bool{false, true} {
		name := "an accept that lands"
		if refused {
			name = "an accept refused"
		}
		t.Run(name, func(t *testing.T) {
			const id = "issue517-lock"
			configDir, root := startEngineForAccepts(t)
			held := holdTheQueueWithARemoval(t, configDir)
			defer overrideLifecycleTimeouts(t)()
			target := filepath.Join(root, "Vault")
			queueAnAccept(t, id, target, root)
			if refused {
				if err := os.WriteFile(filepath.Join(target, "note.md"), []byte("# Note\n"), 0o600); err != nil {
					t.Fatal(err)
				}
			}

			mu.Lock()
			cfg := stCfg
			held.let()
			deadline := time.Now().Add(10 * time.Second)
			for AcceptInFlight(id) && time.Now().Before(deadline) {
				time.Sleep(50 * time.Millisecond)
			}
			taken := !AcceptInFlight(id)
			_, configured := cfg.Folder(id)
			mu.Unlock()
			if !taken {
				t.Fatal("Syncthing did not take the accept while the bridge's lock was held")
			}
			if configured == refused {
				t.Errorf("configured = %v for %s", configured, name)
			}
		})
	}
}

// A folder that landed ahead of the accept at, in or around its path, by a
// change no floor saw, is found in the configuration the accept lands in.
// The bridge's own changes count for the floors (#575); this is the layer
// behind them, so the change ahead is queued here without the floors.
func TestIssue517_AFolderThatLandedAheadIsHeldByItsText(t *testing.T) {
	cases := []struct {
		name string
		at   func(root, target string) string
	}{
		{"at the path", func(_, target string) string { return target }},
		{"inside it", func(_, target string) string { return filepath.Join(target, "Inner") }},
		{"around it", func(root, _ string) string { return root }},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			const id, ahead = "issue517-behind", "issue517-ahead"
			configDir, root := startEngineForAccepts(t)
			target := filepath.Join(root, "Vault")
			held := holdTheQueueWithARemoval(t, configDir)
			defer overrideLifecycleTimeouts(t)()

			lifecycleTimeouts.configCommit = 300 * time.Millisecond
			mu.Lock()
			aheadFolder := config.FolderConfiguration{
				ID:      ahead,
				Label:   "Ahead",
				Path:    c.at(root, target),
				Type:    config.FolderTypeSendReceive,
				Devices: []config.FolderDeviceConfiguration{{DeviceID: stMyID}},
			}
			err := commitConfigLocked(func(cfg *config.Configuration) {
				cfg.Folders = append(cfg.Folders, aheadFolder)
			})
			mu.Unlock()
			if err == nil {
				t.Fatal("the change ahead was not queued")
			}
			// A consent, so that only the configuration can refuse the accept.
			issue517QueueAnAccept(t, id, target, root, target)

			held.let()
			issue517Taken(t, id)
			drainTheQueue(t)
			ids := configuredFolderIDs(t)
			if !ids[ahead] {
				t.Fatal("the folder ahead did not land")
			}
			if ids[id] {
				t.Errorf("the accept landed beside a folder %s", c.name)
			}
			if !issue302PersistedWithout(configDir, id) {
				t.Error("config.xml names the refused accept")
			}
		})
	}
}

// issue517HeldRead stands in for the check's disk read: it waits until let,
// then reads the disk as the check does.
type issue517HeldRead struct {
	entered chan struct{}
	release chan struct{}
	calls   atomic.Int32
	closing sync.Once
}

func (h *issue517HeldRead) let() { h.closing.Do(func() { close(h.release) }) }

// issue517HoldTheRead holds every disk read of the check and sets its
// deadline. Cleanup lets the reads return and waits until none is out, so no
// later accept is refused for it.
func issue517HoldTheRead(t *testing.T, deadline time.Duration) *issue517HeldRead {
	t.Helper()
	h := &issue517HeldRead{entered: make(chan struct{}, 8), release: make(chan struct{})}
	savedRead, savedDeadline := acceptTargetMoved, acceptTargetReadDeadline
	acceptTargetMoved = func(path string, checked os.FileInfo, needsEmpty bool) bool {
		h.calls.Add(1)
		select {
		case h.entered <- struct{}{}:
		default:
		}
		<-h.release
		return savedRead(path, checked, needsEmpty)
	}
	acceptTargetReadDeadline = deadline
	t.Cleanup(func() {
		h.let()
		waitFor(t, "the held read to return", 10*time.Second, func() bool {
			return acceptTargetReadsOut.Load() == 0
		})
		acceptTargetMoved, acceptTargetReadDeadline = savedRead, savedDeadline
	})
	return h
}

// A disk read that does not answer refuses the accept once the deadline has
// passed, so Syncthing's loop goes on and a stop never leaves it behind.
// While that read is out every later check refuses at once, without reading;
// the read returning later applies nothing, and then an accept lands again.
func TestIssue517_ADiskReadThatDoesNotAnswerRefusesTheAccept(t *testing.T) {
	const id, next = "issue517-stalled", "issue517-next"
	const deadline = time.Second
	configDir, root := startEngineForAccepts(t)
	held := holdTheQueueWithARemoval(t, configDir)
	defer overrideLifecycleTimeouts(t)()
	read := issue517HoldTheRead(t, deadline)

	target := filepath.Join(root, "Vault")
	queueAnAccept(t, id, target, root)
	before := issue517Snapshot(t, configDir, target)

	held.let()
	select {
	case <-read.entered:
	case <-time.After(10 * time.Second):
		t.Fatal("Syncthing did not take the accept")
	}
	asked := time.Now()
	for AcceptInFlight(id) && time.Since(asked) < deadline+5*time.Second {
		time.Sleep(10 * time.Millisecond)
	}
	if took := time.Since(asked); AcceptInFlight(id) || took > deadline+time.Second {
		t.Fatalf("the accept was refused after %v (still queued: %v), want within the deadline of %v", took, AcceptInFlight(id), deadline)
	}
	if n := acceptTargetReadsOut.Load(); n != 1 {
		t.Fatalf("%d reads out after the refusal, want the held one", n)
	}
	issue517ExpectNothingChanged(t, configDir, id, before)

	// The loop takes the next change, and its check reads nothing.
	other := filepath.Join(root, "Other")
	if got := AcceptPendingFolder(next, "Other", other, root, ""); got != issue517Refused {
		t.Fatalf("AcceptPendingFolder(%s) = %q while a read is out, want %q", next, got, issue517Refused)
	}
	if n := read.calls.Load(); n != 1 {
		t.Errorf("the check read the disk %d times while a read was out, want 1", n)
	}
	issue517ExpectNothingChanged(t, configDir, next, before)
	// A refusal removes nothing: the folder the bridge made for the missing
	// target stays, empty and without a marker.
	if got := issue517Listing(t, other); !reflect.DeepEqual(got, map[string]string{"./": ""}) {
		t.Errorf("the folder made for the refused accept lists %v, want it there and empty", got)
	}

	// The held read returns: nothing is applied, and the checks read again.
	read.let()
	waitFor(t, "the held read to return", 10*time.Second, func() bool {
		return acceptTargetReadsOut.Load() == 0
	})
	issue517ExpectNothingChanged(t, configDir, id, before)
	if got := AcceptPendingFolder(id, "Vault", target, root, ""); got != "" {
		t.Fatalf("AcceptPendingFolder(%s) = %q once the read returned, want \"\"", id, got)
	}
	if path, ok := configuredPath(t, id); !ok || path != target {
		t.Fatalf("the accept is configured at %q (%v), want %q", path, ok, target)
	}
	if n := read.calls.Load(); n != 2 {
		t.Errorf("the check read the disk %d times, want 2", n)
	}
}

// The directory is noted before the bridge's checks: another one put in its
// place after them, before the accept is queued, is refused when Syncthing
// takes the accept, with a merge consent or without.
func TestIssue517_ADirectorySwappedAfterTheChecksIsRefused(t *testing.T) {
	for _, consented := range []bool{false, true} {
		name := "an empty folder"
		if consented {
			name = "a folder with a merge consent"
		}
		t.Run(name, func(t *testing.T) {
			const id = "issue517-swapped"
			configDir, root := startEngineForAccepts(t)
			target := filepath.Join(root, "Vault")
			other, old := filepath.Join(root, "Other"), filepath.Join(root, "Vault old")
			consent := ""
			if consented {
				issue552FolderWithANote(t, target)
				issue552FolderWithANote(t, other)
				if err := os.WriteFile(filepath.Join(other, "other.md"), []byte("# Other\n"), 0o600); err != nil {
					t.Fatal(err)
				}
				consent = target
			} else {
				issue441Mkdir(t, target)
				issue441Mkdir(t, other)
			}
			before := issue517Snapshot(t, configDir, target, other)
			saved := acceptChecksPassed
			t.Cleanup(func() { acceptChecksPassed = saved })
			// Runs under the bridge's lock: t.Error only.
			acceptChecksPassed = func(string) {
				if err := os.Rename(target, old); err != nil {
					t.Error(err)
				}
				if err := os.Rename(other, target); err != nil {
					t.Error(err)
				}
			}

			got := AcceptPendingFolder(id, "Vault", target, root, consent)
			acceptChecksPassed = saved
			if got != issue517Refused {
				t.Fatalf("AcceptPendingFolder() = %q for a directory put in place after the checks, want %q", got, issue517Refused)
			}
			after := issue517Snapshot(t, configDir, target, old)
			if _, ok := after.folders[id]; ok || !bytes.Equal(after.configXML, before.configXML) {
				t.Errorf("the refusal changed the configuration: configured %v, config.xml changed %v", ok, !bytes.Equal(after.configXML, before.configXML))
			}
			if !reflect.DeepEqual(after.dirs[target], before.dirs[other]) {
				t.Errorf("the folder put in place changed: %v -> %v", before.dirs[other], after.dirs[target])
			}
			if !reflect.DeepEqual(after.dirs[old], before.dirs[target]) {
				t.Errorf("the folder checked changed: %v -> %v", before.dirs[target], after.dirs[old])
			}
		})
	}
}
