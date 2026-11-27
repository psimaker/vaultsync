package main

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"path/filepath"
	"time"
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
// look-and-act: the longest such a step can take, and a margin. On a Mac
// one waits at most 30 s for a booted-out job to go (launchdGone); launchd
// ended a run that ignores TERM about 5 s after bootout, measured on macOS
// 12.7.6 and 27.2. Under systemd a disable --now waits for the unit's stop,
// at most its stop timeout: the unit sets none, so systemd's default of
// 90 s; a stop took under a second where measured. A variable for the
// tests.
var startLockWait = map[string]time.Duration{"darwin": 45 * time.Second, "linux": 105 * time.Second}

// errStartLockBusy: another start, stop or removal held start.lock for
// longer than startLockWait. The caller says what it did not do.
var errStartLockBusy = errors.New("another vaultsync start or stop is at work on the background service")

// takeStartLock takes start.lock for one look-and-act, waiting for one
// another command holds, at most startLockWait; waited says it had to. The
// lock file is taken as the module's other locks are (lockFileNoCreate:
// O_NOFOLLOW, decision 051) and never makes VaultSync's folder: without
// that folder nothing is set up here and nobody holds the lock, so the
// command goes on and says what it finds. Past the wait it never goes on
// without the lock (errStartLockBusy).
func (a *app) takeStartLock() (release func(), waited bool, err error) {
	path := startLockPath(a.lay)
	h, err := lockFileNoCreate(path)
	if errors.Is(err, ErrEngineRunning) {
		waited = true
		h, err = waitForLock(context.Background(), path, a.startLockWait(), lockFileNoCreate)
	}
	switch {
	case err == nil:
		return h.Release, waited, nil
	case errors.Is(err, fs.ErrNotExist):
		return func() {}, waited, nil
	case errors.Is(err, ErrEngineRunning):
		return nil, waited, errStartLockBusy
	}
	return nil, waited, fmt.Errorf("VaultSync's lock file %s could not be taken: %w", tildePath(a.home, path), err)
}

func (a *app) startLockWait() time.Duration {
	if d, ok := startLockWait[a.goos]; ok {
		return d
	}
	return startLockWait["linux"]
}

// startLockRefusal is start's and stop's word for a lock held past the
// wait: nothing was changed, and the command can simply run again.
func (a *app) startLockRefusal(command string, err error) error {
	if !errors.Is(err, errStartLockBusy) {
		return err
	}
	return refuse("Another vaultsync start or stop is at work on the background service, and it did not finish within %s; this %s changed nothing. Run vaultsync %s again.", a.startLockWait(), command, command)
}
