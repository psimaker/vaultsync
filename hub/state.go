package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

// The Hub keeps a tiny state file next to — not inside — Syncthing's config:
// the active pairing code (as its password scalar, never the code itself), the
// devices it paired, and nothing else. Syncthing's config.xml stays the single
// source of truth for devices and folders; this file only records what the Hub
// did so `status` can explain it.
//
// Writes are atomic (temp file + rename) and 0600: the pairing scalar is a
// short-lived secret.
//
// Two processes write the file: `serve` (a failed attempt's count, a recorded
// pairing) and commands such as `vaultsync-hub code`. Every read-modify-write,
// in whichever process, goes through stateStore.update, which holds one lock
// that all of them share from its read to its rename (lockStateFile), so no
// change rests on a stale read and none is lost (decision 097). Readers need
// no lock: a rename always shows a whole file. Both the state file and its
// lock file belong to the Hub's service user (stateTarget), so a command run
// as root does not shut the server out of its own state.

const stateVersion = 1

// maxCodeFailures wrong codes lock the active pairing code (decision 036).
const maxCodeFailures = 5

type pairingCodeState struct {
	Scalar    []byte    `json:"scalar"`
	CreatedAt time.Time `json:"createdAt"`
	ExpiresAt time.Time `json:"expiresAt"`
	Failures  int       `json:"failures"`
}

type pairedDevice struct {
	DeviceID string    `json:"deviceID"`
	Name     string    `json:"name"`
	PairedAt time.Time `json:"pairedAt"`
	Vaults   []string  `json:"vaults"`
}

type hubState struct {
	Version int               `json:"version"`
	Pairing *pairingCodeState `json:"pairing,omitempty"`
	Devices []pairedDevice    `json:"devices"`
}

// errCodeLocked: the active code took maxCodeFailures wrong attempts.
var errCodeLocked = errors.New("the pairing code was locked after repeated wrong attempts — run `vaultsync-hub code` for a new one")

// stateStore is the one way to the state file. load reads it whole, with no
// lock; every change goes through update, which takes the in-process mutex
// and the lock every process shares, re-reads the file, applies the change
// and renames a new file into place. No caller writes with save directly:
// a write outside update could rest on a stale read and undo another
// process's change (decision 097). `serve` keeps nothing of the file between
// requests, so a code issued while it runs is honoured at once.
type stateStore struct {
	path string
	mu   sync.Mutex
	// owner decides who a write leaves the file to (stateFileOwner) and
	// chown hands the new file to them; package seams for tests.
	owner func(statePath string) (fileOwner, error)
	chown func(f *os.File, uid, gid int) error
}

func newStateStore(path string) *stateStore {
	return &stateStore{
		path:  path,
		owner: stateFileOwner,
		chown: func(f *os.File, uid, gid int) error { return f.Chown(uid, gid) },
	}
}

// fileOwner is who a state write leaves the file to.
type fileOwner struct {
	uid, gid int
	change   bool // hand the new file to uid:gid
}

// ownerOf is the owner of a file or folder; a negative gid is "any group".
type ownerOf struct{ uid, gid int }

// stateTarget is who the state file and its lock file must belong to
// (decision 097): the user the Hub's service runs as, read from what is on
// disk. That is the state file's owner, except for a file left to root in a
// folder another user owns, which goes back to the folder's owner. When
// there is no state file yet, root makes it for the folder's owner and any
// other user for themselves. euid is the writer; file is nil when there is
// no state file, dir when the folder's owner is not known.
func stateTarget(euid int, file, dir *ownerOf) ownerOf {
	folderOwned := dir != nil && dir.uid != 0
	switch {
	case file != nil && (file.uid != 0 || !folderOwned):
		return *file
	case folderOwned && (file != nil || euid == 0):
		return *dir
	default:
		return ownerOf{uid: euid, gid: -1}
	}
}

// decideOwner says what a writer does about the owner of one of the two
// files: have is the owner it has (for a new file, the writer's), want the
// one it must have (stateTarget). Root hands it over; any other writer whose
// file would belong to the wrong user is refused.
func decideOwner(path string, euid int, have, want ownerOf) (fileOwner, error) {
	switch {
	case have.uid == want.uid && (euid != 0 || want.gid < 0 || have.gid == want.gid):
		return fileOwner{}, nil
	case euid == 0:
		gid := want.gid
		if gid < 0 {
			gid = have.gid
		}
		return fileOwner{uid: want.uid, gid: gid, change: true}, nil
	default:
		return fileOwner{}, fmt.Errorf("the Hub's state %s must belong to uid %d, and this user, uid %d, cannot make it so; nothing was changed. %s", path, want.uid, euid, wayBack(euid, want, path))
	}
}

// wayBack says what a user does whom the Hub's state shuts out; path is the
// state file or its lock file. The user the state must belong to gets it
// back from root (handBack). Any other user may be a second account, or the
// service itself after the user it runs as was changed; nothing on disk
// tells the two apart, so the words name no uid as the service's and give
// the way that serves both: the Hub's folder and both files go to the user
// the service runs as, and the commands run as that user.
func wayBack(euid int, want ownerOf, path string) string {
	if euid != want.uid {
		return "Give the Hub's folder and both its state files to the user the Hub's service runs as, once, as root, and run the Hub's commands as that user. With the compose setup, that user is PUID and PGID in .env: on the host, in the Hub's folder, `sudo chown -h PUID:PGID hub " + strings.Join(stateFilesInCompose(path), " ") + "` with those numbers, then `docker compose exec hub vaultsync-hub …`."
	}
	return handBack(want, path)
}

// handBack says how the Hub's state goes back to want, the user this process
// is; path is the state file or its lock file. The command on the host names
// the owner by its numbers, which every chown takes, and with -h changes a
// link it is given, never the link's target.
func handBack(want ownerOf, path string) string {
	owner := fmt.Sprint(want.uid)
	if want.gid >= 0 {
		owner += fmt.Sprintf(":%d", want.gid)
	}
	return fmt.Sprintf("Hand the Hub's state back to this user, uid %d, once, as root. With the compose setup: on the host, in the Hub's folder, `sudo chown -h %s %s`, or `docker compose run --rm --no-deps -u 0 hub code`, which as root gives both files to that user (and opens a new pairing code).", want.uid, owner, strings.Join(stateFilesInCompose(path), " "))
}

// stateFilesInCompose names the state file and its lock file as the compose
// setup lays them out on the host, in the Hub's folder; path is either of
// them, the lock file being the state file's name plus ".lock". It names only
// the files there are: chown fails on one that is not, and a released Hub
// that left its state to root made no lock file.
func stateFilesInCompose(path string) []string {
	state := strings.TrimSuffix(path, ".lock")
	var files []string
	for _, f := range []string{state, state + ".lock"} {
		if _, err := os.Lstat(f); err == nil {
			files = append(files, "hub/"+filepath.Base(f))
		}
	}
	if len(files) == 0 {
		files = []string{"hub/" + filepath.Base(state)}
	}
	return files
}

func (s *stateStore) load() (*hubState, error) {
	data, err := os.ReadFile(s.path)
	if errors.Is(err, os.ErrNotExist) {
		return &hubState{Version: stateVersion}, nil
	}
	if errors.Is(err, os.ErrPermission) {
		return nil, stateUnreadable(s.path, err)
	}
	if err != nil {
		return nil, err
	}
	var st hubState
	if err := json.Unmarshal(data, &st); err != nil {
		return nil, fmt.Errorf("state file %s is not valid JSON: %w", s.path, err)
	}
	if st.Version != stateVersion {
		return nil, fmt.Errorf("state file %s has version %d, this hub understands %d", s.path, st.Version, stateVersion)
	}
	return &st, nil
}

// save writes the whole file: a temp file beside it, then a rename. Callers
// hold the state lock (update).
func (s *stateStore) save(st *hubState) error {
	st.Version = stateVersion
	data, err := json.MarshalIndent(st, "", "  ")
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(s.path), 0o700); err != nil {
		return err
	}
	decide, chown := s.owner, s.chown
	if decide == nil {
		decide = stateFileOwner
	}
	if chown == nil {
		chown = func(f *os.File, uid, gid int) error { return f.Chown(uid, gid) }
	}
	owner, err := decide(s.path)
	if err != nil {
		return err
	}
	tmp, err := os.CreateTemp(filepath.Dir(s.path), ".state-*.tmp")
	if err != nil {
		return err
	}
	tmpName := tmp.Name()
	cleanup := func() { _ = os.Remove(tmpName) }
	if err := tmp.Chmod(0o600); err != nil {
		tmp.Close()
		cleanup()
		return err
	}
	if owner.change {
		if err := chown(tmp, owner.uid, owner.gid); err != nil {
			tmp.Close()
			cleanup()
			return fmt.Errorf("keep the owner of %s: %w", s.path, err)
		}
	}
	if _, err := tmp.Write(data); err != nil {
		tmp.Close()
		cleanup()
		return err
	}
	if err := tmp.Sync(); err != nil {
		tmp.Close()
		cleanup()
		return err
	}
	if err := tmp.Close(); err != nil {
		cleanup()
		return err
	}
	if err := os.Rename(tmpName, s.path); err != nil {
		cleanup()
		return err
	}
	return nil
}

// update applies fn with a fresh load and persists the result, holding the
// in-process mutex and the lock every process shares (lockStateFile) from the
// read to the rename. A write that cannot get the lock fails; it never goes
// on without it.
func (s *stateStore) update(fn func(*hubState) error) (*hubState, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	unlock, err := lockStateFile(s.path)
	if err != nil {
		return nil, err
	}
	defer unlock()
	st, err := s.load()
	if err != nil {
		return nil, err
	}
	if err := fn(st); err != nil {
		return nil, err
	}
	if err := s.save(st); err != nil {
		return nil, err
	}
	return st, nil
}

// activePairing returns the pairing code state if one exists and is still
// usable (not expired, not locked out by failures).
func (st *hubState) activePairing(now time.Time) (*pairingCodeState, error) {
	if st.Pairing == nil {
		return nil, errors.New("no pairing code has been issued — run `vaultsync-hub code`")
	}
	if now.After(st.Pairing.ExpiresAt) {
		return nil, errors.New("the pairing code has expired — run `vaultsync-hub code` for a new one")
	}
	if st.Pairing.Failures >= maxCodeFailures {
		return nil, errCodeLocked
	}
	return st.Pairing, nil
}

func (st *hubState) recordDevice(d pairedDevice) {
	for i := range st.Devices {
		if st.Devices[i].DeviceID == d.DeviceID {
			if d.Name != "" {
				st.Devices[i].Name = d.Name
			}
			st.Devices[i].Vaults = mergeStrings(st.Devices[i].Vaults, d.Vaults)
			return
		}
	}
	st.Devices = append(st.Devices, d)
}

// forgetDevice drops the records of deviceID and returns the first one, or
// nil when there was none.
func (st *hubState) forgetDevice(deviceID string) *pairedDevice {
	var dropped *pairedDevice
	kept := st.Devices[:0]
	for _, d := range st.Devices {
		if d.DeviceID == deviceID {
			if dropped == nil {
				dropped = &d
			}
			continue
		}
		kept = append(kept, d)
	}
	st.Devices = kept
	return dropped
}

// errNothingToForget ends forgetDevice's update before the write: the file
// holds no record of the device.
var errNothingToForget = errors.New("no record of the device")

// forgetDevice drops the record of a device the Hub no longer has (decision
// 094) and returns it, or nil when the file holds none — then the file is
// not written at all. The format and its version stay as they are. It goes
// through update, so it holds the lock all writers share from its read to
// its rename (decision 097).
func (s *stateStore) forgetDevice(deviceID string) (*pairedDevice, error) {
	var dropped *pairedDevice
	_, err := s.update(func(st *hubState) error {
		dropped = st.forgetDevice(deviceID)
		if dropped == nil {
			return errNothingToForget
		}
		return nil
	})
	if errors.Is(err, errNothingToForget) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	return dropped, nil
}

func mergeStrings(a, b []string) []string {
	seen := map[string]bool{}
	var out []string
	for _, s := range append(append([]string{}, a...), b...) {
		if !seen[s] {
			seen[s] = true
			out = append(out, s)
		}
	}
	return out
}
