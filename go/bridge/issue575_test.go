package bridge

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/syncthing/syncthing/lib/config"
)

// A path repair or an add that Syncthing has not taken from its queue when
// the bridge's wait ends lands later. While it waits, its path is in no
// configuration, so the checks in the bridge that keep two folders out of one
// directory did not see it, and a share accepted with merge consent, a folder
// added, or another repair could be configured at, in or around the path it
// was headed for (#575). Since #341 a queued accept counts; these count too.

const (
	issue575Moved = "issue575-moved"
	issue575Other = "issue575-other"
)

// issue575Folder adds a folder at configDir/id, waits for its marker file and
// notes its record, as the app's path reconcile does, and returns its path.
func issue575Folder(t *testing.T, configDir, id string) string {
	t.Helper()
	dir := filepath.Join(configDir, id)
	if errMsg := AddFolder(id, id, dir); errMsg != "" {
		t.Fatalf("AddFolder(%s) = %q", id, errMsg)
	}
	waitForFolderMarkerFile(t, id)
	NoteFolderStorage()
	return dir
}

// issue575Move moves a directory the way a container move does: the same
// directory, marker and all, under another path.
func issue575Move(t *testing.T, from, to string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(to), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(from, to); err != nil {
		t.Fatal(err)
	}
}

// issue575QueueRepair asks for a repair while the queue is held and requires
// the answer for a repair still queued.
func issue575QueueRepair(t *testing.T, id, target string) {
	t.Helper()
	saved := lifecycleTimeouts.configCommit
	lifecycleTimeouts.configCommit = 300 * time.Millisecond
	answer := SetFolderPath(id, target)
	lifecycleTimeouts.configCommit = saved
	if answer != folderPathChangeNotConfirmed {
		t.Fatalf("SetFolderPath(%s) = %q while the queue is held, want %q", id, answer, folderPathChangeNotConfirmed)
	}
	if change, ok := inFlight(id); !ok || change != changeRepair {
		t.Fatalf("the repair of %s is not entered as queued", id)
	}
}

// issue575QueuedRepair starts an engine with issue575Moved, moves its
// directory to root/Vault, holds the queue and queues the repair there.
// prepare, when set, runs after the move and before the queue is held.
func issue575QueuedRepair(t *testing.T, prepare func(configDir, root, target string)) (configDir, root, target string, held *heldCommitter) {
	t.Helper()
	configDir, root = startEngineForAccepts(t)
	own := issue575Folder(t, configDir, issue575Moved)
	target = filepath.Join(root, "Vault")
	issue575Move(t, own, target)
	if prepare != nil {
		prepare(configDir, root, target)
	}
	held = holdTheQueueWithARemoval(t, configDir)
	t.Cleanup(overrideLifecycleTimeouts(t))
	issue575QueueRepair(t, issue575Moved, target)
	return configDir, root, target, held
}

// issue575OtherInside sets up issue575Other and moves its directory into
// dir/Other, so that only the overlap is left to refuse its repair there.
func issue575OtherInside(t *testing.T, configDir, dir string) {
	t.Helper()
	issue575Move(t, issue575Folder(t, configDir, issue575Other), filepath.Join(dir, "Other"))
}

// issue575ExpectNoTwoFoldersOverlap fails for every pair of configured
// folders at, in or around the same directory.
func issue575ExpectNoTwoFoldersOverlap(t *testing.T) {
	t.Helper()
	mu.Lock()
	folders := stCfg.RawCopy().Folders
	mu.Unlock()
	for i := range folders {
		for j := i + 1; j < len(folders); j++ {
			if msg := newPlace(folders[i].Path).overlapWith(folders[j].Path); msg != "" {
				t.Errorf("%s at %q and %s at %q are both configured: %s", folders[i].ID, folders[i].Path, folders[j].ID, folders[j].Path, msg)
			}
		}
	}
}

type issue575Case struct {
	name string
	// prepare runs before the queue is held, call once the change is queued
	// at target; want is call's answer with the queued change counted.
	prepare func(t *testing.T, configDir, root, target string)
	call    func(t *testing.T, configDir, root, target string) (answer, want string)
}

// A repair still queued into root/Vault takes that path for every check:
// the share, the folder or the other repair is refused, nothing is queued for
// it, and once the queue is through no two folders overlap.
func TestIssue575_AQueuedRepairsPathIsTakenByEveryFloor(t *testing.T) {
	cases := []issue575Case{
		{name: "an accept with merge consent", call: func(t *testing.T, _, root, target string) (string, string) {
			return AcceptPendingFolder("issue575-share", "Vault", target, root, target), issue441Same
		}},
		{name: "an accept without consent", call: func(t *testing.T, _, root, target string) (string, string) {
			return AcceptPendingFolder("issue575-share", "Vault", target, root, ""), issue441Same
		}},
		{name: "a folder added there", call: func(t *testing.T, _, _, target string) (string, string) {
			return AddFolder("issue575-added", "Added", target), issue441Same
		}},
		{name: "a folder added inside", call: func(t *testing.T, _, _, target string) (string, string) {
			return AddFolder("issue575-added", "Added", filepath.Join(target, "Inner")), issue441Inside
		}},
		{name: "a folder added around", call: func(t *testing.T, _, root, _ string) (string, string) {
			return AddFolder("issue575-added", "Added", root), issue441Around
		}},
		{name: "another folder's repair inside", prepare: func(t *testing.T, configDir, _, target string) {
			issue575OtherInside(t, configDir, target)
		}, call: func(t *testing.T, _, _, target string) (string, string) {
			return SetFolderPath(issue575Other, filepath.Join(target, "Other")), FolderPathOverlapError()
		}},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			var prepare func(configDir, root, target string)
			if c.prepare != nil {
				prepare = func(configDir, root, target string) { c.prepare(t, configDir, root, target) }
			}
			configDir, root, target, held := issue575QueuedRepair(t, prepare)
			lifecycleTimeouts.configCommit = 300 * time.Millisecond
			answer, want := c.call(t, configDir, root, target)
			if answer != want {
				t.Errorf("with a repair queued into %q, the check = %q, want %q", target, answer, want)
			}
			held.let()
			drainTheQueue(t)
			if path, _ := configuredPath(t, issue575Moved); path != target {
				t.Errorf("the queued repair put the folder at %q, want %q", path, target)
			}
			ids := configuredFolderIDs(t)
			for _, id := range []string{"issue575-share", "issue575-added"} {
				if ids[id] {
					t.Errorf("%s is configured beside the repaired folder", id)
				}
			}
			issue575ExpectNoTwoFoldersOverlap(t)
		})
	}
}

// An add still queued at root/Fresh takes that path the same way, and its
// folder ID too.
func TestIssue575_AQueuedAddsPathIsTakenByEveryFloor(t *testing.T) {
	const added = "issue575-added"
	cases := []issue575Case{
		{name: "an accept with merge consent", call: func(t *testing.T, _, root, target string) (string, string) {
			return AcceptPendingFolder("issue575-share", "Vault", target, root, target), issue441Same
		}},
		{name: "an accept without consent", call: func(t *testing.T, _, root, target string) (string, string) {
			return AcceptPendingFolder("issue575-share", "Vault", target, root, ""), issue441Same
		}},
		{name: "a folder added inside", call: func(t *testing.T, _, _, target string) (string, string) {
			return AddFolder("issue575-inner", "Inner", filepath.Join(target, "Inner")), issue441Inside
		}},
		{name: "the same folder added again", call: func(t *testing.T, configDir, _, _ string) (string, string) {
			return AddFolder(added, "Added", filepath.Join(configDir, "elsewhere")), "folder already exists"
		}},
		{name: "a share of the same ID accepted", call: func(t *testing.T, _, root, _ string) (string, string) {
			return AcceptPendingFolder(added, "Vault", filepath.Join(root, "Other"), root, ""), "folder already exists"
		}},
		{name: "another folder's repair inside", prepare: func(t *testing.T, configDir, _, _ string) {
			issue575Folder(t, configDir, issue575Other)
		}, call: func(t *testing.T, configDir, _, target string) (string, string) {
			issue575Move(t, filepath.Join(configDir, issue575Other), filepath.Join(target, "Other"))
			return SetFolderPath(issue575Other, filepath.Join(target, "Other")), FolderPathOverlapError()
		}},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			configDir, root := startEngineForAccepts(t)
			target := filepath.Join(root, "Fresh")
			if c.prepare != nil {
				c.prepare(t, configDir, root, target)
			}
			held := holdTheQueueWithARemoval(t, configDir)
			t.Cleanup(overrideLifecycleTimeouts(t))
			lifecycleTimeouts.configCommit = 300 * time.Millisecond
			if answer := AddFolder(added, "Added", target); !strings.HasPrefix(answer, "modify config: ") {
				t.Fatalf("AddFolder() = %q while the queue is held, want the timed-out commit", answer)
			}
			answer, want := c.call(t, configDir, root, target)
			if answer != want {
				t.Errorf("with an add queued at %q, the check = %q, want %q", target, answer, want)
			}
			held.let()
			drainTheQueue(t)
			if path, _ := configuredPath(t, added); path != target {
				t.Errorf("the queued add is at %q, want %q", path, target)
			}
			ids := configuredFolderIDs(t)
			for _, id := range []string{"issue575-share", "issue575-inner"} {
				if ids[id] {
					t.Errorf("%s is configured beside the added folder", id)
				}
			}
			issue575ExpectNoTwoFoldersOverlap(t)
		})
	}
}

// A second repair of a folder whose repair is still queued is answered at
// once and queues nothing: queued behind the first, it could move the folder
// again, and its entry would replace the first one's in the checks.
func TestIssue575_ASecondRepairWhileOneIsQueuedQueuesNothing(t *testing.T) {
	_, _, target, held := issue575QueuedRepair(t, nil)
	lifecycleTimeouts.configCommit = 5 * time.Second
	mu.Lock()
	commits := stConfigCommits
	mu.Unlock()
	began := time.Now()
	answer := SetFolderPath(issue575Moved, target)
	took := time.Since(began)
	mu.Lock()
	after := stConfigCommits
	mu.Unlock()
	if after != commits {
		t.Errorf("the second repair was handed to Syncthing (%d commits, was %d)", after, commits)
	}
	if took > time.Second {
		t.Errorf("the second repair waited %s for Syncthing", took)
	}
	if answer != folderPathChangeNotConfirmed {
		t.Errorf("the second repair = %q while the first is queued, want %q", answer, folderPathChangeNotConfirmed)
	}
	held.let()
	drainTheQueue(t)
	if path, _ := configuredPath(t, issue575Moved); path != target {
		t.Errorf("the folder is at %q, want %q", path, target)
	}
}

// A floor reads the queued changes first and the configuration second; a
// repair Syncthing takes between the two reads is in the configuration then,
// and the floor still holds its path.
func TestIssue575_ARepairTakenBetweenAFloorsTwoReadsIsSeen(t *testing.T) {
	_, root, target, held := issue575QueuedRepair(t, nil)
	mu.Lock()
	cfg := stCfg
	mu.Unlock()
	saved := queuedFoldersCopied
	t.Cleanup(func() { queuedFoldersCopied = saved })
	ran, configuredBefore := false, false
	queuedFoldersCopied = func() {
		if ran {
			return
		}
		ran = true
		f, _ := cfg.Folder(issue575Moved)
		configuredBefore = f.Path == target
		held.let()
		waitFor(t, "Syncthing to take the repair", 10*time.Second, func() bool {
			_, queued := inFlight(issue575Moved)
			return !queued
		})
	}
	answer := AcceptPendingFolder("issue575-share", "Vault", target, root, target)
	queuedFoldersCopied = saved
	if !ran || configuredBefore {
		t.Fatalf("the instant between the floor's reads was not hit (hook ran %v, repaired before %v)", ran, configuredBefore)
	}
	if answer != issue441Same {
		t.Errorf("the accept = %q while Syncthing took the repair between the floor's reads, want %q", answer, issue441Same)
	}
	drainTheQueue(t)
	issue575ExpectNoTwoFoldersOverlap(t)
}

// issue575RefusingRepair refuses every change of its folder's path, the way
// Syncthing refuses a configuration it cannot take.
type issue575RefusingRepair struct{ id string }

func (r issue575RefusingRepair) VerifyConfiguration(from, to config.Configuration) error {
	before, _, _ := from.Folder(r.id)
	after, _, _ := to.Folder(r.id)
	if before.Path != after.Path {
		return errors.New("issue575 refuses this repair")
	}
	return nil
}

func (issue575RefusingRepair) CommitConfiguration(_, _ config.Configuration) bool { return true }

func (issue575RefusingRepair) String() string { return "issue575-refusing-repair" }

// A repair leaves the floors once Syncthing has taken it: landed, its folder
// is configured at the path; refused, nothing holds the path and the folder
// can be repaired again.
func TestIssue575_ARepairLeavesTheFloorsOnceTaken(t *testing.T) {
	t.Run("landed", func(t *testing.T) {
		_, _, target, held := issue575QueuedRepair(t, nil)
		held.let()
		drainTheQueue(t)
		if _, queued := inFlight(issue575Moved); queued {
			t.Fatal("the repair still counts as queued after it landed")
		}
		if answer := SetFolderPath(issue575Moved, target); answer != "" {
			t.Errorf("SetFolderPath() at the path the repair landed at = %q, want the no-op", answer)
		}
	})
	t.Run("refused by Syncthing", func(t *testing.T) {
		var verifier issue575RefusingRepair
		configDir, _, target, held := issue575QueuedRepair(t, func(string, string, string) {
			mu.Lock()
			cfg := stCfg
			mu.Unlock()
			verifier = issue575RefusingRepair{id: issue575Moved}
			cfg.Subscribe(verifier)
			t.Cleanup(func() { cfg.Unsubscribe(verifier) })
		})
		held.let()
		drainTheQueue(t)
		if _, queued := inFlight(issue575Moved); queued {
			t.Fatal("the repair still counts as queued after Syncthing refused it")
		}
		if path, _ := configuredPath(t, issue575Moved); path != filepath.Join(configDir, issue575Moved) {
			t.Fatalf("the refused repair moved the folder to %q", path)
		}
		mu.Lock()
		stCfg.Unsubscribe(verifier)
		mu.Unlock()
		if answer := SetFolderPath(issue575Moved, target); answer != "" {
			t.Errorf("a repair after the refused one = %q, want it to land", answer)
		}
	})
}

// A repair's or an add's entry is cleared only by the engine it was queued
// in, as an accept's is (#341).
func TestIssue575_AnEarlierEngineClearsNoLaterRepairOrAdd(t *testing.T) {
	t.Cleanup(forgetFoldersInFlight)
	for _, change := range []folderChange{changeRepair, changeAdd} {
		const id = "issue575-later-engine"
		earlier := markInFlight(id, change, "/earlier/Vault")
		forgetFoldersInFlight() // the next start
		later := markInFlight(id, change, "/later/Vault")
		clearInFlight(id, earlier)
		if queued, ok := copyQueuedFolders()[id]; !ok || queued.path != "/later/Vault" {
			t.Fatalf("change %d: after the earlier engine took its change, the queue holds %q (%v), want %q", change, queued.path, ok, "/later/Vault")
		}
		clearInFlight(id, later)
		if _, ok := inFlight(id); ok {
			t.Fatalf("change %d still counts as queued after the engine it was queued in took it", change)
		}
	}
}

// AcceptInFlight answers for accepts only: the app keeps a share waiting by
// it, and a repair or an add of the same ID is no accept of that share.
func TestIssue575_AcceptInFlightSaysNothingOfRepairsOrAdds(t *testing.T) {
	_, root, _, held := issue575QueuedRepair(t, nil)
	lifecycleTimeouts.configCommit = 300 * time.Millisecond
	added := filepath.Join(root, "Fresh")
	if answer := AddFolder("issue575-added", "Added", added); !strings.HasPrefix(answer, "modify config: ") {
		t.Fatalf("AddFolder() = %q while the queue is held", answer)
	}
	for id, want := range map[string]folderChange{issue575Moved: changeRepair, "issue575-added": changeAdd} {
		if change, ok := inFlight(id); !ok || change != want {
			t.Errorf("%s is not entered as queued with its kind", id)
		}
		if AcceptInFlight(id) {
			t.Errorf("AcceptInFlight(%s) = true for a queued repair or add", id)
		}
	}
	held.let()
	drainTheQueue(t)
}

// A repair is checked when it is queued and not again when Syncthing takes
// it. Here the directory at its target is replaced, before the take, by an
// earlier copy of the vault that carries its marker. The repair lands, and
// Syncthing's check of a live folder's directory (decision 084) refuses the
// copy: nothing in it is synced, and the peer keeps every note.
func TestIssue575_ALateRepairIntoAReplacedDirectorySyncsNothing(t *testing.T) {
	if testing.Short() {
		t.Skip("real peer process; skipped in -short")
	}
	rig, earlier := issue329Rig(t)
	defer StopSyncthing()
	NoteFolderStorage()
	record, found := issue315Record(t, issue315FolderID)
	if !found || !record.Strict || record.Stfolder == 0 {
		t.Fatalf("the vault's record is %+v (found %v), want one that holds Syncthing to its directory", record, found)
	}

	container := filepath.Join(rig.configDir, "selected-1-after-the-move")
	issue575Move(t, filepath.Dir(rig.own), container)
	moved := filepath.Join(container, "Vault")
	held := holdTheQueueWithARemoval(t, rig.configDir)
	defer overrideLifecycleTimeouts(t)()
	issue575QueueRepair(t, issue315FolderID, moved)

	aside := filepath.Join(rig.configDir, "recently-deleted", "Vault")
	issue575Move(t, moved, aside)
	issue575Move(t, earlier, moved)
	held.let()
	waitFor(t, "the queued repair to land", 30*time.Second, func() bool {
		path, _ := configuredPath(t, issue315FolderID)
		return path == moved
	})
	rig.expectCopyRefused(t)
	// What the app does next: a path reconcile notes the records and rescans.
	NoteFolderStorage()
	if after, _ := issue315Record(t, issue315FolderID); after != record {
		t.Fatalf("the record followed the copy: %+v, was %+v", after, record)
	}
	RescanFolder(issue315FolderID)
	rig.expectPeerWhole(t, 10*time.Second)
	for name, want := range issue329Synced() {
		if got, err := os.ReadFile(filepath.Join(aside, name)); err != nil || string(got) != want {
			t.Errorf("the vault's own directory lost %s (read error: %v)", name, err)
		}
	}
}

// Here the vault's own directory moves back to its old path before Syncthing
// takes the repair. The repair lands at a path where nothing is: Syncthing
// makes no directory there and syncs nothing, and the next path reconcile
// re-points the folder at its own directory, because the path it is
// configured at is gone (decision 003).
func TestIssue575_ALateRepairAfterTheVaultCameBackSyncsNothingElsewhere(t *testing.T) {
	if testing.Short() {
		t.Skip("real peer process; skipped in -short")
	}
	rig := newIssue315Rig(t)
	defer StopSyncthing()
	NoteFolderStorage()
	peerWhole := func() bool {
		kept, _ := rig.peerFile(t, "kept.md")
		edited, _ := rig.peerFile(t, "edited.md")
		return kept == "# Kept\n\nnever touched again\n" && edited == issue315NoteV1
	}

	container := filepath.Join(rig.configDir, "selected-1-after-the-move")
	issue575Move(t, filepath.Dir(rig.own), container)
	moved := filepath.Join(container, "Vault")
	held := holdTheQueueWithARemoval(t, rig.configDir)
	defer overrideLifecycleTimeouts(t)()
	issue575QueueRepair(t, issue315FolderID, moved)

	issue575Move(t, container, filepath.Dir(rig.own))
	held.let()
	waitFor(t, "the queued repair to land", 30*time.Second, func() bool {
		path, _ := configuredPath(t, issue315FolderID)
		return path == moved
	})
	waitFor(t, "the folder to stop at the path that is gone", 60*time.Second, func() bool {
		return issue329Status(t, issue315FolderID).ErrorReason == "folder_path_missing"
	})
	if waitForCondition(5*time.Second, func() bool { return !peerWhole() }) {
		t.Fatal("the peer lost a note after the late repair")
	}
	if _, err := os.Lstat(container); !os.IsNotExist(err) {
		t.Fatalf("something was made at the path the late repair left (Lstat: %v)", err)
	}

	if errMsg := SetFolderPath(issue315FolderID, rig.own); errMsg != "" {
		t.Fatalf("the repair back to the vault's own directory = %q", errMsg)
	}
	const after = "# After\n\nwritten on the peer after the repair\n"
	rig.writePeer(t, "after.md", after)
	rig.peer.scanAndSettle(t, issue315FolderID)
	rig.waitBridgeHolds(t, rig.own, map[string]string{
		"kept.md": "# Kept\n\nnever touched again\n", "edited.md": issue315NoteV1, "after.md": after,
	})
	if !peerWhole() {
		t.Fatal("the peer lost a note after the repair back")
	}
}
