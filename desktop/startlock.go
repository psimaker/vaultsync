package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"syscall"
	"time"

	"github.com/psimaker/vaultsync/desktop/internal/lock"
)

// start.lock: one look-and-act on the background service at a time (#290,
// decision 098). vaultsync start, stop and the service's removal each look
// at the service manager and act on what they see — load the job, leave it
// alone, stop it, remove it. Two at once acted on the same look: a second
// start loaded the job the first had just loaded (launchd: "Bootstrap
// failed: 5"), and a start loaded the service again in the instant a
// removal took it away. Each takes start.lock for its look-and-act only,
// never for start's wait for the agent's answer: a stop, which a person
// reaches for when a start hangs, never queues behind that wait. The
// service's own run never takes it.

// startLockName is the lock's file in VaultSync's folder; uninstall
// --remove-data knows it (ownLocks, ownedEntries).
const startLockName = "start.lock"

func startLockPath(lay layout) string { return filepath.Join(lay.Base, startLockName) }

// startLockWait is how long a start, stop or removal waits for another's
// look-and-act: the longest such a step can take, and a margin. A variable
// for the tests.
//
// On a Mac the longest step is a stop's, or a load afresh's, wait for a
// booted-out job to go: launchdJobGone looks 300 times, 100 ms apart — 30 s
// and the time each launchctl print takes — after a bootout that may itself
// take a moment. The bound assumes those together stay under 45 s. Where
// measured, a run went about 5 s after its bootout (decision 085, macOS
// 12.7.6 and 27.2), once about 10.5 s after the stop's disable (macOS 27.2,
// decision 098).
//
// Under systemd a disable --now waits for the unit's stop, at most its stop
// timeout: the unit sets none, so systemd's default of 90 s (read on the
// real unit). The bound assumes no step takes longer than that and 15 s;
// stops measured there took under a second.
//
// A holder slower than the bound makes the waiter refuse while it still
// acts, which changes nothing.
var startLockWait = map[string]time.Duration{"darwin": 45 * time.Second, "linux": 105 * time.Second}

// errStartLockBusy: another start, stop or removal held start.lock for
// longer than startLockWait. The caller says what it did not do.
var errStartLockBusy = errors.New("another vaultsync start, stop or removal is at work on the background service")

// startLockUnusable: start.lock could not be taken for another reason than
// a holder — a link, a directory or a file VaultSync may not open in its
// place, or a file system without file locks. The caller says the way out
// (unusableStartLock).
type startLockUnusable struct{ err error }

func (e startLockUnusable) Error() string { return "start.lock could not be taken: " + e.err.Error() }
func (e startLockUnusable) Unwrap() error { return e.err }

// takeStartLock takes start.lock for one look-and-act, waiting for one
// another command holds, at most startLockWait; waited says it had to. A
// wait is said, once, through say — command names who waits — where the
// command's output is a terminal: the line is for a person who watches the
// command. The menu and a script read the command's answer alone, which on
// a Mac the menu shows in four lines (#502). A wait ends with ctx: Ctrl-C
// or a termination signal end it with questionEnded's error, and the
// command then touches nothing (decision 098). The lock file
// is taken as the module's other locks are (lockFileNoCreate: O_NOFOLLOW,
// decision 051) and never makes VaultSync's folder: without that folder
// there is nothing for the lock to guard here, so the command goes on and
// says what it finds. Past the wait it never goes on without the lock
// (errStartLockBusy).
func (a *app) takeStartLock(ctx context.Context, command string, say func(string)) (release func(), waited bool, err error) {
	path := startLockPath(a.lay)
	h, err := lockFileNoCreate(path)
	if errors.Is(err, ErrEngineRunning) {
		waited = true
		if outIsTerminal(a.out) {
			say(fmt.Sprintf("Another vaultsync start, stop or removal of the background service is in progress; this %s waits for it, at most %s.", command, a.startLockWait()))
		}
		h, err = waitForLock(ctx, path, a.startLockWait(), lockFileNoCreate)
		if ctx.Err() != nil {
			// Ended in the wait — also where the lock came free in the
			// same instant: the command acts on nothing.
			if err == nil {
				h.Release()
			}
			return nil, waited, questionEnded(ctx)
		}
	}
	return a.startLockTaken(h, waited, err)
}

// outIsTerminal: w, where a command prints, is a terminal — a person
// watches the command. A test says so for the command it runs.
var outIsTerminal = func(w io.Writer) bool {
	f, ok := w.(*os.File)
	if !ok {
		return false
	}
	st, err := f.Stat()
	return err == nil && st.Mode()&os.ModeCharDevice != 0
}

// tryStartLock takes start.lock without waiting: busy (ErrEngineRunning)
// when another start, stop or removal holds it.
func (a *app) tryStartLock() (release func(), err error) {
	h, err := lockFileNoCreate(startLockPath(a.lay))
	if errors.Is(err, ErrEngineRunning) {
		return nil, err
	}
	release, _, err = a.startLockTaken(h, false, err)
	return release, err
}

func (a *app) startLockTaken(h *lock.Handle, waited bool, err error) (func(), bool, error) {
	switch {
	case err == nil:
		return h.Release, waited, nil
	case errors.Is(err, fs.ErrNotExist):
		return func() {}, waited, nil
	case errors.Is(err, ErrEngineRunning):
		return nil, waited, errStartLockBusy
	}
	return nil, waited, startLockUnusable{err}
}

// startLockUsable looks at start.lock before a command changes anything:
// nil where it can be taken, held or not, or where there is no folder for
// it; startLockUnusable otherwise. It takes the lock for an instant, so a
// file system without file locks shows here and not later.
func (a *app) startLockUsable() error {
	release, err := a.tryStartLock()
	if errors.Is(err, ErrEngineRunning) {
		return nil
	}
	if err != nil {
		return err
	}
	release()
	return nil
}

func (a *app) startLockWait() time.Duration {
	if d, ok := startLockWait[a.goos]; ok {
		return d
	}
	return startLockWait["linux"]
}

// startLockRefusal is start's and stop's word for a lock it could not
// take: held past the wait, nothing was changed and the command can simply
// run again; a wait ended by Ctrl-C changed nothing either; a lock that
// cannot be taken at all is said with its way out.
func (a *app) startLockRefusal(command string, err error) error {
	switch {
	case errors.Is(err, errStartLockBusy):
		return refuse("Another vaultsync start, stop or removal is at work on the background service, and it did not finish within %s; this %s changed nothing. Run vaultsync %s again.", a.startLockWait(), command, command)
	case errors.Is(err, errInterrupted):
		fmt.Fprintln(a.out, "Nothing was changed.")
		return err
	}
	var unusable startLockUnusable
	if errors.As(err, &unusable) {
		return a.unusableStartLock(unusable, "vaultsync "+command, a.svc.withoutFileLocks(command))
	}
	return err
}

// unusableStartLock says why start.lock could not be taken and the way out
// for each cause; again is the command to run once it is put right, and
// noLocks the way out where the file system has no file locks, where no
// VaultSync command can take it (service.withoutFileLocks).
func (a *app) unusableStartLock(e startLockUnusable, again, noLocks string) error {
	start := fmt.Sprintf("VaultSync's lock file %s in %s could not be taken (%v)", startLockName, tildePath(a.home, a.lay.Base), errnoOf(e.err))
	switch {
	case errors.Is(e.err, syscall.ELOOP), errors.Is(e.err, syscall.EISDIR):
		return refuse("%s: a link or a directory stands in its place. Remove it — VaultSync makes the file again — then run %s again.", start, again)
	case errors.Is(e.err, syscall.EACCES), errors.Is(e.err, syscall.EPERM):
		return refuse("%s: it is a file VaultSync may not open, such as one a vaultsync run with sudo made. Remove it — VaultSync makes the file again — then run %s again.", start, again)
	case errors.Is(e.err, syscall.ENOLCK), errors.Is(e.err, syscall.ENOTSUP), errors.Is(e.err, syscall.EOPNOTSUPP):
		return refuse("%s: the file system it is on does not support file locks, which VaultSync needs. %s", start, noLocks)
	}
	return refuse("%s. Put it right, then run %s again.", start, again)
}
