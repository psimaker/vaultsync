package bridge

import (
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/syncthing/syncthing/lib/config"
)

// Since #341 a removed vault's share is offered again inside the commit that
// removes it, so a person can tap Accept while the engine's configuration
// queue still holds the rest of that commit, or any other change. The bridge
// waits for an accept at most lifecycleTimeouts.configCommit. An accept still
// queued when the wait ended was answered with a failure although it landed
// later, a second tap queued a second accept of the same share, and the
// floors that keep two folders out of one directory did not see the queued
// accept at all.

// startEngineForAccepts starts an engine with nothing configured and returns
// its configuration directory and the selected folder the accepts go into.
func startEngineForAccepts(t *testing.T) (configDir, root string) {
	t.Helper()
	configDir = testConfigDir(t)
	if errMsg := StartSyncthing(configDir); errMsg != "" {
		t.Fatalf("StartSyncthing() failed: %s", errMsg)
	}
	root = filepath.Join(configDir, "selected")
	if err := os.MkdirAll(root, 0o700); err != nil {
		t.Fatal(err)
	}
	return configDir, root
}

func addsFolder(id string) func(from, to config.Configuration) bool {
	return func(from, to config.Configuration) bool {
		_, _, had := from.Folder(id)
		_, _, has := to.Folder(id)
		return !had && has
	}
}

// holdTheQueueWithARemoval keeps the engine's configuration loop busy the way
// it is when a share is offered again: a removal the engine has taken into
// its configuration and whose services have not finished with it (#343).
// The bridge answers that removal with success after a short wait; the next
// change waits in the queue until the test lets the removal through.
func holdTheQueueWithARemoval(t *testing.T, configDir string) *heldCommitter {
	t.Helper()
	const busy = "issue341-busy"
	if errMsg := AddFolder(busy, "Busy", filepath.Join(configDir, "busy")); errMsg != "" {
		t.Fatalf("AddFolder(busy) = %q", errMsg)
	}
	held := newHeldCommitter(removesFolder(busy))
	subscribeHeld(t, held)
	saved := lifecycleTimeouts.configCommit
	lifecycleTimeouts.configCommit = 300 * time.Millisecond
	answer := RemoveFolder(busy)
	lifecycleTimeouts.configCommit = saved
	if answer != "" {
		t.Fatalf("RemoveFolder(busy) = %q, want success for a removal already applied", answer)
	}
	select {
	case <-held.entered:
	default:
		t.Fatal("the removal's commit is not under way: nothing holds the queue")
	}
	return held
}

// queueAnAccept accepts a share while the queue is held and requires the
// answer for an accept still queued.
func queueAnAccept(t *testing.T, id, path, root string) {
	t.Helper()
	saved := lifecycleTimeouts.configCommit
	lifecycleTimeouts.configCommit = 300 * time.Millisecond
	answer := AcceptPendingFolder(id, "Vault", path, root, "")
	lifecycleTimeouts.configCommit = saved
	if answer != FolderAcceptNotConfirmedError() {
		t.Fatalf("AcceptPendingFolder(%s) = %q for an accept still queued, want %q", id, answer, FolderAcceptNotConfirmedError())
	}
	if !AcceptInFlight(id) {
		t.Fatalf("AcceptInFlight(%s) = false for an accept still queued", id)
	}
}

// drainTheQueue makes one more change and waits for it: the engine takes
// changes in order, so everything queued before it has been taken then.
func drainTheQueue(t *testing.T) {
	t.Helper()
	saved := lifecycleTimeouts.configCommit
	lifecycleTimeouts.configCommit = 30 * time.Second
	defer func() { lifecycleTimeouts.configCommit = saved }()
	mu.Lock()
	defer mu.Unlock()
	err := commitConfigLocked(func(c *config.Configuration) {
		c.Options.MaxRecvKbps++
	})
	if err != nil {
		t.Fatalf("a change after the queued ones: %v", err)
	}
}

func configuredPath(t *testing.T, id string) (string, bool) {
	t.Helper()
	mu.Lock()
	defer mu.Unlock()
	f, ok := stCfg.Folder(id)
	return f.Path, ok
}

func countFolders(t *testing.T, id string) int {
	t.Helper()
	mu.Lock()
	defer mu.Unlock()
	n := 0
	for _, f := range stCfg.RawCopy().Folders {
		if f.ID == id {
			n++
		}
	}
	return n
}

// An accept still queued when the bridge's wait ends is told apart from a
// refusal: it lands once the change before it is through. Until then a
// second accept of the same share — also into another folder — gets the
// same answer and creates and queues nothing, so the share is configured
// once, where the first accept put it. The share counts as in flight until
// the engine has taken the change, and not after.
func TestIssue341_AnAcceptQueuedBehindAnotherChangeIsToldApartAndNotSentTwice(t *testing.T) {
	const id = "issue341-queued-accept"
	configDir, root := startEngineForAccepts(t)
	held := holdTheQueueWithARemoval(t, configDir)
	defer overrideLifecycleTimeouts(t)()

	first := filepath.Join(root, "Vault")
	queueAnAccept(t, id, first, root)
	if _, ok := configuredPath(t, id); ok {
		t.Fatal("the share is configured although its accept was still queued")
	}

	other := filepath.Join(root, "Other")
	lifecycleTimeouts.configCommit = 300 * time.Millisecond
	if answer := AcceptPendingFolder(id, "Other", other, root, ""); answer != FolderAcceptNotConfirmedError() {
		t.Fatalf("a second AcceptPendingFolder() = %q while the first is queued, want %q", answer, FolderAcceptNotConfirmedError())
	}
	if _, err := os.Stat(other); !os.IsNotExist(err) {
		t.Fatalf("the second accept made its folder (%v): it got past the guard", err)
	}

	held.let()
	drainTheQueue(t)
	if path, ok := configuredPath(t, id); !ok || path != first {
		t.Fatalf("the share is configured at %q (%v), want the first accept's %q", path, ok, first)
	}
	if n := countFolders(t, id); n != 1 {
		t.Fatalf("the share is configured %d times, want once", n)
	}
	// The engine clears the entry on the accept's own commit goroutine, after
	// its change is in; draining the queue with a later change does not wait
	// for that goroutine.
	waitFor(t, "the landed accept to leave the queue", 10*time.Second, func() bool {
		return !AcceptInFlight(id)
	})
	if answer := AcceptPendingFolder(id, "Vault", first, root, ""); answer != "folder already exists" {
		t.Fatalf("AcceptPendingFolder() once it landed = %q, want %q", answer, "folder already exists")
	}
}

// The floors that keep two folders out of one directory count a queued
// accept as a folder (#341, decision 001): another share accepted into its
// folder — merge consent or not —, a folder added in, at or around it, and a
// repair onto it are all refused with the refusal a configured folder gets.
// Without that, both would land in one directory, and only the launch
// shield would see it at the next start.
func TestIssue341_AQueuedAcceptsFolderIsTakenByEveryOverlapFloor(t *testing.T) {
	const queued = "issue341-queued"
	configDir, root := startEngineForAccepts(t)
	// A folder whose directory is moved below, for the repair: its marker
	// moves with it and keeps its file number, so only the overlap is left
	// to refuse the repair.
	const moved = "issue341-moved"
	ownDir := filepath.Join(configDir, "moved")
	if errMsg := AddFolder(moved, "Moved", ownDir); errMsg != "" {
		t.Fatalf("AddFolder(moved) = %q", errMsg)
	}
	waitFor(t, "the moved folder's marker", 10*time.Second, func() bool {
		folder, _ := configuredFolder(moved)
		_, err := os.Stat(folderMarkerPath(folder, ownDir))
		return err == nil
	})
	held := holdTheQueueWithARemoval(t, configDir)
	defer overrideLifecycleTimeouts(t)()

	target := filepath.Join(root, "Vault")
	queueAnAccept(t, queued, target, root)

	t.Run("an accept of another share", func(t *testing.T) {
		for _, consent := range []string{"", target} {
			got := AcceptPendingFolder("issue341-second", "Vault", target, root, consent)
			if want := folderPathOverlapError(target, target); got != want {
				t.Errorf("AcceptPendingFolder(another share, merge consent %q) into a queued accept's folder = %q, want %q", consent, got, want)
			}
		}
		if AcceptInFlight("issue341-second") {
			t.Error("the refused accept was queued")
		}
	})

	t.Run("a folder added", func(t *testing.T) {
		for _, path := range []string{target, filepath.Join(target, "Inner"), root} {
			got := AddFolder("issue341-added", "Added", path)
			if want := folderPathOverlapError(target, path); got != want || want == "" {
				t.Errorf("AddFolder at %q beside a queued accept's %q = %q, want %q", path, target, got, want)
			}
		}
		if got := AddFolder(queued, "Vault", filepath.Join(configDir, "elsewhere")); got != "folder already exists" {
			t.Errorf("AddFolder of the queued accept's own share = %q, want %q", got, "folder already exists")
		}
	})

	t.Run("a repair", func(t *testing.T) {
		inside := filepath.Join(target, "Moved")
		if err := os.Rename(ownDir, inside); err != nil {
			t.Fatal(err)
		}
		if got := SetFolderPath(moved, inside); got != FolderPathOverlapError() {
			t.Errorf("SetFolderPath into a queued accept's folder = %q, want %q", got, FolderPathOverlapError())
		}
		if path, _ := configuredPath(t, moved); path != ownDir {
			t.Errorf("the refused repair moved the folder to %q", path)
		}
		// Moved back: the queued accept lands only in a folder that is still
		// empty, as it was when the accept was checked (#517).
		if err := os.Rename(inside, ownDir); err != nil {
			t.Fatal(err)
		}
	})

	// Judged by where a path leads, as a configured folder's path is
	// (decision 102): a link in the selected folder to the queued accept's
	// folder is that folder, and a path through it is inside it.
	t.Run("through a link", func(t *testing.T) {
		alias := filepath.Join(root, "Alias")
		issue441Link(t, target, alias)
		defer os.Remove(alias)
		for _, consent := range []string{"", alias} {
			if got := AcceptPendingFolder("issue341-linked", "Alias", alias, root, consent); got != issue441Same {
				t.Errorf("AcceptPendingFolder(merge consent %q) through a link to a queued accept's folder = %q, want %q", consent, got, issue441Same)
			}
		}
		if AcceptInFlight("issue341-linked") {
			t.Error("the refused accept was queued")
		}
		if got := AddFolder("issue341-linked", "Alias", filepath.Join(alias, "Inner")); got != issue441Inside {
			t.Errorf("AddFolder through a link into a queued accept's folder = %q, want %q", got, issue441Inside)
		}
	})

	// The new path is one place for the whole call (decision 102): with an
	// accept queued it is looked up once, not once more for each queued
	// accept it is held against.
	t.Run("the new path is looked up once", func(t *testing.T) {
		dir := filepath.Join(root, "Once")
		issue441Mkdir(t, dir)
		counts := issue441CountResolutions(t)
		queueAnAccept(t, "issue341-once", dir, root)
		handle, walk := counts["handle "+dir], counts["walk "+dir]
		if handle > 1 || walk > 1 || handle+walk == 0 {
			t.Errorf("with an accept queued, the new path was looked up %d times by the handle and %d times by the walk, want at most once each and at least once", handle, walk)
		}
	})

	held.let()
	drainTheQueue(t)
	if n := len(configuredFolderIDs(t)); n != 3 {
		t.Fatalf("%d folders configured once the queue drained, want the two queued accepts' and the moved one", n)
	}
}

func configuredFolder(id string) (config.FolderConfiguration, bool) {
	mu.Lock()
	defer mu.Unlock()
	return stCfg.Folder(id)
}

// Only a folder at the accept's own path is the accept: a second accept of
// the same share that got past the guard in the instant between the engine
// taking the first one and the swap is refused by the engine as a duplicate,
// and must not be answered as if it had landed where it asked. The instant
// cannot be hit on purpose, so the test clears the record by hand to stand
// for it. The change ahead goes through only once the second accept has
// passed every check before its commit: its answer then comes from the
// reads after the commit, which is where the path is compared.
func TestIssue341_ADuplicateTheEngineRefusedIsNotTakenForTheAccept(t *testing.T) {
	const id = "issue341-duplicate"
	configDir, root := startEngineForAccepts(t)
	held := holdTheQueueWithARemoval(t, configDir)
	defer overrideLifecycleTimeouts(t)()

	first := filepath.Join(root, "Vault")
	queueAnAccept(t, id, first, root)
	foldersInFlightMu.Lock()
	engine := foldersInFlightEngine
	foldersInFlightMu.Unlock()
	clearInFlight(id, engine)

	savedMarked, savedReads := acceptMarkedInFlight, acceptReadsMade
	t.Cleanup(func() { acceptMarkedInFlight, acceptReadsMade = savedMarked, savedReads })
	acceptMarkedInFlight = func(string) { held.let() }
	readsMade := false
	acceptReadsMade = func(string) { readsMade = true }

	lifecycleTimeouts.configCommit = 20 * time.Second
	second := filepath.Join(root, "Other")
	got := AcceptPendingFolder(id, "Other", second, root, "")
	if !readsMade {
		t.Fatalf("the duplicate accept was answered %q by a check before its commit: the path is never compared", got)
	}
	if got != "folder already exists" {
		t.Fatalf("the duplicate accept = %q, want %q: the first accept's folder was taken for it", got, "folder already exists")
	}
	if path, _ := configuredPath(t, id); path != first {
		t.Fatalf("the share is configured at %q, want the first accept's %q", path, first)
	}
}

// The engine takes an accept into its configuration first and then waits
// for its services. An accept that reached the configuration before the
// wait ended is accepted, whatever the services still do.
func TestIssue341_AnAcceptAppliedBeforeTheWaitEndsIsAccepted(t *testing.T) {
	const id = "issue341-applied-accept"
	configDir, root := startEngineForAccepts(t)
	held := newHeldCommitter(addsFolder(id))
	subscribeHeld(t, held)
	defer overrideLifecycleTimeouts(t)()
	lifecycleTimeouts.configCommit = 300 * time.Millisecond

	path := filepath.Join(root, "Vault")
	answer := AcceptPendingFolder(id, "Vault", path, root, "")
	select {
	case <-held.entered:
	default:
		t.Fatal("the accept's commit was not under way when the bridge answered")
	}
	if answer != "" {
		t.Fatalf("AcceptPendingFolder() = %q for an accept already in the configuration, want success", answer)
	}
	if !issue302Persisted(configDir, id) {
		t.Error("AcceptPendingFolder() answered the accept done while config.xml did not name it (#465)")
	}
	if got, ok := configuredPath(t, id); !ok || got != path {
		t.Fatalf("configured at %q (%v), want %q", got, ok, path)
	}
	if AcceptInFlight(id) {
		t.Fatal("an accept already in the configuration still counts as in flight")
	}
	held.let()
}

// An accept the engine takes in the instant the bridge's wait ended is
// answered as accepted, and it is on disk when that answer comes (#465,
// decision 096). The engine's writer for late changes is held here, so only
// the accept's own write can have written it.
func TestIssue341_AnAcceptTakenAsTheWaitEndsIsOnDiskWhenAnswered(t *testing.T) {
	const id = "issue341-taken-as-the-wait-ends"
	configDir, root := startEngineForAccepts(t)
	held := issue465HoldTheConfigurationLoop(t)

	mu.Lock()
	cfg, writes := stCfg, stConfigWrites
	mu.Unlock()
	writes.mu.Lock()
	writerHeld := true
	letWriter := func() {
		if writerHeld {
			writerHeld = false
			writes.mu.Unlock()
		}
	}
	defer letWriter()

	saved := commitDeadlinePassed
	t.Cleanup(func() { commitDeadlinePassed = saved })
	commitDeadlinePassed = func() {
		held.let()
		issue465Poll(t, "the accept to land as the wait ends", 10*time.Second, func() bool {
			_, landed := cfg.Folder(id)
			return landed
		})
	}

	defer overrideLifecycleTimeouts(t)()
	lifecycleTimeouts.configCommit = 300 * time.Millisecond
	path := filepath.Join(root, "Vault")
	answer := AcceptPendingFolder(id, "Vault", path, root, "")
	onDisk := issue302Persisted(configDir, id)
	letWriter()
	if answer != "" {
		t.Fatalf("AcceptPendingFolder() = %q for an accept taken as the wait ended, want success", answer)
	}
	if !onDisk {
		t.Fatal("AcceptPendingFolder() answered the accept done while config.xml did not name it")
	}
	if AcceptInFlight(id) {
		t.Fatal("an accept the engine took still counts as in flight")
	}
}

// After a wait that ended first, the bridge reads whether the accept is still
// queued before it reads the configuration. An accept the engine takes in the
// instant between the two reads is then found configured and answered as
// accepted, on disk. Read the other way round, it was answered with the
// timed-out commit, the failure #341 is about, for a vault that is configured.
func TestIssue341_AnAcceptTakenBetweenTheAnswersTwoReadsIsAccepted(t *testing.T) {
	const id = "issue341-taken-between-the-reads"
	configDir, root := startEngineForAccepts(t)
	held := holdTheQueueWithARemoval(t, configDir)
	defer overrideLifecycleTimeouts(t)()

	mu.Lock()
	cfg := stCfg
	mu.Unlock()
	saved := acceptReadsMade
	t.Cleanup(func() { acceptReadsMade = saved })
	ran, configuredBefore := false, false
	acceptReadsMade = func(folderID string) {
		if folderID != id || ran {
			return
		}
		ran = true
		_, configuredBefore = cfg.Folder(id)
		held.let()
		waitFor(t, "the engine to take the accept", 10*time.Second, func() bool {
			return !AcceptInFlight(id)
		})
	}

	lifecycleTimeouts.configCommit = 300 * time.Millisecond
	path := filepath.Join(root, "Vault")
	answer := AcceptPendingFolder(id, "Vault", path, root, "")
	if !ran {
		t.Fatal("the accept was answered without the reads after its commit")
	}
	if configuredBefore {
		t.Fatal("the accept was configured before the first read: the instant between the reads was not hit")
	}
	if answer != "" {
		t.Fatalf("AcceptPendingFolder() = %q for an accept the engine took between the two reads, want success", answer)
	}
	if !issue302Persisted(configDir, id) {
		t.Error("AcceptPendingFolder() answered the accept done while config.xml did not name it (#465)")
	}
	if got, ok := configuredPath(t, id); !ok || got != path {
		t.Fatalf("configured at %q (%v), want %q", got, ok, path)
	}
}

// A floor reads two lists, the accepts still queued and the configured
// folders, and the engine clears a queued accept only once it has swapped
// it into the configuration. An accept the engine takes between the two
// reads is in the list read second only if the queue is read first; read the
// other way round it is in neither, and a second folder gets into its
// directory. The hook lets the engine take the accept in that instant, for
// each floor that holds a path against the queue.
func TestIssue341_AnAcceptTakenBetweenAFloorsTwoReadsStillHoldsItsFolder(t *testing.T) {
	const queued = "issue341-lands-in-the-floor"
	cases := []struct {
		name string
		// call runs the floor once the accept is queued at target; want is
		// its answer with the accept counted.
		call func(t *testing.T, configDir, root, target string) (answer, want string)
	}{
		{"an accept of another share", func(t *testing.T, _, root, target string) (string, string) {
			return AcceptPendingFolder("issue341-second", "Vault", target, root, target), issue441Same
		}},
		{"a folder added inside", func(t *testing.T, _, _, target string) (string, string) {
			return AddFolder("issue341-added", "Added", filepath.Join(target, "Inner")), issue441Inside
		}},
		{"the same share added", func(t *testing.T, configDir, _, _ string) (string, string) {
			return AddFolder(queued, "Vault", filepath.Join(configDir, "elsewhere")), "folder already exists"
		}},
		{"a repair", func(t *testing.T, _, _, target string) (string, string) {
			// The folder's directory was moved into the queued accept's,
			// marker and all, so only the overlap is left to refuse it.
			return SetFolderPath("issue341-moved", filepath.Join(target, "Moved")), FolderPathOverlapError()
		}},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			configDir, root := startEngineForAccepts(t)
			ownDir := filepath.Join(configDir, "moved")
			if c.name == "a repair" {
				if errMsg := AddFolder("issue341-moved", "Moved", ownDir); errMsg != "" {
					t.Fatalf("AddFolder(moved) = %q", errMsg)
				}
				waitFor(t, "the moved folder's marker", 10*time.Second, func() bool {
					folder, _ := configuredFolder("issue341-moved")
					_, err := os.Stat(folderMarkerPath(folder, ownDir))
					return err == nil
				})
			}
			held := holdTheQueueWithARemoval(t, configDir)
			defer overrideLifecycleTimeouts(t)()
			target := filepath.Join(root, "Vault")
			consent := ""
			if c.name == "a repair" {
				// The folder's directory is moved into the accept's below: the
				// accept lands in a folder that got files only with a consent (#517).
				consent = target
			}
			issue517QueueAnAccept(t, queued, target, root, consent)
			if c.name == "a repair" {
				if err := os.Rename(ownDir, filepath.Join(target, "Moved")); err != nil {
					t.Fatal(err)
				}
			}

			mu.Lock()
			cfg := stCfg
			mu.Unlock()
			saved := queuedFoldersCopied
			t.Cleanup(func() { queuedFoldersCopied = saved })
			armed, ran, configuredBefore := true, false, false
			queuedFoldersCopied = func() {
				if !armed || ran {
					return
				}
				ran = true
				_, configuredBefore = cfg.Folder(queued)
				held.let()
				waitFor(t, "the engine to take the accept", 10*time.Second, func() bool {
					return !AcceptInFlight(queued)
				})
			}
			answer, want := c.call(t, configDir, root, target)
			armed = false
			if !ran {
				t.Fatal("the floor answered without reading the queue and the configuration")
			}
			if configuredBefore {
				t.Fatal("the accept was configured before the floor's first read: the instant between the reads was not hit")
			}
			if path, ok := configuredPath(t, queued); !ok || path != target {
				t.Fatalf("the accept the engine took is configured at %q (%v), want %q", path, ok, target)
			}
			if answer != want {
				t.Errorf("the floor = %q while the engine took the queued accept between its reads, want %q", answer, want)
			}
			drainTheQueue(t)
			ids := configuredFolderIDs(t)
			for _, id := range []string{"issue341-second", "issue341-added"} {
				if ids[id] {
					t.Errorf("%s is configured beside the accept whose folder it overlaps", id)
				}
			}
			if path, _ := configuredPath(t, queued); path != target {
				t.Errorf("the accept's folder was moved to %q", path)
			}
			if c.name == "a repair" {
				if path, _ := configuredPath(t, "issue341-moved"); path != ownDir {
					t.Errorf("the refused repair moved the folder to %q", path)
				}
			}
		})
	}
}

// The engine works through its queue while it stops and saves what it
// applied; a stop that ends before a queued accept is taken loses it. Here
// the queue is held through the stop, so the accept is lost: the next engine
// starts without it and without its record, and the share may be accepted
// again.
func TestIssue341_AnAcceptAStopNeverTookIsGoneWithThatEngine(t *testing.T) {
	const id = "issue341-lost-accept"
	configDir, root := startEngineForAccepts(t)
	holdTheQueueWithARemoval(t, configDir)
	defer overrideLifecycleTimeouts(t)()
	path := filepath.Join(root, "Vault")
	queueAnAccept(t, id, path, root)

	if errMsg := StopSyncthing(); errMsg != "" {
		t.Fatalf("StopSyncthing() = %q", errMsg)
	}
	if errMsg := StartSyncthing(configDir); errMsg != "" {
		t.Fatalf("StartSyncthing() again = %q", errMsg)
	}
	if AcceptInFlight(id) {
		t.Fatal("the new engine still counts an accept the last one never took")
	}
	if _, ok := configuredPath(t, id); ok {
		t.Fatal("the accept the stopped engine never took is configured")
	}
	if answer := AcceptPendingFolder(id, "Vault", path, root, ""); answer != "" {
		t.Fatalf("AcceptPendingFolder() on the new engine = %q, want success", answer)
	}
}

// The app reads the text from the bridge instead of keeping a copy, so the
// answer must be exactly what the export returns.
func TestIssue341_TheAcceptsAnswerIsTheExportedText(t *testing.T) {
	if FolderAcceptNotConfirmedError() != folderAcceptNotConfirmed || folderAcceptNotConfirmed == "" {
		t.Fatalf("FolderAcceptNotConfirmedError() = %q", FolderAcceptNotConfirmedError())
	}
}

// An accept's entry is cleared only by the engine it was queued in (#341).
// The commit's goroutine reports the accept taken after Modify returns, also
// after the bridge's wait ended, and a stop does not join it: run only after
// a stop, a start and a later accept of the same share, it would clear that
// later accept's entry, and the overlap floors would let another folder into
// the directory the later accept is still queued for.
func TestIssue341_AnEarlierEngineClearsNoLaterAcceptOfTheShare(t *testing.T) {
	const id = "issue341-later-engine"
	t.Cleanup(forgetFoldersInFlight)
	earlier := markInFlight(id, changeAccept, "/earlier/Vault")
	forgetFoldersInFlight() // the next start
	later := markInFlight(id, changeAccept, "/later/Vault")
	if later == earlier {
		t.Fatal("a start did not make the next engine another one")
	}

	clearInFlight(id, earlier)
	if queued, ok := copyQueuedFolders()[id]; !ok || queued.path != "/later/Vault" {
		t.Fatalf("after the earlier engine took its accept, the queue holds %q (%v) for the share, want the later accept's %q", queued.path, ok, "/later/Vault")
	}
	if !AcceptInFlight(id) {
		t.Fatal("the later accept no longer counts as queued after the earlier engine took its own")
	}

	clearInFlight(id, later)
	if AcceptInFlight(id) {
		t.Fatal("the accept still counts as queued after the engine it was queued in took it")
	}
}
