//go:build !windows

package main

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"syscall"
	"time"
)

// stateLockWait bounds the wait for the state lock. The lock is held for one
// small file write, so a longer wait means a writer that hangs; the write then
// fails rather than go on without the lock (decision 097).
var stateLockWait = 5 * time.Second

// flock is flock(2), a package var so tests can stand in for storage that has
// no file locks.
var flock = syscall.Flock

// geteuid and getegid are the effective user and group, package vars so tests
// can stand in for root or for another user.
var (
	geteuid = os.Geteuid
	getegid = os.Getegid
)

// createLock makes a new lock file under its own name, never through a link
// and only if there is none; chownLock and linkLock are fchown(2) on a new
// lock file and link(2). Package vars so tests can stand in for another
// writer that comes first, a hand-over that fails and storage without hard
// links.
var (
	createLock = func(path string) (*os.File, error) {
		return os.OpenFile(path, lockOpenFlags|os.O_CREATE|os.O_EXCL, 0o600)
	}
	chownLock = func(f *os.File, uid, gid int) error { return f.Chown(uid, gid) }
	linkLock  = os.Link
)

// lockStateFile takes the lock that every read-modify-write of the state file
// holds, in whichever process: flock(2) on a lock file beside it. The state
// file cannot carry the lock itself, because each write replaces it by a
// rename. It returns the release.
func lockStateFile(statePath string) (func(), error) {
	lockPath := statePath + ".lock"
	if err := os.MkdirAll(filepath.Dir(lockPath), 0o700); err != nil {
		return nil, fmt.Errorf("the folder of the Hub's state lock %s cannot be made (%v)", lockPath, err)
	}
	want, err := stateOwnerWanted(statePath)
	if err != nil {
		return nil, err
	}
	f, err := openStateLock(lockPath, want)
	if err != nil {
		return nil, err
	}
	// By now the lock file may have been made or put right, so a failure
	// from here on says only that the state was not changed.
	deadline := time.Now().Add(stateLockWait)
	for {
		err := flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)
		if err == nil {
			return func() {
				_ = flock(int(f.Fd()), syscall.LOCK_UN)
				_ = f.Close()
			}, nil
		}
		if !errors.Is(err, syscall.EWOULDBLOCK) {
			f.Close()
			if errors.Is(err, syscall.ENOTSUP) || errors.Is(err, syscall.EOPNOTSUPP) || errors.Is(err, syscall.ENOLCK) || errors.Is(err, syscall.EINVAL) {
				return nil, fmt.Errorf("the Hub's state is on storage that does not support the file lock the Hub needs to keep it whole (flock on %s: %v); the Hub's state was not changed. Keep the Hub's folder on a local disk, or mount its storage with lock support (for NFS, with its lock service running)", lockPath, err)
			}
			return nil, fmt.Errorf("the Hub's state lock %s: %v; the Hub's state was not changed", lockPath, err)
		}
		if time.Now().After(deadline) {
			f.Close()
			return nil, fmt.Errorf("the Hub's state is busy: its lock %s has been held for %s, by another vaultsync-hub or another program on this host; the Hub's state was not changed", lockPath, stateLockWait)
		}
		time.Sleep(2 * time.Millisecond)
	}
}

// lockOpenFlags open a lock file for reading and writing (an exclusive lock
// on NFS needs a descriptor open for writing), never through a link, and
// without waiting on a pipe.
const lockOpenFlags = os.O_RDWR | syscall.O_NOFOLLOW | syscall.O_NONBLOCK

// openStateLock opens the lock file, only if it is a regular file, or makes
// it (makeStateLock). A stray one with another mode or, under root, another
// owner is put right on the descriptor, so nothing is changed at any other
// path, and only while it has one link: a second link would carry the change
// to the file that link names. A writer that is neither root nor the lock's
// owner is refused like one for the state file (decideOwner).
func openStateLock(lockPath string, want ownerOf) (*os.File, error) {
	f, err := os.OpenFile(lockPath, lockOpenFlags, 0)
	if errors.Is(err, os.ErrNotExist) {
		f, err = makeStateLock(lockPath, want)
		if err == nil || !errors.Is(err, os.ErrExist) {
			return f, err
		}
		// Made by another writer a moment ago: theirs is opened like any.
		f, err = os.OpenFile(lockPath, lockOpenFlags, 0)
	}
	if err != nil {
		switch {
		case errors.Is(err, syscall.EISDIR):
			return nil, fmt.Errorf("the Hub's state lock %s is not a regular file; nothing was changed. Remove it", lockPath)
		case errors.Is(err, syscall.ELOOP):
			return nil, fmt.Errorf("the Hub's state lock %s is a link, which the Hub never follows; nothing was changed. Remove the link", lockPath)
		case errors.Is(err, os.ErrPermission):
			return nil, notThisUsers("state lock", lockPath, err, want, "nothing was changed")
		}
		return nil, fmt.Errorf("the Hub's state lock %s cannot be opened (%v); nothing was changed", lockPath, err)
	}
	fi, err := f.Stat()
	if err != nil {
		f.Close()
		return nil, fmt.Errorf("the Hub's state lock %s: %v; nothing was changed", lockPath, err)
	}
	if !fi.Mode().IsRegular() {
		f.Close()
		return nil, fmt.Errorf("the Hub's state lock %s is not a regular file; nothing was changed. Remove it", lockPath)
	}
	have, links := ownerOf{uid: -1, gid: -1}, uint64(1)
	if st, ok := fi.Sys().(*syscall.Stat_t); ok {
		have, links = ownerOf{uid: int(st.Uid), gid: int(st.Gid)}, uint64(st.Nlink)
	}
	owner, err := decideOwner(lockPath, geteuid(), have, want)
	if err != nil {
		f.Close()
		return nil, err
	}
	private := fi.Mode().Perm() == 0o600
	if !owner.change && private {
		return f, nil
	}
	if links != 1 {
		f.Close()
		return nil, fmt.Errorf("the Hub's state lock %s has %d links, and the Hub changes the owner or mode only of a lock file with one; nothing was changed. Remove the lock file and its other links, such as a %s beside it that a writer stopped while making it left", lockPath, links, lockTempPattern(lockPath))
	}
	if owner.change {
		if err := f.Chown(owner.uid, owner.gid); err != nil {
			f.Close()
			return nil, fmt.Errorf("the Hub's state lock %s cannot be given to uid %d (%v); nothing was changed", lockPath, owner.uid, err)
		}
	}
	if !private {
		if err := f.Chmod(0o600); err != nil {
			f.Close()
			if owner.change {
				return nil, fmt.Errorf("the Hub's state lock %s was given to uid %d but cannot be made private (%v); the state itself was not changed", lockPath, owner.uid, err)
			}
			return nil, fmt.Errorf("the Hub's state lock %s cannot be made private (%v); nothing was changed", lockPath, err)
		}
	}
	return f, nil
}

// lockTempPattern names a new lock file's temporary file, as os.CreateTemp
// takes it: the "*" is a number.
func lockTempPattern(lockPath string) string {
	return "." + filepath.Base(lockPath) + "-*.tmp"
}

// makeStateLock makes the lock file with its final owner and mode before any
// other writer can find it, so none ever finds one of the wrong user or mode,
// and one that is refused, or fails before the file has its name, leaves
// nothing behind. A writer that is the user the file must belong to makes it
// under its own name, only if there is none, 0600: it is right the moment it
// has it and needs no hard link. Root, which must hand it over, makes it under
// a temporary name beside it, 0600 and handed to that user, and only then
// links it to its name (link(2)). Nothing ever removes the lock file once it
// has its name: every writer must lock the same file. When another writer
// made it first, the error wraps os.ErrExist and the lock file is theirs to
// open.
func makeStateLock(lockPath string, want ownerOf) (*os.File, error) {
	euid := geteuid()
	owner, err := decideOwner(lockPath, euid, ownerOf{uid: euid, gid: getegid()}, want)
	if err != nil {
		return nil, err
	}
	if !owner.change {
		f, err := createLock(lockPath)
		if errors.Is(err, os.ErrExist) {
			return nil, err
		}
		if err != nil {
			return nil, fmt.Errorf("the Hub's state lock %s cannot be made (%v); nothing was changed", lockPath, err)
		}
		// Born 0600 less the umask, so never more open than that, but a
		// umask that takes the owner's bits would shut the next writer out.
		if fi, err := f.Stat(); err != nil || fi.Mode().Perm() != 0o600 {
			if err := f.Chmod(0o600); err != nil {
				f.Close()
				return nil, fmt.Errorf("the Hub's state lock %s was made but cannot be made private (%v); the Hub's state was not changed", lockPath, err)
			}
		}
		return f, nil
	}
	tmp, err := os.CreateTemp(filepath.Dir(lockPath), lockTempPattern(lockPath))
	if err != nil {
		return nil, fmt.Errorf("the Hub's state lock %s cannot be made (%v); nothing was changed", lockPath, err)
	}
	name := tmp.Name()
	// fail ends with what is left: nothing, or the temporary file when it
	// cannot be removed. advice follows it.
	fail := func(what, advice string) (*os.File, error) {
		tmp.Close()
		if err := os.Remove(name); err != nil {
			return nil, fmt.Errorf("%s; its temporary file %s is left behind (%v) and can be removed%s", what, name, err, advice)
		}
		return nil, fmt.Errorf("%s; nothing was changed%s", what, advice)
	}
	if err := tmp.Chmod(0o600); err != nil {
		return fail(fmt.Sprintf("the Hub's state lock %s cannot be made private (%v)", lockPath, err), "")
	}
	if owner.change {
		if err := chownLock(tmp, owner.uid, owner.gid); err != nil {
			return fail(fmt.Sprintf("the Hub's state lock %s cannot be given to uid %d (%v)", lockPath, owner.uid, err), "")
		}
	}
	if err := linkLock(name, lockPath); err != nil {
		if errors.Is(err, os.ErrExist) {
			tmp.Close()
			_ = os.Remove(name)
			return nil, err
		}
		// Only root links, so the user the file must belong to has a way
		// that needs no link.
		way := fmt.Sprintf(". Run the command as uid %d, the user the Hub's state must belong to: that user's write makes the lock file without a link", owner.uid)
		switch {
		case errors.Is(err, syscall.EPERM):
			return fail(fmt.Sprintf("the Hub's state lock %s cannot be made: the hard link root makes it with was refused (%v), either because the storage has no hard links or because the system refuses root a link to a file it has given to another user (fs.protected_hardlinks, for a root without CAP_FOWNER and CAP_DAC_OVERRIDE)", lockPath, err), way)
		case errors.Is(err, syscall.ENOTSUP) || errors.Is(err, syscall.EOPNOTSUPP):
			return fail(fmt.Sprintf("the Hub's state lock %s cannot be made: the storage does not support the hard link root makes it with (%v)", lockPath, err), way)
		}
		return fail(fmt.Sprintf("the Hub's state lock %s cannot be made (%v)", lockPath, err), "")
	}
	// The lock file has its name; the temporary one goes. Should that fail,
	// the lock works all the same, and only a second name of it is left.
	_ = os.Remove(name)
	return tmp, nil
}

// notThisUsers explains a state file or lock file this user may not open.
// One that belongs to another user names it and the way back (wayBack);
// any other cause, such as a mode, is named as it is. unchanged says what
// was not changed.
func notThisUsers(what, path string, err error, want ownerOf, unchanged string) error {
	euid := geteuid()
	if fi, serr := os.Lstat(path); serr == nil {
		if st, ok := fi.Sys().(*syscall.Stat_t); ok && int(st.Uid) != euid {
			return fmt.Errorf("the Hub's %s %s belongs to uid %d and cannot be opened by this user, uid %d; %s. %s", what, path, st.Uid, euid, unchanged, wayBack(euid, want, path))
		}
	}
	return fmt.Errorf("the Hub's %s %s cannot be opened by this user (%v); %s. Check the mode of the file and of its folder", what, path, err, unchanged)
}

// stateUnreadable is load's error for a state file this user may not read.
// A write reads the state after it has taken the lock, which may have made
// the lock file, so it says only that the state was not changed.
func stateUnreadable(path string, err error) error {
	want, werr := stateOwnerWanted(path)
	if werr != nil {
		return fmt.Errorf("the Hub's state file %s cannot be read by this user (%v); the Hub's state was not changed. Check the mode of the file and of its folder", path, err)
	}
	return notThisUsers("state file", path, err, want, "the Hub's state was not changed")
}

// stateOwnerWanted reads the state file's and its folder's owners and returns
// who both files must belong to (stateTarget).
func stateOwnerWanted(statePath string) (ownerOf, error) {
	var file, dir *ownerOf
	fi, err := os.Stat(statePath)
	switch {
	case err == nil:
		if st, ok := fi.Sys().(*syscall.Stat_t); ok {
			file = &ownerOf{uid: int(st.Uid), gid: int(st.Gid)}
		}
	case !errors.Is(err, os.ErrNotExist):
		return ownerOf{}, err
	}
	if di, err := os.Stat(filepath.Dir(statePath)); err == nil {
		if st, ok := di.Sys().(*syscall.Stat_t); ok {
			dir = &ownerOf{uid: int(st.Uid), gid: int(st.Gid)}
		}
	}
	return stateTarget(geteuid(), file, dir), nil
}

// stateFileOwner decides who a write leaves the new state file to: it is made
// by the writer and must belong to stateTarget's user.
func stateFileOwner(statePath string) (fileOwner, error) {
	want, err := stateOwnerWanted(statePath)
	if err != nil {
		return fileOwner{}, err
	}
	return decideOwner(statePath, geteuid(), ownerOf{uid: geteuid(), gid: getegid()}, want)
}
