package bridge

import (
	"bufio"
	"bytes"
	"encoding/json"
	"encoding/xml"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"testing"
	"time"

	"github.com/syncthing/syncthing/lib/config"
	"github.com/syncthing/syncthing/lib/protocol"
	"github.com/syncthing/syncthing/lib/syncthing"
)

// Every change the bridge makes to the engine's configuration goes through
// commitConfigLocked, and the bridge answers once the engine has the change.
// config.xml, the file the next start loads, used to be written only by the
// configuration wrapper's five-second timer and at a stop (#302). An app
// that ends in those seconds — closed in the app switcher, or ended by iOS,
// neither of which stops the engine — starts the next time from a file
// without the change (#465).

const (
	issue465Peer     = "MFZWI3D-BONSGYC-YLTMRWG-C43ENR5-QXGZDMM-FZWI3DP-BONSGYY-LTMRWAD"
	issue465Removed  = "issue465-removed"
	issue465Accepted = "issue465-accepted"
	issue465Added    = "issue465-added"
)

// Each call is followed at once by a read of config.xml: no stop, no sleep,
// no poll. What the bridge reported as done must be what the next start
// loads.
func TestIssue465_EachChangeIsInConfigXMLWhenTheCallReturns(t *testing.T) {
	configDir := testConfigDir(t)
	root := filepath.Join(configDir, "Vaults")
	// The vault this test removes is on disk before the test begins: a
	// removal of a vault that never reached the file proves nothing.
	issue465StartWithVaultOnDisk(t, configDir, issue465Removed, filepath.Join(root, "Kept"))
	issue465OfferFrom(t, issue465Peer)

	lacking := 0
	expect := func(step string, holds func(issue465OnDisk) bool) {
		t.Helper()
		onDisk, err := issue465ReadConfigXML(configDir)
		if err != nil || !holds(onDisk) {
			lacking++
			t.Errorf("%s: config.xml lacked the change when the call returned (read error: %v)", step, err)
		}
	}

	if errMsg := AddDevice(issue465Peer, "Peer"); errMsg != "" {
		t.Fatalf("AddDevice() = %q", errMsg)
	}
	expect("AddDevice", func(d issue465OnDisk) bool { return d.devices[issue465Peer] })

	if errMsg := AddFolder(issue465Added, "Vault", filepath.Join(root, "Added")); errMsg != "" {
		t.Fatalf("AddFolder() = %q", errMsg)
	}
	expect("AddFolder", func(d issue465OnDisk) bool { _, ok := d.folders[issue465Added]; return ok })

	if errMsg := AcceptPendingFolder(issue465Accepted, "Shared", filepath.Join(root, "Shared"), root, false); errMsg != "" {
		t.Fatalf("AcceptPendingFolder() = %q", errMsg)
	}
	expect("AcceptPendingFolder", func(d issue465OnDisk) bool {
		f, ok := d.folders[issue465Accepted]
		return ok && f.devices[issue465Peer]
	})

	// The launch shield pauses a folder once and records that it did (#45):
	// a pause that is not on disk runs the folder again at the next start,
	// and the record keeps the shield from pausing it a second time.
	if errMsg := SetFolderPaused(issue465Accepted, true); errMsg != "" {
		t.Fatalf("SetFolderPaused() = %q", errMsg)
	}
	expect("SetFolderPaused", func(d issue465OnDisk) bool { return d.folders[issue465Accepted].paused })

	if errMsg := RemoveFolder(issue465Removed); errMsg != "" {
		t.Fatalf("RemoveFolder() = %q", errMsg)
	}
	expect("RemoveFolder", func(d issue465OnDisk) bool { _, ok := d.folders[issue465Removed]; return !ok })

	if lacking > 0 {
		t.Logf("%d of 5 calls returned before config.xml held their change", lacking)
	}
}

// The way an app ends when it is closed in the app switcher or ended by
// iOS: no stop, the process is killed. The next start loads config.xml and
// drops the database of every folder it does not name. A vault removed and
// a share accepted just before the kill must come back as the bridge
// answered them: the removed one not configured, the accepted one
// configured with the index it had and shared with the device that offered
// it.
func TestIssue465_AKillRightAfterTheAnswersKeepsWhatTheBridgeAnswered(t *testing.T) {
	if os.Getenv(issue465ChildEnv) != "" {
		configDir := os.Getenv(issue465DirEnv)
		root := filepath.Join(configDir, "Vaults")
		issue465StartWithVaultOnDisk(t, configDir, issue465Removed, filepath.Join(root, "Kept"))
		removedIndex := issue465IndexID(t, issue465Removed)
		// A share is offered by a device this one knows.
		if errMsg := AddDevice(issue465Peer, "Peer"); errMsg != "" {
			t.Fatalf("AddDevice() = %q", errMsg)
		}
		issue465OfferFrom(t, issue465Peer)
		if errMsg := AcceptPendingFolder(issue465Accepted, "Shared", filepath.Join(root, "Shared"), root, false); errMsg != "" {
			t.Fatalf("AcceptPendingFolder() = %q", errMsg)
		}
		issue465IndexNote(t, issue465Accepted, filepath.Join(root, "Shared"))
		acceptedIndex := issue465IndexID(t, issue465Accepted)
		if errMsg := RemoveFolder(issue465Removed); errMsg != "" {
			t.Fatalf("RemoveFolder() = %q", errMsg)
		}
		issue465Say("removed-index", removedIndex.String())
		issue465Say("accepted-index", acceptedIndex.String())
		issue465ReadyToDie()
	}

	configDir := testConfigDir(t)
	said := issue465KillChildWhenReady(t, "^TestIssue465_AKillRightAfterTheAnswersKeepsWhatTheBridgeAnswered$", configDir)

	if errMsg := StartSyncthing(configDir); errMsg != "" {
		t.Fatalf("StartSyncthing() after the kill = %q", errMsg)
	}
	configured := configuredFolderIDs(t)
	if configured[issue465Removed] {
		t.Errorf("the vault removed before the kill is configured again: index %s before the removal, %s now, state %q",
			said["removed-index"], issue465IndexID(t, issue465Removed), issue465FolderState(t, issue465Removed))
	}
	if !configured[issue465Accepted] {
		t.Errorf("the share accepted before the kill is not configured, and the start dropped its database (database lists it: %t)",
			issue465DatabaseLists(t, issue465Accepted))
	} else {
		if now := issue465IndexID(t, issue465Accepted).String(); now != said["accepted-index"] {
			t.Errorf("the share accepted before the kill has index %s, want the %s it had", now, said["accepted-index"])
		}
		if !issue465SharedWith(t, issue465Accepted, issue465Peer) {
			t.Error("the share accepted before the kill is no longer shared with the device that offered it")
		}
	}
}

// The engine takes a change into its configuration first and then waits for
// every service: the model stops a removed folder, takes away its marker and
// drops its database there. Another service that is slow with the same
// change holds the bridge's call open after the model has dropped the
// database. A kill while the call still waits must not bring the vault back:
// configured again with no index, the engine takes it for a new folder,
// makes its marker again and syncs it — into a directory that holds files,
// without the question an accept asks. A write after the wait, as the
// engine's own API makes it, comes too late for this kill.
func TestIssue465_AKillAfterTheModelDroppedARemovedFolderDoesNotBringItBack(t *testing.T) {
	if os.Getenv(issue465ChildEnv) != "" {
		configDir := os.Getenv(issue465DirEnv)
		issue465StartWithVaultOnDisk(t, configDir, issue465Removed, filepath.Join(configDir, "Vaults", "Kept"))
		removedIndex := issue465IndexID(t, issue465Removed)
		// RemoveFolder holds the bridge's lock for its whole wait.
		store := issue315Store(t)
		held := newHeldCommitter(removesFolder(issue465Removed))
		subscribeHeld(t, held)
		// The wait outlasts everything below: the kill comes while the call
		// still waits.
		lifecycleTimeouts.configCommit = 5 * time.Minute
		answered := make(chan string, 1)
		go func() { answered <- RemoveFolder(issue465Removed) }()
		select {
		case <-held.entered:
		case <-time.After(10 * time.Second):
			t.Fatal("the removal's commit was not held")
		}
		waitFor(t, "the model to drop the removed folder's database", 10*time.Second, func() bool {
			return !issue465StoreLists(t, store, issue465Removed)
		})
		// The model's removal and the bridge's write run side by side from
		// the moment the engine takes the change, and a kill between the two
		// is the race decision 096 leaves open. The write gets a moment and
		// must come within it; with the change held, nothing else writes the
		// file, the wrapper's timer included.
		written := false
		for deadline := time.Now().Add(2 * time.Second); !written && time.Now().Before(deadline); time.Sleep(time.Millisecond) {
			written = issue302PersistedWithout(configDir, issue465Removed)
		}
		select {
		case answer := <-answered:
			t.Fatalf("RemoveFolder() answered %q before the kill, want it still waiting", answer)
		default:
		}
		issue465Say("written", fmt.Sprint(written))
		issue465Say("removed-index", removedIndex.String())
		issue465ReadyToDie()
	}

	configDir := testConfigDir(t)
	said := issue465KillChildWhenReady(t, "^TestIssue465_AKillAfterTheModelDroppedARemovedFolderDoesNotBringItBack$", configDir)
	if said["written"] != "true" {
		t.Errorf("config.xml still named the removed vault 2s after the model dropped its database, while RemoveFolder waited "+
			"(written: %q): the write did not come when the engine took the change", said["written"])
	}

	if errMsg := StartSyncthing(configDir); errMsg != "" {
		t.Fatalf("StartSyncthing() after the kill = %q", errMsg)
	}
	if configuredFolderIDs(t)[issue465Removed] {
		t.Errorf("the vault removed before the kill (killed while RemoveFolder waited, its database already dropped; "+
			"config.xml without it at the kill: %s) is configured again: index %s before the removal, %s now, state %q",
			said["written"], said["removed-index"], issue465IndexID(t, issue465Removed), issue465FolderState(t, issue465Removed))
	}
}

// A removal queued behind another change has not reached the configuration
// when the bridge's wait ends (#343). A kill before it lands must leave the
// vault exactly as it was: configured, with the index it had. Holds today;
// it fails for any design that writes a change to the file before the
// engine has taken it.
func TestIssue465_AKillBeforeAQueuedRemovalLandsLeavesTheVaultAsItWas(t *testing.T) {
	if os.Getenv(issue465ChildEnv) != "" {
		configDir := os.Getenv(issue465DirEnv)
		issue465StartWithVaultOnDisk(t, configDir, issue465Removed, filepath.Join(configDir, "Vaults", "Kept"))
		removedIndex := issue465IndexID(t, issue465Removed)
		issue465HoldTheConfigurationLoop(t)
		lifecycleTimeouts.configCommit = 300 * time.Millisecond
		if answer := RemoveFolder(issue465Removed); answer != FolderRemovalNotConfirmedError() {
			t.Fatalf("RemoveFolder() = %q, want %q", answer, FolderRemovalNotConfirmedError())
		}
		issue465Say("removed-index", removedIndex.String())
		issue465ReadyToDie()
	}

	configDir := testConfigDir(t)
	said := issue465KillChildWhenReady(t, "^TestIssue465_AKillBeforeAQueuedRemovalLandsLeavesTheVaultAsItWas$", configDir)

	if errMsg := StartSyncthing(configDir); errMsg != "" {
		t.Fatalf("StartSyncthing() after the kill = %q", errMsg)
	}
	if !configuredFolderIDs(t)[issue465Removed] {
		t.Fatal("a removal that never reached the configuration took the vault away")
	}
	if now := issue465IndexID(t, issue465Removed).String(); now != said["removed-index"] {
		t.Errorf("the vault has index %s after the kill, want the %s it had", now, said["removed-index"])
	}
}

// A change that is still queued when the bridge's wait ends lands later
// (#343). It must reach config.xml when it lands, not when the wrapper's
// timer next runs: the app has already moved on, and may be ended at any
// moment. The timer is armed by the change held in front of it, so it would
// write about five seconds after that one; the bound here is half of that.
func TestIssue465_ARemovalThatLandsAfterTheWaitIsOnDiskWhenItLands(t *testing.T) {
	configDir := testConfigDir(t)
	issue465StartWithVaultOnDisk(t, configDir, issue465Removed, filepath.Join(configDir, "Vaults", "Kept"))
	held := issue465HoldTheConfigurationLoop(t)

	defer overrideLifecycleTimeouts(t)()
	lifecycleTimeouts.configCommit = 300 * time.Millisecond
	if answer := RemoveFolder(issue465Removed); answer != FolderRemovalNotConfirmedError() {
		t.Fatalf("RemoveFolder() = %q, want %q", answer, FolderRemovalNotConfirmedError())
	}
	held.let()

	issue465Poll(t, "the queued removal to land", 10*time.Second, func() bool {
		return !configuredFolderIDs(t)[issue465Removed]
	})
	landed := time.Now()
	const bound = 2500 * time.Millisecond
	for !issue302PersistedWithout(configDir, issue465Removed) {
		if time.Since(landed) > bound {
			t.Fatalf("config.xml still named the vault %v after its removal landed: only the wrapper's timer writes it", bound)
		}
		time.Sleep(time.Millisecond)
	}
	t.Logf("config.xml lacked the vault %v after its removal landed", time.Since(landed))
}

// The file can name a removal before the model has dropped the folder's
// database: the start that loads it drops the database of every folder it
// does not name, and the vault stays removed. Holds today; it is the order a
// write before the wait for the services makes possible.
func TestIssue465_AStartCompletesARemovalTheFileNamesBeforeTheDatabaseDropsIt(t *testing.T) {
	configDir := testConfigDir(t)
	dir := filepath.Join(configDir, "Vaults", "Kept")
	issue465StartWithVaultOnDisk(t, configDir, issue465Removed, dir)
	myID, err := protocol.DeviceIDFromString(DeviceID())
	if err != nil {
		t.Fatal(err)
	}
	if errMsg := StopSyncthing(); errMsg != "" {
		t.Fatalf("StopSyncthing() = %q", errMsg)
	}

	// config.xml as the bridge's write leaves it, the database as the model
	// left it before it dropped the folder.
	path := filepath.Join(configDir, "config.xml")
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	cfg, _, err := config.ReadXML(bytes.NewReader(raw), myID)
	if err != nil {
		t.Fatal(err)
	}
	cfg.Folders = slices.DeleteFunc(cfg.Folders, func(f config.FolderConfiguration) bool { return f.ID == issue465Removed })
	var out bytes.Buffer
	if err := cfg.WriteXML(&out); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, out.Bytes(), 0o600); err != nil {
		t.Fatal(err)
	}

	if errMsg := StartSyncthing(configDir); errMsg != "" {
		t.Fatalf("StartSyncthing() = %q", errMsg)
	}
	if configuredFolderIDs(t)[issue465Removed] {
		t.Fatal("the vault the file no longer names is configured")
	}
	if issue465DatabaseLists(t, issue465Removed) {
		t.Fatal("the start kept the database of a folder the file no longer names")
	}
	if _, err := os.Stat(filepath.Join(dir, "note.md")); err != nil {
		t.Fatalf("the vault's note: %v", err)
	}
	// The model never got to take the marker away: it stays behind.
	marker := filepath.Join(dir, config.DefaultMarkerName)
	if _, err := os.Stat(marker); err != nil {
		t.Fatalf("the vault's marker: %v", err)
	}

	// An accept into that directory asks first (rule 7): with the notes,
	// and with nothing but the marker left behind.
	issue465OfferFrom(t, issue465Peer)
	const refused = "the target folder already contains files"
	if answer := AcceptPendingFolder(issue465Removed, "Vault", dir, filepath.Dir(dir), false); answer != refused {
		t.Fatalf("an accept without the user's yes into the directory with the vault's notes = %q, want %q", answer, refused)
	}
	if err := os.Remove(filepath.Join(dir, "note.md")); err != nil {
		t.Fatal(err)
	}
	if answer := AcceptPendingFolder(issue465Removed, "Vault", dir, filepath.Dir(dir), false); answer != refused {
		t.Fatalf("an accept without the user's yes into a directory that holds only the marker left behind = %q, want %q", answer, refused)
	}
}

// A write that fails leaves a change the engine has taken live, and the
// answer says so (#343). The one log line names neither the path nor the
// vault. FlushConfiguration tells a caller that must know whether the change
// is on disk, and the next change writes again, even one that alters nothing.
func TestIssue465_AFailedWriteKeepsTheAnswerAndIsWrittenAgain(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("a read-only directory does not stop root")
	}
	configDir := testConfigDir(t)
	root := filepath.Join(configDir, "Vaults")
	issue465StartWithVaultOnDisk(t, configDir, issue465Removed, filepath.Join(root, "Kept"))

	var logged bytes.Buffer
	configWriteLog.SetOutput(&logged)
	t.Cleanup(func() { configWriteLog.SetOutput(os.Stderr) })

	// config.xml is replaced by a new file in its directory: a directory
	// that cannot be written fails the write, and nothing else.
	if err := os.Chmod(configDir, 0o500); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Chmod(configDir, 0o700) })

	const label = "Secret Vault Name"
	if answer := AddFolder(issue465Added, label, filepath.Join(root, "Added")); answer != "" {
		t.Fatalf("AddFolder() with config.xml not writable = %q, want success: the engine has taken the change", answer)
	}
	if !configuredFolderIDs(t)[issue465Added] {
		t.Fatal("the folder is not configured")
	}
	// The write failed before its rename: the previous file is whole.
	onDisk, err := issue465ReadConfigXML(configDir)
	if err != nil {
		t.Fatalf("config.xml after the failed write: %v", err)
	}
	if _, ok := onDisk.folders[issue465Added]; ok {
		t.Fatal("config.xml names the folder although its directory could not be written")
	}
	if _, ok := onDisk.folders[issue465Removed]; !ok {
		t.Fatal("config.xml lost the vault it named before the failed write")
	}
	line := logged.String()
	if !strings.Contains(line, "config.xml was not written (permission denied)") {
		t.Fatalf("log = %q, want the one line that config.xml was not written, with the error's kind", line)
	}
	if n := strings.Count(line, "\n"); n != 1 {
		t.Fatalf("log has %d lines, want 1: %q", n, line)
	}

	const failed = "config.xml was not written: permission denied"
	if answer := FlushConfiguration(); answer != failed {
		t.Fatalf("FlushConfiguration() with config.xml not writable = %q, want %q", answer, failed)
	}
	for _, private := range []string{configDir, root, label, issue465Added} {
		if strings.Contains(logged.String(), private) {
			t.Fatalf("log = %q names %q", logged.String(), private)
		}
	}

	if err := os.Chmod(configDir, 0o700); err != nil {
		t.Fatal(err)
	}
	// The start turned both kinds of discovery on: asking for that again
	// alters nothing, and writes because the last write failed.
	if errMsg := SetDiscoveryEnabled(true, true); errMsg != "" {
		t.Fatalf("SetDiscoveryEnabled(true, true) = %q", errMsg)
	}
	if !issue302Persisted(configDir, issue465Added) {
		t.Fatal("the change after the failed write did not write config.xml again")
	}
	if answer := FlushConfiguration(); answer != "" {
		t.Fatalf("FlushConfiguration() = %q, want \"\" once config.xml is written", answer)
	}

	if errMsg := StopSyncthing(); errMsg != "" {
		t.Fatalf("StopSyncthing() = %q", errMsg)
	}
	if answer := FlushConfiguration(); answer != "syncthing not running" {
		t.Fatalf("FlushConfiguration() with no engine = %q, want %q", answer, "syncthing not running")
	}
}

// A change still queued when the bridge's wait ends is written when the
// engine takes it, also while another call holds the bridge's lock — as
// another call does for its whole wait. A removal that lands then has its
// folder's database dropped by the model at once, and the other call can
// answer "" before it releases the lock.
func TestIssue465_ALateChangeIsWrittenWhileAnotherCallHoldsTheLock(t *testing.T) {
	configDir := testConfigDir(t)
	issue465StartWithVaultOnDisk(t, configDir, issue465Removed, filepath.Join(configDir, "Vaults", "Kept"))
	held := issue465HoldTheConfigurationLoop(t)

	defer overrideLifecycleTimeouts(t)()
	lifecycleTimeouts.configCommit = 300 * time.Millisecond
	if answer := RemoveFolder(issue465Removed); answer != FolderRemovalNotConfirmedError() {
		t.Fatalf("RemoveFolder() = %q, want %q", answer, FolderRemovalNotConfirmedError())
	}

	mu.Lock()
	cfg := stCfg
	locked := true
	unlock := func() {
		if locked {
			locked = false
			mu.Unlock()
		}
	}
	defer unlock()

	held.let()
	issue465Poll(t, "the queued removal to land", 10*time.Second, func() bool {
		_, still := cfg.Folder(issue465Removed)
		return !still
	})
	landed := time.Now()
	const bound = 2500 * time.Millisecond
	for !issue302PersistedWithout(configDir, issue465Removed) {
		if time.Since(landed) > bound {
			unlock()
			t.Fatalf("config.xml still named the vault %v after its removal landed, while another call held the bridge's lock", bound)
		}
		time.Sleep(time.Millisecond)
	}
	unlock()
	t.Logf("config.xml lacked the vault %v after its removal landed", time.Since(landed))
}

// A removal that lands in the instant after the bridge's wait ended is
// answered as done (#343). It is on disk when that answer comes: the
// engine's writer for late changes is held here, so only RemoveFolder's own
// write can have written it.
func TestIssue465_ARemovalThatLandsAsTheWaitEndsIsOnDiskWhenAnsweredDone(t *testing.T) {
	configDir := testConfigDir(t)
	issue465StartWithVaultOnDisk(t, configDir, issue465Removed, filepath.Join(configDir, "Vaults", "Kept"))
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
		issue465Poll(t, "the removal to land as the wait ends", 10*time.Second, func() bool {
			_, still := cfg.Folder(issue465Removed)
			return !still
		})
	}

	defer overrideLifecycleTimeouts(t)()
	lifecycleTimeouts.configCommit = 300 * time.Millisecond
	answer := RemoveFolder(issue465Removed)
	onDisk := issue302PersistedWithout(configDir, issue465Removed)
	letWriter()
	if answer != "" {
		t.Fatalf("RemoveFolder() = %q for a removal that landed as the wait ended, want success", answer)
	}
	if !onDisk {
		t.Fatal("RemoveFolder() answered the removal done while config.xml still named the vault")
	}
}

// The writer that waits for a change still queued when the bridge's wait
// ended ends with its engine: a change the engine never takes, because it
// stopped first, leaves no goroutine of the writer behind. The writer ends as
// the stop begins, before the engine stops. (While a commit's subscriber is
// held, a stop runs into suture's ten-second stop timeout, on main too; the
// held commit is let go once the writer is gone.)
func TestIssue465_ALateWriterEndsWithItsEngine(t *testing.T) {
	configDir := testConfigDir(t)
	issue465StartWithVaultOnDisk(t, configDir, issue465Removed, filepath.Join(configDir, "Vaults", "Kept"))
	held := issue465HoldTheConfigurationLoop(t)

	defer overrideLifecycleTimeouts(t)()
	lifecycleTimeouts.configCommit = 300 * time.Millisecond
	before := issue465LateWriters()
	if answer := RemoveFolder(issue465Removed); answer != FolderRemovalNotConfirmedError() {
		t.Fatalf("RemoveFolder() = %q, want %q", answer, FolderRemovalNotConfirmedError())
	}
	issue465Poll(t, "the writer for the queued removal", 2*time.Second, func() bool {
		return issue465LateWriters() == before+1
	})

	stopped := make(chan string, 1)
	stopping := time.Now()
	go func() { stopped <- StopSyncthing() }()
	deadline := stopping.Add(5 * time.Second)
	for issue465LateWriters() != before {
		if time.Now().After(deadline) {
			// Counted before the held commit goes: once it goes, the
			// change lands and the writer leaves anyway.
			waiting := issue465LateWriters()
			held.let()
			<-stopped
			t.Fatalf("%d writers still wait for a change the stopping engine never took, want %d", waiting, before)
		}
		time.Sleep(time.Millisecond)
	}
	gone := time.Since(stopping)
	select {
	case errMsg := <-stopped:
		t.Fatalf("the stop returned (%q) before the held commit was let go: the check above proves nothing", errMsg)
	default:
	}
	held.let()
	if errMsg := <-stopped; errMsg != "" {
		t.Fatalf("StopSyncthing() = %q", errMsg)
	}
	t.Logf("the writer was gone %v after the stop began, while the engine was still stopping", gone)
}

// The bridge writes under its lock and the late writer under its own, so two
// writes can run at once. Each write and its record of whether it reached the
// disk are one step: a write that reached the disk first and recorded its
// success last would hide the failure of the newer write, and the next change
// that alters nothing would not write again. Here the first write has
// reached the disk and not yet said so when the second one fails.
func TestIssue465_AnEarlierWriteDoesNotHideALaterFailure(t *testing.T) {
	var logged bytes.Buffer
	configWriteLog.SetOutput(&logged)
	t.Cleanup(func() { configWriteLog.SetOutput(os.Stderr) })

	entered, release := make(chan struct{}), make(chan struct{})
	var calls atomic.Int32
	w := &configWrites{live: true, ended: make(chan struct{}), cfg: issue465SavingWrapper{save: func() error {
		if calls.Add(1) == 1 {
			close(entered)
			<-release
			return nil
		}
		return syscall.ENOSPC
	}}}
	letFirst := sync.OnceFunc(func() { close(release) })
	defer letFirst()

	first, second := make(chan error, 1), make(chan error, 1)
	go func() { first <- w.write() }()
	select {
	case <-entered:
	case <-time.After(10 * time.Second):
		t.Fatal("the first write never began")
	}
	go func() { second <- w.write() }()
	// The second write either waits for the first, or has already failed.
	for deadline := time.Now().Add(10 * time.Second); len(second) == 0 && !issue465AWriteWaitsForAnother(); time.Sleep(time.Millisecond) {
		if time.Now().After(deadline) {
			t.Fatal("the second write neither finished nor waited for the first")
		}
	}
	letFirst()
	if err := <-first; err != nil {
		t.Fatalf("first write = %v, want success", err)
	}
	if err := <-second; !errors.Is(err, syscall.ENOSPC) {
		t.Fatalf("second write = %v, want %v", err, syscall.ENOSPC)
	}
	if !w.unwritten() {
		t.Fatal("the newer write failed, and the record says the file holds the configuration: the next change would not write again")
	}
}

// The stop ends the late writer first and waits for a write in progress. That
// wait is part of the stop's own deadline (decision 038): a write held up by
// a slow disk makes the stop answer its timeout and free the bridge's lock,
// and the next start waits until the stop, the write included, is through.
func TestIssue465_AStopWaitsForALateWriteOnlyWithinItsDeadline(t *testing.T) {
	configDir := testConfigDir(t)
	if errMsg := StartSyncthing(configDir); errMsg != "" {
		t.Fatalf("StartSyncthing() = %q", errMsg)
	}
	mu.Lock()
	writes := stConfigWrites
	mu.Unlock()
	// A late write in progress.
	writes.mu.Lock()
	letWriter := sync.OnceFunc(writes.mu.Unlock)
	defer letWriter()

	defer overrideLifecycleTimeouts(t)()
	lifecycleTimeouts.stop = 300 * time.Millisecond
	stopped := make(chan string, 1)
	go func() { stopped <- StopSyncthing() }()
	var errMsg string
	select {
	case errMsg = <-stopped:
	case <-time.After(10 * time.Second):
		letWriter()
		<-stopped
		t.Fatal("the stop waited for the late write past its own deadline, with the bridge's lock held")
	}
	if want := "stop: timed out after 300ms"; errMsg != want {
		t.Fatalf("StopSyncthing() during a late write = %q, want %q", errMsg, want)
	}
	if got := StartSyncthing(configDir); got != "start: the previous engine is still stopping" {
		t.Fatalf("StartSyncthing() while the stop waits for the write = %q, want it refused", got)
	}

	letWriter()
	mu.Lock()
	pending := stStopPending
	mu.Unlock()
	select {
	case <-pending:
	case <-time.After(30 * time.Second):
		t.Fatal("the stop did not finish once the write was done")
	}
}

// A call that changes nothing writes nothing: a start over a current
// config.xml — every launch and every background run — and a change to
// values the configuration already has. The file is replaced by each write,
// so its number tells.
func TestIssue465_ACallThatChangesNothingDoesNotWriteTheFile(t *testing.T) {
	configDir := testConfigDir(t)
	path := filepath.Join(configDir, "config.xml")
	if errMsg := StartSyncthing(configDir); errMsg != "" {
		t.Fatalf("StartSyncthing() = %q", errMsg)
	}
	if errMsg := AddFolder(issue465Added, "Vault", filepath.Join(configDir, "Vaults", "Added")); errMsg != "" {
		t.Fatalf("AddFolder() = %q", errMsg)
	}
	if errMsg := StopSyncthing(); errMsg != "" {
		t.Fatalf("StopSyncthing() = %q", errMsg)
	}
	before := issue465FileNumber(t, path)

	if errMsg := StartSyncthing(configDir); errMsg != "" {
		t.Fatalf("StartSyncthing() again = %q", errMsg)
	}
	if now := issue465FileNumber(t, path); now != before {
		t.Fatal("a start over a current config.xml wrote it")
	}

	// The start turned both kinds of discovery on: asking for that again
	// commits a change that alters nothing.
	if errMsg := SetDiscoveryEnabled(true, true); errMsg != "" {
		t.Fatalf("SetDiscoveryEnabled(true, true) = %q", errMsg)
	}
	if now := issue465FileNumber(t, path); now != before {
		t.Fatal("a change that altered nothing wrote config.xml")
	}

	// And a change that alters it is written: the file number tells.
	if errMsg := SetDiscoveryEnabled(false, false); errMsg != "" {
		t.Fatalf("SetDiscoveryEnabled(false, false) = %q", errMsg)
	}
	if now := issue465FileNumber(t, path); now == before {
		t.Fatal("a change that altered the configuration did not write config.xml")
	}
}

// The bridge's writes race the wrapper's own: its timer and the last write
// at a stop are the same Save. Each writes the configuration as it is under
// the wrapper's lock, and the configuration only moves forward, so the file
// a call leaves is never older than the call: here a Save runs without a
// pause beside the calls, and after each answer the file names every folder
// added so far. At least one of those saves lands while the calls run, or
// the test raced nothing.
func TestIssue465_NoOlderFileWinsWhenWritesRace(t *testing.T) {
	configDir := testConfigDir(t)
	if errMsg := StartSyncthing(configDir); errMsg != "" {
		t.Fatalf("StartSyncthing() = %q", errMsg)
	}
	mu.Lock()
	cfg := stCfg
	mu.Unlock()
	stop := make(chan struct{})
	stopped := make(chan struct{})
	first := make(chan struct{})
	var saves atomic.Int64
	go func() {
		defer close(stopped)
		for {
			select {
			case <-stop:
				return
			default:
			}
			if err := cfg.Save(); err == nil {
				if saves.Add(1) == 1 {
					close(first)
				}
			}
		}
	}()
	end := func() {
		close(stop)
		<-stopped
	}
	select {
	case <-first:
	case <-time.After(10 * time.Second):
		end()
		t.Fatal("no racing save succeeded before the calls began")
	}

	before := saves.Load()
	var added []string
	for i := 0; i < 30; i++ {
		id := fmt.Sprintf("issue465-race-%02d", i)
		if errMsg := AddFolder(id, "Vault", filepath.Join(configDir, "Vaults", id)); errMsg != "" {
			end()
			t.Fatalf("AddFolder(%s) = %q", id, errMsg)
		}
		added = append(added, id)
		onDisk, err := issue465ReadConfigXML(configDir)
		if err != nil {
			end()
			t.Fatalf("after AddFolder(%s): config.xml unreadable: %v", id, err)
		}
		for _, want := range added {
			if _, ok := onDisk.folders[want]; !ok {
				end()
				t.Fatalf("after AddFolder(%s): config.xml lacks %s", id, want)
			}
		}
	}
	during := saves.Load() - before
	end()
	if during == 0 {
		t.Fatal("no racing save succeeded while the 30 calls ran: the test raced nothing")
	}
	t.Logf("%d racing saves beside 30 calls", during)
}

// --- helpers -----------------------------------------------------------------

const (
	issue465ChildEnv = "VAULTSYNC_BRIDGE_ISSUE465_CHILD"
	issue465DirEnv   = "VAULTSYNC_BRIDGE_ISSUE465_DIR"
	issue465Said     = "issue465-said:"
	issue465Ready    = "issue465-ready-to-die"
)

// issue465OnDisk is what config.xml names: what the next start loads.
type issue465OnDisk struct {
	folders map[string]issue465DiskFolder
	devices map[string]bool
}

type issue465DiskFolder struct {
	paused  bool
	devices map[string]bool
}

// issue465ReadConfigXML reads config.xml as it lies on disk. A file that
// cannot be read or parsed is an error, never an empty configuration.
func issue465ReadConfigXML(configDir string) (issue465OnDisk, error) {
	raw, err := os.ReadFile(filepath.Join(configDir, "config.xml"))
	if err != nil {
		return issue465OnDisk{}, err
	}
	var cfg struct {
		Folders []struct {
			ID      string `xml:"id,attr"`
			Paused  bool   `xml:"paused"`
			Devices []struct {
				ID string `xml:"id,attr"`
			} `xml:"device"`
		} `xml:"folder"`
		Devices []struct {
			ID string `xml:"id,attr"`
		} `xml:"device"`
	}
	if err := xml.Unmarshal(raw, &cfg); err != nil {
		return issue465OnDisk{}, err
	}
	onDisk := issue465OnDisk{folders: map[string]issue465DiskFolder{}, devices: map[string]bool{}}
	for _, f := range cfg.Folders {
		folder := issue465DiskFolder{paused: f.Paused, devices: map[string]bool{}}
		for _, d := range f.Devices {
			folder.devices[d.ID] = true
		}
		onDisk.folders[f.ID] = folder
	}
	for _, d := range cfg.Devices {
		onDisk.devices[d.ID] = true
	}
	return onDisk, nil
}

// issue465StartWithVaultOnDisk starts the engine in configDir with the
// vault id in dir, one note indexed, and leaves it running with the vault in
// config.xml: the stop in between writes it (#302).
func issue465StartWithVaultOnDisk(t *testing.T, configDir, id, dir string) {
	t.Helper()
	if errMsg := StartSyncthing(configDir); errMsg != "" {
		t.Fatalf("StartSyncthing() = %q", errMsg)
	}
	if errMsg := AddFolder(id, "Vault", dir); errMsg != "" {
		t.Fatalf("AddFolder() = %q", errMsg)
	}
	issue465IndexNote(t, id, dir)
	if errMsg := StopSyncthing(); errMsg != "" {
		t.Fatalf("StopSyncthing() = %q", errMsg)
	}
	if !issue302Persisted(configDir, id) {
		t.Fatal("config.xml lacks the vault after the stop")
	}
	if errMsg := StartSyncthing(configDir); errMsg != "" {
		t.Fatalf("StartSyncthing() again = %q", errMsg)
	}
	issue465Poll(t, "the vault's note in its index after the restart", 30*time.Second, func() bool {
		return issue465LocalFiles(t, id) == 1
	})
}

// issue465IndexNote writes a note into the folder's directory and waits for
// the folder's index to hold it.
func issue465IndexNote(t *testing.T, id, dir string) {
	t.Helper()
	if err := os.WriteFile(filepath.Join(dir, "note.md"), []byte("# A note\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	issue465Poll(t, "the note in the folder's index", 30*time.Second, func() bool {
		_ = RescanFolder(id)
		return issue465LocalFiles(t, id) == 1
	})
}

func issue465LocalFiles(t *testing.T, id string) int {
	t.Helper()
	var st FolderStatus
	if err := json.Unmarshal([]byte(GetFolderStatusJSON(id)), &st); err != nil {
		return -1
	}
	return st.LocalFiles
}

func issue465FolderState(t *testing.T, id string) string {
	t.Helper()
	var st FolderStatus
	if err := json.Unmarshal([]byte(GetFolderStatusJSON(id)), &st); err != nil {
		return "unreadable"
	}
	return st.State
}

// issue465OfferFrom makes every accept find the share offered by peer, the
// way a peer's offer reaches the engine.
func issue465OfferFrom(t *testing.T, peer string) {
	t.Helper()
	id, err := protocol.DeviceIDFromString(peer)
	if err != nil {
		t.Fatal(err)
	}
	saved := offeringDevicesFor
	t.Cleanup(func() { offeringDevicesFor = saved })
	offeringDevicesFor = func(*syncthing.Internals, string) ([]protocol.DeviceID, error) {
		return []protocol.DeviceID{id}, nil
	}
}

// issue465HoldTheConfigurationLoop makes an unrelated change and holds its
// commit, so the next change waits in the engine's queue (#343).
func issue465HoldTheConfigurationLoop(t *testing.T) *heldCommitter {
	t.Helper()
	const marker = 46546
	held := newHeldCommitter(func(from, to config.Configuration) bool {
		return to.Options.MaxRecvKbps == marker && from.Options.MaxRecvKbps != marker
	})
	subscribeHeld(t, held)
	mu.Lock()
	cfg := stCfg
	mu.Unlock()
	go func() {
		if waiter, err := cfg.Modify(func(c *config.Configuration) { c.Options.MaxRecvKbps = marker }); err == nil {
			waiter.Wait()
		}
	}()
	select {
	case <-held.entered:
	case <-time.After(10 * time.Second):
		t.Fatal("the unrelated change never reached its commit")
	}
	return held
}

// issue465IndexID reads the folder's local index ID. It must only be asked
// for a folder the engine has: the database makes one for any other.
func issue465IndexID(t *testing.T, id string) protocol.IndexID {
	t.Helper()
	index, err := issue315Store(t).GetIndexID(id, protocol.LocalDeviceID)
	if err != nil {
		t.Fatalf("GetIndexID: %v", err)
	}
	return index
}

// issue465LateWriters counts the goroutines that wait to write a late
// change, from a dump of every goroutine (as #152's tests read one).
func issue465LateWriters() int {
	buf := make([]byte, 1<<16)
	n := runtime.Stack(buf, true)
	for n == len(buf) {
		buf = make([]byte, 2*len(buf))
		n = runtime.Stack(buf, true)
	}
	count := 0
	for _, g := range strings.Split(string(buf[:n]), "\n\n") {
		if strings.Contains(g, ".(*configWrites).writeWhenTaken(") {
			count++
		}
	}
	return count
}

// issue465AWriteWaitsForAnother reports whether a write of config.xml waits
// for another one to finish, from a dump of every goroutine.
func issue465AWriteWaitsForAnother() bool {
	buf := make([]byte, 1<<16)
	n := runtime.Stack(buf, true)
	for n == len(buf) {
		buf = make([]byte, 2*len(buf))
		n = runtime.Stack(buf, true)
	}
	for _, g := range strings.Split(string(buf[:n]), "\n\n") {
		if strings.Contains(g, ".(*configWrites).write(") && strings.Contains(g, "sync.(*Mutex).") {
			return true
		}
	}
	return false
}

// issue465SavingWrapper is a configuration wrapper whose Save the test
// decides. Nothing else of it is used.
type issue465SavingWrapper struct {
	config.Wrapper
	save func() error
}

func (w issue465SavingWrapper) Save() error { return w.save() }

// issue465SharedWith reports whether the running engine shares the folder
// with the device.
func issue465SharedWith(t *testing.T, folderID, device string) bool {
	t.Helper()
	id, err := protocol.DeviceIDFromString(device)
	if err != nil {
		t.Fatal(err)
	}
	mu.Lock()
	folder, ok := stCfg.Folder(folderID)
	mu.Unlock()
	return ok && folder.SharedWith(id)
}

func issue465FileNumber(t *testing.T, path string) uint64 {
	t.Helper()
	n, err := fileNumber(path)
	if errors.Is(err, errNoFileNumbers) {
		t.Skip("this file system gives no file numbers")
	}
	if err != nil {
		t.Fatal(err)
	}
	return n
}

// issue465DatabaseLists reports whether the engine's database holds a folder.
func issue465DatabaseLists(t *testing.T, id string) bool {
	t.Helper()
	return issue465StoreLists(t, issue315Store(t), id)
}

// issue465StoreLists asks store, taken while the bridge's lock was free.
func issue465StoreLists(t *testing.T, store engineDatabase, id string) bool {
	t.Helper()
	lister, ok := store.(interface{ ListFolders() ([]string, error) })
	if !ok {
		t.Fatal("the engine's database cannot list its folders — adjust the test for this Syncthing version")
	}
	folders, err := lister.ListFolders()
	if err != nil {
		t.Fatalf("ListFolders: %v", err)
	}
	return slices.Contains(folders, id)
}

// issue465Poll waits for cond, looking every few milliseconds. It is for
// the setup of a case; the reads a case asserts on follow its call at once.
func issue465Poll(t *testing.T, what string, timeout time.Duration, cond func() bool) {
	t.Helper()
	deadline := time.Now().Add(timeout)
	for !cond() {
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for %s", what)
		}
		time.Sleep(5 * time.Millisecond)
	}
}

func issue465Say(key, value string) {
	fmt.Printf("%s%s=%s\n", issue465Said, key, value)
}

// issue465ReadyToDie tells the parent the child has done its part and waits
// for the kill. The engine is left running, as in an app that is ended.
func issue465ReadyToDie() {
	fmt.Println(issue465Ready)
	time.Sleep(time.Hour)
}

// issue465KillChildWhenReady runs this test binary again as a child for the
// test named by pattern, in configDir, and kills it with SIGKILL the moment
// it says it is ready: what the child's engine left on disk is then what a
// killed app leaves. Returns what the child said.
func issue465KillChildWhenReady(t *testing.T, pattern, configDir string) map[string]string {
	t.Helper()
	if testing.Short() {
		t.Skip("kills a child process running the engine; skipped in -short")
	}
	child := exec.Command(os.Args[0], "-test.run="+pattern, "-test.count=1", "-test.v")
	child.Env = append(os.Environ(), issue465ChildEnv+"=1", issue465DirEnv+"="+configDir)
	var stderr bytes.Buffer
	child.Stderr = &stderr
	stdout, err := child.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := child.Start(); err != nil {
		t.Fatal(err)
	}
	said := map[string]string{}
	var all strings.Builder
	ready := make(chan bool, 1)
	go func() {
		scanner := bufio.NewScanner(stdout)
		for scanner.Scan() {
			line := scanner.Text()
			all.WriteString(line + "\n")
			if kv, ok := strings.CutPrefix(line, issue465Said); ok {
				if k, v, ok := strings.Cut(kv, "="); ok {
					said[k] = v
				}
			}
			if line == issue465Ready {
				ready <- true
				return
			}
		}
		ready <- false
	}()
	var ok, answered bool
	select {
	case ok = <-ready:
		answered = true
	case <-time.After(3 * time.Minute):
	}
	readyAt := time.Now()
	_ = child.Process.Kill()
	killedIn := time.Since(readyAt)
	if !answered {
		// The reader is done with what the child wrote before Wait closes
		// the pipe.
		<-ready
	}
	_ = child.Wait()
	if !ok {
		t.Fatalf("the child never got ready:\n--- its output ---\n%s--- its stderr ---\n%s", all.String(), stderr.String())
	}
	t.Logf("killed the child %v after it said it was ready", killedIn)
	return said
}
