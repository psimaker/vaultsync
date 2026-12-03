package main

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/psimaker/vaultsync/hub/syncthing"
)

// #448: while Syncthing 2.x converts a 1.x database, a temporary server on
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
	poll, n, l := syncthingPoll, syncthingConversionNote, syncthingConversionLimit
	syncthingPoll, syncthingConversionNote, syncthingConversionLimit = 5*time.Millisecond, note, limit
	t.Cleanup(func() { syncthingPoll, syncthingConversionNote, syncthingConversionLimit = poll, n, l })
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
	}
}

const (
	issue448Converting = "Syncthing is converting its database"
	issue448Waited     = "The Hub has waited"
	issue448Finished   = "Syncthing has finished converting its database."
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
	if n := log.count(issue448Converting); n != 1 {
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

// status and vault ask once: they say at once that Syncthing converts,
// instead of a decode error after their 10 s, and print no line that they
// wait.
func TestIssue448_AQuestionToAConvertingSyncthingIsAnsweredAtOnce(t *testing.T) {
	issue448Fast(t, time.Hour, time.Hour)
	url := issue448Syncthing(t, issue448Phase{"converting", 0})
	var log issue448Log
	t0 := time.Now()
	_, _, err := waitForSyncthing(issue448Ctx(t), url, 10*time.Second, false, log.say)
	if !errors.Is(err, errSyncthingConverting) {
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

// What `vaultsync-hub status` prints while Syncthing converts.
func TestIssue448_StatusSaysSyncthingIsConverting(t *testing.T) {
	issue448Fast(t, time.Hour, time.Hour)
	url := issue448Syncthing(t, issue448Phase{"converting", 0})
	err := cmdStatus(issue448Ctx(t), config{apiURL: url})
	if !errors.Is(err, errSyncthingConverting) {
		t.Fatalf("status: %v", err)
	}
	for _, want := range []string{"converting its database", "Migration complete"} {
		if !strings.Contains(err.Error(), want) {
			t.Errorf("status says %q, without %q", err.Error(), want)
		}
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
	if err == nil || !strings.Contains(err.Error(), "still converting its database after") {
		t.Fatalf("got %v", err)
	}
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
	if log.count(issue448Converting) != 1 || log.count(issue448Finished) != 1 {
		t.Errorf("log: %q", log.lines)
	}
}

// --- what a device is told ---------------------------------------------------

// issue448Pairing is a pairing fixture whose Syncthing starts to answer like
// the conversion's server, or like something else that made no write, once
// the handshake is done: on every request ("all"), on writes only, or on the
// write that adds a folder only.
func issue448Pairing(t *testing.T, which string, answer string) (*pairingFixture, *atomic.Bool) {
	t.Helper()
	fake, _ := newFakeSyncthing(t, fakeHubID)
	var on atomic.Bool
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hit := on.Load() && (which == "all" ||
			which == "writes" && r.Method != http.MethodGet ||
			which == "folder" && r.Method == http.MethodPost && r.URL.Path == "/rest/config/folders")
		if hit {
			w.Header().Set("Content-Type", "text/plain")
			_, _ = w.Write([]byte(answer))
			return
		}
		fake.serve(w, r)
	}))
	t.Cleanup(srv.Close)
	prov := newTestProvisioner(t, fake, NewSyncthingClient(srv.URL, fake.apiKey))
	store := newStateStore(filepath.Join(t.TempDir(), "state.json"))
	ps := newPairingServer(store, prov, "Test Hub", "test")
	fx := &pairingFixture{fake: fake, store: store, server: ps, now: time.Now()}
	ps.now = func() time.Time { return fx.now }
	ps.logf = func(string, ...any) {}
	fx.http = httptest.NewServer(ps.handler())
	t.Cleanup(fx.http.Close)
	fx.issueCode(t)
	return fx, &on
}

// On main the device read a decode error during a conversion, and when the
// conversion began between a read and a write, the Hub's writes "succeeded"
// without being made: the device was registered and the vault created in
// name only, and the device was told the vault was not found. Now every case
// tells the device, in one line without the answer's text, that nothing was
// done, and nothing is reported done.
func TestIssue448_ADeviceIsToldWhatHappenedAndNothingCountsAsDone(t *testing.T) {
	const other = "Upgrade in progress\n2026-12-03 INF path=/var/syncthing/vaults/private-notes\n"
	for _, tc := range []struct {
		which, answer, want string
	}{
		{"all", issue448Answer, "could not register the device: GET /rest/config/devices: " + syncthing.ErrDatabaseMigration.Error()},
		{"writes", issue448Answer, "could not register the device: POST /rest/config/devices: " + syncthing.ErrDatabaseMigration.Error()},
		{"folder", issue448Answer, "could not create the vault: POST /rest/config/folders: " + syncthing.ErrDatabaseMigration.Error()},
		{"writes", other, "could not register the device: POST /rest/config/devices: HTTP 200 with 76 bytes of text: " + syncthing.ErrNotAWriteAnswer.Error()},
		{"folder", other, "could not create the vault: POST /rest/config/folders: HTTP 200 with 76 bytes of text: " + syncthing.ErrNotAWriteAnswer.Error()},
	} {
		t.Run(tc.which, func(t *testing.T) {
			fx, on := issue448Pairing(t, tc.which, tc.answer)
			c := fx.client()
			ctx := context.Background()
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
			if reply.Provisioned != nil {
				t.Errorf("a vault was reported: %+v", *reply.Provisioned)
			}
			if fx.fake.folderByLabel("Notes") != nil {
				t.Error("Syncthing got the folder")
			}
			if tc.which != "folder" && fx.fake.hasDevice(fakeDeviceID) {
				t.Error("Syncthing got the device")
			}
			st, err := fx.store.load()
			if err != nil || len(st.Devices) != 0 {
				t.Errorf("the Hub recorded a paired device: %+v %v", st.Devices, err)
			}
		})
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
