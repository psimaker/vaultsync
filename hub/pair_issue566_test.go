package main

import (
	"bytes"
	"context"
	"errors"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"testing/iotest"
	"time"
)

// #566: Ctrl-C or a termination signal at a `vaultsync-hub pair` question
// ends it at once, before anything changes, as device remove and the desktop
// agent's ask do (#380).

// blockingReader returns data, then waits in Read until unblock is closed.
// started is closed once Read has to wait for input.
type blockingReader struct {
	mu      sync.Mutex
	data    string
	started chan struct{}
	unblock chan struct{}
	once    sync.Once
}

func newBlockingReader(data string) *blockingReader {
	return &blockingReader{data: data, started: make(chan struct{}), unblock: make(chan struct{})}
}

func (r *blockingReader) Read(p []byte) (int, error) {
	r.mu.Lock()
	if r.data != "" {
		n := copy(p, r.data)
		r.data = r.data[n:]
		r.mu.Unlock()
		return n, nil
	}
	r.mu.Unlock()
	r.once.Do(func() { close(r.started) })
	<-r.unblock
	return 0, io.EOF
}

func TestIssue566_AnInterruptAtTheHubQuestionEndsItAtOnce(t *testing.T) {
	hubs := []discoveredHub{
		{Address: "192.168.1.20:8390"},
		{Address: "192.168.1.30:8390"},
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	reader := newBlockingReader("")
	defer close(reader.unblock)
	var out bytes.Buffer
	ended := make(chan error, 1)
	go func() {
		_, err := chooseHubOn(ctx, reader, &out, hubs)
		ended <- err
	}()
	select {
	case <-reader.started:
	case <-time.After(5 * time.Second):
		t.Fatalf("the Hub question did not wait for an answer:\n%s", out.String())
	}
	cancel()
	select {
	case err := <-ended:
		if !errors.Is(err, errPairInterrupted) || !strings.HasSuffix(err.Error(), "Nothing was changed") {
			t.Fatalf("an interrupt at the Hub question: %v", err)
		}
	case <-time.After(5 * time.Second):
		t.Fatalf("the Hub question still waits for Return after the interrupt:\n%s", out.String())
	}
	if !strings.HasSuffix(out.String(), "Which Hub printed your code? \n") {
		t.Fatalf("output after the interrupt:\n%q", out.String())
	}
}

func TestIssue566_AnInterruptAtTheVaultQuestionEndsItAtOnce(t *testing.T) {
	vaults := []vaultInfo{{Label: "Notes"}}
	for _, tc := range []struct {
		name  string
		input string
		tail  string
	}{
		{"at the vault choice", "", "Choice: \n"},
		{"at the new vault name", "2\n", "Name of the new vault: \n"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			ctx, cancel := context.WithCancel(context.Background())
			defer cancel()
			reader := newBlockingReader(tc.input)
			defer close(reader.unblock)
			var out bytes.Buffer
			type choice struct {
				name   string
				create bool
				err    error
			}
			ended := make(chan choice, 1)
			go func() {
				name, create, err := chooseVaultOn(ctx, reader, &out, vaults)
				ended <- choice{name, create, err}
			}()
			select {
			case <-reader.started:
			case <-time.After(5 * time.Second):
				t.Fatalf("the vault question did not wait for an answer:\n%s", out.String())
			}
			cancel()
			select {
			case got := <-ended:
				if !errors.Is(got.err, errPairInterrupted) || !strings.HasSuffix(got.err.Error(), "Nothing was changed") {
					t.Fatalf("an interrupt at the vault question: %q, %v, %v", got.name, got.create, got.err)
				}
			case <-time.After(5 * time.Second):
				t.Fatalf("the vault question still waits for Return after the interrupt:\n%s", out.String())
			}
			if !strings.HasSuffix(out.String(), tc.tail) {
				t.Fatalf("output after the interrupt:\n%q\nwant suffix:\n%q", out.String(), tc.tail)
			}
		})
	}
}

// cancelLineReader answers a line as soon as the context ends, like Return
// arriving with Ctrl-C. The end of the context still wins.
type cancelLineReader struct {
	ctx     context.Context
	started chan struct{}
	once    sync.Once
}

func (r *cancelLineReader) Read(p []byte) (int, error) {
	r.once.Do(func() { close(r.started) })
	<-r.ctx.Done()
	return copy(p, "1\n"), nil
}

func TestIssue566_ALineThatArrivesWithTheInterruptIsNotAnAnswer(t *testing.T) {
	hubs := []discoveredHub{
		{Address: "192.168.1.20:8390"},
		{Address: "192.168.1.30:8390"},
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	reader := &cancelLineReader{ctx: ctx, started: make(chan struct{})}
	var out bytes.Buffer
	ended := make(chan error, 1)
	go func() {
		_, err := chooseHubOn(ctx, reader, &out, hubs)
		ended <- err
	}()
	select {
	case <-reader.started:
	case <-time.After(5 * time.Second):
		t.Fatal("the Hub question did not wait for an answer")
	}
	cancel()
	select {
	case err := <-ended:
		if !errors.Is(err, errPairInterrupted) {
			t.Fatalf("a line arriving with the interrupt: %v", err)
		}
	case <-time.After(5 * time.Second):
		t.Fatalf("the Hub question still waits for Return after the interrupt:\n%s", out.String())
	}
}

func TestIssue566_AnAlreadyEndedContextAsksNothing(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	var hubOut, vaultOut bytes.Buffer
	if _, err := chooseHubOn(ctx, strings.NewReader("1\n"), &hubOut, []discoveredHub{{Address: "192.168.1.20:8390"}}); !errors.Is(err, errPairInterrupted) {
		t.Fatalf("the Hub question: %v", err)
	}
	if hubOut.Len() != 0 {
		t.Fatalf("the Hub question printed %q", hubOut.String())
	}
	if _, _, err := chooseVaultOn(ctx, strings.NewReader("1\n"), &vaultOut, []vaultInfo{{Label: "Notes"}}); !errors.Is(err, errPairInterrupted) {
		t.Fatalf("the vault question: %v", err)
	}
	if vaultOut.Len() != 0 {
		t.Fatalf("the vault question printed %q", vaultOut.String())
	}
}

func TestIssue566_TheVaultQuestionsStillTakeTheirAnswers(t *testing.T) {
	vaults := []vaultInfo{{Label: "Notes"}}
	ctx := context.Background()
	var out bytes.Buffer
	name, create, err := chooseVaultOn(ctx, strings.NewReader("1\n"), &out, vaults)
	if err != nil || name != "Notes" || create {
		t.Fatalf("an existing vault: %q, %v, %v", name, create, err)
	}
	out.Reset()
	name, create, err = chooseVaultOn(ctx, strings.NewReader("2\nWork\n"), &out, vaults)
	if err != nil || name != "Work" || !create {
		t.Fatalf("a new vault: %q, %v, %v", name, create, err)
	}
}

// A line without its Return is no answer either.
func TestIssue566_TheEndOfInputIsNotAnAnswer(t *testing.T) {
	ctx := context.Background()
	hubs := []discoveredHub{{Address: "192.168.1.20:8390"}, {Address: "192.168.1.30:8390"}}
	for _, input := range []string{"", "1"} {
		if i, err := chooseHubOn(ctx, strings.NewReader(input), io.Discard, hubs); !errors.Is(err, errPairInputEnded) {
			t.Errorf("the Hub question after %q: %d, %v", input, i, err)
		}
	}
	for _, input := range []string{"", "1", "2\n", "2\nWork"} {
		if name, create, err := chooseVaultOn(ctx, strings.NewReader(input), io.Discard, []vaultInfo{{Label: "Notes"}}); !errors.Is(err, errPairInputEnded) {
			t.Errorf("the vault question after %q: %q, %v, %v", input, name, create, err)
		}
	}
	broken := errors.New("input/output error")
	if _, err := chooseHubOn(ctx, iotest.ErrReader(broken), io.Discard, hubs); !errors.Is(err, broken) || !strings.HasSuffix(err.Error(), "Nothing was changed") {
		t.Errorf("the Hub question after a failed read: %v", err)
	}
}

// The whole command: only an answer to the last question adds the Hub to the
// local Syncthing, and this device to the Hub.
func TestIssue566_PairChangesNothingBeforeTheLastAnswer(t *testing.T) {
	for _, tc := range []struct {
		name string
		ask  func(answer *os.File, interrupt func())
		want error
	}{
		{"an interrupt", func(_ *os.File, interrupt func()) { time.AfterFunc(50*time.Millisecond, interrupt) }, errPairInterrupted},
		{"the end of the input", func(answer *os.File, _ func()) { answer.Close() }, errPairInputEnded},
		{"an answer", func(answer *os.File, _ func()) { _, _ = answer.WriteString("1\n") }, nil},
	} {
		t.Run(tc.name, func(t *testing.T) {
			fx := newPairingFixture(t)
			if _, err := fx.server.prov.createVault(context.Background(), "Notes", false); err != nil {
				t.Fatal(err)
			}
			local, api := newFakeSyncthing(t, fakeDeviceID)
			file := filepath.Join(t.TempDir(), "config.xml")
			if err := writeFile(file, "<configuration><gui><address>"+strings.TrimPrefix(api.URL, "http://")+"</address><apikey>"+local.apiKey+"</apikey></gui></configuration>"); err != nil {
				t.Fatal(err)
			}
			t.Setenv("SYNCTHING_CONFIG", file)

			ctx, interrupt := context.WithTimeout(context.Background(), 15*time.Second)
			defer interrupt()
			terminal, answer, err := os.Pipe()
			if err != nil {
				t.Fatal(err)
			}
			defer answer.Close()
			open := openTTY
			t.Cleanup(func() { openTTY = open })
			openTTY = func() (*os.File, error) {
				tc.ask(answer, interrupt)
				return terminal, nil
			}

			err = cmdPair(ctx, config{}, []string{"--code", fx.code, "--hub", strings.TrimPrefix(fx.http.URL, "http://"), "--name", "Laptop"})
			if !errors.Is(err, tc.want) {
				t.Fatalf("pair ended with %v, want %v", err, tc.want)
			}
			knows := func(f *fakeSyncthing, id string) bool {
				f.mu.Lock()
				defer f.mu.Unlock()
				return slices.ContainsFunc(f.devices, func(d deviceConfig) bool { return d.DeviceID == id })
			}
			paired := tc.want == nil
			if got := knows(local, fakeHubID); got != paired {
				t.Errorf("the local Syncthing has the Hub: %v, want %v", got, paired)
			}
			if got := knows(fx.fake, fakeDeviceID); got != paired {
				t.Errorf("the Hub has this device: %v, want %v", got, paired)
			}
		})
	}
}
