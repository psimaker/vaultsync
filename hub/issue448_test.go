package main

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/psimaker/vaultsync/hub/pairing"
	"github.com/psimaker/vaultsync/hub/syncthing"
)

// #448: while Syncthing migrates its database at a start — 2.x converting a
// 1.x database, or a 2.x release changing its own — a temporary server on
// its GUI port answers every request with HTTP 200 and the line below plus
// the engine's log so far. The Hub's service waits through it and says so;
// status and vault say so at once; nothing it answers counts as done
// (decision 100).
const issue448Answer = "*** Database migration in progress ***\n\n" +
	"2026-12-03 10:24:20 INF Still migrating folder (folder=vs-1 path=/var/syncthing/vaults/private-notes files=36000)\n"

// issue448Phase is what the rig's Syncthing does for a while.
type issue448Phase struct {
	what string // "converting", "down" (the connection ends unanswered), "up"
	for_ time.Duration
}

// issue448Syncthing is a Hub's Syncthing that goes through phases, the last
// one for good; ping answers as Syncthing does once it is "up".
func issue448Syncthing(t *testing.T, phases ...issue448Phase) string {
	t.Helper()
	start := time.Now()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		what := phases[len(phases)-1].what
		at := time.Since(start)
		for _, p := range phases {
			if at < p.for_ {
				what = p.what
				break
			}
			at -= p.for_
		}
		switch what {
		case "converting":
			w.Header().Set("Content-Type", "text/plain")
			_, _ = w.Write([]byte(issue448Answer))
		case "down":
			conn, _, err := w.(http.Hijacker).Hijack()
			if err == nil {
				_ = conn.Close()
			}
		default:
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"ping":"pong"}`))
		}
	}))
	t.Cleanup(srv.Close)
	cfg := filepath.Join(t.TempDir(), "config.xml")
	if err := writeFile(cfg, `<configuration><gui><address>127.0.0.1:8384</address><apikey>k448</apikey></gui></configuration>`); err != nil {
		t.Fatal(err)
	}
	t.Setenv("SYNCTHING_CONFIG", cfg)
	return srv.URL
}

// issue448Fast makes the waits take milliseconds.
func issue448Fast(t *testing.T, note, limit time.Duration) {
	t.Helper()
	poll, n, l := syncthingPoll, syncthingMigrationNote, syncthingMigrationLimit
	syncthingPoll, syncthingMigrationNote, syncthingMigrationLimit = 5*time.Millisecond, note, limit
	t.Cleanup(func() { syncthingPoll, syncthingMigrationNote, syncthingMigrationLimit = poll, n, l })
}

// issue448Ctx bounds a test's wait, so that a wait that never ends fails the
// test instead of hanging it.
func issue448Ctx(t *testing.T) context.Context {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	t.Cleanup(cancel)
	return ctx
}

// issue448Log collects what a wait says.
type issue448Log struct {
	mu    sync.Mutex
	lines []string
}

func (l *issue448Log) say(s string) { l.mu.Lock(); l.lines = append(l.lines, s); l.mu.Unlock() }
func (l *issue448Log) count(sub string) int {
	l.mu.Lock()
	defer l.mu.Unlock()
	n := 0
	for _, s := range l.lines {
		if strings.Contains(s, sub) {
			n++
		}
	}
	return n
}
func (l *issue448Log) noneCarriesTheAnswer(t *testing.T) {
	t.Helper()
	l.mu.Lock()
	defer l.mu.Unlock()
	for _, s := range l.lines {
		if strings.Contains(s, "/var/syncthing") || strings.Contains(s, "private-notes") || strings.Contains(s, "***") || strings.Contains(s, "\n") {
			t.Errorf("a log line carries the answer's text: %q", s)
		}
		issue448SaysNoOneKindOnly(t, s)
	}
}

// issue448SaysNoOneKindOnly fails a text that calls the migration a 1.x to
// 2.x conversion or points to a log line only that kind prints: the same
// answer comes while a 2.x opens a database an update changed.
func issue448SaysNoOneKindOnly(t *testing.T, s string) {
	t.Helper()
	for _, only := range []string{"Migration complete", "2.x format", "converting", "conversion"} {
		if strings.Contains(s, only) {
			t.Errorf("%q names one kind of migration only (%q)", s, only)
		}
	}
}

const (
	issue448Migrating = "Syncthing is migrating its database after an update and does not answer yet"
	issue448Waited    = "The Hub has waited"
	issue448Finished  = "Syncthing answers again: its database migration is done."
)

// The service's wait goes on for as long as Syncthing converts, past its own
// budget, and the Hub says what is going on: once at the start, a note now
// and then, and once at the end.
func TestIssue448_TheServiceWaitsThroughAConversionLongerThanItsBudget(t *testing.T) {
	issue448Fast(t, 60*time.Millisecond, time.Hour)
	url := issue448Syncthing(t, issue448Phase{"converting", 400 * time.Millisecond}, issue448Phase{"up", 0})
	var log issue448Log
	client, _, err := waitForSyncthing(issue448Ctx(t), url, 50*time.Millisecond, true, log.say)
	if err != nil || client == nil {
		t.Fatalf("the wait ended during the conversion: %v", err)
	}
	if n := log.count(issue448Migrating); n != 1 {
		t.Errorf("the conversion was announced %d times: %q", n, log.lines)
	}
	if log.count(issue448Waited) < 1 {
		t.Errorf("no note while waiting: %q", log.lines)
	}
	if n := log.count(issue448Finished); n != 1 {
		t.Errorf("the end was said %d times: %q", n, log.lines)
	}
	log.noneCarriesTheAnswer(t)
}

// status and vault ask once: they say at once that Syncthing migrates,
// instead of a decode error after their 10 s, and print no line that they
// wait.
func TestIssue448_AQuestionToAConvertingSyncthingIsAnsweredAtOnce(t *testing.T) {
	issue448Fast(t, time.Hour, time.Hour)
	url := issue448Syncthing(t, issue448Phase{"converting", 0})
	var log issue448Log
	t0 := time.Now()
	_, _, err := waitForSyncthing(issue448Ctx(t), url, 10*time.Second, false, log.say)
	if !errors.Is(err, errSyncthingMigrating) {
		t.Fatalf("got %v", err)
	}
	if len(log.lines) != 0 {
		t.Errorf("a question that is answered at once says it waits: %q", log.lines)
	}
	if took := time.Since(t0); took > 2*time.Second {
		t.Errorf("the answer took %s", took)
	}
	if msg := err.Error(); strings.Contains(msg, "decode") || strings.Contains(msg, "/var/syncthing") {
		t.Errorf("message: %q", msg)
	}
}

// What `vaultsync-hub status` prints while Syncthing migrates its database:
// that it does, and to try again once Syncthing answers — never a log line
// to wait for, which only one kind of migration prints.
func TestIssue448_StatusSaysSyncthingIsMigrating(t *testing.T) {
	issue448Fast(t, time.Hour, time.Hour)
	url := issue448Syncthing(t, issue448Phase{"converting", 0})
	err := cmdStatus(issue448Ctx(t), config{apiURL: url})
	if !errors.Is(err, errSyncthingMigrating) {
		t.Fatalf("status: %v", err)
	}
	for _, want := range []string{"migrating its database after an update", "does not answer yet", "try again once it answers"} {
		if !strings.Contains(err.Error(), want) {
			t.Errorf("status says %q, without %q", err.Error(), want)
		}
	}
	issue448SaysNoOneKindOnly(t, err.Error())
}

// `vaultsync-hub pair` on a computer whose Syncthing migrates its database
// says so, instead of that no Syncthing runs there.
func TestIssue448_PairSaysTheLocalSyncthingIsMigrating(t *testing.T) {
	issue448Fast(t, time.Hour, time.Hour)
	url := issue448Syncthing(t, issue448Phase{"converting", 0})
	host := strings.TrimPrefix(url, "http://")
	if err := writeFile(os.Getenv("SYNCTHING_CONFIG"), `<configuration><gui><address>`+host+`</address><apikey>k448</apikey></gui></configuration>`); err != nil {
		t.Fatal(err)
	}
	code, err := pairing.GenerateCode()
	if err != nil {
		t.Fatal(err)
	}
	t0 := time.Now()
	err = cmdPair(issue448Ctx(t), config{}, []string{"--code", code, "--hub", "127.0.0.1:1"})
	if !errors.Is(err, errSyncthingMigrating) || !strings.HasPrefix(err.Error(), "on this computer, syncthing is migrating its database") {
		t.Fatalf("pair: %v", err)
	}
	if strings.Contains(err.Error(), "no running Syncthing") {
		t.Errorf("pair says no Syncthing runs: %q", err.Error())
	}
	issue448SaysNoOneKindOnly(t, err.Error())
	if took := time.Since(t0); took > 2*time.Second {
		t.Errorf("the answer took %s", took)
	}
}

// docker stop (the context) ends a wait through a conversion.
func TestIssue448_TheContextEndsAWaitThroughAConversion(t *testing.T) {
	issue448Fast(t, time.Hour, time.Hour)
	url := issue448Syncthing(t, issue448Phase{"converting", 0})
	ctx, cancel := context.WithTimeout(context.Background(), 150*time.Millisecond)
	defer cancel()
	t0 := time.Now()
	_, _, err := waitForSyncthing(ctx, url, 50*time.Millisecond, true, nil)
	if !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("got %v", err)
	}
	if took := time.Since(t0); took > 2*time.Second {
		t.Errorf("the wait ended %s after its context", took)
	}
}

// A conversion that never ends — an engine stuck while it answers the line —
// does not hold the service for good: after syncthingConversionLimit the wait
// ends with a message that says so, and Docker starts the service again.
func TestIssue448_AConversionThatNeverEndsEndsTheWaitAtItsLimit(t *testing.T) {
	issue448Fast(t, 40*time.Millisecond, 300*time.Millisecond)
	url := issue448Syncthing(t, issue448Phase{"converting", 0})
	var log issue448Log
	t0 := time.Now()
	_, _, err := waitForSyncthing(issue448Ctx(t), url, 50*time.Millisecond, true, log.say)
	took := time.Since(t0)
	if err == nil || !strings.Contains(err.Error(), "still answered that it migrates its database 300ms after its first such answer") {
		t.Fatalf("got %v", err)
	}
	issue448SaysNoOneKindOnly(t, err.Error())
	if took < 300*time.Millisecond || took > 5*time.Second {
		t.Errorf("the wait ended after %s", took)
	}
	if log.count(issue448Finished) != 0 {
		t.Errorf("an end was said that did not come: %q", log.lines)
	}
	if log.count(issue448Waited) < 2 {
		t.Errorf("notes: %q", log.lines)
	}
	log.noneCarriesTheAnswer(t)
	if strings.Contains(err.Error(), "/var/syncthing") {
		t.Errorf("message: %q", err.Error())
	}
}

// When the conversion answers stop but Syncthing does not answer as itself,
// the budget runs from the last conversion answer, and nothing claims the
// conversion finished.
func TestIssue448_AfterTheConversionTheBudgetRunsFromItsLastAnswer(t *testing.T) {
	issue448Fast(t, time.Hour, time.Hour)
	url := issue448Syncthing(t, issue448Phase{"converting", 200 * time.Millisecond}, issue448Phase{"down", 0})
	var log issue448Log
	t0 := time.Now()
	_, _, err := waitForSyncthing(issue448Ctx(t), url, 150*time.Millisecond, true, log.say)
	took := time.Since(t0)
	if err == nil || !strings.Contains(err.Error(), "not reachable after") || errors.Is(err, syncthing.ErrDatabaseMigration) {
		t.Fatalf("got %v", err)
	}
	if took < 300*time.Millisecond {
		t.Errorf("the budget did not run from the last conversion answer: ended after %s", took)
	}
	if log.count(issue448Finished) != 0 {
		t.Errorf("the end of the conversion was said before Syncthing answered: %q", log.lines)
	}
}

// Docker restarts Syncthing when its disk fills during a conversion, and the
// conversion starts over: converting, no answer, converting again. The wait
// goes on, announces the conversion once and its end once, at the first real
// answer.
func TestIssue448_ConvertingThenDownThenConvertingAgainWaitsOn(t *testing.T) {
	issue448Fast(t, time.Hour, time.Hour)
	url := issue448Syncthing(t,
		issue448Phase{"converting", 150 * time.Millisecond},
		issue448Phase{"down", 100 * time.Millisecond},
		issue448Phase{"converting", 150 * time.Millisecond},
		issue448Phase{"up", 0})
	var log issue448Log
	client, _, err := waitForSyncthing(issue448Ctx(t), url, 250*time.Millisecond, true, log.say)
	if err != nil || client == nil {
		t.Fatalf("got %v", err)
	}
	if log.count(issue448Migrating) != 1 || log.count(issue448Finished) != 1 {
		t.Errorf("log: %q", log.lines)
	}
}

// --- what a device is told ---------------------------------------------------

// issue448Pairing is a pairing fixture on a real vaults root whose Syncthing
// starts to answer with answer once on is set, after the handshake:
//   - "all": every request;
//   - "writes": every write;
//   - "from-create": every request from the write that adds a folder on, as
//     when the migration begins at that moment;
//   - "create": the write that adds a folder only;
//   - "share": the write that puts a folder back with the device in it only.
func issue448Pairing(t *testing.T, which, answer string) (*pairingFixture, *atomic.Bool, string) {
	t.Helper()
	fake, _ := newFakeSyncthing(t, fakeHubID)
	var on, from atomic.Bool
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		create := r.Method == http.MethodPost && r.URL.Path == "/rest/config/folders"
		if on.Load() && which == "from-create" && create {
			from.Store(true)
		}
		hit := on.Load() && (which == "all" ||
			which == "writes" && r.Method != http.MethodGet ||
			which == "from-create" && from.Load() ||
			which == "create" && create ||
			which == "share" && r.Method == http.MethodPut && strings.HasPrefix(r.URL.Path, "/rest/config/folders/"))
		if hit {
			w.Header().Set("Content-Type", "text/plain")
			_, _ = w.Write([]byte(answer))
			return
		}
		fake.serve(w, r)
	}))
	t.Cleanup(srv.Close)
	root := t.TempDir()
	prov := newProvisioner(NewSyncthingClient(srv.URL, fake.apiKey), root, root)
	store := newStateStore(filepath.Join(t.TempDir(), "state.json"))
	ps := newPairingServer(store, prov, "Test Hub", "test")
	fx := &pairingFixture{fake: fake, store: store, server: ps, now: time.Now()}
	ps.now = func() time.Time { return fx.now }
	ps.logf = func(string, ...any) {}
	fx.http = httptest.NewServer(ps.handler())
	t.Cleanup(fx.http.Close)
	fx.issueCode(t)
	t.Cleanup(func() { on.Store(false) })
	return fx, &on, root
}

// issue448Shared reports whether the fake's folder labelled label is shared
// with device.
func issue448Shared(fake *fakeSyncthing, label, device string) bool {
	f := fake.folderByLabel(label)
	if f == nil {
		return false
	}
	for _, d := range f.Devices {
		if d.DeviceID == device {
			return true
		}
	}
	return false
}

// A device that pairs while Syncthing migrates its database, or while
// something that made no write answers in its place, is told in one line
// what exists on the Hub by then — the steps of decision 097: the folder
// list is read first, the pairing recorded next, then the device registered,
// the vault created and shared — and nothing is reported done that was not
// made. A failed creation leaves its directory as decision 099 point 5 says.
// The code stays valid, and a pairing again once Syncthing answers ends
// cleanly: one record, the device registered, the vault shared, its one
// directory reused.
func TestIssue448_ADeviceIsToldWhatHappenedAndNothingCountsAsDone(t *testing.T) {
	const other = "Upgrade in progress on this server, please come back later today\n2026-12-03 INF path=/var/syncthing/vaults/private-notes\n"
	const text = `HTTP 200 with the text "Upgrade in progress on this server, please come…": ` // the first line, cut at 48 bytes
	mig := syncthing.ErrDatabaseMigration.Error()
	notWrite := syncthing.ErrNotAWriteAnswer.Error()
	const (
		register = pairing.RegistrationRefusedPrefix + ": the Hub recorded this pairing and did nothing else: "
		create   = "could not create the vault: the device is registered with the Hub, and nothing was shared: "
		share    = "could not share the vault: the device is registered with the Hub and the vault exists there, but nothing was shared: "
	)
	for _, tc := range []struct {
		name, which, answer string
		want                string
		recorded            bool // the pairing is in the Hub's state
		registered          bool // the device is in Syncthing
		vault               bool // the folder is in Syncthing
		dir                 bool // its directory is in the vaults root
	}{
		{"migration from the first read", "all", issue448Answer, "could not read vaults: GET /rest/config/folders: " + mig, false, false, false, false},
		{"migration at the registration", "writes", issue448Answer, register + "POST /rest/config/devices: " + mig, true, false, false, false},
		{"migration from the creation on", "from-create", issue448Answer, create + "POST /rest/config/folders: " + mig, true, true, false, true},
		{"migration at the share", "share", issue448Answer, share + "PUT /rest/config/folders/…: " + mig, true, true, true, true},
		{"text at the registration", "writes", other, register + "POST /rest/config/devices: " + text + notWrite, true, false, false, false},
		{"text at the creation", "create", other, create + "POST /rest/config/folders: " + text + notWrite, true, true, false, false},
		{"text at the share", "share", other, share + "PUT /rest/config/folders/…: " + text + notWrite, true, true, true, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			fx, on, root := issue448Pairing(t, tc.which, tc.answer)
			ctx := issue448Ctx(t)
			c := fx.client()
			if _, err := c.Handshake(ctx, fx.code); err != nil {
				t.Fatal(err)
			}
			on.Store(true)
			reply, err := c.Provision(ctx, 1, fakeDeviceID, "Laptop", "Notes", true)
			if err != nil {
				t.Fatal(err)
			}
			if reply.Error != tc.want {
				t.Errorf("the device was told %q\n                      want %q", reply.Error, tc.want)
			}
			// A device shows the first 300 bytes of an error (#324): the
			// whole line fits, and it holds nothing of the answer past its
			// first line.
			if len(reply.Error) > 300 || strings.ContainsAny(reply.Error, "\r\n") {
				t.Errorf("the error is %d bytes or more than one line: %q", len(reply.Error), reply.Error)
			}
			for _, part := range []string{"private-notes", "/var/syncthing", "INF", "***", fakeDeviceID} {
				if strings.Contains(reply.Error, part) {
					t.Errorf("the error carries %q: %q", part, reply.Error)
				}
			}
			if reply.Provisioned != nil {
				t.Errorf("a vault was reported: %+v", *reply.Provisioned)
			}
			st, err := fx.store.load()
			if err != nil {
				t.Fatal(err)
			}
			if recorded := len(st.Devices) == 1 && st.Devices[0].DeviceID == fakeDeviceID; recorded != tc.recorded || len(st.Devices) > 1 {
				t.Errorf("the Hub's record: %+v, want recorded %v", st.Devices, tc.recorded)
			}
			if got := fx.fake.hasDevice(fakeDeviceID); got != tc.registered {
				t.Errorf("the device is in Syncthing: %v, want %v", got, tc.registered)
			}
			if got := fx.fake.folderByLabel("Notes") != nil; got != tc.vault {
				t.Errorf("the vault is in Syncthing: %v, want %v", got, tc.vault)
			}
			if issue448Shared(fx.fake, "Notes", fakeDeviceID) {
				t.Error("the vault was shared with the device")
			}
			if left := issue438Entries(t, root); tc.dir != (len(left) == 1 && left[0] == "notes") || len(left) > 1 || !tc.dir && len(left) != 0 {
				t.Errorf("the vaults root holds %v, want the vault's directory: %v", left, tc.dir)
			}

			// Syncthing answers again: the same code pairs, and nothing of
			// the attempt before is in the way.
			on.Store(false)
			c = fx.client()
			if _, err := c.Handshake(ctx, fx.code); err != nil {
				t.Fatalf("the handshake after the migration: %v", err)
			}
			reply, err = c.Provision(ctx, 1, fakeDeviceID, "Laptop", "Notes", true)
			if err != nil || reply.Error != "" || reply.Provisioned == nil || reply.Provisioned.Label != "Notes" {
				t.Fatalf("the pairing after the migration: %+v %v", reply, err)
			}
			if st, err := fx.store.load(); err != nil || len(st.Devices) != 1 || st.Devices[0].DeviceID != fakeDeviceID || len(st.Devices[0].Vaults) != 1 || st.Devices[0].Vaults[0] != "Notes" {
				t.Errorf("the Hub's record after the pairing again: %+v %v", st.Devices, err)
			}
			if !fx.fake.hasDevice(fakeDeviceID) || !issue448Shared(fx.fake, "Notes", fakeDeviceID) {
				t.Error("the device is not registered, or the vault not shared with it")
			}
			if left := issue438Entries(t, root); len(left) != 1 || left[0] != "notes" || fx.fake.folderByLabel("Notes").Path != filepath.Join(root, "notes") {
				t.Errorf("the vaults root holds %v, the vault is at %q", left, fx.fake.folderByLabel("Notes").Path)
			}
		})
	}
}

// A vault the Hub's owner added in Syncthing itself can have an ID of any
// length. The line a device is told when its share meets a migration still
// fits the 300 bytes a device shows (#324), with the advice at its end.
func TestIssue448_TheAdviceFitsWhateverTheVaultsID(t *testing.T) {
	fx, on, root := issue448Pairing(t, "share", issue448Answer)
	id := strings.Repeat("a-vault-added-by-hand-", 12)
	fx.fake.mu.Lock()
	fx.fake.folders = append(fx.fake.folders, folderConfig{ID: id, Label: "Shared", Path: filepath.Join(root, "shared")})
	fx.fake.mu.Unlock()
	ctx := issue448Ctx(t)
	c := fx.client()
	if _, err := c.Handshake(ctx, fx.code); err != nil {
		t.Fatal(err)
	}
	on.Store(true)
	reply, err := c.Provision(ctx, 1, fakeDeviceID, "Laptop", "Shared", false)
	if err != nil {
		t.Fatal(err)
	}
	if len(reply.Error) > 300 || !strings.HasSuffix(reply.Error, "try again once it answers") || strings.Contains(reply.Error, "a-vault-added-by-hand") {
		t.Errorf("the device was told %d bytes: %q", len(reply.Error), reply.Error)
	}
}

// A conversion that begins at the moment a vault is created: the create gets
// the conversion's answer, and so does the read of Syncthing's folder list
// after it. Nothing shows that Syncthing has no such folder, so the
// directory the call made stays — #438's one rule (decision 099 point 5), on
// a real file system. A write answered with other text is not done either;
// while the list can be read and holds no such folder, the empty directory
// the call made goes, as after any other failed create.
func TestIssue448_AConversionThatBeginsAtTheCreateKeepsTheDirectory(t *testing.T) {
	for _, tc := range []struct {
		name     string
		converts bool // every request from the create on gets the conversion's answer
		want     error
		stays    bool
	}{
		{"the conversion begins", true, syncthing.ErrDatabaseMigration, true},
		{"a text answer to the create", false, syncthing.ErrNotAWriteAnswer, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			root := t.TempDir()
			var converting atomic.Bool
			client := issue438Syncthing(t, func(w http.ResponseWriter, r *http.Request, _ *fakeSyncthing) bool {
				create := r.Method == http.MethodPost && r.URL.Path == "/rest/config/folders"
				if create && tc.converts {
					converting.Store(true)
				}
				switch {
				case converting.Load():
					w.Header().Set("Content-Type", "text/plain")
					_, _ = w.Write([]byte(issue448Answer))
				case create:
					w.Header().Set("Content-Type", "text/plain; charset=utf-8")
					_, _ = w.Write([]byte("Not Found from another program\n"))
				default:
					return false
				}
				return true
			})
			p := newProvisioner(client, root, root)
			if _, err := p.createVault(issue448Ctx(t), "Notes", false); !errors.Is(err, tc.want) {
				t.Fatalf("createVault: %v, want %v", err, tc.want)
			}
			left := issue438Entries(t, root)
			if tc.stays && (len(left) != 1 || left[0] != "notes") {
				t.Fatalf("the directory the create made did not stay: %v", left)
			}
			if !tc.stays && len(left) != 0 {
				t.Fatalf("left in the vaults root: %v", left)
			}
		})
	}
}
