package bridge

import (
	"os"
	"path/filepath"
	"testing"
	"time"
)

// #526: tests noted a folder's record, or moved its directory, right after
// an add or an accept. The engine's model takes configuration changes only
// once it runs, a moment after StartSyncthing has returned; a folder added
// before that gets its marker from the model after the add has returned, and
// after the add has looked for the marker to record (#315). The record is
// then missing until the next note, and a directory moved before the model
// came leaves the folder at its old place with a new marker. Those tests now
// wait for the marker file and then note the record, as the app's path
// reconcile does.

// waitForFolderMarkerFile waits until the folder's directory holds its marker
// file: the file in `.stfolder` whose number the folder's record names. The
// engine makes `.stfolder` first and the file in it a moment later, and the
// bridge's check before a filters write, which waitForFolderMarker waits for,
// looks at `.stfolder` alone. A note in that moment records nothing, and a
// move takes the directory without its marker file.
func waitForFolderMarkerFile(t *testing.T, folderID string) {
	t.Helper()
	waitFor(t, "the marker file of folder "+folderID, 30*time.Second, func() bool {
		folder, running, exists := getFolderConfig(folderID)
		return running && exists && verifyFolderMarker(folder, folder.Path) == ""
	})
}

// The wait returns once the marker file is there, not while `.stfolder` alone
// is, and a note made then records the file.
func TestIssue526_WaitForFolderMarkerFileWaitsForTheFileInStfolder(t *testing.T) {
	configDir := testConfigDir(t)
	if errMsg := StartSyncthing(configDir); errMsg != "" {
		t.Fatalf("StartSyncthing() failed: %s", errMsg)
	}
	defer StopSyncthing()

	const folderID = "issue526"
	folderPath := filepath.Join(configDir, "issue526")
	if errMsg := AddFolder(folderID, "Issue 526", folderPath); errMsg != "" {
		t.Fatalf("AddFolder failed: %s", errMsg)
	}
	waitForFolderMarkerFile(t, folderID)
	NoteFolderStorage()

	// `.stfolder` without the marker file in it: the bridge's check before a
	// filters write passes, and the wait for the file goes on.
	folder, _, _ := getFolderConfig(folderID)
	marker := folderMarkerPath(folder, folderPath)
	content, err := os.ReadFile(marker)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(marker); err != nil {
		t.Fatal(err)
	}
	if !folderMarkerThere(folderID) {
		t.Fatal("folderMarkerThere with .stfolder there and its marker file gone = false, want true: the test no longer shows what the two waits tell apart")
	}

	const backAfter = 600 * time.Millisecond
	written := make(chan error, 1)
	start := time.Now()
	go func() {
		time.Sleep(backAfter)
		written <- os.WriteFile(marker, content, 0o644)
	}()
	waitForFolderMarkerFile(t, folderID)
	waited := time.Since(start)
	if err := <-written; err != nil {
		t.Fatal(err)
	}
	if waited < backAfter {
		t.Fatalf("waitForFolderMarkerFile returned after %v, before the marker file was there (%v)", waited, backAfter)
	}

	// A note made once the wait has returned reads the file.
	NoteFolderStorage()
	record, found := issue315Record(t, folderID)
	if want := issue315MarkerNumber(t, folderID, folderPath); !found || record.Marker != want {
		t.Fatalf("the record noted after the wait is %+v (found %v), want the marker file's number %d", record, found, want)
	}
}
