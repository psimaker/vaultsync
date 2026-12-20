package main

import (
	"bytes"
	"context"
	"errors"
	"io"
	"strings"
	"sync"
	"testing"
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
