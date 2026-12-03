package main

import (
	"encoding/xml"
	"errors"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"
)

// fakeRunner records the service manager's commands; loaded says whether
// `launchctl print` finds the job.
type fakeRunner struct {
	// mu: two commands may run at once against one fake (#290, point 3);
	// a test reads calls through callsSoFar while they run.
	mu     sync.Mutex
	calls  []string
	loaded bool
	fail   map[string]error
	// answers holds the output of a command (by its full text).
	answers map[string]string
	// Like launchd (measured on macOS 12.7.6 and 27.2, #290): a disabled job
	// cannot be bootstrapped; a booted-out job whose process has not ended
	// yet still answers lingerAfterBootout prints, as `state = SIGTERMed`,
	// before it is gone; an idle job is loaded without running; neverRuns
	// makes every run exit at once, so launchd shows the job between two
	// spawns, `state = spawn scheduled`.
	disabled           bool
	idle, neverRuns    bool
	lingerAfterBootout int
	lingering          int
	// noSession: the user has no session for the service to run in — launchd
	// has no gui domain for them, the systemd user manager is not running
	// (#232). Every launchctl / systemctl call fails the way the real ones do.
	noSession bool
	// probeFails, when set, is what the session probe (the domain print,
	// show-environment) answers while failing for another reason than a
	// missing session.
	probeFails string
	// noDomainText is launchd's answer for a missing gui domain when
	// noSession is set ("Could not find domain for user gui: <uid>" when
	// empty; macOS 27 over SSH says "Could not print domain: 125: Domain
	// does not support specified action").
	noDomainText string
	// notFound: the service manager's binary is not on PATH — nothing runs.
	notFound bool
	// probes records the session probes (the domain print, show-environment)
	// apart from the actions in calls.
	probes []string
	// The menu-bar app's start at login is a job of its own beside the
	// agent's: loaded, and idle (loaded, its app not running — quit, or
	// ended at once as a second instance). onTrayBootout runs as launchd
	// stops the job's app: a test lets go of tray.lock there.
	trayLoaded, trayIdle bool
	onTrayBootout        func()
	// trayOverride: the job is disabled — the person's `launchctl
	// disable`; `launchctl enable` clears it, print-disabled lists it, and
	// bootstrap and kickstart refuse it. trayBootoutVanishes: the job
	// leaves on its own as bootout is asked (a logout, a setup loading it
	// afresh), and bootout says so.
	trayOverride, trayBootoutVanishes bool
	// trayLingerAfterBootout: a booted-out job still answers that many
	// prints, as `state = SIGTERMed`, its app still running; the app ends
	// (onTrayBootout) as launchd lets go of the job.
	trayLingerAfterBootout, trayLingering int
	// loadedProgram is the program of the service's definition launchd
	// loaded at its last bootstrap — which `launchctl print` names — kept
	// apart from the file until the next bootout and bootstrap.
	loadedProgram string
	// onCall runs at each action call, before it is answered: a test looks
	// at what the state was when launchd was asked.
	onCall func(call string)
	// systemd models the user unit: enable --now, start and restart make it
	// active, disable --now and stop inactive, and is-active answers from
	// unitActive as systemctl does (exit 3 for an inactive unit);
	// is-enabled answers from unitEnabled, which enable sets and disable
	// clears.
	systemd, unitActive, unitEnabled bool
}

// callsSoFar is calls, read while other commands may still run.
func (f *fakeRunner) callsSoFar() []string {
	f.mu.Lock()
	defer f.mu.Unlock()
	return append([]string(nil), f.calls...)
}

// trayJob is launchd for the menu-bar app's start at login.
func (f *fakeRunner) trayJob(call string) (string, error) {
	switch {
	case strings.HasPrefix(call, "launchctl print"):
		if f.trayLingering > 0 {
			if f.trayLingering--; f.trayLingering == 0 && f.onTrayBootout != nil && !f.trayIdle {
				f.onTrayBootout()
			}
			return "\tstate = SIGTERMed\n", nil // still on its way out
		}
		if !f.trayLoaded {
			return "", errors.New("not loaded")
		}
		if f.trayIdle {
			return "\tstate = not running\n", nil
		}
		return "\tstate = running\n", nil
	case strings.HasPrefix(call, "launchctl bootstrap"):
		if f.trayOverride {
			return "Bootstrap failed: 5: Input/output error", errors.New("exit status 5")
		}
		f.trayLoaded, f.trayIdle = true, false
	case strings.HasPrefix(call, "launchctl bootout"):
		if f.trayBootoutVanishes {
			f.trayLoaded = false
		}
		if !f.trayLoaded {
			return "Boot-out failed: 3: No such process", errors.New("exit status 3")
		}
		f.trayLoaded = false
		if f.trayLingering = f.trayLingerAfterBootout; f.trayLingering > 0 {
			break // the app ends as launchd lets go of the job
		}
		if f.onTrayBootout != nil && !f.trayIdle {
			f.onTrayBootout()
		}
	case strings.HasPrefix(call, "launchctl disable"):
		f.trayOverride = true
	case strings.HasPrefix(call, "launchctl enable"):
		f.trayOverride = false
	case strings.HasPrefix(call, "launchctl kickstart"):
		if !f.trayLoaded || f.trayOverride {
			return "", errors.New("cannot kickstart")
		}
		f.trayIdle = false
	}
	return f.answers[call], nil
}

// exitErr is how a command that ran and failed reports, like *exec.ExitError.
type exitErr int

func (e exitErr) Error() string { return "exit status " + strconv.Itoa(int(e)) }
func (e exitErr) ExitCode() int { return int(e) }

// noDomain is launchd's answer without a gui domain for the user.
func (f *fakeRunner) noDomain(args []string) string {
	if f.noDomainText != "" {
		return f.noDomainText
	}
	return "Bad request.\nCould not find domain for user gui: " + launchdUID(args)
}

// launchdUID reads the uid out of a gui/<uid>[/label] target.
func launchdUID(args []string) string {
	for _, a := range args {
		if strings.HasPrefix(a, "gui/") {
			uid, _, _ := strings.Cut(strings.TrimPrefix(a, "gui/"), "/")
			return uid
		}
	}
	return "?"
}

func (f *fakeRunner) run(name string, args ...string) (string, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	call := name + " " + strings.Join(args, " ")
	if f.notFound {
		return "", &exec.Error{Name: name, Err: exec.ErrNotFound}
	}
	domainProbe := strings.HasPrefix(call, "launchctl print gui/") && strings.Count(call, "/") == 1
	if call == "systemctl --user show-environment" || domainProbe {
		// A look at the session, not an action: recorded apart.
		f.probes = append(f.probes, call)
		switch {
		case f.noSession && name == "launchctl":
			return f.noDomain(args), exitErr(112)
		case f.noSession:
			return "Failed to connect to bus: No medium found", exitErr(1)
		case f.probeFails != "":
			return f.probeFails, exitErr(1)
		case domainProbe:
			// The domain itself: there as long as the user has a desktop session.
			return "gui/" + launchdUID(args) + " = {\n", nil
		}
		return f.answers[call], nil
	}
	f.calls = append(f.calls, call)
	if hook := f.onCall; hook != nil {
		// Without the fake's lock: a hook may run another command against
		// this fake meanwhile (#290, point 3). Taken again however the hook
		// ends — a t.Fatal in it ends this goroutine, and the deferred
		// Unlock above must then find the lock held, or the whole test
		// binary dies instead of one test failing.
		func() {
			f.mu.Unlock()
			defer f.mu.Lock()
			hook(call)
		}()
	}
	if f.noSession {
		if name == "launchctl" {
			return f.noDomain(args), exitErr(112)
		}
		return "Failed to connect to bus: No medium found", exitErr(1)
	}
	for prefix, err := range f.fail {
		if strings.HasPrefix(call, prefix) {
			return "boom", err
		}
	}
	if strings.HasPrefix(call, "launchctl print-disabled") {
		out := "disabled services = {\n"
		if f.disabled {
			// vaultsync stop disables the service's job; start enables it.
			out += "\t\"" + launchdLabel + "\" => disabled\n"
		}
		if f.trayOverride {
			out += "\t\"" + trayLabel + "\" => disabled\n"
		}
		return out + "}\n", nil
	}
	if name == "launchctl" && strings.Contains(call, "/"+trayLabel) {
		return f.trayJob(call)
	}
	if f.systemd && name == "systemctl" {
		switch {
		case strings.HasPrefix(call, "systemctl --user is-active"):
			if f.unitActive {
				return "active\n", nil
			}
			return "inactive\n", exitErr(3)
		case strings.HasPrefix(call, "systemctl --user is-enabled"):
			if f.unitEnabled {
				return "enabled\n", nil
			}
			return "disabled\n", exitErr(1)
		case strings.HasPrefix(call, "systemctl --user enable --now"), strings.HasPrefix(call, "systemctl --user start"), strings.HasPrefix(call, "systemctl --user restart"):
			f.unitActive = true
			if strings.Contains(call, " enable ") {
				f.unitEnabled = true
			}
		case strings.HasPrefix(call, "systemctl --user disable --now"), strings.HasPrefix(call, "systemctl --user stop"):
			f.unitActive = false
			if strings.Contains(call, " disable ") {
				f.unitEnabled = false
			}
		}
	}
	switch {
	case strings.HasPrefix(call, "launchctl print"):
		if f.lingering > 0 {
			f.lingering--
			return "\tstate = SIGTERMed\n", nil // still on its way out
		}
		if !f.loaded {
			return "", errors.New("not loaded")
		}
		program := ""
		if f.loadedProgram != "" {
			program = "\tprogram = " + f.loadedProgram + "\n"
		}
		switch {
		case f.neverRuns:
			return "\tstate = spawn scheduled\n" + program, nil
		case f.idle:
			return "\tstate = not running\n" + program, nil
		}
		return "\tstate = running\n" + program, nil
	case strings.HasPrefix(call, "launchctl bootstrap"):
		// A disabled job, and one already loaded, cannot be bootstrapped:
		// "Bootstrap failed: 5: Input/output error", exit 5 (measured on
		// macOS 27.2 for both, #290).
		if f.disabled || f.loaded {
			return "Bootstrap failed: 5: Input/output error\nTry re-running the command as root for richer errors.", errors.New("exit status 5")
		}
		f.loaded, f.idle = true, false
		f.loadedProgram = plistProgramOf(args[len(args)-1])
	case strings.HasPrefix(call, "launchctl bootout"):
		switch {
		case f.loaded:
			f.loaded = false
			f.lingering = f.lingerAfterBootout
		case f.lingering > 0:
			// already on its way out; the removal goes on
		default:
			return "Boot-out failed: 3: No such process", errors.New("exit status 3")
		}
	case strings.HasPrefix(call, "launchctl disable"):
		f.disabled = true
	case strings.HasPrefix(call, "launchctl enable"):
		f.disabled = false
	case strings.HasPrefix(call, "launchctl kickstart"):
		if !f.loaded || f.disabled {
			return "", errors.New("cannot kickstart")
		}
		f.idle = false
	}
	// A configured answer (systemctl is-active, for one) stands for the
	// rest; anything else succeeds silently.
	return f.answers[call], nil
}

func testService(t *testing.T, goos string, run runner) (service, string) {
	t.Helper()
	home := filepath.Join(t.TempDir(), "home with space")
	lay, err := layoutFor(goos, home, envOf(nil))
	if err != nil {
		t.Fatal(err)
	}
	svc := service{goos: goos, home: home, uid: 501, getenv: envOf(nil), lay: lay, run: run, pause: func(time.Duration) {}}
	if f, ok := run.(*fakeRunner); ok {
		// The user manager's runtime directory is there exactly while the
		// manager runs.
		svc.stat = func(string) error {
			if f.noSession {
				return fs.ErrNotExist
			}
			return nil
		}
	}
	return svc, home
}

func TestIssue175_LaunchAgentFile(t *testing.T) {
	svc, home := testService(t, "darwin", &fakeRunner{})
	exe := filepath.Join(home, "Library", "Application Support", "VaultSync", "bin", "vaultsync")
	data, err := svc.unitFile(exe)
	if err != nil {
		t.Fatal(err)
	}
	// A well-formed plist whose program is the agent's own copy, kept alive.
	var plist struct {
		Dict struct {
			Inner []byte `xml:",innerxml"`
		} `xml:"dict"`
	}
	if err := xml.Unmarshal(data, &plist); err != nil {
		t.Fatalf("not XML: %v\n%s", err, data)
	}
	text := string(data)
	for _, want := range []string{
		"<key>Label</key>\n\t<string>eu.vaultsync.agent</string>",
		"<string>" + exe + "</string>\n\t\t<string>run</string>\n\t\t<string>--state-dir</string>\n\t\t<string>" + svc.lay.Base + "</string>",
		"<key>RunAtLoad</key>\n\t<true/>",
		"<key>KeepAlive</key>\n\t<true/>",
		"<string>" + filepath.Join(home, "Library", "Logs", "VaultSync", "vaultsync.log") + "</string>",
	} {
		if !strings.Contains(text, want) {
			t.Errorf("plist lacks %q:\n%s", want, text)
		}
	}
	// XML-special characters in a path are escaped, not interpreted.
	odd, err := svc.unitFile("/Users/a&b/<x>/vaultsync")
	if err != nil || !strings.Contains(string(odd), "<string>/Users/a&amp;b/&lt;x&gt;/vaultsync</string>") {
		t.Fatalf("escaping: %v\n%s", err, odd)
	}
	if _, err := svc.unitFile("/tmp/bad\npath"); err == nil {
		t.Fatal("a path with a newline must be refused")
	}
	if p, _ := svc.unitPath(); p != filepath.Join(home, "Library", "LaunchAgents", "eu.vaultsync.agent.plist") {
		t.Fatalf("plist path: %s", p)
	}
}

func TestIssue175_SystemdUserUnitFile(t *testing.T) {
	svc, home := testService(t, "linux", &fakeRunner{})
	exe := filepath.Join(home, ".local", "state", "vaultsync", "bin", "vaultsync")
	data, err := svc.unitFile(exe)
	if err != nil {
		t.Fatal(err)
	}
	text := string(data)
	for _, want := range []string{
		"ExecStart=\"" + exe + "\" run --state-dir \"" + svc.lay.Base + "\"\n",
		"Restart=always\n",
		"RestartSec=10\n",
		"WantedBy=default.target\n",
	} {
		if !strings.Contains(text, want) {
			t.Errorf("unit lacks %q:\n%s", want, text)
		}
	}
	// systemd would expand % specifiers and $ variables in ExecStart.
	if got := systemdQuote(`/home/100%/$HOME/a"b\c`); got != `"/home/100%%/$$HOME/a\"b\\c"` {
		t.Fatalf("systemdQuote: %s", got)
	}
	if p, _ := svc.unitPath(); p != filepath.Join(home, ".config", "systemd", "user", "vaultsync.service") {
		t.Fatalf("unit path: %s", p)
	}
	// The unit goes where the user manager looks: its XDG_CONFIG_HOME, not
	// the shell's.
	xdg := filepath.Join(t.TempDir(), "cfg")
	svc.getenv = envOf(map[string]string{"XDG_CONFIG_HOME": filepath.Join(t.TempDir(), "shell-only")})
	svc.run = &fakeRunner{answers: map[string]string{"systemctl --user show-environment": "HOME=/home/me\nXDG_CONFIG_HOME=" + xdg}}
	if p, _ := svc.unitPath(); p != filepath.Join(xdg, "systemd", "user", "vaultsync.service") {
		t.Fatalf("unit path from the manager's XDG_CONFIG_HOME: %s", p)
	}
	svc.run = &fakeRunner{}
	if p, _ := svc.unitPath(); p != filepath.Join(home, ".config", "systemd", "user", "vaultsync.service") {
		t.Fatalf("unit path without a manager XDG_CONFIG_HOME: %s", p)
	}
}

func TestIssue175_LaunchAgentInstallIsIdempotent(t *testing.T) {
	run := &fakeRunner{}
	svc, _ := testService(t, "darwin", run)
	exe := svc.lay.Agent
	changed, err := svc.install(exe, true)
	if err != nil || !changed {
		t.Fatalf("first install: changed=%v err=%v", changed, err)
	}
	if strings.Join(run.calls, "|") != "launchctl print gui/501/eu.vaultsync.agent|launchctl enable gui/501/eu.vaultsync.agent|launchctl bootstrap gui/501 "+mustUnitPath(t, svc) {
		t.Fatalf("first install ran: %v", run.calls)
	}
	if st, err := os.Stat(svc.lay.Logs); err != nil || !st.IsDir() {
		t.Fatalf("log directory missing: %v", err)
	}

	run.calls = nil
	changed, err = svc.install(exe, false)
	if err != nil || changed || len(run.calls) != 1 || !strings.HasPrefix(run.calls[0], "launchctl print") {
		t.Fatalf("second install must only look: changed=%v err=%v calls=%v", changed, err, run.calls)
	}

	// A new agent binary restarts the job; a changed plist reloads it.
	run.calls = nil
	if _, err := svc.install(exe, true); err != nil || run.calls[len(run.calls)-1] != "launchctl kickstart -k gui/501/eu.vaultsync.agent" {
		t.Fatalf("binary change: %v %v", err, run.calls)
	}
	run.calls = nil
	if _, err := svc.install(exe+"-moved", false); err != nil ||
		strings.Join(run.calls, "|") != "launchctl print gui/501/eu.vaultsync.agent|launchctl bootout gui/501/eu.vaultsync.agent|launchctl print gui/501/eu.vaultsync.agent|launchctl enable gui/501/eu.vaultsync.agent|launchctl bootstrap gui/501 "+mustUnitPath(t, svc) {
		t.Fatalf("plist change: %v %v", err, run.calls)
	}

	// stop pauses the job across restarts and returns once launchd let go of
	// it; start enables it first, then brings it back.
	run.calls = nil
	if err := svc.stop(); err != nil || strings.Join(run.calls, "|") != "launchctl disable gui/501/eu.vaultsync.agent|launchctl print gui/501/eu.vaultsync.agent|launchctl bootout gui/501/eu.vaultsync.agent|launchctl print gui/501/eu.vaultsync.agent" {
		t.Fatalf("stop: %v %v", err, run.calls)
	}
	run.calls = nil
	if _, err := svc.start(false); err != nil || strings.Join(run.calls, "|") != "launchctl enable gui/501/eu.vaultsync.agent|launchctl print gui/501/eu.vaultsync.agent|launchctl bootstrap gui/501 "+mustUnitPath(t, svc) {
		t.Fatalf("start: %v %v", err, run.calls)
	}

	// Uninstall stops the job and removes exactly the plist; twice is fine.
	// It says whether it found a job: the first time yes, the second no.
	run.calls = nil
	if found, err := svc.uninstall(); err != nil || !found {
		t.Fatalf("uninstall: found=%v err=%v", found, err)
	}
	if _, err := os.Stat(mustUnitPath(t, svc)); !errors.Is(err, os.ErrNotExist) {
		t.Fatal("plist still there")
	}
	if strings.Join(run.calls, "|") != "launchctl print gui/501/eu.vaultsync.agent|launchctl bootout gui/501/eu.vaultsync.agent" {
		t.Fatalf("uninstall ran: %v", run.calls)
	}
	if found, err := svc.uninstall(); err != nil || found {
		t.Fatalf("second uninstall: found=%v err=%v", found, err)
	}
}

func TestIssue175_SystemdInstallIsIdempotent(t *testing.T) {
	run := &fakeRunner{}
	svc, _ := testService(t, "linux", run)
	exe := svc.lay.Agent
	if _, err := svc.install(exe, true); err != nil {
		t.Fatal(err)
	}
	want := "systemctl --user daemon-reload|systemctl --user enable vaultsync.service|systemctl --user restart vaultsync.service"
	if strings.Join(run.calls, "|") != want {
		t.Fatalf("first install ran: %v", run.calls)
	}
	run.calls = nil
	changed, err := svc.install(exe, false)
	if err != nil || changed || strings.Join(run.calls, "|") != "systemctl --user enable vaultsync.service|systemctl --user start vaultsync.service" {
		t.Fatalf("second install: changed=%v err=%v calls=%v", changed, err, run.calls)
	}
	run.calls = nil
	if err := svc.stop(); err != nil || strings.Join(run.calls, "|") != "systemctl --user disable --now vaultsync.service" {
		t.Fatalf("stop: %v %v", err, run.calls)
	}
	run.calls = nil
	// One look first, which tells a unit that was already active (#290);
	// the action is the same.
	if _, err := svc.start(false); err != nil || strings.Join(run.calls, "|") != "systemctl --user is-active vaultsync.service|systemctl --user enable --now vaultsync.service" {
		t.Fatalf("start: %v %v", err, run.calls)
	}
	run.calls = nil
	if found, err := svc.uninstall(); err != nil || !found {
		t.Fatalf("uninstall: found=%v err=%v", found, err)
	}
	if strings.Join(run.calls, "|") != "systemctl --user disable --now vaultsync.service|systemctl --user daemon-reload|systemctl --user reset-failed vaultsync.service" {
		t.Fatalf("uninstall ran: %v", run.calls)
	}
	// Without the file, the manager is asked; a unit it still runs is
	// stopped all the same, one it does not is not found.
	run.calls = nil
	if found, err := svc.uninstall(); err != nil || found || strings.Join(run.calls, "|") != "systemctl --user is-active vaultsync.service|systemctl --user daemon-reload|systemctl --user reset-failed vaultsync.service" {
		t.Fatalf("second uninstall: found=%v err=%v calls=%v", found, err, run.calls)
	}
	run.answers = map[string]string{"systemctl --user is-active vaultsync.service": "active"}
	run.calls = nil
	if found, err := svc.uninstall(); err != nil || !found || !strings.Contains(strings.Join(run.calls, "|"), "systemctl --user stop vaultsync.service|") {
		t.Fatalf("a unit running without its file is stopped by stop, which needs no file: found=%v err=%v calls=%v", found, err, run.calls)
	}
	// Any live state counts — an auto-restart on its way included.
	run.answers = map[string]string{"systemctl --user is-active vaultsync.service": "activating"}
	run.calls = nil
	if found, err := svc.uninstall(); err != nil || !found || !strings.Contains(strings.Join(run.calls, "|"), "systemctl --user stop vaultsync.service|") {
		t.Fatalf("a unit in activating without its file: found=%v err=%v calls=%v", found, err, run.calls)
	}
	run.answers = nil
	if svc.installed() {
		t.Fatal("unit still installed")
	}
	// A failing service manager is reported, not ignored.
	run.fail = map[string]error{"systemctl --user enable": errors.New("Failed to connect to bus")}
	if _, err := svc.install(exe, false); err == nil || !strings.Contains(err.Error(), "enable") {
		t.Fatalf("expected the enable failure, got %v", err)
	}
}

func mustUnitPath(t *testing.T, s service) string {
	t.Helper()
	p, err := s.unitPath()
	if err != nil {
		t.Fatal(err)
	}
	return p
}

// `systemctl --user show-environment` quotes values
// (shell_maybe_quote); a config folder with a space must still be found.
func TestIssue175_ManagerEnvironmentIsUnquoted(t *testing.T) {
	for raw, want := range map[string]string{
		`/home/me/.config`:          `/home/me/.config`,
		`$'/home/me/my config'`:     `/home/me/my config`,
		`$'/home/me/it\'s\x41\101'`: `/home/me/it'sAA`,
		`"/home/me/a \"b\" \$c"`:    `/home/me/a "b" $c`,
	} {
		if got := unquoteShellValue(raw); got != want {
			t.Errorf("unquoteShellValue(%s) = %q, want %q", raw, got, want)
		}
	}
	svc, home := testService(t, "linux", &fakeRunner{answers: map[string]string{
		"systemctl --user show-environment": "LANG=C.UTF-8\nXDG_CONFIG_HOME=$'" + filepath.Join("/srv", "my config") + "'\nHOME=" + "/home/me",
	}})
	_ = home
	if p, _ := svc.unitPath(); p != filepath.Join("/srv", "my config", "systemd", "user", "vaultsync.service") {
		t.Fatalf("unit path: %s", p)
	}
}

// A Mac's service manager that could not be asked is not "no job": the
// removal refuses rather than take the file and leave the job running
// until the logout with nothing to stop it by. No session at all is a job
// nothing runs, and the file goes.
func TestIssue176_UninstallWhenTheManagerCannotBeAsked(t *testing.T) {
	run := &fakeRunner{}
	svc, _ := testService(t, "darwin", run)
	writeFile(t, mustUnitPath(t, svc), "plist")
	run.probeFails = "Bootstrap failed: 5: Input/output error"
	if _, err := svc.uninstall(); err == nil || !strings.Contains(err.Error(), "could not be asked") {
		t.Fatalf("a manager that could not be asked: %v", err)
	}
	if _, err := os.Stat(mustUnitPath(t, svc)); err != nil {
		t.Fatalf("the plist went although the manager could not be asked: %v", err)
	}
	run.probeFails = ""
	// No session at all is a job nothing runs: the file goes.
	run.noSession = true
	if found, err := svc.uninstall(); err != nil || found {
		t.Fatalf("no session: found=%v err=%v", found, err)
	}
	run.noSession = false
}
