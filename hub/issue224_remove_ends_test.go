package main

import (
	"bytes"
	"context"
	"errors"
	"io"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"sync"
	"testing"
	"time"
	"unicode"
)

// #224, decision 094: how `vaultsync-hub device remove` ends when it is
// interrupted, when the Hub's Syncthing answers the removal but the change
// cannot be read back or was not saved, and what it prints of a name.

// heldTerminal is a terminal nobody types on: a read waits until ctx ends,
// then answers line (the operator's Return that came with the interrupt),
// or, with no line, waits until the test ends.
type heldTerminal struct {
	ctx  context.Context
	line string
	done chan struct{}
}

func (h *heldTerminal) Read(p []byte) (int, error) {
	<-h.ctx.Done()
	if h.line != "" {
		n := copy(p, h.line)
		h.line = ""
		return n, nil
	}
	<-h.done
	return 0, io.EOF
}

func (h *heldTerminal) Close() error { return nil }

// promptWatch is the command's output; it sends the interrupt a moment after
// the question is shown, as an operator's Ctrl-C at the prompt.
type promptWatch struct {
	mu     sync.Mutex
	buf    bytes.Buffer
	once   sync.Once
	cancel func()
}

func (w *promptWatch) Write(p []byte) (int, error) {
	w.mu.Lock()
	defer w.mu.Unlock()
	if strings.Contains(string(p), "anything else keeps it") {
		w.once.Do(func() { time.AfterFunc(50*time.Millisecond, w.cancel) })
	}
	return w.buf.Write(p)
}

func (w *promptWatch) String() string {
	w.mu.Lock()
	defer w.mu.Unlock()
	return w.buf.String()
}

func TestIssue224_AnInterruptAtTheQuestionEndsItAndRemovesNothing(t *testing.T) {
	for _, tc := range []struct{ name, line string }{
		{"while it waits for Return", ""},
		{"with the short ID typed as it came", "bbbbbbb\n"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			fx := newRemoveFixture(t)
			ctx, cancel := context.WithCancel(context.Background())
			defer cancel()
			done := make(chan struct{})
			defer close(done)
			out := &promptWatch{cancel: cancel}
			o := fx.options("", nil)
			o.out = out
			o.terminal = func() (io.ReadCloser, error) { return &heldTerminal{ctx: ctx, line: tc.line, done: done}, nil }
			ended := make(chan error, 1)
			go func() { ended <- removeDevice(ctx, fx.client, "BBBBBBB", o) }()
			var err error
			select {
			case err = <-ended:
			case <-time.After(5 * time.Second):
				t.Fatalf("the question still waits for Return after the interrupt:\n%s", out)
			}
			if !errors.Is(err, errRemovalInterrupted) || !strings.HasSuffix(err.Error(), "Nothing was removed") {
				t.Fatalf("an interrupt at the question: %v", err)
			}
			fx.nothingRemoved(t, err)
			// The command returned before it asked the Hub's Syncthing
			// anything more: the one look at the connections is the one
			// before the question.
			fx.fake.mu.Lock()
			reads := fx.fake.connReads
			fx.fake.mu.Unlock()
			if reads != 1 {
				t.Fatalf("the Hub's Syncthing was asked for its connections %d times; after an interrupt nothing may follow the question", reads)
			}
		})
	}
}

// The Hub's Syncthing answers the removal without an error, but what it holds
// afterwards cannot be read, or still has the device: the record stays, the
// text says what is established and that a run with the full ID finishes it,
// and that run does.
func TestIssue224_ARemovalNotReadBackKeepsTheRecordAndARunWithTheFullIDFinishesIt(t *testing.T) {
	for _, tc := range []struct {
		name  string
		set   func(f *fakeSyncthing)
		clear func(f *fakeSyncthing)
		want  []string
	}{
		{
			name:  "the device list cannot be read",
			set:   func(f *fakeSyncthing) { f.readBackFails = map[string]bool{"/rest/config/devices": true} },
			clear: func(f *fakeSyncthing) { f.readBackFails = nil },
			want: []string{
				"the Hub's Syncthing answered the removal of BBBBBBB (hermes) without an error, but did not answer when asked for its devices (",
				"Its record in the Hub's state file is kept. Run this command again with its full ID, " + idOldHermes + ", to finish: it removes the device if the Hub's Syncthing still lists it, and drops the record if not",
			},
		},
		{
			name:  "the vaults cannot be read",
			set:   func(f *fakeSyncthing) { f.readBackFails = map[string]bool{"/rest/config/folders": true} },
			clear: func(f *fakeSyncthing) { f.readBackFails = nil },
			want: []string{
				"the Hub's Syncthing answered the removal of BBBBBBB (hermes) without an error, but did not answer when asked for its vaults (",
				"Run this command again with its full ID, " + idOldHermes + ", to finish",
			},
		},
		{
			name:  "the device list comes back without an answer",
			set:   func(f *fakeSyncthing) { f.readBackEmpty = map[string]bool{"/rest/config/devices": true} },
			clear: func(f *fakeSyncthing) { f.readBackEmpty = nil },
			want: []string{
				"the Hub's Syncthing answered the removal of BBBBBBB (hermes) without an error, but answered without a list of its devices when asked. Its record in the Hub's state file is kept. Run this command again with its full ID, " + idOldHermes + ", to finish",
			},
		},
		{
			name:  "the vault list comes back without an answer",
			set:   func(f *fakeSyncthing) { f.readBackEmpty = map[string]bool{"/rest/config/folders": true} },
			clear: func(f *fakeSyncthing) { f.readBackEmpty = nil },
			want: []string{
				"the Hub's Syncthing answered the removal of BBBBBBB (hermes) without an error, but answered without a list of its vaults when asked. Its record in the Hub's state file is kept. Run this command again with its full ID, " + idOldHermes + ", to finish",
			},
		},
		{
			name:  "the answer changed nothing",
			set:   func(f *fakeSyncthing) { f.delIgnored = true },
			clear: func(f *fakeSyncthing) { f.delIgnored = false },
			want: []string{
				"the Hub's Syncthing answered the removal of BBBBBBB (hermes) without an error but still lists the device, so it is not removed. Its record in the Hub's state file is kept. Run this command again with its full ID, " + idOldHermes,
			},
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			fx := newRemoveFixture(t)
			fx.fake.mu.Lock()
			tc.set(fx.fake)
			fx.fake.mu.Unlock()
			err := removeDevice(context.Background(), fx.client, "BBBBBBB", fx.options(idOldHermes, nil))
			if err == nil {
				t.Fatalf("a removal not read back passed:\n%s", fx.out)
			}
			for _, want := range tc.want {
				if !strings.Contains(err.Error(), want) {
					t.Errorf("the text lacks %q:\n%v", want, err)
				}
			}
			if strings.Contains(fx.out.String(), "✓") {
				t.Errorf("a removal not read back was called done:\n%s", fx.out)
			}
			if got := fx.recordIDs(t); !reflect.DeepEqual(got, sortedIDs(idOldHermes, idNewHermes, idLaptop)) {
				t.Fatalf("records after a removal not read back: %v", got)
			}
			fx.fake.mu.Lock()
			tc.clear(fx.fake)
			fx.fake.mu.Unlock()
			fx.out.Reset()
			if err := removeDevice(context.Background(), fx.client, idOldHermes, fx.options(idOldHermes, nil)); err != nil {
				t.Fatalf("the run with the full ID: %v\n%s", err, fx.out)
			}
			if got := fx.recordIDs(t); !reflect.DeepEqual(got, sortedIDs(idNewHermes, idLaptop)) {
				t.Fatalf("records after the run with the full ID: %v", got)
			}
			if got := fx.deviceIDs(); !reflect.DeepEqual(got, sortedIDs(fakeHubID, idNewHermes, idLaptop)) {
				t.Fatalf("devices after the run with the full ID: %v", got)
			}
		})
	}
}

// A list that comes back without a body is no answer: an empty device list
// would make the device look gone and drop its record by its full ID while
// the Hub's Syncthing still has it and shares its vaults with it.
func TestIssue224_AListWithoutAnAnswerRemovesNothing(t *testing.T) {
	for _, tc := range []struct{ path, want string }{
		{"/rest/config/devices", "the Hub's Syncthing answered without a list of its devices, so what it has is not known. Nothing was removed"},
		{"/rest/config/folders", "the Hub's Syncthing answered without a list of its vaults, so what it shares with the device is not known. Nothing was removed"},
	} {
		t.Run(tc.path, func(t *testing.T) {
			fx := newRemoveFixture(t)
			fx.fake.mu.Lock()
			fx.fake.emptyAnswer = map[string]bool{tc.path: true}
			fx.fake.mu.Unlock()
			err := removeDevice(context.Background(), fx.client, idOldHermes, fx.options(idOldHermes, nil))
			if err == nil || err.Error() != tc.want {
				t.Fatalf("got  %v\nwant %s\n%s", err, tc.want, fx.out)
			}
			fx.nothingRemoved(t, err)
		})
	}
}

// When the removal gets no answer — the connection drops, or the command is
// interrupted while it waits — the change may have been applied and its save
// have failed, which Syncthing's next start undoes. A run with the full ID
// before that start would find no device and drop the record, so the text
// asks for the restart first, as after an error answer.
func TestIssue224_ARemovalWithoutAnAnswerAsksForARestartFirst(t *testing.T) {
	for _, tc := range []struct {
		name string
		set  func(f *fakeSyncthing, cancel func())
		want string
	}{
		{
			name: "the connection drops",
			set:  func(f *fakeSyncthing, cancel func()) { f.delNoAnswer = true },
			want: "the Hub's Syncthing did not answer the removal of BBBBBBB (hermes) (",
		},
		{
			name: "the command is interrupted",
			set:  func(f *fakeSyncthing, cancel func()) { f.delInterrupt = cancel },
			want: "the command was interrupted while the Hub's Syncthing removed BBBBBBB (hermes), so",
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			fx := newRemoveFixture(t)
			ctx, cancel := context.WithCancel(context.Background())
			defer cancel()
			fx.fake.mu.Lock()
			tc.set(fx.fake, cancel)
			fx.fake.mu.Unlock()
			err := removeDevice(ctx, fx.client, "BBBBBBB", fx.options(idOldHermes, nil))
			if err == nil {
				t.Fatalf("a removal without an answer passed:\n%s", fx.out)
			}
			msg := err.Error()
			for _, want := range []string{
				tc.want,
				"so whether it is removed is not known: it may still be on the Hub, or be taken off without the change saved and be back on its vaults after Syncthing's next start",
				"Its record in the Hub's state file is kept",
				"Restart the Hub's Syncthing (with the compose setup, `docker compose restart syncthing`), then run this command again with its full ID, " + idOldHermes,
			} {
				if !strings.Contains(msg, want) {
					t.Errorf("the text lacks %q:\n%s", want, msg)
				}
			}
			if strings.Contains(msg, "answered the removal") || strings.Contains(msg, "drop") {
				t.Errorf("the text claims an answer, or leads to dropping the record:\n%s", msg)
			}
			if strings.Contains(fx.out.String(), "✓") {
				t.Errorf("a removal without an answer was called done:\n%s", fx.out)
			}
			if got := fx.recordIDs(t); !reflect.DeepEqual(got, sortedIDs(idOldHermes, idNewHermes, idLaptop)) {
				t.Fatalf("records after a removal without an answer: %v", got)
			}
			fx.fake.mu.Lock()
			deletes := len(fx.fake.deviceDeletes)
			fx.fake.mu.Unlock()
			if deletes != 1 {
				t.Fatalf("%d removals were sent, want 1", deletes)
			}
		})
	}
}

// A database migration's temporary server answers every request with 200 and
// a line of text (decision 100). `device remove` asks once, as status does,
// and says so; a migration that begins between its reads and the removal
// answers the removal itself, which then changed nothing: the record stays,
// no restart is asked for, and no line of the migration's log is shown.
func TestIssue224_ADatabaseMigrationRemovesNothingAndSaysSo(t *testing.T) {
	t.Run("at the first look", func(t *testing.T) {
		issue448Fast(t, time.Hour, time.Hour)
		url := issue448Syncthing(t, issue448Phase{"converting", 0})
		start := time.Now()
		err := cmdDevice(issue448Ctx(t), config{apiURL: url}, []string{"remove", "BBBBBBB", "--confirm", idOldHermes})
		if !errors.Is(err, errSyncthingMigrating) || !strings.HasPrefix(err.Error(), "syncthing is migrating its database after an update and does not answer yet") || !strings.HasSuffix(err.Error(), "try again once it answers. Nothing was removed") {
			t.Fatalf("device remove during a migration: %v", err)
		}
		if took := time.Since(start); took > 3*time.Second {
			t.Fatalf("device remove waited %v through the migration", took)
		}
	})
	t.Run("at the removal", func(t *testing.T) {
		fx := newRemoveFixture(t)
		fx.fake.mu.Lock()
		fx.fake.delMigrating = true
		fx.fake.mu.Unlock()
		err := removeDevice(context.Background(), fx.client, "BBBBBBB", fx.options(idOldHermes, nil))
		want := "the Hub's Syncthing answered the removal of BBBBBBB (hermes) from its database migration, which takes no change, so nothing was removed. Its record in the Hub's state file is kept. Run this command again once Syncthing answers"
		if err == nil || err.Error() != want {
			t.Fatalf("got  %v\nwant %s", err, want)
		}
		if strings.Contains(fx.out.String(), "✓") || strings.Contains(fx.out.String()+err.Error(), "/srv/") {
			t.Fatalf("a migration's answer was called done, or its log shown:\n%s", fx.out)
		}
		if got := fx.recordIDs(t); !reflect.DeepEqual(got, sortedIDs(idOldHermes, idNewHermes, idLaptop)) {
			t.Fatalf("records after a migration's answer: %v", got)
		}
		fx.fake.mu.Lock()
		fx.fake.delMigrating = false
		fx.fake.mu.Unlock()
		fx.out.Reset()
		if err := removeDevice(context.Background(), fx.client, "BBBBBBB", fx.options(idOldHermes, nil)); err != nil {
			t.Fatalf("the run once Syncthing answers: %v\n%s", err, fx.out)
		}
		if got := fx.recordIDs(t); !reflect.DeepEqual(got, sortedIDs(idNewHermes, idLaptop)) {
			t.Fatalf("records after the run once Syncthing answers: %v", got)
		}
	})
}

// A removal answered with a line of text, not with what a change Syncthing
// made answers, is not known to be done (decision 100): the record stays and
// the restart comes first.
func TestIssue224_ARemovalAnsweredWithTextIsNotKnownToBeDone(t *testing.T) {
	fx := newRemoveFixture(t)
	fx.fake.mu.Lock()
	fx.fake.delTextAnswer = true
	fx.fake.mu.Unlock()
	err := removeDevice(context.Background(), fx.client, "BBBBBBB", fx.options(idOldHermes, nil))
	if err == nil {
		t.Fatalf("a removal answered with text passed:\n%s", fx.out)
	}
	for _, want := range []string{
		"the Hub's Syncthing answered the removal of BBBBBBB (hermes) with something other than the answer of a change (",
		"so whether it is removed is not known",
		"Restart the Hub's Syncthing (with the compose setup, `docker compose restart syncthing`), then run this command again with its full ID, " + idOldHermes,
	} {
		if !strings.Contains(err.Error(), want) {
			t.Errorf("the text lacks %q:\n%v", want, err)
		}
	}
	if strings.Contains(fx.out.String(), "✓") {
		t.Fatalf("a removal answered with text was called done:\n%s", fx.out)
	}
	if got := fx.recordIDs(t); !reflect.DeepEqual(got, sortedIDs(idOldHermes, idNewHermes, idLaptop)) {
		t.Fatalf("records after a removal answered with text: %v", got)
	}
}

// On Windows the question is asked on standard input, which a script can
// fill. Only a console counts as the terminal there: piped input or a file
// never stands in for --confirm with the full ID (decision 094 (5)).
func TestIssue224_PipedInputIsNoTerminal(t *testing.T) {
	r, w, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer r.Close()
	defer w.Close()
	if isCharDevice(r) {
		t.Fatal("a pipe was taken for a terminal")
	}
	f, err := os.Create(filepath.Join(t.TempDir(), "answer"))
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	if isCharDevice(f) {
		t.Fatal("a file was taken for a terminal")
	}
}

// A Hub without a vault: Syncthing answers its folder list with [], which is
// an answer (only a list without a body is none), and the device goes.
func TestIssue224_ADeviceOfAHubWithoutAVaultIsRemoved(t *testing.T) {
	fx := newRemoveFixture(t)
	fx.fake.mu.Lock()
	fx.fake.folders = nil
	fx.fake.mu.Unlock()
	if err := removeDevice(context.Background(), fx.client, "BBBBBBB", fx.options(idOldHermes, nil)); err != nil {
		t.Fatalf("a removal from a Hub without a vault: %v\n%s", err, fx.out)
	}
	if !strings.Contains(fx.out.String(), "✓ BBBBBBB (hermes) is removed from the Hub.\n") {
		t.Fatalf("the output:\n%s", fx.out)
	}
	if got := fx.recordIDs(t); !reflect.DeepEqual(got, sortedIDs(idNewHermes, idLaptop)) {
		t.Fatalf("records: %v", got)
	}
}

// A device off the list but still on a vault — no real engine leaves that —
// is not called removed, and the vault is named cleaned.
func TestIssue224_ADeviceStillOnAVaultIsNotCalledRemoved(t *testing.T) {
	fx := newRemoveFixture(t)
	fx.fake.mu.Lock()
	fx.fake.delKeepsShares = true
	fx.fake.folders[0].Label = "No\u2028tes"
	fx.fake.mu.Unlock()
	err := removeDevice(context.Background(), fx.client, "BBBBBBB", fx.options(idOldHermes, nil))
	want := "the Hub's Syncthing answered the removal of BBBBBBB (hermes) without an error and no longer lists the device, but still shares Notes with it. Its record in the Hub's state file is kept. Take the device off that vault in the Hub's Syncthing Web UI, then run this command again with its full ID, " + idOldHermes + ", to drop the record"
	if err == nil || err.Error() != want {
		t.Fatalf("got  %v\nwant %s", err, want)
	}
	if got := fx.recordIDs(t); !reflect.DeepEqual(got, sortedIDs(idOldHermes, idNewHermes, idLaptop)) {
		t.Fatalf("records: %v", got)
	}
}

// Syncthing applies a removal, cannot save it and answers an error: the
// device is gone until Syncthing's next start brings it back. The text says
// the removal is not for good and never leads to dropping the record alone.
func TestIssue224_ARemovalSyncthingCouldNotSaveIsNotCalledDone(t *testing.T) {
	fx := newRemoveFixture(t)
	fx.fake.mu.Lock()
	fx.fake.delUnsaved = true
	fx.fake.mu.Unlock()
	err := removeDevice(context.Background(), fx.client, "BBBBBBB", fx.options(idOldHermes, nil))
	if err == nil {
		t.Fatalf("an unsaved removal passed:\n%s", fx.out)
	}
	msg := err.Error()
	for _, want := range []string{
		"the Hub's Syncthing answered the removal of BBBBBBB (hermes) with an error (",
		"so it is not removed for good",
		"be back on its vaults after Syncthing's next start",
		"Its record in the Hub's state file is kept",
		"restart the Hub's Syncthing",
		"then run this command again with its full ID, " + idOldHermes,
	} {
		if !strings.Contains(msg, want) {
			t.Errorf("the text lacks %q:\n%s", want, msg)
		}
	}
	if strings.Contains(msg, "drop") || strings.Contains(msg, "vaultsync-hub status") {
		t.Errorf("the text leads to dropping the record while the change may be unsaved:\n%s", msg)
	}
	if strings.Contains(fx.out.String(), "✓") {
		t.Errorf("an unsaved removal was called done:\n%s", fx.out)
	}
	if got := fx.recordIDs(t); !reflect.DeepEqual(got, sortedIDs(idOldHermes, idNewHermes, idLaptop)) {
		t.Fatalf("records after an unsaved removal: %v", got)
	}
}

// A device's name comes from the device. Each line `device remove` prints
// names it cleaned (decision 061), the question's text included.
func TestIssue224_ADevicesNameIsCleanedInEveryLineDeviceRemovePrints(t *testing.T) {
	const dirty = "her\u2028mes\u202E\x1b[2J\n✓ x"
	clean := sanitizeName(dirty)
	if clean != "hermes[2J✓ x" {
		t.Fatalf("the cleaned name is %q", clean)
	}
	dirtyFixture := func(t *testing.T) *removeFixture {
		fx := newRemoveFixture(t)
		fx.fake.mu.Lock()
		for i := range fx.fake.devices {
			if fx.fake.devices[i].DeviceID != fakeHubID {
				fx.fake.devices[i].Name = dirty
			}
		}
		fx.fake.mu.Unlock()
		if _, err := fx.store.update(func(st *hubState) error {
			for i := range st.Devices {
				st.Devices[i].Name = dirty
			}
			st.recordDevice(pairedDevice{DeviceID: testDeviceID("EEEEEEE"), Name: dirty, PairedAt: fx.seen})
			return nil
		}); err != nil {
			t.Fatal(err)
		}
		return fx
	}
	var printed []string
	runCtx := func(ctx context.Context, name string, fx *removeFixture, arg string, o removeOptions, wantLabel string) {
		t.Helper()
		err := removeDevice(ctx, fx.client, arg, o)
		text := fx.out.String()
		if err != nil {
			text += "error: " + err.Error()
		}
		if !strings.Contains(text, wantLabel) {
			t.Errorf("%s: the text lacks %q:\n%s", name, wantLabel, text)
		}
		printed = append(printed, name+"\n"+text)
	}
	run := func(name string, fx *removeFixture, arg string, o removeOptions, wantLabel string) {
		t.Helper()
		runCtx(context.Background(), name, fx, arg, o, wantLabel)
	}
	label := func(id string) string { return shortDeviceID(id) + " (" + clean + ")" }

	fx := dirtyFixture(t)
	run("the question and the removal", fx, "BBBBBBB", fx.options("", typed("bbbbbbb\n")), "✓ "+label(idOldHermes)+" is removed")
	fx = dirtyFixture(t)
	run("a wrong answer", fx, "BBBBBBB", fx.options("", typed("no\n")), "Device "+label(idOldHermes))
	fx = dirtyFixture(t)
	run("--confirm with another ID", fx, "BBBBBBB", fx.options(idNewHermes, nil), "not "+label(idOldHermes)+"'s full device ID")
	fx = dirtyFixture(t)
	run("a connected device", fx, "CCCCCCC", fx.options(idNewHermes, nil), label(idNewHermes)+" is connected right now")
	fx = dirtyFixture(t)
	fx.fake.mu.Lock()
	for i := range fx.fake.devices {
		if fx.fake.devices[i].DeviceID == idLaptop {
			fx.fake.devices[i].Introducer = true
		}
	}
	fx.fake.mu.Unlock()
	run("an introducer", fx, "BBBBBBB", fx.options(idOldHermes, nil), label(idLaptop)+" is marked as an introducer")
	fx = dirtyFixture(t)
	run("a record by its short ID", fx, "EEEEEEE", fx.options("", nil), "("+clean+") from its pairing")
	fx = dirtyFixture(t)
	run("a record by its full ID", fx, testDeviceID("EEEEEEE"), fx.options("", nil), "("+clean+", paired ")
	fx = dirtyFixture(t)
	fx.fake.mu.Lock()
	fx.fake.delUnsaved = true
	fx.fake.mu.Unlock()
	run("an unsaved removal", fx, "BBBBBBB", fx.options(idOldHermes, nil), "the removal of "+label(idOldHermes)+" with an error")
	fx = dirtyFixture(t)
	fx.fake.mu.Lock()
	fx.fake.delIgnored = true
	fx.fake.mu.Unlock()
	run("a removal not read back", fx, "BBBBBBB", fx.options(idOldHermes, nil), "the removal of "+label(idOldHermes)+" without an error")
	fx = dirtyFixture(t)
	fx.fake.mu.Lock()
	fx.fake.delNoAnswer = true
	fx.fake.mu.Unlock()
	run("a removal without an answer", fx, "BBBBBBB", fx.options(idOldHermes, nil), "did not answer the removal of "+label(idOldHermes))
	fx = dirtyFixture(t)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	fx.fake.mu.Lock()
	fx.fake.delInterrupt = cancel
	fx.fake.mu.Unlock()
	runCtx(ctx, "an interrupt during the removal", fx, "BBBBBBB", fx.options(idOldHermes, nil), "interrupted while the Hub's Syncthing removed "+label(idOldHermes))
	fx = dirtyFixture(t)
	fx.fake.mu.Lock()
	fx.fake.delMigrating = true
	fx.fake.mu.Unlock()
	run("a migration's answer to the removal", fx, "BBBBBBB", fx.options(idOldHermes, nil), "the removal of "+label(idOldHermes)+" from its database migration")
	fx = dirtyFixture(t)
	fx.fake.mu.Lock()
	fx.fake.delTextAnswer = true
	fx.fake.mu.Unlock()
	run("a removal answered with text", fx, "BBBBBBB", fx.options(idOldHermes, nil), "the removal of "+label(idOldHermes)+" with something other than")
	fx = dirtyFixture(t)
	fx.fake.mu.Lock()
	fx.fake.connFail = true
	fx.fake.mu.Unlock()
	run("connections not read", fx, "BBBBBBB", fx.options(idOldHermes, nil), "did not say whether "+label(idOldHermes)+" is connected")
	fx = dirtyFixture(t)
	o := fx.options(idOldHermes, nil)
	o.forget = func(string) (*pairedDevice, error) { return nil, errors.New("disk full") }
	run("a record that cannot be dropped", fx, "BBBBBBB", o, label(idOldHermes)+" is removed from the Hub's Syncthing")

	for _, text := range printed {
		for _, r := range text {
			if r != '\n' && unicode.In(r, unicode.Cc, unicode.Cf, unicode.Zl, unicode.Zp) {
				t.Errorf("device remove printed U+%04X:\n%s", r, text)
				break
			}
		}
		if strings.Contains(text, "\n✓ x") {
			t.Errorf("a name made a line of its own:\n%s", text)
		}
	}
}

// The argument is checked before the wait for the Hub's Syncthing: a name is
// refused at once, not after ten seconds of waiting for an engine that does
// not answer.
func TestIssue224_ANameIsRefusedBeforeTheWaitForSyncthing(t *testing.T) {
	fx := newRemoveFixture(t)
	fx.close()
	cfg := statusConfig(t, fx.url, fx.fake.apiKey, fx.store.path)
	start := time.Now()
	out, err := captureStdout(t, func() error { return cmdDevice(context.Background(), cfg, []string{"remove", "hermes"}) })
	if err == nil || !strings.Contains(err.Error(), `"hermes" is not a device ID`) {
		t.Fatalf("a name: %v\n%s", err, out)
	}
	if took := time.Since(start); took > 3*time.Second || strings.Contains(out, "waiting") {
		t.Fatalf("the name was refused only after %v of waiting for Syncthing:\n%s", took, out)
	}
}
