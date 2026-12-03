//go:build unix

package main

import (
	"bytes"
	"context"
	"errors"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/psimaker/vaultsync/desktop/internal/lock"
)

// #290, point 3: start, stop and the service's removal at once. Two of them
// each looked at the service manager and acted on what they saw: a second
// start's bootstrap of the job the first had just loaded failed ("Bootstrap
// failed: 5: Input/output error", seen three times out of three on macOS
// 27.2 after a stop), and a start could load the service again in the
// instant an uninstall took it away.

// twin is a second command on the same computer: the same service manager
// and folders, its own output.
func twin(a *app) *app {
	b := *a
	b.out = &bytes.Buffer{}
	return &b
}

// meanwhile runs cmd in a goroutine the moment the first call that starts
// with prefix is made — before the fake answers it — and returns what cmd
// did against the service manager while that call was held, and a wait for
// cmd's end. A command that waits its turn makes no call meanwhile.
func meanwhile(t *testing.T, run *fakeRunner, prefix string, cmd func() error) (during func() []string, done func() error) {
	t.Helper()
	var seen []string
	fired := false
	errc := make(chan error, 1)
	run.onCall = func(call string) {
		if fired || !strings.HasPrefix(call, prefix) {
			return
		}
		fired = true
		before := len(run.callsSoFar())
		go func() { errc <- cmd() }()
		// Long enough for a command that does not wait its turn to have
		// asked the service manager something.
		time.Sleep(300 * time.Millisecond)
		seen = run.callsSoFar()[before:]
	}
	return func() []string {
			if !fired {
				t.Fatalf("no call %q was made, so this test tests nothing", prefix)
			}
			return seen
		}, func() error {
			select {
			case err := <-errc:
				return err
			case <-time.After(60 * time.Second):
				t.Fatal("the second command did not end")
				return nil
			}
		}
}

func countCalls(calls []string, prefix string) int {
	n := 0
	for _, c := range calls {
		if strings.HasPrefix(c, prefix) {
			n++
		}
	}
	return n
}

// Two starts after a stop: the second looked while the first loaded the job,
// found nothing loaded, and loaded it too — and the first's bootstrap then
// failed with launchd's exit 5 while the service ran. The second now waits
// for the first's look-and-act and takes what it left: the job runs, and is
// left alone (#290, point 3).
func TestIssue290_TwoStartsAtOnceLoadTheServiceOnce(t *testing.T) {
	a, run := darwinServiceOfThisBuild(t)
	run.loaded, run.disabled = false, true // vaultsync stop
	quickAnswerWait(t)
	holdEngineLock(t, a) // the run that comes up
	answeringAgent(t, a)
	b := twin(a)
	during, done := meanwhile(t, run, "launchctl bootstrap", b.startService)
	if err := a.startService(); err != nil {
		t.Fatalf("the first start: %v\n%s", err, startText(a))
	}
	bErr := done()
	if got := during(); len(got) != 0 {
		t.Fatalf("the second start asked launchd while the first loaded the job: %v", got)
	}
	if bErr != nil || !strings.Contains(startText(b), "already running") {
		t.Fatalf("the second start: %v\n%s", bErr, startText(b))
	}
	if n := countCalls(run.callsSoFar(), "launchctl bootstrap"); n != 1 {
		t.Fatalf("the job was loaded %d times: %v", n, run.callsSoFar())
	}
}

// A start in the instant the service's removal takes the service away loaded
// it again: on a Mac a bootstrap of the file the removal had not yet removed
// (launchd then keeps the job until logout), under systemd an enable --now
// between the removal's disable --now and the unit file's removal. The start
// now waits for the removal's look-and-act and finds the service not
// installed (#290, point 3).
func TestIssue290_AStartDuringTheServicesRemovalLoadsNothing(t *testing.T) {
	for goos, c := range map[string]struct {
		arrange func(t *testing.T) (*app, *fakeRunner)
		removal string
	}{
		"darwin": {darwinServiceOfThisBuild, "launchctl bootout"},
		"linux": {func(t *testing.T) (*app, *fakeRunner) {
			a, run := linuxServiceOfThisBuild(t)
			run.unitActive, run.unitEnabled = true, true
			return a, run
		}, "systemctl --user disable --now"},
	} {
		t.Run(goos, func(t *testing.T) {
			a, run := c.arrange(t)
			quickAnswerWait(t)
			b := twin(a)
			during, done := meanwhile(t, run, c.removal, b.startService)
			if err := a.uninstall(context.Background(), []string{"--yes"}); err != nil {
				t.Fatalf("the removal: %v", err)
			}
			bErr := done()
			if got := during(); len(got) != 0 {
				t.Fatalf("a start asked the service manager while the removal took the service away: %v", got)
			}
			if bErr == nil || !strings.Contains(bErr.Error(), "not installed") {
				t.Fatalf("the start after the removal: %v\n%s", bErr, startText(b))
			}
			calls := run.callsSoFar()
			if n := countCalls(calls, "launchctl bootstrap") + countCalls(calls, "systemctl --user enable"); n != 0 {
				t.Fatalf("the service was loaded again: %v", calls)
			}
			if _, err := os.Stat(mustUnitPath(t, a.svc)); !errors.Is(err, os.ErrNotExist) {
				t.Fatalf("the service's file: %v", err)
			}
		})
	}
}

// A stop while a start waits for the agent's answer: the stop is the command
// a person reaches for when a start hangs, so it does not wait behind that
// answer, and the service stays stopped. The start then says it was stopped
// meanwhile, not that the service runs, and never loads the stopped job
// again — where it had left a run alone (decision 085's guard), launchd
// refused the load of the disabled job with exit 5 (#290, point 3).
func TestIssue290_AStopWhileAStartWaitsForItsAnswer(t *testing.T) {
	for name, c := range map[string]struct {
		arrange func(t *testing.T) (*app, *fakeRunner)
		stopped func(run *fakeRunner) bool
	}{
		"darwin, loaded afresh": {darwinServiceOfThisBuild, func(run *fakeRunner) bool { return run.disabled && !run.loaded }},
		"darwin, left alone": {func(t *testing.T) (*app, *fakeRunner) {
			a, run := darwinServiceOfThisBuild(t)
			holdEngineLock(t, a)
			return a, run
		}, func(run *fakeRunner) bool { return run.disabled && !run.loaded }},
		"linux": {linuxServiceOfThisBuild, func(run *fakeRunner) bool { return !run.unitActive && !run.unitEnabled }},
	} {
		t.Run(name, func(t *testing.T) {
			a, run := c.arrange(t)
			quickAnswerWait(t)
			stop := twin(a)
			var stopErr error
			var stopTook time.Duration
			asked := false
			a.svc.pause = func(d time.Duration) {
				if d != startAnswerEvery || asked {
					return
				}
				asked = true
				began := time.Now()
				stopErr = stop.stopService()
				stopTook = time.Since(began)
			}
			err := a.startService()
			if !asked {
				t.Fatal("the start never waited for an answer, so this test tests nothing")
			}
			if stopErr != nil || stopTook > 5*time.Second {
				t.Fatalf("the stop during the start's wait: %v after %v", stopErr, stopTook)
			}
			if !c.stopped(run) {
				t.Fatalf("the service is not stopped: %v", run.callsSoFar())
			}
			out := startText(a)
			if err == nil || !strings.Contains(err.Error(), "stopped") || strings.Contains(out, "does not answer yet") {
				t.Fatalf("the start overtaken by a stop: %v\n%s", err, out)
			}
			if strings.Contains(err.Error(), "exit status 5") {
				t.Fatalf("the start tried to load the stopped job again: %v", err)
			}
		})
	}
}

// Starts and a stop one after another, each while the one before waits for
// the agent's answer: the service ends as the last of them asked, and an
// earlier start says nothing the later ones made untrue (#290, point 3).
func TestIssue290_StartsAndAStopEndAsTheLastAsked(t *testing.T) {
	for name, c := range map[string]struct {
		order       []string
		running     bool
		firstSaysIt string
	}{
		"start, start, stop": {[]string{"start", "stop"}, false, "stopped"},
		"start, stop, start": {[]string{"stop", "start"}, true, "does not answer yet"},
	} {
		t.Run(name, func(t *testing.T) {
			a, run := darwinServiceOfThisBuild(t)
			quickAnswerWait(t)
			others := map[string]*app{"start": twin(a), "stop": twin(a)}
			ran := false
			var errs []error
			a.svc.pause = func(d time.Duration) {
				if d != startAnswerEvery || ran {
					return
				}
				ran = true
				for _, cmd := range c.order {
					if cmd == "start" {
						errs = append(errs, others[cmd].startService())
					} else {
						errs = append(errs, others[cmd].stopService())
					}
				}
			}
			err := a.startService()
			if !ran {
				t.Fatal("the first start never waited for an answer, so this test tests nothing")
			}
			for i, e := range errs {
				if c.order[i] == "stop" && e != nil {
					t.Fatalf("the stop: %v", e)
				}
			}
			if running := run.loaded && !run.disabled; running != c.running {
				t.Fatalf("the service runs: %v, after %s: %v", running, name, run.callsSoFar())
			}
			said := startText(a)
			if err != nil {
				said += err.Error()
			}
			if !strings.Contains(said, c.firstSaysIt) {
				t.Fatalf("the first start, after %s, said: %s", name, said)
			}
		})
	}
}

// uninstall --remove-data does not take VaultSync's folder apart while a
// start, stop or removal of the service holds start.lock: its probe, before
// anything is asked or changed, names that at once — not the service
// removal's wait for the lock, which would refuse later and in other words
// with the menu-bar icon's start at login already gone (#290, point 3).
func TestIssue290_RemoveDataRefusesBesideAHeldStartLock(t *testing.T) {
	saved := startLockWait
	startLockWait = map[string]time.Duration{"darwin": 2 * time.Second, "linux": 2 * time.Second}
	t.Cleanup(func() { startLockWait = saved })
	a, link := uninstallable(t)
	run := a.svc.run.(*fakeRunner)
	unlock, err := lockFile(startLockPath(a.lay))
	if err != nil {
		t.Fatal(err)
	}
	defer unlock()
	began := time.Now()
	err = a.uninstall(context.Background(), []string{"--remove-data", "--yes"})
	took := time.Since(began)
	if err == nil || refusalText(err) != startBusyRefusal {
		t.Fatalf("a removal beside a held start.lock, refused by the probe: %v", err)
	}
	if took > time.Second {
		t.Fatalf("the refusal came after %v: the removal waited for the lock rather than probing it", took)
	}
	for _, call := range run.callsSoFar() {
		if strings.Contains(call, "disable") || strings.Contains(call, "bootout") || strings.Contains(call, " stop") {
			t.Fatalf("the probe's refusal came after the service manager was asked to remove something: %v", run.callsSoFar())
		}
	}
	if _, err := os.Stat(a.lay.State); err != nil {
		t.Fatalf("the record went: %v", err)
	}
	if _, err := os.Lstat(link); err != nil {
		t.Fatalf("the command link went: %v", err)
	}
}

// start.lock is VaultSync's own file: uninstall --remove-data holds it while
// it takes the folder apart, so a start, stop or removal of the service meets
// a held lock meanwhile, and removes it with the folder (#290, point 3).
func TestIssue290_RemoveDataTakesTheStartLockFile(t *testing.T) {
	a, _ := uninstallable(t)
	writeFile(t, startLockPath(a.lay), "")
	saved := ownEntriesRemovedHook
	t.Cleanup(func() { ownEntriesRemovedHook = saved })
	looked := false
	ownEntriesRemovedHook = func(lay layout) {
		looked = true
		if held, err := lock.Probe(startLockPath(lay)); err != nil || !held {
			t.Errorf("start.lock while the removal takes the folder apart: held=%v %v", held, err)
		}
	}
	if err := a.uninstall(context.Background(), []string{"--remove-data", "--yes"}); err != nil {
		t.Fatalf("the removal: %v", err)
	}
	if !looked {
		t.Fatal("the removal never took the folder apart, so this test tests nothing")
	}
	if _, err := os.Lstat(a.lay.Base); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("VaultSync's folder stayed (%v): start.lock is not its own to the removal", err)
	}
}

// start.lock is never taken through a link (decision 051): something put in
// its place is refused, and nothing is made where it points (#290, point 3).
func TestIssue290_TheStartLockIsNeverTakenThroughALink(t *testing.T) {
	for _, goos := range []string{"darwin", "linux"} {
		t.Run(goos, func(t *testing.T) {
			var a *app
			if goos == "darwin" {
				a, _ = darwinServiceOfThisBuild(t)
			} else {
				a, _ = linuxServiceOfThisBuild(t)
			}
			target := filepath.Join(t.TempDir(), "elsewhere")
			if err := os.Symlink(target, filepath.Join(a.lay.Base, "start.lock")); err != nil {
				t.Fatal(err)
			}
			if err := a.startService(); err == nil {
				t.Fatalf("start went on beside a link in start.lock's place:\n%s", startText(a))
			}
			if _, err := os.Lstat(target); !errors.Is(err, os.ErrNotExist) {
				t.Fatalf("something was made where the link points: %v", err)
			}
		})
	}
}

// A start that waited for another start's look-and-act leaves the job that
// one just loaded alone — also before its run has taken the engine lock,
// when decision 085's look alone would load it afresh and end the run in its
// first moment (decision 098).
func TestIssue290_AStartThatWaitedLeavesTheJustLoadedRunAlone(t *testing.T) {
	a, run := darwinServiceOfThisBuild(t)
	run.loaded, run.disabled = false, true // vaultsync stop
	quickAnswerWait(t)
	answeringAgent(t, a) // the run answers; it has not taken the engine lock
	b := twin(a)
	_, done := meanwhile(t, run, "launchctl bootstrap", b.startService)
	if err := a.startService(); err != nil {
		t.Fatalf("the first start: %v\n%s", err, startText(a))
	}
	if err := done(); err != nil || !strings.Contains(startText(b), "already running") {
		t.Fatalf("the second start: %v\n%s", err, startText(b))
	}
	calls := run.callsSoFar()
	if n := countCalls(calls, "launchctl bootstrap"); n != 1 || countCalls(calls, "launchctl bootout") != 0 {
		t.Fatalf("the run the first start loaded was loaded afresh: %v", calls)
	}
}

// Decision 085's guard looks at launchd once more where a run left alone
// gave no answer, and may load the job afresh: a look-and-act of its own,
// under start.lock. A stop that comes in that instant waits for it — it
// would otherwise disable and boot out the job between the guard's look and
// its load, and launchd refuses the load of a disabled job (exit 5) — and
// then stops the service (#290, point 3).
func TestIssue290_AStopWaitsForTheGuardsLookAndAct(t *testing.T) {
	a, run := darwinServiceOfThisBuild(t)
	holdEngineLock(t, a) // a living run: start leaves it alone
	quickAnswerWait(t)   // and it gives no answer
	stop := twin(a)
	during, done := meanwhile(t, run, "launchctl print-disabled", stop.stopService)
	_ = a.startService()
	stopErr := done()
	if got := during(); len(got) != 0 {
		t.Fatalf("a stop asked launchd while the guard looked and acted: %v", got)
	}
	if stopErr != nil || !run.disabled || run.loaded {
		t.Fatalf("the stop after the guard: %v, disabled=%v loaded=%v %v", stopErr, run.disabled, run.loaded, run.callsSoFar())
	}
}

// A wait for start.lock ends: past startLockWait start, stop and the
// service's removal refuse, say that another start, stop or removal is at
// work and to run the command again, and touch nothing of the service
// (decision 098).
func TestIssue290_AWaitForTheStartLockEnds(t *testing.T) {
	saved := startLockWait
	startLockWait = map[string]time.Duration{"darwin": 50 * time.Millisecond, "linux": 50 * time.Millisecond}
	t.Cleanup(func() { startLockWait = saved })
	for name, c := range map[string]struct {
		goos  string
		cmd   func(a *app) error
		again string
	}{
		"start on a Mac":     {"darwin", (*app).startService, "Run vaultsync start again"},
		"stop on a Mac":      {"darwin", (*app).stopService, "Run vaultsync stop again"},
		"uninstall on a Mac": {"darwin", func(a *app) error { return a.uninstall(context.Background(), []string{"--yes"}) }, "Run vaultsync uninstall again"},
		"start on Linux":     {"linux", (*app).startService, "Run vaultsync start again"},
		"stop on Linux":      {"linux", (*app).stopService, "Run vaultsync stop again"},
	} {
		t.Run(name, func(t *testing.T) {
			var a *app
			var run *fakeRunner
			if c.goos == "darwin" {
				a, run = darwinServiceOfThisBuild(t)
			} else {
				a, run = linuxServiceOfThisBuild(t)
			}
			unlock, err := lockFile(startLockPath(a.lay))
			if err != nil {
				t.Fatal(err)
			}
			defer unlock()
			err = c.cmd(a)
			if err == nil || !strings.Contains(refusalText(err), "Another vaultsync start, stop or removal is at work") || !strings.Contains(refusalText(err), c.again) {
				t.Fatalf("past the wait: %v", err)
			}
			for _, call := range run.callsSoFar() {
				if strings.Contains(call, launchdLabel) || strings.Contains(call, systemdUnit) {
					t.Fatalf("the service was touched without the lock: %v", run.callsSoFar())
				}
			}
			if _, err := os.Stat(mustUnitPath(t, a.svc)); err != nil {
				t.Fatalf("the service's file: %v", err)
			}
		})
	}
}

// serviceActions are the calls that change the service or the menu-bar
// icon's start at login, as against the looks.
func serviceActions(calls []string) []string {
	var acts []string
	for _, c := range calls {
		for _, verb := range []string{"launchctl bootstrap", "launchctl bootout", "launchctl enable", "launchctl disable", "launchctl kickstart", "systemctl --user enable", "systemctl --user disable", "systemctl --user start", "systemctl --user stop", "systemctl --user restart", "systemctl --user daemon-reload"} {
			if strings.HasPrefix(c, verb) {
				acts = append(acts, c)
			}
		}
	}
	return acts
}

// outputIsATerminal says, for the commands a test runs, whether out —
// where they print — is a terminal (outIsTerminal). Any other writer is
// none: the check looks at the stream the line goes to.
func outputIsATerminal(t *testing.T, out io.Writer, terminal bool) {
	t.Helper()
	saved := outIsTerminal
	outIsTerminal = func(w io.Writer) bool { return terminal && w == out }
	t.Cleanup(func() { outIsTerminal = saved })
}

// A wait for start.lock is said where a person watches the command — what
// it prints reaches a terminal — and nowhere else: the menu shows a start's
// answer in four lines on a Mac, and the wait line pushed the answer out of
// them. Without a terminal the command waits the same and ends the same,
// and what it prints is its answer alone (#290, point 3; decision 098).
func TestIssue290_TheWaitIsSaidOnlyWhereTheOutputIsATerminal(t *testing.T) {
	type outcome struct {
		said, err string
		actions   []string
	}
	for name, c := range map[string]struct {
		goos    string
		command string
		arrange func(t *testing.T, a *app, run *fakeRunner)
		cmd     func(a *app) error
	}{
		"start on a Mac": {"darwin", "start", func(t *testing.T, a *app, _ *fakeRunner) {
			holdEngineLock(t, a)
			answeringAgent(t, a)
		}, (*app).startService},
		"stop on a Mac":      {"darwin", "stop", nil, (*app).stopService},
		"uninstall on a Mac": {"darwin", "uninstall", nil, func(a *app) error { return a.uninstall(context.Background(), []string{"--yes"}) }},
		"start on Linux": {"linux", "start", func(t *testing.T, a *app, _ *fakeRunner) {
			holdEngineLock(t, a)
			answeringAgent(t, a)
		}, (*app).startService},
		"stop on Linux": {"linux", "stop", func(_ *testing.T, _ *app, run *fakeRunner) {
			run.unitActive, run.unitEnabled = true, true
		}, (*app).stopService},
		"uninstall on Linux": {"linux", "uninstall", func(_ *testing.T, _ *app, run *fakeRunner) {
			run.unitActive, run.unitEnabled = true, true
		}, func(a *app) error { return a.uninstall(context.Background(), []string{"--yes"}) }},
	} {
		t.Run(name, func(t *testing.T) {
			line := "Another vaultsync start, stop or removal of the background service is in progress; this " + c.command + " waits for it, at most "
			waitFor := func(t *testing.T, terminal bool) outcome {
				var a *app
				var run *fakeRunner
				if c.goos == "darwin" {
					a, run = darwinServiceOfThisBuild(t)
				} else {
					a, run = linuxServiceOfThisBuild(t)
				}
				if c.arrange != nil {
					c.arrange(t, a, run)
				}
				out := &lockedBuffer{}
				a.out = out
				outputIsATerminal(t, out, terminal)
				unlock, err := lockFile(startLockPath(a.lay))
				if err != nil {
					t.Fatal(err)
				}
				errc := make(chan error, 1)
				go func() { errc <- c.cmd(a) }()
				select {
				case err := <-errc:
					unlock()
					t.Fatalf("ended while another command held start.lock: %v\n%s", err, out.String())
				case <-time.After(1500 * time.Millisecond):
				}
				if acts := serviceActions(run.callsSoFar()); len(acts) != 0 {
					unlock()
					t.Fatalf("acted on the service while another command held start.lock: %v", acts)
				}
				unlock() // the start, stop or removal waited for is done
				select {
				case err = <-errc:
				case <-time.After(30 * time.Second):
					t.Fatal("did not end once start.lock came free")
				}
				o := outcome{said: strings.ReplaceAll(out.String(), a.home, "~"), actions: serviceActions(run.callsSoFar())}
				if err != nil {
					o.err = strings.ReplaceAll(err.Error(), a.home, "~")
				}
				return o
			}
			var watched, alone outcome
			t.Run("a terminal", func(t *testing.T) { watched = waitFor(t, true) })
			t.Run("no terminal", func(t *testing.T) { alone = waitFor(t, false) })
			if t.Failed() {
				return
			}
			if n := strings.Count(watched.said, line); n != 1 {
				t.Fatalf("in a terminal the wait was said %d times:\n%s", n, watched.said)
			}
			if strings.Contains(alone.said, "waits for it") || strings.Contains(alone.said, "in progress") {
				t.Fatalf("without a terminal the wait was said:\n%s", alone.said)
			}
			i := strings.Index(watched.said, line)
			n := strings.IndexByte(watched.said[i:], '\n')
			if n < 0 || watched.said[:i]+watched.said[i+n+1:] != alone.said {
				t.Fatalf("without a terminal the command did not print its answer alone:\n--- a terminal\n%s--- no terminal\n%s", watched.said, alone.said)
			}
			if watched.err != alone.err || strings.Join(watched.actions, "|") != strings.Join(alone.actions, "|") || len(alone.actions) == 0 {
				t.Fatalf("the command ended differently:\na terminal: %q %v\nno terminal: %q %v", watched.err, watched.actions, alone.err, alone.actions)
			}
		})
	}
}

// The menu reads a command's output through a pipe, a script through a pipe
// or a file: none of them is a terminal, so none gets the wait line (#290,
// point 3).
func TestIssue290_APipeAFileOrABufferIsNoTerminal(t *testing.T) {
	r, w, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer r.Close()
	defer w.Close()
	f, err := os.Create(filepath.Join(t.TempDir(), "out"))
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	for name, out := range map[string]io.Writer{"a pipe": w, "a file": f, "a buffer": &bytes.Buffer{}} {
		if outIsTerminal(out) {
			t.Errorf("%s was taken for a terminal", name)
		}
	}
}

// A wait for start.lock says so, once — who waits, and for how long at
// most — and ends with Ctrl-C. A command interrupted there touches nothing,
// also once the lock comes free: an uninstall stopped in its wait does not
// remove the service when the start, stop or removal it waited for is done
// (decision 098).
func TestIssue290_AWaitForTheStartLockSaysSoAndEndsWithCtrlC(t *testing.T) {
	for name, c := range map[string]struct {
		goos       string
		command    string
		args       []string
		removeData bool
		says       string
	}{
		"start on a Mac":                   {"darwin", "start", nil, false, "Nothing was changed."},
		"stop on a Mac":                    {"darwin", "stop", nil, false, "Nothing was changed."},
		"uninstall on a Mac":               {"darwin", "uninstall", []string{"--yes"}, false, "The background service was not removed. Run vaultsync uninstall again"},
		"uninstall --remove-data on a Mac": {"darwin", "uninstall", []string{"--remove-data", "--yes"}, true, "The background service was not removed. Run vaultsync uninstall --remove-data again"},
		"start on Linux":                   {"linux", "start", nil, false, "Nothing was changed."},
		"stop on Linux":                    {"linux", "stop", nil, false, "Nothing was changed."},
		"uninstall on Linux":               {"linux", "uninstall", []string{"--yes"}, false, "The background service was not removed. Run vaultsync uninstall again"},
	} {
		t.Run(name, func(t *testing.T) {
			var a *app
			var run *fakeRunner
			if c.goos == "darwin" {
				a, run = darwinServiceOfThisBuild(t)
			} else {
				a, run = linuxServiceOfThisBuild(t)
				run.unitActive, run.unitEnabled = true, true
			}
			withInstallLocks(t, a.lay)
			out := &lockedBuffer{}
			a.out = out
			outputIsATerminal(t, out, true) // a person watches the wait
			var unlock func()
			take := func() {
				u, err := lockFile(startLockPath(a.lay))
				if err != nil {
					t.Error(err)
					return
				}
				unlock = u
			}
			if c.removeData {
				// After the removal's probe, which would refuse beside a
				// held start.lock at once: where it takes the menu-bar
				// icon's start at login away (its second look at it).
				looks := 0
				run.onCall = func(call string) {
					if strings.HasPrefix(call, "launchctl print "+a.svc.launchdTargetOf(trayLabel)) {
						if looks++; looks == 2 {
							take()
						}
					}
				}
			} else {
				take()
			}
			t.Cleanup(func() {
				if unlock != nil {
					unlock()
				}
			})
			ctx, cancel := context.WithCancelCause(context.Background())
			defer cancel(nil)
			errc := make(chan error, 1)
			go func() {
				switch c.command {
				case "start":
					errc <- a.startServiceUntil(ctx)
				case "stop":
					errc <- a.stopServiceUntil(ctx)
				default:
					errc <- a.uninstall(ctx, c.args)
				}
			}()
			waiting := "this " + c.command + " waits for it, at most " + a.startLockWait().String()
			for deadline := time.Now().Add(10 * time.Second); !strings.Contains(out.String(), waiting); {
				if time.Now().After(deadline) {
					t.Fatalf("the wait was not said:\n%s", out.String())
				}
				time.Sleep(10 * time.Millisecond)
			}
			before := len(run.callsSoFar())
			cancel(stoppedBy{os.Interrupt})
			// The wait ends with Ctrl-C, while the lock is still held — not
			// once it comes free.
			var err error
			select {
			case err = <-errc:
			case <-time.After(3 * time.Second):
				t.Fatal("Ctrl-C did not end the wait while the lock was held")
			}
			unlock() // the start, stop or removal waited for is done
			unlock = nil
			// A command that took the lock after all would act within a
			// second of its release.
			time.Sleep(1200 * time.Millisecond)
			if !errors.Is(err, errInterrupted) {
				t.Fatalf("an interrupted wait ended with %v\n%s", err, out.String())
			}
			said := out.String()
			if n := strings.Count(said, "Another vaultsync start, stop or removal of the background service is in progress"); n != 1 {
				t.Fatalf("the wait was said %d times:\n%s", n, said)
			}
			if !strings.Contains(said, c.says) {
				t.Fatalf("after Ctrl-C in the wait:\n%s", said)
			}
			if after := run.callsSoFar()[before:]; len(after) != 0 {
				t.Fatalf("the service manager was asked after Ctrl-C: %v", after)
			}
			if acts := serviceActions(run.callsSoFar()); len(acts) != 0 {
				t.Fatalf("the service was touched: %v", acts)
			}
			if _, err := os.Stat(mustUnitPath(t, a.svc)); err != nil {
				t.Fatalf("the service's file: %v", err)
			}
			if c.removeData {
				if _, err := os.Stat(a.lay.State); err != nil {
					t.Fatalf("the record went: %v", err)
				}
			}
		})
	}
}

// Decision 085's guard takes start.lock on a Mac only, and never waits for
// it: one held there belongs to a start, stop or removal acting on the
// service right now, whose outcome stands. The guard then does not look,
// and the start says so — it changed something already, so it never says
// it changed nothing. Under systemd it does not take it at all (#290,
// point 3).
func TestIssue290_TheGuardNeverWaitsForTheStartLock(t *testing.T) {
	for name, c := range map[string]struct {
		arrange func(t *testing.T) (*app, *fakeRunner)
		says    string
	}{
		"a Mac": {func(t *testing.T) (*app, *fakeRunner) {
			a, run := darwinServiceOfThisBuild(t)
			holdEngineLock(t, a) // a living run, left alone
			return a, run
		}, "another vaultsync start, stop or removal is at work on it right now"},
		"Linux": {func(t *testing.T) (*app, *fakeRunner) {
			a, run := linuxServiceOfThisBuild(t)
			run.unitActive, run.unitEnabled = true, true
			holdEngineLock(t, a)
			return a, run
		}, "does not answer yet"},
	} {
		t.Run(name, func(t *testing.T) {
			a, run := c.arrange(t)
			quickAnswerWait(t) // and it gives no answer
			held := false
			a.svc.pause = func(d time.Duration) {
				if d != startAnswerEvery || held {
					return
				}
				held = true
				unlock, err := lockFile(startLockPath(a.lay))
				if err != nil {
					t.Error(err)
					return
				}
				t.Cleanup(unlock)
			}
			began := time.Now()
			err := a.startService()
			took := time.Since(began)
			if !held {
				t.Fatal("the start never waited for an answer, so this test tests nothing")
			}
			if err != nil || took > 5*time.Second {
				t.Fatalf("the start beside a start.lock held after its own look-and-act: %v after %v\n%s", err, took, startText(a))
			}
			if !strings.Contains(startText(a), c.says) || strings.Contains(startText(a), "changed nothing") {
				t.Fatalf("the start said:\n%s", startText(a))
			}
			calls := run.callsSoFar()
			if countCalls(calls, "launchctl bootout") != 0 || countCalls(calls, "launchctl bootstrap") != 0 {
				t.Fatalf("the guard acted beside the held lock: %v", calls)
			}
		})
	}
}

// A removal while a start waits for the agent's answer: the start says that
// the service was removed meanwhile — not launchd's error for a load of the
// file the removal took away, and not to run setup again as if it had
// failed — and loads nothing (#290, point 3).
func TestIssue290_AStartOvertakenByARemovalSaysSo(t *testing.T) {
	saved := engineOwnerGrace
	engineOwnerGrace = 50 * time.Millisecond
	t.Cleanup(func() { engineOwnerGrace = saved })
	for name, arrange := range map[string]func(t *testing.T) (*app, *fakeRunner){
		"a Mac, loaded afresh": darwinServiceOfThisBuild,
		"a Mac, left alone": func(t *testing.T) (*app, *fakeRunner) {
			a, run := darwinServiceOfThisBuild(t)
			holdEngineLock(t, a)
			return a, run
		},
		"Linux": linuxServiceOfThisBuild,
	} {
		t.Run(name, func(t *testing.T) {
			a, run := arrange(t)
			quickAnswerWait(t)
			removal := twin(a)
			var removalErr error
			removed, afterRemoval := false, 0
			a.svc.pause = func(d time.Duration) {
				if d != startAnswerEvery || removed {
					return
				}
				removed = true
				removalErr = removal.uninstall(context.Background(), []string{"--yes"})
				afterRemoval = len(run.callsSoFar())
			}
			err := a.startService()
			if !removed {
				t.Fatal("the start never waited for an answer, so this test tests nothing")
			}
			if removalErr != nil {
				t.Fatalf("the removal: %v", removalErr)
			}
			if err == nil || !strings.Contains(refusalText(err), "was removed while this start waited for it") {
				t.Fatalf("the start overtaken by a removal: %v\n%s", err, startText(a))
			}
			if after := run.callsSoFar()[afterRemoval:]; len(serviceActions(after)) != 0 {
				t.Fatalf("the start acted on the service after its removal: %v", after)
			}
			if _, err := os.Stat(mustUnitPath(t, a.svc)); !errors.Is(err, os.ErrNotExist) {
				t.Fatalf("the service's file: %v", err)
			}
		})
	}
}

// A start.lock that cannot be taken — a link, a directory or a file
// VaultSync may not open in its place, a file system without file locks —
// is said before start, stop or a plain uninstall changes anything, the
// menu-bar icon's start at login included, with the way out for each
// cause (#290, point 3).
func TestIssue290_AStartLockThatCannotBeTakenIsSaidWithItsWayOut(t *testing.T) {
	causes := map[string]struct {
		arrange func(t *testing.T, path string)
		says    []string
	}{
		"a link": {func(t *testing.T, path string) {
			if err := os.Symlink(filepath.Join(t.TempDir(), "elsewhere"), path); err != nil {
				t.Fatal(err)
			}
		}, []string{"a link or a directory stands in its place. Remove it", "then run vaultsync %s again"}},
		"a directory": {func(t *testing.T, path string) {
			if err := os.Mkdir(path, 0o700); err != nil {
				t.Fatal(err)
			}
		}, []string{"a link or a directory stands in its place. Remove it", "then run vaultsync %s again"}},
		"a file it may not open": {func(t *testing.T, path string) {
			if os.Geteuid() == 0 {
				t.Skip("root opens what a permission keeps")
			}
			writeFile(t, path, "")
			if err := os.Chmod(path, 0); err != nil {
				t.Fatal(err)
			}
		}, []string{"a file VaultSync may not open", "Remove it", "then run vaultsync %s again"}},
		"no file locks": {func(t *testing.T, path string) {
			saved := takeLockFile
			takeLockFile = func(p string) (*lock.Handle, error) {
				if p == path {
					return nil, &os.PathError{Op: "flock", Path: p, Err: syscall.ENOLCK}
				}
				return saved(p)
			}
			t.Cleanup(func() { takeLockFile = saved })
		}, []string{"does not support file locks, which VaultSync needs"}},
	}
	noLocks := map[string]string{
		"darwin start":     "Its background service cannot run from there either.",
		"darwin stop":      "launchctl disable gui/",
		"darwin uninstall": "launchctl bootout gui/",
		"linux start":      "Its background service cannot run from there either.",
		"linux stop":       "systemctl --user disable --now vaultsync.service",
		"linux uninstall":  "systemctl --user disable --now vaultsync.service, then delete",
	}
	for cause, c := range causes {
		for _, goos := range []string{"darwin", "linux"} {
			for _, command := range []string{"start", "stop", "uninstall"} {
				t.Run(cause+", "+command+" on "+goos, func(t *testing.T) {
					var a *app
					var run *fakeRunner
					if goos == "darwin" {
						a, run = darwinServiceOfThisBuild(t)
						writeFile(t, a.svc.trayPlistPath(), "the menu-bar icon's start at login")
						run.trayLoaded = true
					} else {
						a, run = linuxServiceOfThisBuild(t)
						run.unitActive, run.unitEnabled = true, true
					}
					c.arrange(t, startLockPath(a.lay))
					var err error
					switch command {
					case "start":
						err = a.startService()
					case "stop":
						err = a.stopService()
					default:
						err = a.uninstall(context.Background(), []string{"--yes"})
					}
					said := refusalText(err)
					want := append([]string(nil), c.says...)
					if cause == "no file locks" {
						want = append(want, noLocks[goos+" "+command])
					}
					for _, w := range want {
						if strings.Contains(w, "%s") {
							w = strings.ReplaceAll(w, "%s", command)
						}
						if !strings.Contains(said, w) {
							t.Fatalf("missing %q in: %v", w, err)
						}
					}
					if acts := serviceActions(run.callsSoFar()); len(acts) != 0 {
						t.Fatalf("something was changed before the refusal: %v", acts)
					}
					if _, err := os.Stat(mustUnitPath(t, a.svc)); err != nil {
						t.Fatalf("the service's file: %v", err)
					}
					if goos == "darwin" {
						if _, err := os.Stat(a.svc.trayPlistPath()); err != nil {
							t.Fatalf("the menu-bar icon's start at login: %v", err)
						}
					}
				})
			}
		}
	}
}

// Ctrl-C in the very instant the lock comes free: the take that follows
// succeeds, and the command still acts on nothing — it lets the lock go
// again and ends as interrupted (decision 098).
func TestIssue290_CtrlCAsTheStartLockComesFreeActsOnNothing(t *testing.T) {
	for name, c := range map[string]struct {
		// takes is the take of start.lock at which the holder lets go:
		// uninstall looks at the lock once before its question.
		takes int
		cmd   func(a *app, ctx context.Context) error
		says  string
	}{
		"start":     {2, (*app).startServiceUntil, "Nothing was changed."},
		"stop":      {2, (*app).stopServiceUntil, "Nothing was changed."},
		"uninstall": {3, func(a *app, ctx context.Context) error { return a.uninstall(ctx, []string{"--yes"}) }, "The background service was not removed."},
	} {
		t.Run(name, func(t *testing.T) {
			a, run := linuxServiceOfThisBuild(t)
			run.unitActive, run.unitEnabled = true, true
			path := startLockPath(a.lay)
			unlock, err := lockFile(path)
			if err != nil {
				t.Fatal(err)
			}
			ctx, cancel := context.WithCancelCause(context.Background())
			defer cancel(nil)
			saved := takeLockFile
			t.Cleanup(func() { takeLockFile = saved })
			takes := 0
			takeLockFile = func(p string) (*lock.Handle, error) {
				if p == path {
					if takes++; takes == c.takes {
						unlock()
						cancel(stoppedBy{os.Interrupt})
					}
				}
				return saved(p)
			}
			err = c.cmd(a, ctx)
			if takes < c.takes {
				t.Fatalf("start.lock was taken %d times, so this test tests nothing", takes)
			}
			if !errors.Is(err, errInterrupted) {
				t.Fatalf("Ctrl-C as the lock came free: %v\n%s", err, startText(a))
			}
			if !strings.Contains(startText(a), c.says) {
				t.Fatalf("said:\n%s", startText(a))
			}
			if acts := serviceActions(run.callsSoFar()); len(acts) != 0 {
				t.Fatalf("the service was touched: %v", acts)
			}
			if !run.unitActive || !run.unitEnabled {
				t.Fatalf("the unit changed: active=%v enabled=%v", run.unitActive, run.unitEnabled)
			}
			if _, err := os.Stat(mustUnitPath(t, a.svc)); err != nil {
				t.Fatalf("the service's file: %v", err)
			}
			if held, err := lock.Probe(path); err != nil || held {
				t.Fatalf("start.lock after the command: held=%v %v", held, err)
			}
		})
	}
}

// A hook of the fake service manager that ends its goroutine — t.Fatal in
// it does — leaves the fake usable: the test fails, not the whole binary
// with "unlock of unlocked mutex" (#290, point 3).
func TestIssue290_AHookThatEndsItsGoroutineLeavesTheFakeUsable(t *testing.T) {
	f := &fakeRunner{}
	f.onCall = func(string) { runtime.Goexit() }
	done := make(chan struct{})
	go func() {
		defer close(done)
		_, _ = f.run("launchctl", "bootout", "gui/1/"+launchdLabel)
	}()
	<-done
	if got := f.callsSoFar(); len(got) != 1 {
		t.Fatalf("calls: %v", got)
	}
}
