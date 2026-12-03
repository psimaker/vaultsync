package bridge

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// #481: tests set a folder's filters, or acted on it, right after AddFolder.
// The engine's model takes configuration changes only once it runs, a
// moment after StartSyncthing has returned; a folder added before that gets
// its marker only after AddFolder has returned. Since #371 the bridge writes
// a folder's filters only while the folder's directory holds its marker, so
// on a slow runner the write came first and was refused. Those tests now
// wait with waitForFolderMarker, which has to wait for exactly the check the
// bridge makes before it writes.
func TestIssue481_WaitForFolderMarkerWaitsForWhatTheFiltersNeed(t *testing.T) {
	configDir := testConfigDir(t)
	if errMsg := StartSyncthing(configDir); errMsg != "" {
		t.Fatalf("StartSyncthing() failed: %s", errMsg)
	}
	defer StopSyncthing()

	const folderID = "issue481"
	folderPath := filepath.Join(configDir, "issue481")
	if errMsg := AddFolder(folderID, "Issue 481", folderPath); errMsg != "" {
		t.Fatalf("AddFolder failed: %s", errMsg)
	}
	waitForFolderMarker(t, folderID)
	if errMsg := SetFolderIgnores(folderID, `["*.tmp"]`); errMsg != "" {
		t.Fatalf("SetFolderIgnores with the marker there = %q, want ''", errMsg)
	}

	// The folder's directory moved aside: the check fails, and the bridge
	// refuses the filters.
	aside := filepath.Join(configDir, "issue481-aside")
	if err := os.Rename(folderPath, aside); err != nil {
		t.Fatal(err)
	}
	if folderMarkerThere(folderID) {
		t.Fatal("folderMarkerThere with the folder's directory moved aside = true, want false")
	}
	if got := SetFolderIgnores(folderID, `["*.tmp"]`); !strings.HasPrefix(got, "folder directory or marker missing") {
		t.Fatalf("SetFolderIgnores with the folder's directory moved aside = %q, want the directory refusal", got)
	}

	// Moved back while the wait runs: the wait returns once the check passes
	// again, not before, and the filters are written then.
	const backAfter = 600 * time.Millisecond
	movedBack := make(chan error, 1)
	start := time.Now()
	go func() {
		time.Sleep(backAfter)
		movedBack <- os.Rename(aside, folderPath)
	}()
	waitForFolderMarker(t, folderID)
	waited := time.Since(start)
	if err := <-movedBack; err != nil {
		t.Fatal(err)
	}
	if waited < backAfter {
		t.Fatalf("waitForFolderMarker returned after %v, before the directory was back (%v)", waited, backAfter)
	}
	if errMsg := SetFolderIgnores(folderID, `["*.tmp"]`); errMsg != "" {
		t.Fatalf("SetFolderIgnores once the wait returned = %q, want ''", errMsg)
	}
}
