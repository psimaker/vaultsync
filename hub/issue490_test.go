//go:build !windows

package main

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"testing"
	"time"

	"github.com/psimaker/vaultsync/hub/pairing"
)

// #490: the server and commands such as `vaultsync-hub code` are two
// processes that change one state file. Each change is a fresh read, the
// change and a rename; two at once used to leave only the later one. Every
// read-modify-write now holds one lock shared by all of them (decision 097).

const issue490Writes = 150

// seedCode gives the state file an open code to count failures against.
func seedCode(t *testing.T, store *stateStore) {
	t.Helper()
	now := time.Now()
	if _, err := store.update(func(st *hubState) error {
		st.Pairing = &pairingCodeState{Scalar: []byte{4, 9, 0}, CreatedAt: now, ExpiresAt: now.Add(time.Hour)}
		return nil
	}); err != nil {
		t.Fatal(err)
	}
}

// writes is one writer's run: its longest write, the wait for the lock
// included, and the error that ended it.
type writes struct {
	longest time.Duration
	err     error
}

func (w writes) String() string { return fmt.Sprintf("longest write %s, error %v", w.longest, w.err) }

// The writers pause a moment between writes, as the server and a command
// do; back to back, one could take the lock again before the other's next
// look, and the test would measure fairness instead of lost changes.
func writeN(store *stateStore, n int, change func(st *hubState, i int)) writes {
	var w writes
	for i := 0; i < n; i++ {
		time.Sleep(time.Millisecond)
		began := time.Now()
		_, err := store.update(func(st *hubState) error { change(st, i); return nil })
		if took := time.Since(began); took > w.longest {
			w.longest = took
		}
		if err != nil {
			w.err = err
			return w
		}
	}
	return w
}

func countFailures(store *stateStore, n int) writes {
	return writeN(store, n, func(st *hubState, _ int) { st.Pairing.Failures++ })
}

func recordDevices(store *stateStore, n int) writes {
	return writeN(store, n, func(st *hubState, i int) {
		st.recordDevice(pairedDevice{DeviceID: fmt.Sprintf("D%04d", i), Name: "d"})
	})
}

// lostChanges says what the file lost of both writers' changes, or nothing.
func lostChanges(path string) string {
	st, err := newStateStore(path).load()
	if err != nil {
		return err.Error()
	}
	if st.Pairing == nil || st.Pairing.Failures != issue490Writes || len(st.Devices) != issue490Writes {
		failures := -1
		if st.Pairing != nil {
			failures = st.Pairing.Failures
		}
		return fmt.Sprintf("lost changes: %d of %d failed attempts and %d of %d pairings in the file", failures, issue490Writes, len(st.Devices), issue490Writes)
	}
	return ""
}

func checkNothingLost(t *testing.T, path string) {
	t.Helper()
	if lost := lostChanges(path); lost != "" {
		t.Fatal(lost)
	}
}

// Two stores on one file hold it as two processes do: each its own mutex and
// its own descriptor of the lock file, which flock keeps apart.
func TestIssue490_TwoWritersOnOneFileLoseNothing(t *testing.T) {
	path := filepath.Join(t.TempDir(), "state.json")
	server, command := newStateStore(path), newStateStore(path)
	seedCode(t, server)
	var wg sync.WaitGroup
	var counted, recorded writes
	wg.Add(2)
	go func() {
		defer wg.Done()
		counted = countFailures(server, issue490Writes)
	}()
	go func() {
		defer wg.Done()
		recorded = recordDevices(command, issue490Writes)
	}()
	wg.Wait()
	t.Logf("counting: %v; recording: %v", counted, recorded)
	if counted.err != nil || recorded.err != nil {
		t.Fatalf("counting: %v; recording: %v", counted, recorded)
	}
	checkNothingLost(t, path)
}

// TestIssue490_ChildWriter is the second process of the next test; it runs
// only when that test starts it.
func TestIssue490_ChildWriter(t *testing.T) {
	path := os.Getenv("VAULTSYNC_HUB_490_CHILD")
	if path == "" {
		t.Skip("the second process of TestIssue490_AnotherProcessAndThisOneLoseNothing")
	}
	w := countFailures(newStateStore(path), issue490Writes)
	t.Logf("the other process: %v", w)
	if w.err != nil {
		t.Fatal(w.err)
	}
}

// A failure must carry both processes' output and their longest write, so it
// can be told apart from a slow disk. Each run logs both writers' longest
// write; with VAULTSYNC_HUB_490_KEEP set, a failed one also writes all of it
// to a file in that folder.
func TestIssue490_AnotherProcessAndThisOneLoseNothing(t *testing.T) {
	path := filepath.Join(t.TempDir(), "state.json")
	seedCode(t, newStateStore(path))
	child := exec.Command(os.Args[0], "-test.run=^TestIssue490_ChildWriter$", "-test.count=1", "-test.v")
	child.Env = append(os.Environ(), "VAULTSYNC_HUB_490_CHILD="+path)
	var out bytes.Buffer
	child.Stdout, child.Stderr = &out, &out
	began := time.Now()
	if err := child.Start(); err != nil {
		t.Fatal(err)
	}
	recorded := recordDevices(newStateStore(path), issue490Writes)
	werr := child.Wait()
	took := time.Since(began)
	var failed []string
	if werr != nil {
		failed = append(failed, fmt.Sprintf("the other process: %v", werr))
	}
	if recorded.err != nil {
		failed = append(failed, fmt.Sprintf("this process: %v", recorded.err))
	}
	if lost := lostChanges(path); lost != "" {
		failed = append(failed, lost)
	}
	report := fmt.Sprintf("both writers took %s; this process: %v\nthe other process's output:\n%s", took, recorded, out.String())
	if len(failed) == 0 {
		t.Logf("%s", report)
		return
	}
	report = strings.Join(failed, "\n") + "\n" + report
	if dir := os.Getenv("VAULTSYNC_HUB_490_KEEP"); dir != "" {
		name := filepath.Join(dir, fmt.Sprintf("490-%s-%d.txt", time.Now().Format("20060102-150405.000"), os.Getpid()))
		if err := os.WriteFile(name, []byte(report), 0o644); err != nil {
			t.Errorf("keeping the failure in %s: %v", name, err)
		} else {
			t.Logf("kept in %s", name)
		}
	}
	t.Fatal(report)
}

// A write waits a bounded time for the lock, then fails and changes nothing.
func TestIssue490_AWriteWaitsABoundedTimeThenFailsClosed(t *testing.T) {
	saved := stateLockWait
	stateLockWait = 300 * time.Millisecond
	t.Cleanup(func() { stateLockWait = saved })
	path := filepath.Join(t.TempDir(), "state.json")
	store := newStateStore(path)
	seedCode(t, store)
	before, _ := os.ReadFile(path)

	held, err := lockStateFile(path)
	if err != nil {
		t.Fatal(err)
	}
	start := time.Now()
	_, err = store.update(func(st *hubState) error { st.Pairing.Failures++; return nil })
	took := time.Since(start)
	if err == nil || !strings.Contains(err.Error(), "is busy") || !strings.Contains(err.Error(), "the Hub's state was not changed") {
		t.Fatalf("a write while another holds the lock: %v", err)
	}
	if took < stateLockWait || took > stateLockWait+2*time.Second {
		t.Fatalf("waited %s for a %s bound", took, stateLockWait)
	}
	if after, _ := os.ReadFile(path); !bytes.Equal(before, after) {
		t.Fatal("a write without the lock changed the file")
	}
	held()
	if _, err := store.update(func(st *hubState) error { st.Pairing.Failures++; return nil }); err != nil {
		t.Fatalf("after the lock was released: %v", err)
	}
}

// The lock file is private to the state's owner, opened for writing (an
// exclusive lock on NFS needs that), never through a link, and a regular
// file only (decision 097).
func TestIssue490_ANewLockFileIsPrivate(t *testing.T) {
	old := syscall.Umask(0)
	t.Cleanup(func() { syscall.Umask(old) })
	path := filepath.Join(t.TempDir(), "state.json")
	seedCode(t, newStateStore(path))
	for _, f := range []string{path, path + ".lock"} {
		if fi, err := os.Stat(f); err != nil || fi.Mode().Perm() != 0o600 {
			t.Fatalf("%s: %v %v, want 0600", f, fi.Mode().Perm(), err)
		}
	}
}

func TestIssue490_AStrayLockFileIsPutRight(t *testing.T) {
	path := filepath.Join(t.TempDir(), "state.json")
	store := newStateStore(path)
	seedCode(t, store)
	if err := os.Chmod(path+".lock", 0o644); err != nil {
		t.Fatal(err)
	}
	if _, err := store.update(func(st *hubState) error { st.Pairing.Failures++; return nil }); err != nil {
		t.Fatal(err)
	}
	if fi, _ := os.Stat(path + ".lock"); fi.Mode().Perm() != 0o600 {
		t.Fatalf("a stray 0644 lock file is %v after a write", fi.Mode().Perm())
	}
}

func TestIssue490_ALockFileIsNeverALinkOrAnythingButAFile(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "state.json")
	store := newStateStore(path)
	seedCode(t, store)
	lock := path + ".lock"
	before, _ := os.ReadFile(path)
	elsewhere := filepath.Join(t.TempDir(), "elsewhere")
	existing := filepath.Join(t.TempDir(), "existing")
	if err := os.WriteFile(existing, []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
	cases := []struct {
		name string
		make func() error
		says string
	}{
		{"a link to nothing", func() error { return os.Symlink(elsewhere, lock) }, "is a link"},
		{"a link to a file", func() error { return os.Symlink(existing, lock) }, "is a link"},
		{"a directory", func() error { return os.Mkdir(lock, 0o700) }, "not a regular file"},
		{"a pipe", func() error { return syscall.Mkfifo(lock, 0o600) }, "not a regular file"},
	}
	for _, c := range cases {
		if err := os.RemoveAll(lock); err != nil {
			t.Fatal(err)
		}
		if err := c.make(); err != nil {
			t.Fatal(err)
		}
		_, err := store.update(func(st *hubState) error { st.Pairing.Failures++; return nil })
		if err == nil || !strings.Contains(err.Error(), c.says) || !strings.Contains(err.Error(), "nothing was changed") {
			t.Errorf("%s: %v", c.name, err)
		}
		if after, _ := os.ReadFile(path); !bytes.Equal(before, after) {
			t.Errorf("%s: the state file changed", c.name)
		}
	}
	if _, err := os.Lstat(elsewhere); !os.IsNotExist(err) {
		t.Fatalf("a link's target was made: %v", err)
	}
	if fi, _ := os.Stat(existing); fi.Mode().Perm() != 0o644 {
		t.Fatalf("a link's target was changed: %v", fi.Mode().Perm())
	}
}

// A lock file or a state file this user cannot use, and a folder it cannot
// make the lock in, fail closed; the words name the way back. A file of this
// user's own is named by its mode, and only one of another user's by that
// user (decision 097).
func TestIssue490_UnusableStateFailsClosedAndNamesTheWayBack(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("root opens every file; these cases need another user")
	}
	path := filepath.Join(t.TempDir(), "state.json")
	store := newStateStore(path)
	seedCode(t, store)
	before, _ := os.ReadFile(path)
	unchanged := func(what string) {
		t.Helper()
		if after, _ := os.ReadFile(path); !bytes.Equal(before, after) {
			t.Fatalf("%s changed the state file", what)
		}
	}
	says := func(what string, err error, words ...string) {
		t.Helper()
		if err == nil {
			t.Fatalf("%s: no error", what)
		}
		for _, w := range words {
			if !strings.Contains(err.Error(), w) {
				t.Fatalf("%s does not say %q: %v", what, w, err)
			}
		}
		if strings.Contains(err.Error(), "belongs to") || strings.Contains(err.Error(), "chown") {
			t.Fatalf("%s blames another user for this user's own file: %v", what, err)
		}
	}
	lock := path + ".lock"
	if err := os.Chmod(lock, 0); err != nil {
		t.Fatal(err)
	}
	_, err := store.update(func(st *hubState) error { st.Pairing.Failures++; return nil })
	says("an unusable lock file", err, "cannot be opened by this user", "nothing was changed", "Check the mode")
	unchanged("an unusable lock file")
	if err := os.Chmod(lock, 0o600); err != nil {
		t.Fatal(err)
	}

	// Without a lock file, the write makes it before it reads the state, so
	// the words claim only that the state was not changed.
	if err := os.Remove(lock); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(path, 0); err != nil {
		t.Fatal(err)
	}
	_, err = store.update(func(st *hubState) error { st.Pairing.Failures++; return nil })
	says("an unreadable state file", err, "cannot be opened by this user", "the Hub's state was not changed", "Check the mode")
	if _, lerr := os.Lstat(lock); lerr != nil || strings.Contains(err.Error(), "nothing was changed") {
		t.Fatalf("an unreadable state file, its lock file made (%v): %v", lerr, err)
	}
	// Seen as another user, the same file names its owner and the way back.
	saved := geteuid
	geteuid = func() int { return os.Geteuid() + 1 }
	_, err = store.load()
	geteuid = saved
	if want := fmt.Sprintf("belongs to uid %d and cannot be opened by this user, uid %d", os.Geteuid(), os.Geteuid()+1); err == nil ||
		!strings.Contains(err.Error(), want) || !strings.Contains(err.Error(), "Give the Hub's folder and both its state files to the user the Hub's service runs as") {
		t.Fatalf("another user's state file: %v", err)
	}
	if err := os.Chmod(path, 0o600); err != nil {
		t.Fatal(err)
	}
	unchanged("an unreadable state file")

	if err := os.Remove(lock); err != nil {
		t.Fatal(err)
	}
	dir := filepath.Dir(path)
	if err := os.Chmod(dir, 0o500); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Chmod(dir, 0o700) })
	_, err = store.update(func(st *hubState) error { st.Pairing.Failures++; return nil })
	if err == nil || !strings.Contains(err.Error(), "cannot be made") || !strings.Contains(err.Error(), "nothing was changed") {
		t.Fatalf("a folder without room for the lock file: %v", err)
	}
	unchanged("a folder without room for the lock file")

	// A folder this user cannot search hides the state file's owner too: the
	// words still say what was not changed and where to look.
	if err := os.Chmod(dir, 0o600); err != nil {
		t.Fatal(err)
	}
	_, err = store.load()
	says("a folder this user cannot search", err, "cannot be read by this user", "the Hub's state was not changed", "Check the mode of the file and of its folder")
	if err := os.Chmod(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	unchanged("a folder this user cannot search")
}

func TestIssue490_AFilesystemWithoutFileLocksFailsClosed(t *testing.T) {
	path := filepath.Join(t.TempDir(), "state.json")
	store := newStateStore(path)
	seedCode(t, store)
	before, _ := os.ReadFile(path)
	saved := flock
	flock = func(int, int) error { return syscall.ENOTSUP }
	t.Cleanup(func() { flock = saved })
	// Without a lock file, the write makes it before it tries the lock, so
	// the words claim only that the state was not changed.
	if err := os.Remove(path + ".lock"); err != nil {
		t.Fatal(err)
	}
	_, err := store.update(func(st *hubState) error { st.Pairing.Failures++; return nil })
	if err == nil || !strings.Contains(err.Error(), "does not support the file lock") || !strings.Contains(err.Error(), "Keep the Hub's folder on a local disk") ||
		!strings.Contains(err.Error(), "the Hub's state was not changed") {
		t.Fatalf("no flock: %v", err)
	}
	if _, lerr := os.Lstat(path + ".lock"); lerr != nil || strings.Contains(err.Error(), "nothing was changed") {
		t.Fatalf("no flock, the lock file made (%v): %v", lerr, err)
	}
	if after, _ := os.ReadFile(path); !bytes.Equal(before, after) {
		t.Fatal("a write without the lock changed the file")
	}
}

// An attempt starts from the higher of the server's count and the state
// file's, read before the attempt is verified: a write that then fails
// before it reads the file counts on from there (decision 097).
func TestIssue490_AnAttemptCountsOnFromTheFile(t *testing.T) {
	fx := newPairingFixture(t)
	// Four wrong attempts this server did not count.
	if _, err := fx.store.update(func(st *hubState) error { st.Pairing.Failures = maxCodeFailures - 1; return nil }); err != nil {
		t.Fatal(err)
	}
	saved := flock
	flock = func(int, int) error { return syscall.ENOTSUP }
	t.Cleanup(func() { flock = saved })
	ctx := context.Background()
	if _, err := fx.client().Handshake(ctx, "TULIP-ANCHOR-00"); !errors.Is(err, pairing.ErrCodeRejected) {
		t.Fatalf("the wrong attempt: %v", err)
	}
	var apiErr *pairing.APIError
	if _, err := fx.client().Handshake(ctx, fx.code); !errors.As(err, &apiErr) || !strings.Contains(apiErr.Body, "locked") {
		t.Fatalf("the right code after %d wrong attempts in the file and one more: %v", maxCodeFailures-1, err)
	}

	// The same for an attempt on a session that was open before the file
	// held the count.
	flock = saved
	fx = newPairingFixture(t)
	id, confirm := fx.openSession(t, "TULIP-ANCHOR-00")
	if _, err := fx.store.update(func(st *hubState) error { st.Pairing.Failures = maxCodeFailures - 1; return nil }); err != nil {
		t.Fatal(err)
	}
	flock = func(int, int) error { return syscall.ENOTSUP }
	if status, msg, err := fx.finishSession(id, confirm); err != nil || status != http.StatusForbidden || !strings.Contains(msg, "rejected") {
		t.Fatalf("the wrong attempt on the earlier session: HTTP %d %q %v", status, msg, err)
	}
	if _, err := fx.client().Handshake(ctx, fx.code); !errors.As(err, &apiErr) || !strings.Contains(apiErr.Body, "locked") {
		t.Fatalf("the right code after the earlier session's attempt: %v", err)
	}
}

// A writer that is refused makes no lock file: one left to the wrong user
// would shut the Hub's service out of its state.
func TestIssue490_ARefusedWriterMakesNoLockFile(t *testing.T) {
	path := filepath.Join(t.TempDir(), "state.json")
	store := newStateStore(path)
	seedCode(t, store)
	lock := path + ".lock"
	if err := os.Remove(lock); err != nil {
		t.Fatal(err)
	}
	before, _ := os.ReadFile(path)
	saved := geteuid
	geteuid = func() int { return os.Geteuid() + 1 }
	t.Cleanup(func() { geteuid = saved })
	_, err := store.update(func(st *hubState) error { st.Pairing.Failures++; return nil })
	if err == nil || !strings.Contains(err.Error(), "cannot make it so") || !strings.Contains(err.Error(), "nothing was changed") {
		t.Fatalf("another user's first write: %v", err)
	}
	if _, err := os.Lstat(lock); !os.IsNotExist(err) {
		t.Fatalf("a refused writer made the lock file: %v", err)
	}
	if entries, _ := os.ReadDir(filepath.Dir(path)); len(entries) != 1 {
		t.Fatalf("a refused writer left files behind: %v", entries)
	}
	if after, _ := os.ReadFile(path); !bytes.Equal(before, after) {
		t.Fatal("a refused write changed the state file")
	}
}

// A new lock file that root hands over has its owner and mode before it has
// its name: no writer ever finds one of the wrong user, and one whose
// hand-over fails, or whose hard link is refused, leaves nothing behind.
func TestIssue490_ANewLockFileIsWholeBeforeItHasItsName(t *testing.T) {
	savedEuid, savedChown, savedLink := geteuid, chownLock, linkLock
	t.Cleanup(func() { geteuid, chownLock, linkLock = savedEuid, savedChown, savedLink })
	// Root, as far as the decision goes: the new lock is handed to the
	// folder's owner. That is this user, which this user may do as well; run
	// as root, the folder is given to another user first.
	geteuid = func() int { return 0 }
	owner := os.Geteuid()
	folder := func() string {
		dir := t.TempDir()
		if os.Geteuid() == 0 {
			owner = 4242
			if err := os.Chown(dir, 4242, 4343); err != nil {
				t.Fatal(err)
			}
		}
		return dir
	}

	path := filepath.Join(folder(), "state.json")
	lock := path + ".lock"
	handed := 0
	chownLock = func(f *os.File, uid, gid int) error {
		handed++
		if _, err := os.Lstat(lock); !os.IsNotExist(err) {
			t.Errorf("the lock file had its name before its owner: %v", err)
		}
		if fi, err := f.Stat(); err != nil || fi.Mode().Perm() != 0o600 {
			t.Errorf("the lock file was handed over before it was private: %v %v", fi.Mode().Perm(), err)
		}
		if uid != owner {
			t.Errorf("handed to uid %d, want the folder's owner, uid %d", uid, owner)
		}
		return f.Chown(uid, gid)
	}
	seedCode(t, newStateStore(path))
	if handed != 1 {
		t.Fatalf("handed over %d times", handed)
	}
	if fi, err := os.Lstat(lock); err != nil || !fi.Mode().IsRegular() || fi.Mode().Perm() != 0o600 {
		t.Fatalf("the lock file: %v %v", fi, err)
	} else if st, ok := fi.Sys().(*syscall.Stat_t); ok && int(st.Uid) != owner {
		t.Fatalf("the lock file belongs to uid %d, want %d", st.Uid, owner)
	}
	if entries, _ := os.ReadDir(filepath.Dir(path)); len(entries) != 2 {
		t.Fatalf("a temporary file was left: %v", entries)
	}

	fails := []struct {
		name  string
		stub  func()
		words []string
	}{
		{"a hand-over that fails", func() {
			chownLock = func(*os.File, int, int) error { return syscall.EPERM }
		}, []string{"cannot be given to uid", "nothing was changed"}},
		// EPERM has two causes the Hub cannot tell apart, so both are named.
		{"a hard link that is refused", func() {
			chownLock = savedChown
			linkLock = func(string, string) error { return &os.LinkError{Op: "link", Err: syscall.EPERM} }
		}, []string{"the hard link root makes it with was refused", "the storage has no hard links", "fs.protected_hardlinks", "nothing was changed",
			fmt.Sprintf("Run the command as uid %d, the user the Hub's state must belong to", owner)}},
		{"storage without hard links", func() {
			linkLock = func(string, string) error { return &os.LinkError{Op: "link", Err: syscall.ENOTSUP} }
		}, []string{"the storage does not support the hard link root makes it with", "nothing was changed",
			fmt.Sprintf("Run the command as uid %d, the user the Hub's state must belong to", owner)}},
	}
	for _, c := range fails {
		c.stub()
		fresh := filepath.Join(folder(), "state.json")
		_, err := newStateStore(fresh).update(func(st *hubState) error { st.Version = stateVersion; return nil })
		if err == nil {
			t.Fatalf("%s: the write went through", c.name)
		}
		for _, w := range c.words {
			if !strings.Contains(err.Error(), w) {
				t.Errorf("%s does not say %q: %v", c.name, w, err)
			}
		}
		if entries, _ := os.ReadDir(filepath.Dir(fresh)); len(entries) != 0 {
			t.Errorf("%s left files behind: %v", c.name, entries)
		}
	}
}

// The user the Hub's state belongs to makes the lock file under its own name:
// no hand-over is due, so it takes no hard link, and storage without hard
// links, on which an earlier Hub worked, keeps working for that user. A umask
// that takes the owner's bits does not shut the next writer out.
func TestIssue490_TheStatesOwnUserMakesTheLockFileWithoutALink(t *testing.T) {
	saved := linkLock
	t.Cleanup(func() { linkLock = saved })
	linked := 0
	linkLock = func(string, string) error {
		linked++
		return &os.LinkError{Op: "link", Err: syscall.EPERM}
	}
	for _, umask := range []int{0o022, 0o377} {
		path := filepath.Join(t.TempDir(), "state.json")
		old := syscall.Umask(umask)
		seedCode(t, newStateStore(path))
		syscall.Umask(old)
		if linked != 0 {
			t.Fatalf("umask %#o: the state's own user took %d hard links", umask, linked)
		}
		fi, err := os.Lstat(path + ".lock")
		if err != nil || !fi.Mode().IsRegular() || fi.Mode().Perm() != 0o600 {
			t.Fatalf("umask %#o: the lock file: %v %v", umask, fi, err)
		}
		if st := fi.Sys().(*syscall.Stat_t); int(st.Uid) != os.Geteuid() || st.Nlink != 1 {
			t.Fatalf("umask %#o: the lock file belongs to uid %d with %d links", umask, st.Uid, st.Nlink)
		}
		if entries, _ := os.ReadDir(filepath.Dir(path)); len(entries) != 2 {
			t.Fatalf("umask %#o: files besides the state and its lock: %v", umask, entries)
		}
		if _, err := newStateStore(path).update(func(st *hubState) error { st.Pairing.Failures++; return nil }); err != nil {
			t.Fatalf("umask %#o: the next write: %v", umask, err)
		}
	}
}

// A writer that finds the lock file made by another a moment before it makes
// its own locks the other's file, so both lock the same one: where the state's
// own user makes it under its name, and where root hands it over and links it.
func TestIssue490_AWriterThatComesSecondLocksTheFirstOnesFile(t *testing.T) {
	savedEuid, savedCreate, savedLink := geteuid, createLock, linkLock
	t.Cleanup(func() { geteuid, createLock, linkLock = savedEuid, savedCreate, savedLink })
	for _, asRoot := range []bool{false, true} {
		way := map[bool]string{false: "made under its name", true: "handed over and linked"}[asRoot]
		// Root, as far as the decision goes, hands the lock file to the
		// folder's owner; run as root, the folder is another user's.
		geteuid = savedEuid
		folder := t.TempDir
		if asRoot {
			geteuid = func() int { return 0 }
			folder = func() string {
				dir := t.TempDir()
				if os.Geteuid() == 0 {
					if err := os.Chown(dir, 4242, 4343); err != nil {
						t.Fatal(err)
					}
				}
				return dir
			}
		}
		var created, linked atomic.Int32
		var theirs os.FileInfo
		first := func(name string) {
			if err := os.WriteFile(name, nil, 0o600); err != nil {
				t.Fatal(err)
			}
			theirs, _ = os.Stat(name)
		}
		createLock = func(name string) (*os.File, error) { created.Add(1); first(name); return savedCreate(name) }
		linkLock = func(old, name string) error { linked.Add(1); first(name); return savedLink(old, name) }
		path := filepath.Join(folder(), "state.json")
		seedCode(t, newStateStore(path))
		if asRoot != (linked.Load() == 1) || asRoot == (created.Load() == 1) {
			t.Fatalf("%s: made %d times, linked %d times", way, created.Load(), linked.Load())
		}
		if mine, err := os.Stat(path + ".lock"); err != nil || theirs == nil || !os.SameFile(mine, theirs) {
			t.Fatalf("%s: the lock file is not the one the first writer made: %v", way, err)
		}
		if entries, _ := os.ReadDir(filepath.Dir(path)); len(entries) != 2 {
			t.Fatalf("%s: a temporary file was left: %v", way, entries)
		}

		// Writers that all find no lock file end on one and lose nothing.
		created.Store(0)
		linked.Store(0)
		createLock = func(name string) (*os.File, error) { created.Add(1); return savedCreate(name) }
		linkLock = func(old, name string) error { linked.Add(1); return savedLink(old, name) }
		for round := 0; round < 10; round++ {
			fresh := filepath.Join(folder(), "state.json")
			seedCode(t, newStateStore(fresh))
			if err := os.Remove(fresh + ".lock"); err != nil {
				t.Fatal(err)
			}
			const writers = 8
			var wg sync.WaitGroup
			start := make(chan struct{})
			for i := 0; i < writers; i++ {
				wg.Add(1)
				go func() {
					defer wg.Done()
					<-start
					if _, err := newStateStore(fresh).update(func(st *hubState) error { st.Pairing.Failures++; return nil }); err != nil {
						t.Error(err)
					}
				}()
			}
			close(start)
			wg.Wait()
			st, err := newStateStore(fresh).load()
			if err != nil {
				t.Fatal(err)
			}
			if st.Pairing.Failures != writers {
				t.Fatalf("%s, round %d: %d of %d writes kept", way, round, st.Pairing.Failures, writers)
			}
			if entries, _ := os.ReadDir(filepath.Dir(fresh)); len(entries) != 2 {
				t.Fatalf("%s, round %d: files besides the state and its lock: %v", way, round, entries)
			}
		}
		if asRoot != (linked.Load() > 0) || asRoot == (created.Load() > 0) {
			t.Fatalf("%s: made %d times, linked %d times", way, created.Load(), linked.Load())
		}
		createLock, linkLock = savedCreate, savedLink
	}
}

// A lock file with a second link is never given another owner or mode: the
// change would reach the file the other link names.
func TestIssue490_ALockFileWithASecondLinkIsLeftAsItIs(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "state.json")
	store := newStateStore(path)
	seedCode(t, store)
	other := filepath.Join(dir, "other")
	if err := os.Link(path+".lock", other); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(other, 0o644); err != nil {
		t.Fatal(err)
	}
	before, _ := os.ReadFile(path)
	_, err := store.update(func(st *hubState) error { st.Pairing.Failures++; return nil })
	if err == nil || !strings.Contains(err.Error(), "2 links") || !strings.Contains(err.Error(), "nothing was changed") ||
		!strings.Contains(err.Error(), "such as a .state.json.lock-*.tmp beside it") {
		t.Fatalf("a lock file with a second link: %v", err)
	}
	if fi, _ := os.Stat(other); fi.Mode().Perm() != 0o644 {
		t.Fatalf("the other link's file is %v", fi.Mode().Perm())
	}
	if after, _ := os.ReadFile(path); !bytes.Equal(before, after) {
		t.Fatal("the state file changed")
	}
}

// The real owner run: only as root (run by hand with sudo; CI's runner is no
// root). The decision itself is tested everywhere (issue490_owner_test.go).
func TestIssue490_AsRootAWriteKeepsTheStateFilesOwner(t *testing.T) {
	if os.Geteuid() != 0 {
		t.Skip("needs root")
	}
	const uid, gid = 4242, 4343
	dir := t.TempDir()
	path := filepath.Join(dir, "state.json")
	store := newStateStore(path)
	seedCode(t, store)
	if err := os.Chown(path, uid, gid); err != nil {
		t.Fatal(err)
	}
	// A stray lock file of an earlier build: root's, 0644.
	if err := os.Chmod(path+".lock", 0o644); err != nil {
		t.Fatal(err)
	}
	if _, err := store.update(func(st *hubState) error { st.Pairing.Failures++; return nil }); err != nil {
		t.Fatal(err)
	}
	ownerIs(t, path, uid, gid, 0o600)
	ownerIs(t, path+".lock", uid, gid, 0o600)

	// New files take their folder's owner.
	if err := os.Chown(dir, uid, gid); err != nil {
		t.Fatal(err)
	}
	fresh := filepath.Join(dir, "fresh.json")
	seedCode(t, newStateStore(fresh))
	ownerIs(t, fresh, uid, gid, 0o600)
	ownerIs(t, fresh+".lock", uid, gid, 0o600)

	// A state file left to root in a folder the service owns goes back to
	// the folder's owner on root's next write — the way back the refusal names.
	if err := os.Chown(fresh, 0, 0); err != nil {
		t.Fatal(err)
	}
	if err := os.Chown(fresh+".lock", 0, 0); err != nil {
		t.Fatal(err)
	}
	if _, err := newStateStore(fresh).update(func(st *hubState) error { st.Pairing.Failures++; return nil }); err != nil {
		t.Fatal(err)
	}
	ownerIs(t, fresh, uid, gid, 0o600)
	ownerIs(t, fresh+".lock", uid, gid, 0o600)

	// As root, a lock file with a second link keeps its owner and mode: the
	// change would reach the file the other link names.
	other := filepath.Join(dir, "other")
	if err := os.Remove(fresh + ".lock"); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(other, nil, 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.Link(other, fresh+".lock"); err != nil {
		t.Fatal(err)
	}
	if _, err := newStateStore(fresh).update(func(st *hubState) error { st.Pairing.Failures++; return nil }); err == nil || !strings.Contains(err.Error(), "2 links") {
		t.Fatalf("a lock file with a second link as root: %v", err)
	}
	ownerIs(t, other, 0, 0, 0o644)

	// As root, nothing is made or changed at a link's target.
	target := filepath.Join(t.TempDir(), "target")
	if err := os.Remove(path + ".lock"); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(target, path+".lock"); err != nil {
		t.Fatal(err)
	}
	if _, err := store.update(func(st *hubState) error { st.Pairing.Failures++; return nil }); err == nil || !strings.Contains(err.Error(), "is a link") {
		t.Fatalf("a linked lock file as root: %v", err)
	}
	if _, err := os.Lstat(target); !os.IsNotExist(err) {
		t.Fatalf("root made the link's target: %v", err)
	}
}

func ownerIs(t *testing.T, path string, uid, gid int, mode os.FileMode) {
	t.Helper()
	fi, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	st := fi.Sys().(*syscall.Stat_t)
	if int(st.Uid) != uid || int(st.Gid) != gid || fi.Mode().Perm() != mode {
		t.Fatalf("%s is %d:%d %v, want %d:%d %v", path, st.Uid, st.Gid, fi.Mode().Perm(), uid, gid, mode)
	}
}

// The refusal for another user, through the effective user the decision reads.
func TestIssue490_AnotherUsersWriteThatCannotKeepTheOwnerIsRefused(t *testing.T) {
	path := filepath.Join(t.TempDir(), "state.json")
	store := newStateStore(path)
	seedCode(t, store)
	before, _ := os.ReadFile(path)
	saved := geteuid
	geteuid = func() int { return os.Geteuid() + 1 }
	t.Cleanup(func() { geteuid = saved })
	_, err := store.update(func(st *hubState) error { st.Pairing.Failures++; return nil })
	want := "must belong to uid " + strconv.Itoa(os.Geteuid()) + ", and this user, uid " + strconv.Itoa(os.Geteuid()+1) + ", cannot make it so"
	if err == nil || !strings.Contains(err.Error(), want) || !strings.Contains(err.Error(), "Give the Hub's folder and both its state files to the user the Hub's service runs as") {
		t.Fatalf("another user's write: %v", err)
	}
	if after, _ := os.ReadFile(path); !bytes.Equal(before, after) {
		t.Fatal("a refused write changed the file")
	}
	if entries, _ := os.ReadDir(filepath.Dir(path)); len(entries) != 2 {
		t.Fatalf("a refused write left files behind: %v", entries)
	}
}
