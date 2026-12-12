//go:build !windows

package main

import (
	"context"
	"strings"
	"testing"
	"time"
)

// The removal's write of the state file holds the lock every writer shares
// (decision 097): while another holds it, the record stays and the command
// says so, after the engine's change, as decision 094 (2) says.
func TestIssue224_TheRecordIsDroppedUnderTheSharedLock(t *testing.T) {
	saved := stateLockWait
	stateLockWait = 200 * time.Millisecond
	t.Cleanup(func() { stateLockWait = saved })
	fx := newRemoveFixture(t)
	held, err := lockStateFile(fx.store.path)
	if err != nil {
		t.Fatal(err)
	}
	err = removeDevice(context.Background(), fx.client, "BBBBBBB", fx.options(idOldHermes, nil))
	held()
	if err == nil || !strings.Contains(err.Error(), "is removed from the Hub's Syncthing") || !strings.Contains(err.Error(), "is busy") {
		t.Fatalf("a removal while another holds the state lock: %v", err)
	}
	if got := fx.recordIDs(t); len(got) != 3 {
		t.Fatalf("the record went without the lock: %v", got)
	}
	if err := removeDevice(context.Background(), fx.client, idOldHermes, fx.options("", nil)); err != nil {
		t.Fatalf("the second run: %v", err)
	}
	if got := fx.recordIDs(t); len(got) != 2 {
		t.Fatalf("records after the second run: %v", got)
	}
}
