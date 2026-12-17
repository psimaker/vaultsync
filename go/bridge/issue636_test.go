package bridge

import (
	"encoding/json"
	"fmt"
	"iter"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	"github.com/prometheus/client_golang/prometheus"
	"github.com/syncthing/syncthing/lib/config"
	"github.com/syncthing/syncthing/lib/fs"
	"github.com/syncthing/syncthing/lib/protocol"
	"github.com/syncthing/syncthing/lib/syncthing"
)

// Syncthing replaces a note in two steps: it removes the old file, then
// renames the new one into place. Neither a scan between the two nor a
// deletion that failed may send a deletion to the other devices (#636).

const (
	issue636FSType = "issue636-faults"
	issue636Base   = "# Note\n\nas both devices had it\n"
	issue636Peer   = "# Note\n\nedited on the other device, the newer text\n"
	issue636Here   = "# Note\n\nedited on this device while the two were apart\n"
	issue636Copy   = "note.sync-conflict-20261201-101010-ABCDEFG.md"
)

// issue636Fault fails the next left calls of op on name that the named
// method of Syncthing's folder makes through its filesystem.
type issue636Fault struct {
	op, name, caller string
	left, fired      int
}

var issue636Faults struct {
	sync.Mutex
	armed []*issue636Fault
	// watch holds, per name, the methods that found it missing.
	watch map[string][]string
	made  int
}

func init() {
	fs.RegisterFilesystemType(issue636FSType, func(uri string, opts ...fs.Option) (fs.Filesystem, error) {
		issue636Faults.Lock()
		issue636Faults.made++
		issue636Faults.Unlock()
		return &issue636FS{Filesystem: fs.NewFilesystem(fs.FilesystemTypeBasic, uri, opts...)}, nil
	})
}

// issue636FS is the basic filesystem with the armed faults.
type issue636FS struct{ fs.Filesystem }

func (f *issue636FS) Lstat(name string) (fs.FileInfo, error) {
	if issue636Fails("Lstat", name) {
		return nil, &os.PathError{Op: "lstat", Path: name, Err: syscall.EMFILE}
	}
	info, err := f.Filesystem.Lstat(name)
	if fs.IsNotExist(err) {
		issue636Saw(name)
	}
	return info, err
}

func (f *issue636FS) Remove(name string) error {
	if issue636Fails("Remove", name) {
		return &os.PathError{Op: "remove", Path: name, Err: syscall.EMFILE}
	}
	return f.Filesystem.Remove(name)
}

func (f *issue636FS) Rename(oldname, newname string) error {
	if issue636Fails("Rename", newname) {
		return &os.LinkError{Op: "rename", Old: oldname, New: newname, Err: syscall.EMFILE}
	}
	return f.Filesystem.Rename(oldname, newname)
}

func issue636Fails(op, name string) bool {
	issue636Faults.Lock()
	defer issue636Faults.Unlock()
	caller, via := "", ""
	for _, fault := range issue636Faults.armed {
		if fault.op != op || fault.name != name || fault.left == 0 {
			continue
		}
		if caller == "" {
			caller, via = issue636Caller()
		}
		if fault.caller == caller && via == op {
			fault.left--
			fault.fired++
			return true
		}
	}
	return false
}

func issue636Saw(name string) {
	issue636Faults.Lock()
	defer issue636Faults.Unlock()
	if seen, ok := issue636Faults.watch[name]; ok {
		if caller, via := issue636Caller(); via == "Lstat" && !slices.Contains(seen, caller) {
			issue636Faults.watch[name] = append(seen, caller)
		}
	}
}

// issue636Caller names the innermost method of Syncthing's folder on the
// stack, the step of the puller or the scanner that made the call, and the
// method of the folder's filesystem it called.
func issue636Caller() (caller, via string) {
	pcs := make([]uintptr, 64)
	frames := runtime.CallersFrames(pcs[:runtime.Callers(2, pcs)])
	for {
		frame, more := frames.Next()
		if _, fn, ok := strings.Cut(frame.Function, "/lib/fs."); ok {
			via, _, _ = strings.Cut(fn[strings.LastIndex(fn, ".")+1:], "-")
		}
		for _, receiver := range []string{"/lib/model.(*sendReceiveFolder).", "/lib/model.(*folder)."} {
			if _, method, ok := strings.Cut(frame.Function, receiver); ok {
				if i := strings.IndexAny(method, ".-"); i >= 0 {
					method = method[:i]
				}
				if method != "inWritableDir" {
					return method, via
				}
			}
		}
		if !more {
			return "", via
		}
	}
}

// issue636Arm fails the next times calls of op on name that caller makes.
func issue636Arm(t *testing.T, op, name, caller string, times int) *issue636Fault {
	t.Helper()
	fault := &issue636Fault{op: op, name: filepath.FromSlash(name), caller: caller, left: times}
	issue636Faults.Lock()
	issue636Faults.armed = append(issue636Faults.armed, fault)
	issue636Faults.Unlock()
	t.Cleanup(func() {
		issue636Faults.Lock()
		issue636Faults.armed, issue636Faults.watch = nil, nil
		issue636Faults.Unlock()
	})
	return fault
}

func (f *issue636Fault) count() int {
	issue636Faults.Lock()
	defer issue636Faults.Unlock()
	return f.fired
}

func (f *issue636Fault) disarm() {
	issue636Faults.Lock()
	defer issue636Faults.Unlock()
	f.left = 0
}

// issue636Watch records which methods find name missing from now on.
func issue636Watch(name string) {
	issue636Faults.Lock()
	defer issue636Faults.Unlock()
	if issue636Faults.watch == nil {
		issue636Faults.watch = map[string][]string{}
	}
	issue636Faults.watch[name] = nil
}

func issue636Seen(name string) []string {
	issue636Faults.Lock()
	defer issue636Faults.Unlock()
	return slices.Clone(issue636Faults.watch[name])
}

// issue636WaitFired waits until every fault has failed n calls. A fault that
// never fires means Syncthing no longer makes the call in that method.
func issue636WaitFired(t *testing.T, n int, faults ...*issue636Fault) {
	t.Helper()
	if waitForCondition(120*time.Second, func() bool {
		return !slices.ContainsFunc(faults, func(f *issue636Fault) bool { return f.count() < n })
	}) {
		return
	}
	for _, f := range faults {
		if got := f.count(); got < n {
			t.Errorf("%s of %s in %s failed %d times, want %d: Syncthing no longer makes that call there", f.op, f.name, f.caller, got, n)
		}
	}
	t.FailNow()
}

// newIssue636Rig is the rig of #315 with notes added by the peer and this
// device's folder on the faulty filesystem, without its watcher or timed
// scans, so the test decides when a scan runs.
func newIssue636Rig(t *testing.T, notes map[string]string, pullerPauseS int) *issue315Rig {
	t.Helper()
	rig := newIssue315Rig(t)
	issue636Faults.Lock()
	made := issue636Faults.made
	issue636Faults.Unlock()
	mu.Lock()
	err := commitConfigLocked(func(cfg *config.Configuration) {
		for i := range cfg.Folders {
			if cfg.Folders[i].ID == issue315FolderID {
				cfg.Folders[i].FilesystemType = issue636FSType
				cfg.Folders[i].FSWatcherEnabled = false
				cfg.Folders[i].RescanIntervalS = 0
				cfg.Folders[i].PullerPauseS = pullerPauseS
			}
		}
	})
	mu.Unlock()
	if err != nil {
		t.Fatalf("configure the folder: %v", err)
	}
	waitFor(t, "the folder on the faulty filesystem", 30*time.Second, func() bool {
		issue636Faults.Lock()
		defer issue636Faults.Unlock()
		return issue636Faults.made > made
	})
	all := map[string]string{"kept.md": "# Kept\n\nnever touched again\n", "edited.md": issue315NoteV1}
	for name, text := range notes {
		issue636WritePeer(t, rig, name, text)
		all[name] = text
	}
	rig.peer.scanAndSettle(t, issue315FolderID)
	rig.waitBridgeHolds(t, rig.own, all)
	return rig
}

func issue636WritePeer(t *testing.T, rig *issue315Rig, name, text string) {
	t.Helper()
	path := filepath.Join(rig.peerVault, filepath.FromSlash(name))
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(text), 0o600); err != nil {
		t.Fatal(err)
	}
}

// issue636Scan scans this device's folder and returns once the scan is done.
func issue636Scan(t *testing.T) {
	t.Helper()
	var msg string
	if !waitForCondition(30*time.Second, func() bool {
		msg = RescanFolder(issue315FolderID)
		return msg == ""
	}) {
		t.Fatalf("RescanFolder = %q", msg)
	}
}

// issue636Idle waits until this device's folder has been idle for a second.
func issue636Idle(t *testing.T) {
	t.Helper()
	since := time.Time{}
	if !waitForCondition(60*time.Second, func() bool {
		if !issue604FolderIdle() {
			since = time.Time{}
			return false
		}
		if since.IsZero() {
			since = time.Now()
		}
		return time.Since(since) >= time.Second
	}) {
		t.Fatalf("the folder did not become idle: %s", GetFolderStatusJSON(issue315FolderID))
	}
}

// issue636Index is the part of the engine's database these tests read.
type issue636Index interface {
	GetDeviceFile(folder string, device protocol.DeviceID, file string) (protocol.FileInfo, bool, error)
	GetGlobalFile(folder string, file string) (protocol.FileInfo, bool, error)
	GetDeviceSequence(folder string, device protocol.DeviceID) (int64, error)
	AllLocalFiles(folder string, device protocol.DeviceID) (iter.Seq[protocol.FileInfo], func() error)
	AllNeededGlobalFiles(folder string, device protocol.DeviceID, order config.PullOrder, limit, offset int) (iter.Seq[protocol.FileInfo], func() error)
	CountLocal(folder string, device protocol.DeviceID) (syncthing.Counts, error)
	CountGlobal(folder string) (syncthing.Counts, error)
	CountNeed(folder string, device protocol.DeviceID) (syncthing.Counts, error)
}

func issue636DB(t *testing.T) issue636Index {
	t.Helper()
	index, ok := issue315Store(t).(issue636Index)
	if !ok {
		t.Fatal("the engine's database lacks the reads these tests use")
	}
	return index
}

// issue636Local returns this device's entry for name.
func issue636Local(t *testing.T, name string) (protocol.FileInfo, bool) {
	t.Helper()
	fi, ok, err := issue636DB(t).GetDeviceFile(issue315FolderID, protocol.LocalDeviceID, filepath.FromSlash(name))
	if err != nil {
		t.Fatal(err)
	}
	return fi, ok
}

func issue636Sequence(t *testing.T) int64 {
	t.Helper()
	sequence, err := issue636DB(t).GetDeviceSequence(issue315FolderID, protocol.LocalDeviceID)
	if err != nil {
		t.Fatal(err)
	}
	return sequence
}

type issue636Completion struct {
	Completion float64 `json:"completion"`
	NeedItems  int     `json:"needItems"`
	Sequence   int64   `json:"sequence"`
}

// issue636PeerView returns what the peer has of this device's index.
func issue636PeerView(t *testing.T, rig *issue315Rig) issue636Completion {
	t.Helper()
	var completion issue636Completion
	rig.peer.mustDo(t, http.MethodGet, "/rest/db/completion?folder="+issue315FolderID+"&device="+DeviceID(), nil, &completion)
	return completion
}

// issue636Settle waits until both devices are idle with nothing to fetch and
// the peer has all of this device's index, for three seconds in a row.
func issue636Settle(t *testing.T, rig *issue315Rig) {
	t.Helper()
	why := ""
	settled := func() bool {
		var st FolderStatus
		if err := json.Unmarshal([]byte(GetFolderStatusJSON(issue315FolderID)), &st); err != nil || st.State != "idle" || st.NeedFiles != 0 {
			why = fmt.Sprintf("this device is %q, needing %d: %s", st.State, st.NeedFiles, st.ErrorMessage)
			return false
		}
		if peer := rig.peer.dbStatus(t, issue315FolderID); peer.State != "idle" || peer.NeedFiles != 0 {
			why = fmt.Sprintf("the peer is %q, needing %d", peer.State, peer.NeedFiles)
			return false
		}
		view, own := issue636PeerView(t, rig), issue636Sequence(t)
		if view.Completion != 100 || view.NeedItems != 0 || view.Sequence != own {
			why = fmt.Sprintf("the peer sees this device %.1f%% complete, needing %d, at sequence %d of %d", view.Completion, view.NeedItems, view.Sequence, own)
			return false
		}
		return true
	}
	since := time.Time{}
	for deadline := time.Now().Add(150 * time.Second); time.Now().Before(deadline); time.Sleep(200 * time.Millisecond) {
		if !settled() {
			since = time.Time{}
			continue
		}
		if since.IsZero() {
			since = time.Now()
		}
		if time.Since(since) >= 3*time.Second {
			return
		}
	}
	t.Fatalf("the two devices did not settle: %s", why)
}

// issue636Expect checks that name holds want on this device and on the peer.
func issue636Expect(t *testing.T, rig *issue315Rig, name, want string) {
	t.Helper()
	if got, err := os.ReadFile(filepath.Join(rig.own, filepath.FromSlash(name))); err != nil || string(got) != want {
		t.Errorf("%s on this device = %q (%v), want %q", name, got, err, want)
	}
	if got, ok := rig.peerFile(t, filepath.FromSlash(name)); !ok || got != want {
		t.Errorf("%s on the peer = %q (there: %v), want %q; the peer's entry: %s", name, got, ok, want, issue604PeerEntry(t, rig, name))
	}
}

// issue636Gone checks that name is on neither device.
func issue636Gone(t *testing.T, rig *issue315Rig, name string) {
	t.Helper()
	if _, err := os.Lstat(filepath.Join(rig.own, filepath.FromSlash(name))); !os.IsNotExist(err) {
		t.Errorf("%s is still on this device (%v)", name, err)
	}
	if _, err := os.Lstat(filepath.Join(rig.peerVault, filepath.FromSlash(name))); !os.IsNotExist(err) {
		t.Errorf("%s is on the peer again (%v); the peer's entry: %s", name, err, issue604PeerEntry(t, rig, name))
	}
}

// issue636NoCopy checks that neither device holds a conflict copy of name.
func issue636NoCopy(t *testing.T, rig *issue315Rig, name string) {
	t.Helper()
	for _, dir := range []string{rig.own, rig.peerVault} {
		if c := issue604CopyOf(t, dir, name); c != "" {
			t.Errorf("a conflict copy of %s is in %s: %s", name, filepath.Base(dir), c)
		}
	}
}

// issue636Counter reads one of Syncthing's counters for this device's folder.
func issue636Counter(t *testing.T, name string) float64 {
	t.Helper()
	families, err := prometheus.DefaultGatherer.Gather()
	if err != nil {
		t.Fatal(err)
	}
	for _, family := range families {
		if family.GetName() != name {
			continue
		}
		for _, metric := range family.GetMetric() {
			for _, label := range metric.GetLabel() {
				if label.GetName() == "folder" && label.GetValue() == issue315FolderID {
					return metric.GetCounter().GetValue()
				}
			}
		}
	}
	return 0
}

func issue636Add(c *syncthing.Counts, fi protocol.FileInfo) {
	switch {
	case fi.IsDeleted():
		c.Deleted++
	case fi.IsDirectory():
		c.Directories++
		c.Bytes += fi.Size
	case fi.IsSymlink():
		c.Symlinks++
		c.Bytes += fi.Size
	default:
		c.Files++
		c.Bytes += fi.Size
	}
}

// issue636CheckCounts recounts the folder from the rows of its index and
// compares the result with the counters Syncthing keeps, and with what the
// peer has of this device's index.
func issue636CheckCounts(t *testing.T, rig *issue315Rig) {
	t.Helper()
	index := issue636DB(t)
	internals := getInternals()
	if internals == nil {
		t.Fatal("the engine is not running")
	}
	local := map[string]protocol.FileInfo{}
	var localCount, globalCount, needCount syncthing.Counts
	files, errFn := index.AllLocalFiles(issue315FolderID, protocol.LocalDeviceID)
	for fi := range files {
		local[fi.Name] = fi
		if fi.LocalFlags&protocol.FlagLocalIgnored == 0 {
			issue636Add(&localCount, fi)
		}
	}
	if err := errFn(); err != nil {
		t.Fatal(err)
	}
	var names, need []string
	globals, errFn := internals.AllGlobalFiles(issue315FolderID)
	for meta := range globals {
		names = append(names, meta.Name)
	}
	if err := errFn(); err != nil {
		t.Fatal(err)
	}
	for _, name := range names {
		gf, ok, err := index.GetGlobalFile(issue315FolderID, name)
		if err != nil || !ok || gf.IsInvalid() {
			continue
		}
		issue636Add(&globalCount, gf)
		if lf, has := local[name]; has && !lf.Version.Equal(gf.Version) || !has && !gf.IsDeleted() {
			issue636Add(&needCount, gf)
			need = append(need, name)
		}
	}
	slices.Sort(need)
	same := func(a, b syncthing.Counts) bool {
		return a.Files == b.Files && a.Directories == b.Directories && a.Symlinks == b.Symlinks && a.Deleted == b.Deleted && a.Bytes == b.Bytes
	}
	for _, c := range []struct {
		what      string
		recounted syncthing.Counts
		kept      func() (syncthing.Counts, error)
	}{
		{"local", localCount, func() (syncthing.Counts, error) { return index.CountLocal(issue315FolderID, protocol.LocalDeviceID) }},
		{"global", globalCount, func() (syncthing.Counts, error) { return index.CountGlobal(issue315FolderID) }},
		{"need", needCount, func() (syncthing.Counts, error) { return index.CountNeed(issue315FolderID, protocol.LocalDeviceID) }},
	} {
		kept, err := c.kept()
		if err != nil {
			t.Fatal(err)
		}
		if !same(kept, c.recounted) {
			t.Errorf("the %s counters %+v differ from the recount %+v", c.what, kept, c.recounted)
		}
	}
	var listed []string
	needed, errFn := index.AllNeededGlobalFiles(issue315FolderID, protocol.LocalDeviceID, config.PullOrderAlphabetic, 0, 0)
	for fi := range needed {
		listed = append(listed, fi.Name)
	}
	if err := errFn(); err != nil {
		t.Fatal(err)
	}
	slices.Sort(listed)
	if !slices.Equal(listed, need) {
		t.Errorf("the files this device needs are %q, the recount says %q", listed, need)
	}

	own := issue636Sequence(t)
	waitFor(t, "the peer to have this device's index", 30*time.Second, func() bool {
		return issue636PeerView(t, rig).Sequence == own
	})
	var remote struct {
		Files []struct {
			Name string `json:"name"`
		} `json:"files"`
	}
	rig.peer.mustDo(t, http.MethodGet, "/rest/db/remoteneed?folder="+issue315FolderID+"&device="+url.QueryEscape(DeviceID()), nil, &remote)
	// A change of the peer's that has not reached this device yet is
	// needed here only in the peer's eyes.
	var theirs []string
	for _, f := range remote.Files {
		if name := filepath.FromSlash(f.Name); slices.Contains(names, name) {
			theirs = append(theirs, name)
		}
	}
	slices.Sort(theirs)
	if !slices.Equal(theirs, need) {
		t.Errorf("the peer counts %q as needed on this device, this device %q", theirs, need)
	}
	t.Logf("recounted at sequence %d: local %+v, global %+v, needed %q", own, localCount, globalCount, need)
}

func TestIssue636_AnInterruptedUpdateKeepsTheNote(t *testing.T) {
	if testing.Short() {
		t.Skip("real peer process; skipped in -short")
	}
	began := time.Now()
	defer func() { t.Logf("duration %s", time.Since(began).Round(time.Millisecond)) }()
	const (
		plain   = "plain.md"        // (a) an update from the peer
		both    = "both.md"         // (c) both devices edited it apart
		waits   = "waits.md"        // (e) deleted here while the peer's update waits
		deleted = "deleted-here.md" // (f) an ordinary deletion here
		restart = "restart.md"      // (d) the engine stops between the two steps
		unread  = "unread.md"       // (g) as (a), and the scan's look at it fails
	)
	rig := newIssue636Rig(t, map[string]string{
		plain: issue636Base, issue636Copy: issue636Base, both: issue636Base,
		waits: issue636Base, deleted: issue636Base, restart: issue636Base, unread: issue636Base,
	}, 0)
	bridgeID := DeviceID()

	// Apart: this device edits both.md; two seconds later the peer edits it
	// and three other notes, so the peer's text is the newer one.
	rig.peer.mustDo(t, http.MethodPost, "/rest/system/pause?device="+bridgeID, nil, nil)
	waitFor(t, "the two apart", 60*time.Second, func() bool { return !bridgeConnected(rig.peer.id) })
	if err := os.WriteFile(filepath.Join(rig.own, both), []byte(issue636Here), 0o600); err != nil {
		t.Fatal(err)
	}
	issue636Scan(t)
	time.Sleep(2 * time.Second)
	for _, name := range []string{plain, issue636Copy, both, waits, unread} {
		rig.writePeer(t, name, issue636Peer)
	}
	rig.peer.scanAndSettle(t, issue315FolderID)

	// Together: each update stops half-way until the test lets it finish,
	// (a) to (c) after the old file is gone, (e) before.
	faults := []*issue636Fault{
		issue636Arm(t, "Rename", plain, "performFinish", 1000),
		issue636Arm(t, "Rename", issue636Copy, "performFinish", 1000),
		issue636Arm(t, "Rename", both, "performFinish", 1000),
		issue636Arm(t, "Lstat", waits, "performFinish", 1000),
		issue636Arm(t, "Rename", unread, "performFinish", 1000),
	}
	look := issue636Arm(t, "Lstat", unread, "newerVersionWaits", 1000)
	issue636Watch(both)
	rig.peer.mustDo(t, http.MethodPost, "/rest/system/resume?device="+bridgeID, nil, nil)
	issue636WaitFired(t, 1, faults...)

	// (c) moved this device's edit to a conflict copy and queued a scan of
	// the copy. Once the copy is in the index, that scan has run.
	waitFor(t, "this device's conflict copy of both.md in its index", 60*time.Second, func() bool {
		copyName := issue604CopyOf(t, rig.own, both)
		_, ok := issue636Local(t, copyName)
		return copyName != "" && ok
	})
	issue636Idle(t)
	entry, _ := issue636Local(t, both)
	t.Logf("before any scan of the test, both.md is recorded deleted: %v; found missing by %q", entry.IsDeleted(), issue636Seen(both))
	for _, name := range []string{plain, issue636Copy, both, unread} {
		if _, err := os.Lstat(filepath.Join(rig.own, name)); !os.IsNotExist(err) {
			t.Fatalf("%s is still here after the first step (%v)", name, err)
		}
	}

	// The user deletes (e) and (f). One scan sees all six missing.
	for _, name := range []string{waits, deleted} {
		if err := os.Remove(filepath.Join(rig.own, name)); err != nil {
			t.Fatal(err)
		}
	}
	pulls := issue636Counter(t, "syncthing_model_folder_pulls_total")
	issue636Scan(t)
	waitFor(t, "the pull the scan scheduled", 60*time.Second, func() bool {
		var st FolderStatus
		return json.Unmarshal([]byte(GetFolderStatusJSON(issue315FolderID)), &st) == nil && st.State == "idle" &&
			(st.NeedFiles == 0 || issue636Counter(t, "syncthing_model_folder_pulls_total") > pulls)
	})
	issue636Idle(t)
	issue636CheckCounts(t, rig)
	if look.count() == 0 {
		t.Errorf("no scan looked at %s through newerVersionWaits; Syncthing no longer makes that call there", unread)
	}

	// The next pull finishes every update.
	for _, f := range append(faults, look) {
		f.disarm()
	}
	if err := os.WriteFile(filepath.Join(rig.own, "trigger.md"), []byte("# Trigger\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	issue636Scan(t)
	issue636Settle(t, rig)
	for _, name := range []string{plain, issue636Copy, both, waits, unread} {
		issue636Expect(t, rig, name, issue636Peer)
	}
	for _, name := range []string{plain, waits, unread} {
		issue636NoCopy(t, rig, name)
	}
	if copyName := issue604CopyOf(t, rig.own, both); copyName == "" {
		t.Errorf("no conflict copy of both.md here")
	} else {
		issue636Expect(t, rig, copyName, issue636Here)
	}
	issue636Gone(t, rig, deleted)

	// (d) The engine stops between the two steps and starts again: its first
	// scan runs before its first pull.
	fault := issue636Arm(t, "Rename", restart, "performFinish", 1000)
	rig.writePeer(t, restart, issue636Peer)
	rig.peer.scanAndSettle(t, issue315FolderID)
	issue636WaitFired(t, 1, fault)
	issue636Idle(t)
	if _, err := os.Lstat(filepath.Join(rig.own, restart)); !os.IsNotExist(err) {
		t.Fatalf("%s is still here after the first step (%v)", restart, err)
	}
	if entry, _ := issue636Local(t, restart); entry.IsDeleted() {
		t.Fatalf("%s is recorded deleted before the stop", restart)
	}
	issue315StopWithConfigOnDisk(t, rig.configDir, issue636FSType)
	fault.disarm()
	if errMsg := StartSyncthing(rig.configDir); errMsg != "" {
		t.Fatalf("StartSyncthing() failed: %s", errMsg)
	}
	issue636Settle(t, rig)
	issue636Expect(t, rig, restart, issue636Peer)
	issue636NoCopy(t, rig, restart)
}

// A note whose newer version cannot be fetched while the peer is away comes
// back with the peer, through the ordinary retry and without a local change.
func TestIssue636_AMissingNoteComesBackWithThePeer(t *testing.T) {
	if testing.Short() {
		t.Skip("real peer process; skipped in -short")
	}
	began := time.Now()
	defer func() { t.Logf("duration %s", time.Since(began).Round(time.Millisecond)) }()
	const away = "away.md"
	rig := newIssue636Rig(t, map[string]string{away: issue636Base}, 2)
	bridgeID := DeviceID()

	fault := issue636Arm(t, "Rename", away, "performFinish", 1000)
	rig.writePeer(t, away, issue636Peer)
	rig.peer.scanAndSettle(t, issue315FolderID)
	issue636WaitFired(t, 1, fault)

	// The peer goes away, and the update's temporary file with it, so no
	// retry can finish the update before the peer is back.
	rig.peer.mustDo(t, http.MethodPost, "/rest/system/pause?device="+bridgeID, nil, nil)
	waitFor(t, "the two apart", 60*time.Second, func() bool { return !bridgeConnected(rig.peer.id) })
	temps, err := filepath.Glob(filepath.Join(rig.own, ".syncthing.*"))
	if err != nil || len(temps) == 0 {
		t.Fatalf("no temporary file of the update here (%v)", err)
	}
	for _, temp := range temps {
		if err := os.Remove(temp); err != nil {
			t.Fatal(err)
		}
	}
	fault.disarm()
	issue636Idle(t)
	if _, err := os.Lstat(filepath.Join(rig.own, away)); !os.IsNotExist(err) {
		t.Fatalf("%s is still here after the first step (%v)", away, err)
	}

	issue636Scan(t)
	scans0 := issue636Counter(t, "syncthing_model_folder_scans_total")
	pulls0 := issue636Counter(t, "syncthing_model_folder_pulls_total")
	if entry, _ := issue636Local(t, away); entry.IsDeleted() {
		t.Errorf("%s is recorded deleted while the peer is away", away)
	}
	time.Sleep(8 * time.Second)
	scansAway := issue636Counter(t, "syncthing_model_folder_scans_total") - scans0
	pullsAway := issue636Counter(t, "syncthing_model_folder_pulls_total") - pulls0

	rig.peer.mustDo(t, http.MethodPost, "/rest/system/resume?device="+bridgeID, nil, nil)
	issue636Settle(t, rig)
	scans := issue636Counter(t, "syncthing_model_folder_scans_total") - scans0
	pulls := issue636Counter(t, "syncthing_model_folder_pulls_total") - pulls0
	t.Logf("while the peer was away for 8 s: %v scans, %v pulls; until both settled: %v scans, %v pulls", scansAway, pullsAway, scans, pulls)
	issue636Expect(t, rig, away, issue636Peer)
	issue636NoCopy(t, rig, away)
	if scans > 1 || pulls > 10 {
		t.Errorf("%v scans and %v pulls after the scan of the test: the scan and the pull keep starting each other", scans, pulls)
	}
}

// A deletion from the peer that fails here is retried, and the item never
// comes back to the peer as new.
func TestIssue636_AFailedDeletionIsRetried(t *testing.T) {
	if testing.Short() {
		t.Skip("real peer process; skipped in -short")
	}
	began := time.Now()
	defer func() { t.Logf("duration %s", time.Since(began).Round(time.Millisecond)) }()
	const (
		behind = "sub/gone.md"     // the look at its directory fails
		note   = "remove-fails.md" // the removal fails, and the look after it
		dir    = "emptydir"        // the same for a directory
	)
	rig := newIssue636Rig(t, map[string]string{behind: issue636Base, note: issue636Base}, 2)
	if err := os.Mkdir(filepath.Join(rig.peerVault, dir), 0o700); err != nil {
		t.Fatal(err)
	}
	rig.peer.scanAndSettle(t, issue315FolderID)
	waitFor(t, "the directory here", 60*time.Second, func() bool {
		info, err := os.Lstat(filepath.Join(rig.own, dir))
		return err == nil && info.IsDir() && issue604FolderIdle()
	})

	faults := []*issue636Fault{
		issue636Arm(t, "Lstat", "sub", "checkToBeDeleted", 1),
		issue636Arm(t, "Remove", note, "deleteFileWithCurrent", 1),
		issue636Arm(t, "Lstat", note, "deleteFileWithCurrent", 1),
		issue636Arm(t, "Remove", dir, "deleteDirOnDisk", 1),
		issue636Arm(t, "Lstat", dir, "deleteDirOnDisk", 1),
	}
	for _, name := range []string{behind, note, dir} {
		if err := os.Remove(filepath.Join(rig.peerVault, filepath.FromSlash(name))); err != nil {
			t.Fatal(err)
		}
	}
	rig.peer.scanAndSettle(t, issue315FolderID)
	issue636WaitFired(t, 1, faults...)
	issue636Idle(t)

	// A scan before the retry finds all three still here.
	issue636Scan(t)
	issue636Settle(t, rig)
	for _, name := range []string{behind, note, dir} {
		issue636Gone(t, rig, name)
	}
}

// A note renamed here only in upper and lower case while a newer version of it
// waits is not missing: it settles as upstream settles it, with the newer text
// in a conflict copy. Only a case-insensitive volume, as on iOS, has the case.
func TestIssue636_ACaseOnlyRenameSettlesAsUpstream(t *testing.T) {
	if testing.Short() {
		t.Skip("real peer process; skipped in -short")
	}
	probe := t.TempDir()
	if err := os.WriteFile(filepath.Join(probe, "Probe"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Lstat(filepath.Join(probe, "probe")); err != nil {
		t.Skip("the volume is case-sensitive, so a case-only rename makes no case conflict here; the test runs on macOS")
	}
	began := time.Now()
	defer func() { t.Logf("duration %s", time.Since(began).Round(time.Millisecond)) }()
	const before, after = "Case.md", "case.md"
	rig := newIssue636Rig(t, map[string]string{before: issue636Base}, 2)
	issue636WritePeer(t, rig, before, issue636Peer)
	fault := issue636Arm(t, "Lstat", before, "performFinish", 1000)
	rig.peer.scanAndSettle(t, issue315FolderID)
	issue636WaitFired(t, 1, fault)
	issue636Idle(t)

	// The pull failed before it touched the note; the user renames it.
	if err := os.Rename(filepath.Join(rig.own, before), filepath.Join(rig.own, after)); err != nil {
		t.Fatal(err)
	}
	issue636Scan(t)
	issue636Idle(t)
	fault.disarm()
	if err := os.WriteFile(filepath.Join(rig.own, "trigger.md"), []byte("# Trigger\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	issue636Scan(t)
	issue636Settle(t, rig)

	for _, side := range []struct{ label, dir string }{{"this device", rig.own}, {"the peer", rig.peerVault}} {
		entries, err := os.ReadDir(side.dir)
		if err != nil {
			t.Fatal(err)
		}
		var names []string
		for _, entry := range entries {
			names = append(names, entry.Name())
		}
		if !slices.Contains(names, after) || slices.Contains(names, before) {
			t.Errorf("%s holds %q, want %s and not %s", side.label, names, after, before)
		}
		if got, err := os.ReadFile(filepath.Join(side.dir, after)); err != nil || string(got) != issue636Base {
			t.Errorf("%s on %s = %q (%v), want the text it had", after, side.label, got, err)
		}
		if c := issue604CopyOf(t, side.dir, before); c == "" {
			t.Errorf("%s holds no conflict copy of %s with the newer text", side.label, before)
		} else if got, err := os.ReadFile(filepath.Join(side.dir, c)); err != nil || string(got) != issue636Peer {
			t.Errorf("%s on %s = %q (%v), want the newer text", c, side.label, got, err)
		}
	}
}
