package bridge

import (
	"os"
	"path/filepath"
	"testing"

	"golang.org/x/text/unicode/norm"
)

// A consent to combine a share with a folder that holds files holds for the
// literal path it was given for, compared byte for byte, and for no other
// (#552). Syncthing runs as in TestAcceptPendingFolderNonEmptyTarget.

const (
	// One name in two Unicode normalizations: NFC and NFD of "Café".
	issue552Composed   = "Caf\xc3\xa9"
	issue552Decomposed = "Cafe\xcc\x81"
)

func issue552Root(t *testing.T) string {
	t.Helper()
	configDir := testConfigDir(t)
	if errMsg := StartSyncthing(configDir); errMsg != "" {
		t.Fatalf("StartSyncthing() failed: %s", errMsg)
	}
	return filepath.Join(configDir, "selected")
}

func issue552FolderWithANote(t *testing.T, dir string) {
	t.Helper()
	if err := os.MkdirAll(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "mine.md"), []byte("# Mine\n"), 0o600); err != nil {
		t.Fatal(err)
	}
}

func issue552Exists(path string) bool {
	_, err := os.Lstat(path)
	return err == nil
}

func TestIssue552_AConfirmationAcceptsTheFolderItNamed(t *testing.T) {
	root := issue552Root(t)
	named := filepath.Join(root, issue552Composed)
	issue552FolderWithANote(t, named)

	if got := AcceptPendingFolder("issue552-named", "Notes", named, root, named); got != "" {
		t.Fatalf("AcceptPendingFolder() with consent for its own path = %q, want success", got)
	}
	if !issue441Configured("issue552-named") {
		t.Fatal("the share accepted with consent for its own path is not configured")
	}
}

func TestIssue552_AConfirmationForAnotherFolderAcceptsNothing(t *testing.T) {
	root := issue552Root(t)
	named := filepath.Join(root, issue552Composed)
	issue552FolderWithANote(t, named)
	if issue552Decomposed == issue552Composed || norm.NFC.String(issue552Decomposed) != issue552Composed {
		t.Fatal("the two spellings must be one name in two normalizations")
	}
	withFiles := filepath.Join(root, issue552Composed+" (2)")
	issue552FolderWithANote(t, withFiles)
	link := filepath.Join(root, "Link")
	if err := os.Symlink(named, link); err != nil {
		t.Fatal(err)
	}

	// The named folder stays unconfigured and unqueued, so no row is
	// refused as an overlap with it before the consent is read.
	rows := []struct {
		name string
		path string
	}{
		{"another folder that holds files", withFiles},
		{"another folder that does not exist", filepath.Join(root, issue552Composed+" (3)")},
		{"the name in lower case", filepath.Join(root, "caf\xc3\xa9")},
		{"the name in NFD", filepath.Join(root, issue552Decomposed)},
		{"a link to the folder", link},
		{"the path with a trailing slash", named + "/"},
		{"the path through a parent reference", root + "/x/../" + issue552Composed},
	}
	for i, row := range rows {
		t.Run(row.name, func(t *testing.T) {
			id := "issue552-row-" + string(rune('a'+i))
			existed := issue552Exists(row.path)
			got := AcceptPendingFolder(id, "Notes", row.path, root, named)
			t.Logf("%s: %q", row.name, got)
			if got != mergeConsentForAnotherPath {
				t.Errorf("AcceptPendingFolder(%q) with consent for %q = %q, want %q", row.path, named, got, mergeConsentForAnotherPath)
			}
			if issue441Configured(id) || AcceptInFlight(id) {
				t.Errorf("the share refused for %s is configured or queued", row.name)
			}
			if !existed && issue552Exists(row.path) {
				t.Errorf("the refused accept made %q", row.path)
			}
		})
	}
}

func TestIssue552_ARefusedConfirmationLeavesTheOfferPending(t *testing.T) {
	r := newIssue341RigOffered(t, "Notes")
	own := r.bridgeDir("Notes")
	issue552FolderWithANote(t, own)

	if got := AcceptPendingFolder(issue341ID("Notes"), "Notes", own, r.selected, r.bridgeDir("Notes (2)")); got != mergeConsentForAnotherPath {
		t.Fatalf("AcceptPendingFolder() with consent for another folder = %q, want %q", got, mergeConsentForAnotherPath)
	}
	if r.configured(t, "Notes") {
		t.Fatal("the refused share is configured")
	}
	if !r.offeredNow(t, "Notes") {
		t.Fatal("the share is no longer offered after the refusal")
	}

	// A consent for its own folder then accepts it, and it syncs there.
	if got := AcceptPendingFolder(issue341ID("Notes"), "Notes", own, r.selected, own); got != "" {
		t.Fatalf("AcceptPendingFolder() with consent for its own folder = %q, want success", got)
	}
	r.waitBridgeHolds(t, "Notes", own, "note.md", issue341Note)
}
