package bridge

import (
	"bytes"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// Two folders never overlap on disk — not one directory, not one inside the
// other (decision 001). The bridge's floor (folderPathOverlapError, asked by
// AddFolder, AcceptPendingFolder and SetFolderPath) compares the two paths as
// text: cleaned, lower case, equal or a prefix. A directory has more than one
// spelling: through a symbolic link, the system's own (`/var` and `/tmp` lead
// to `/private/…` on Apple's systems), and on a volume that does not tell
// them apart, a name in another Unicode normalization (#441).
//
// Each test below gives the floor one directory under two spellings and
// expects the refusal it gives for one spelling. Where a test needs a volume
// that treats two names as one directory, it asks the volume first and skips
// where the two are two directories: there is no overlap there to refuse.

const (
	issue441Same   = "another folder already syncs to this path"
	issue441Inside = "this path is inside a directory another folder already syncs"
	issue441Around = "another folder already syncs a directory inside this path"

	issue441NotDirect = "the folder must be a direct subfolder of the selected folder"
)

// issue441Link makes link a symbolic link to target.
func issue441Link(t *testing.T, target, link string) {
	t.Helper()
	if err := os.Symlink(target, link); err != nil {
		t.Fatalf("Symlink: %v", err)
	}
}

// issue441Mkdir makes a directory and its parents.
func issue441Mkdir(t *testing.T, path string) {
	t.Helper()
	if err := os.MkdirAll(path, 0o700); err != nil {
		t.Fatalf("MkdirAll: %v", err)
	}
}

// issue441SameDirectory says whether the two paths name one directory on
// disk now.
func issue441SameDirectory(a, b string) bool {
	ia, errA := os.Stat(a)
	ib, errB := os.Stat(b)
	return errA == nil && errB == nil && ia.IsDir() && ib.IsDir() && os.SameFile(ia, ib)
}

// issue441Configured says whether a folder of this ID is configured.
func issue441Configured(folderID string) bool {
	_, _, exists := getFolderConfig(folderID)
	return exists
}

// issue441WantAddRefused asserts that AddFolder refused the path with want
// and configured nothing.
func issue441WantAddRefused(t *testing.T, folderID, path, want string) {
	t.Helper()
	if errMsg := AddFolder(folderID, folderID, path); errMsg != want {
		t.Errorf("AddFolder(%q) = %q, want %q", folderID, errMsg, want)
	}
	if issue441Configured(folderID) {
		t.Errorf("the refused folder %q is configured", folderID)
	}
}

// issue441WantAcceptRefused asserts that AcceptPendingFolder refused the
// path with want and configured nothing.
func issue441WantAcceptRefused(t *testing.T, folderID, path, root string, allowNonEmpty bool, want string) {
	t.Helper()
	if errMsg := AcceptPendingFolder(folderID, folderID, path, root, allowNonEmpty); errMsg != want {
		t.Errorf("AcceptPendingFolder(%q, allowNonEmpty=%v) = %q, want %q", folderID, allowNonEmpty, errMsg, want)
	}
	if issue441Configured(folderID) {
		t.Errorf("the refused share %q is configured", folderID)
	}
}

// The other folder's directory, reached through a link: above it, or in its
// place. The two folders would sync one directory, each taking the other's
// notes for its own (#45).
func TestIssue441_AddFolderRefusesAnotherFoldersDirectoryThroughALink(t *testing.T) {
	t.Run("a link above it", func(t *testing.T) {
		root := issue330Start(t)
		realDir := filepath.Join(root, "Real")
		if errMsg := AddFolder("issue441-a", "Vault", filepath.Join(realDir, "Vault")); errMsg != "" {
			t.Fatalf("AddFolder a: %s", errMsg)
		}
		alias := filepath.Join(root, "Alias")
		issue441Link(t, realDir, alias)

		issue441WantAddRefused(t, "issue441-b", filepath.Join(alias, "Vault"), issue441Same)
	})
	t.Run("a link in its place", func(t *testing.T) {
		root := issue330Start(t)
		own := filepath.Join(root, "Vault")
		if errMsg := AddFolder("issue441-a", "Vault", own); errMsg != "" {
			t.Fatalf("AddFolder a: %s", errMsg)
		}
		alias := filepath.Join(root, "Alias")
		issue441Link(t, own, alias)

		issue441WantAddRefused(t, "issue441-b", alias, issue441Same)
	})
}

// A path inside the other folder's directory, through a link to it. The
// path itself does not exist yet: AddFolder makes it after the check.
func TestIssue441_AddFolderRefusesAPathInsideAnotherFolderThroughALink(t *testing.T) {
	root := issue330Start(t)
	own := filepath.Join(root, "Vault")
	if errMsg := AddFolder("issue441-a", "Vault", own); errMsg != "" {
		t.Fatalf("AddFolder a: %s", errMsg)
	}
	alias := filepath.Join(root, "Alias")
	issue441Link(t, own, alias)

	issue441WantAddRefused(t, "issue441-b", filepath.Join(alias, "Inner"), issue441Inside)
}

// A path around the other folder's directory, which that folder was
// configured with through a link.
func TestIssue441_AddFolderRefusesAPathAroundAnotherFolderThroughALink(t *testing.T) {
	root := issue330Start(t)
	realDir := filepath.Join(root, "Real")
	issue441Mkdir(t, realDir)
	alias := filepath.Join(root, "Alias")
	issue441Link(t, realDir, alias)
	if errMsg := AddFolder("issue441-a", "Vault", filepath.Join(alias, "Vault")); errMsg != "" {
		t.Fatalf("AddFolder a: %s", errMsg)
	}

	issue441WantAddRefused(t, "issue441-b", realDir, issue441Around)
}

// The other folder's directory is gone, and its configured path runs through
// a link that is still there. Its path counts, as a missing directory's path
// counts for the text (decision 082): should the directory come back, the two
// folders would sync it together.
func TestIssue441_AnotherFoldersMissingDirectoryCountsThroughALink(t *testing.T) {
	root := issue330Start(t)
	alias := filepath.Join(filepath.Dir(root), "Alias")
	issue441Link(t, root, alias)
	configured := filepath.Join(alias, "Vault")
	if errMsg := AddFolder("issue441-a", "Vault", configured); errMsg != "" {
		t.Fatalf("AddFolder a: %s", errMsg)
	}
	waitForFolderMarker(t, "issue441-a")
	issue330Rename(t, filepath.Join(root, "Vault"), filepath.Join(root, "Elsewhere"))
	if _, err := os.Stat(configured); !os.IsNotExist(err) {
		t.Fatalf("the first folder's directory is still at its path (stat err = %v)", err)
	}

	issue441WantAddRefused(t, "issue441-b", filepath.Join(root, "Vault"), issue441Same)
}

// A share accepted into the other folder's directory through a link in the
// selected folder is refused as the same directory, whether or not the
// accept may sync into a directory that holds files.
func TestIssue441_AcceptRefusesAnotherFoldersDirectoryThroughALink(t *testing.T) {
	root := issue330Start(t)
	own := filepath.Join(root, "Vault")
	if errMsg := AddFolder("issue441-a", "Vault", own); errMsg != "" {
		t.Fatalf("AddFolder a: %s", errMsg)
	}
	waitForFolderMarker(t, "issue441-a")
	alias := filepath.Join(root, "Alias")
	issue441Link(t, own, alias)

	t.Run("allowNonEmpty false", func(t *testing.T) {
		issue441WantAcceptRefused(t, "issue441-b", alias, root, false, issue441Same)
	})
	t.Run("allowNonEmpty true", func(t *testing.T) {
		issue441WantAcceptRefused(t, "issue441-c", alias, root, true, issue441Same)
	})
}

// A share accepted through a link to an empty folder inside another vault is
// refused. A direct subfolder of the selected folder is judged by where it
// leads (decision 102).
func TestIssue441_AcceptRefusesAPathInsideAnotherFolderThroughALink(t *testing.T) {
	root := issue330Start(t)
	own := filepath.Join(root, "Vault")
	if errMsg := AddFolder("issue441-a", "Vault", own); errMsg != "" {
		t.Fatalf("AddFolder a: %s", errMsg)
	}
	empty := filepath.Join(own, "Empty")
	issue441Mkdir(t, empty)
	alias := filepath.Join(root, "Alias")
	issue441Link(t, empty, alias)

	issue441WantAcceptRefused(t, "issue441-b", alias, root, false, issue441NotDirect)
}

// A share accepted into a folder that holds another vault's directory, which
// that vault was configured with through a link.
func TestIssue441_AcceptRefusesAPathAroundAnotherFolderThroughALink(t *testing.T) {
	root := issue330Start(t)
	realDir := filepath.Join(root, "Real")
	issue441Mkdir(t, realDir)
	alias := filepath.Join(filepath.Dir(root), "Alias")
	issue441Link(t, realDir, alias)
	if errMsg := AddFolder("issue441-a", "Vault", filepath.Join(alias, "Vault")); errMsg != "" {
		t.Fatalf("AddFolder a: %s", errMsg)
	}

	issue441WantAcceptRefused(t, "issue441-b", realDir, root, true, issue441Around)
}

// The path repair onto a folder's own directory that another folder syncs
// under another spelling (decision 082). The move is a rename on one volume,
// so the marker and the record of the folder's directory (decision 063) say
// the directory is this folder's; the overlap is the only thing left that
// could refuse the repair.
func TestIssue441_TheRepairRefusesAnotherFoldersDirectoryThroughALink(t *testing.T) {
	type variant struct {
		name                 string
		otherViaLink, target func(root, alias string) string
	}
	variants := []variant{
		{
			name:         "the other folder configured through the link",
			otherViaLink: func(root, alias string) string { return filepath.Join(alias, "Notes") },
			target:       func(root, alias string) string { return filepath.Join(root, "Notes") },
		},
		{
			name:         "the repair's path through the link",
			otherViaLink: func(root, alias string) string { return filepath.Join(root, "Notes") },
			target:       func(root, alias string) string { return filepath.Join(alias, "Notes") },
		},
	}
	for _, v := range variants {
		t.Run(v.name, func(t *testing.T) {
			root := issue330Start(t)
			alias := filepath.Join(filepath.Dir(root), "Alias")
			issue441Link(t, root, alias)
			own := filepath.Join(root, "Vault")
			if errMsg := AddFolder("issue441-a", "Vault", own); errMsg != "" {
				t.Fatalf("AddFolder a: %s", errMsg)
			}
			waitForFolderMarker(t, "issue441-a")
			NoteFolderStorage()
			issue330Rename(t, own, filepath.Join(root, "Notes"))

			if errMsg := AddFolder("issue441-b", "Notes", v.otherViaLink(root, alias)); errMsg != "" {
				t.Fatalf("AddFolder b: %s", errMsg)
			}

			issue330WantRefused(t, "issue441-a", v.target(root, alias), own)
		})
	}
}

// The system's own link: on Apple's systems `/var` and `/tmp` lead to
// `/private/var` and `/private/tmp`, so on an iPhone `/var/mobile/…` and
// `/private/var/mobile/…` name one place. No link of the test's making is
// involved.
func TestIssue441_TheSystemsOwnLinkIsOneDirectory(t *testing.T) {
	root := issue330Start(t)
	other := ""
	for _, candidate := range []string{"/private" + root, strings.TrimPrefix(root, "/private")} {
		if candidate != root && issue441SameDirectory(candidate, root) {
			other = candidate
			break
		}
	}
	if other == "" {
		t.Skipf("the test directory %q has no second spelling through /private on this system", root)
	}
	if errMsg := AddFolder("issue441-a", "Vault", filepath.Join(root, "Vault")); errMsg != "" {
		t.Fatalf("AddFolder a: %s", errMsg)
	}

	// The path inside first: once a folder at the second spelling of the
	// directory itself went through, the text alone would refuse it.
	issue441WantAddRefused(t, "issue441-b", filepath.Join(other, "Vault", "Inner"), issue441Inside)
	issue441WantAddRefused(t, "issue441-c", filepath.Join(other, "Vault"), issue441Same)
}

// One name in two Unicode normalizations: the composed é (U+00E9) and an e
// followed by the combining acute accent (U+0301). A volume that does not
// tell them apart — APFS on the Mac, and on the iPhone since iOS 11 — has
// one directory for both.
func TestIssue441_TwoNormalizationsOfOneNameAreOneDirectory(t *testing.T) {
	composed := "Caf\xc3\xa9"
	decomposed := "Cafe\xcc\x81"
	if bytes.Equal([]byte(composed), []byte(decomposed)) {
		t.Fatalf("the two spellings are the same bytes")
	}
	root := issue330Start(t)
	if errMsg := AddFolder("issue441-a", "Cafe", filepath.Join(root, composed)); errMsg != "" {
		t.Fatalf("AddFolder a: %s", errMsg)
	}
	if !issue441SameDirectory(filepath.Join(root, composed), filepath.Join(root, decomposed)) {
		t.Skip("this volume keeps the two normalizations apart: they are two directories")
	}

	issue441WantAddRefused(t, "issue441-b", filepath.Join(root, decomposed), issue441Same)
}

// One name in two cases. The floor compares without regard to case, which is
// right on a volume that does not tell case apart and refuses more than it
// has to on one that does. Green before #441; it stays so.
func TestIssue441_TwoCasesOfOneNameStayRefused(t *testing.T) {
	root := issue330Start(t)
	if errMsg := AddFolder("issue441-a", "Notes", filepath.Join(root, "Notes")); errMsg != "" {
		t.Fatalf("AddFolder a: %s", errMsg)
	}
	t.Logf("on this volume Notes and notes are one directory: %v", issue441SameDirectory(filepath.Join(root, "Notes"), filepath.Join(root, "notes")))

	issue441WantAddRefused(t, "issue441-b", filepath.Join(root, "notes"), issue441Same)
	issue441WantAcceptRefused(t, "issue441-c", filepath.Join(root, "NOTES"), root, true, issue441Same)
}

// A link that leads beside another folder is no overlap: the floor refuses
// what overlaps, not what is a link. Green before #441; it stays so.
func TestIssue441_ALinkBesideAnotherFolderGoesThrough(t *testing.T) {
	root := issue330Start(t)
	if errMsg := AddFolder("issue441-a", "Vault", filepath.Join(root, "Vault")); errMsg != "" {
		t.Fatalf("AddFolder a: %s", errMsg)
	}
	beside := filepath.Join(root, "VaultOther")
	issue441Mkdir(t, beside)
	alias := filepath.Join(root, "Alias")
	issue441Link(t, beside, alias)

	if errMsg := AddFolder("issue441-b", "Beside", alias); errMsg != "" {
		t.Errorf("AddFolder through a link beside another folder = %q, want \"\"", errMsg)
	}
	aliasTwo := filepath.Join(root, "AliasTwo")
	besideTwo := filepath.Join(root, "Vault2")
	issue441Mkdir(t, besideTwo)
	issue441Link(t, besideTwo, aliasTwo)
	if errMsg := AcceptPendingFolder("issue441-c", "AliasTwo", aliasTwo, root, false); errMsg != "" {
		t.Errorf("AcceptPendingFolder through a link beside another folder = %q, want \"\"", errMsg)
	}
}

// issue441DirectSubfolders are the cases of
// TestIssue441_ADirectSubfolderIsJudgedByWhereItLeads. Each makes what it
// needs in or beside the selected folder, root, and returns the path to
// accept.
var issue441DirectSubfolders = []struct {
	name string
	path func(t *testing.T, root string) string
}{
	{"a", func(t *testing.T, root string) string {
		alias := filepath.Join(root, "Alias")
		issue441Link(t, root, alias)
		return alias
	}},
	{"b", func(t *testing.T, root string) string {
		target := filepath.Join(root, "Notes", "Inner")
		issue441Mkdir(t, target)
		alias := filepath.Join(root, "Alias")
		issue441Link(t, target, alias)
		return alias
	}},
	{"c", func(t *testing.T, root string) string {
		target := filepath.Join(filepath.Dir(root), "Elsewhere")
		issue441Mkdir(t, target)
		alias := filepath.Join(root, "Alias")
		issue441Link(t, target, alias)
		return alias
	}},
	{"d", func(t *testing.T, root string) string {
		other := issue441OtherSpelling(t, root)
		target := filepath.Join(filepath.Dir(root), "Elsewhere")
		issue441Mkdir(t, target)
		issue441Link(t, target, other)
		return filepath.Join(other, "New")
	}},
	{"e", func(t *testing.T, root string) string {
		return filepath.Join(issue441OtherSpelling(t, root), "New")
	}},
}

// issue441OtherSpelling returns the path beside root that cases d and e
// use, and skips where the volume has none to give.
func issue441OtherSpelling(t *testing.T, root string) string {
	t.Helper()
	other := filepath.Join(filepath.Dir(root), strings.ToUpper(filepath.Base(root)))
	if _, err := os.Lstat(other); !os.IsNotExist(err) {
		t.Skip("not on this volume")
	}
	return other
}

// issue441Exists says whether anything is at path, a link included.
func issue441Exists(path string) bool {
	_, err := os.Lstat(path)
	return err == nil
}

// A direct subfolder of the selected folder is judged by where it leads
// (decision 102). Nothing is configured or made for a refused share.
func TestIssue441_ADirectSubfolderIsJudgedByWhereItLeads(t *testing.T) {
	for _, tc := range issue441DirectSubfolders {
		t.Run(tc.name, func(t *testing.T) {
			root := issue330Start(t)
			path := tc.path(t, root)
			pathBefore, parentBefore := issue441Exists(path), issue441Exists(filepath.Dir(path))

			for i, allowNonEmpty := range []bool{false, true} {
				issue441WantAcceptRefused(t, fmt.Sprintf("issue441-%d", i), path, root, allowNonEmpty, issue441NotDirect)
			}
			if issue441Exists(path) != pathBefore || issue441Exists(filepath.Dir(path)) != parentBefore {
				t.Errorf("a refused share made a directory")
			}
		})
	}
}

// A path that is itself a link that leads nowhere has no resolved form and
// no file number, so the floor gives no answer for it. What refuses it is
// the making of its directory: a directory is never made in a link's place,
// nor where the link leads, and nothing is configured.
func TestIssue441_APathThatIsALinkToNothingIsRefused(t *testing.T) {
	root := issue330Start(t)
	nowhere := filepath.Join(root, "Nowhere")
	link := filepath.Join(root, "Link")
	issue441Link(t, nowhere, link)

	calls := []struct {
		id   string
		call func(id string) string
	}{
		{"issue441-b", func(id string) string { return AddFolder(id, "Link", link) }},
		{"issue441-c", func(id string) string { return AcceptPendingFolder(id, "Link", link, root, false) }},
		{"issue441-d", func(id string) string { return AcceptPendingFolder(id, "Link", link, root, true) }},
	}
	for _, c := range calls {
		if errMsg := c.call(c.id); !strings.HasPrefix(errMsg, "create folder path:") {
			t.Errorf("%s into a link that leads nowhere = %q, want the refusal to create the folder path", c.id, errMsg)
		}
		if issue441Configured(c.id) {
			t.Errorf("the refused folder %q is configured", c.id)
		}
	}
	if issue441Exists(nowhere) {
		t.Errorf("a refused folder made the directory its link leads to")
	}
	if info, err := os.Lstat(link); err != nil || info.Mode()&os.ModeSymlink == 0 {
		t.Errorf("the link is no longer a link (err = %v)", err)
	}
}

// The new path of an add, an accept or a repair is resolved once for the
// whole call, not once for each configured folder it is compared with
// (decision 102). Every comparison then sees it the same way.
func TestIssue441_ANewPathIsResolvedOncePerCall(t *testing.T) {
	start := func(t *testing.T) (string, map[string]int) {
		root := issue330Start(t)
		for _, name := range []string{"One", "Two", "Three"} {
			if errMsg := AddFolder("issue441-"+name, name, filepath.Join(root, "Vaults", name)); errMsg != "" {
				t.Fatalf("AddFolder %s: %s", name, errMsg)
			}
		}
		return root, issue441CountResolutions(t)
	}
	wantOnce := func(t *testing.T, counts map[string]int, dir string) {
		t.Helper()
		handle, walk := counts["handle "+dir], counts["walk "+dir]
		if handle > 1 || walk > 1 || handle+walk == 0 {
			t.Errorf("the new path's directory was resolved %d times by the handle and %d times by the walk, want at most once each and at least once", handle, walk)
		}
	}
	t.Run("an add", func(t *testing.T) {
		root, counts := start(t)
		dir := filepath.Join(root, "Elsewhere")
		issue441Mkdir(t, dir)
		if errMsg := AddFolder("issue441-new", "New", filepath.Join(dir, "New")); errMsg != "" {
			t.Fatalf("AddFolder: %s", errMsg)
		}
		wantOnce(t, counts, dir)
	})
	t.Run("an accept", func(t *testing.T) {
		root, counts := start(t)
		dir := filepath.Join(root, "Accepted")
		issue441Mkdir(t, dir)
		if errMsg := AcceptPendingFolder("issue441-new", "Accepted", dir, root, false); errMsg != "" {
			t.Fatalf("AcceptPendingFolder: %s", errMsg)
		}
		wantOnce(t, counts, dir)
	})
	t.Run("a repair", func(t *testing.T) {
		root, counts := start(t)
		own := filepath.Join(root, "Vault")
		if errMsg := AddFolder("issue441-a", "Vault", own); errMsg != "" {
			t.Fatalf("AddFolder a: %s", errMsg)
		}
		waitForFolderMarker(t, "issue441-a")
		NoteFolderStorage()
		moved := filepath.Join(root, "Moved")
		issue330Rename(t, own, moved)
		issue330WantRepaired(t, "issue441-a", moved)
		wantOnce(t, counts, moved)
	})
}

// issue441CountResolutions counts, for the rest of the test, how often each
// way of resolving is asked for each directory.
func issue441CountResolutions(t *testing.T) map[string]int {
	t.Helper()
	counts := map[string]int{}
	resolvers := map[string]*func(string) (string, error){"handle": &resolveByHandle, "walk": &resolveByWalk}
	for kind, resolver := range resolvers {
		saved := *resolver
		t.Cleanup(func() { *resolver = saved })
		*resolver = func(dir string) (string, error) {
			counts[kind+" "+filepath.Clean(dir)]++
			return saved(dir)
		}
	}
	return counts
}

// A path that cannot be read gives no resolved form and no file number: the
// text decides for it, as it did before #441. It still refuses the other
// folder's path as spelled, and it refuses nothing for being unreadable.
func TestIssue441_APathThatCannotBeReadIsComparedAsText(t *testing.T) {
	t.Run("a loop of links", func(t *testing.T) {
		root := issue330Start(t)
		above := filepath.Join(root, "Loop")
		configured := filepath.Join(above, "Vault")
		if errMsg := AddFolder("issue441-a", "Vault", configured); errMsg != "" {
			t.Fatalf("AddFolder a: %s", errMsg)
		}
		waitForFolderMarker(t, "issue441-a")
		if err := os.RemoveAll(above); err != nil {
			t.Fatalf("RemoveAll: %v", err)
		}
		issue441Link(t, above, above)

		issue441WantAddRefused(t, "issue441-b", configured, issue441Same)
		if errMsg := AddFolder("issue441-c", "Beside", filepath.Join(root, "Beside")); errMsg != "" {
			t.Errorf("AddFolder beside a folder whose path is a loop = %q, want \"\"", errMsg)
		}
	})
	t.Run("a link that leads nowhere", func(t *testing.T) {
		root := issue330Start(t)
		above := filepath.Join(root, "Gone")
		configured := filepath.Join(above, "Vault")
		if errMsg := AddFolder("issue441-a", "Vault", configured); errMsg != "" {
			t.Fatalf("AddFolder a: %s", errMsg)
		}
		waitForFolderMarker(t, "issue441-a")
		if err := os.RemoveAll(above); err != nil {
			t.Fatalf("RemoveAll: %v", err)
		}
		issue441Link(t, filepath.Join(root, "Nowhere"), above)

		issue441WantAddRefused(t, "issue441-b", configured, issue441Same)
		if errMsg := AddFolder("issue441-c", "Beside", filepath.Join(root, "Beside")); errMsg != "" {
			t.Errorf("AddFolder beside a folder whose path leads nowhere = %q, want \"\"", errMsg)
		}
	})
	t.Run("permission refused", issue441PermissionRefused)
}

func issue441PermissionRefused(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("permissions do not stop the superuser")
	}
	root := issue330Start(t)
	locked := filepath.Join(root, "Locked")
	configured := filepath.Join(locked, "Vault")
	if errMsg := AddFolder("issue441-a", "Vault", configured); errMsg != "" {
		t.Fatalf("AddFolder a: %s", errMsg)
	}
	waitForFolderMarker(t, "issue441-a")
	if err := os.Chmod(locked, 0o000); err != nil {
		t.Fatalf("Chmod: %v", err)
	}
	t.Cleanup(func() { _ = os.Chmod(locked, 0o700) })

	issue441WantAddRefused(t, "issue441-b", configured, issue441Same)
	if errMsg := AddFolder("issue441-c", "Beside", filepath.Join(root, "Beside")); errMsg != "" {
		t.Errorf("AddFolder beside a folder whose path cannot be read = %q, want \"\"", errMsg)
	}
}

// Unicode NFC is what holds a name that is not on disk: a folder whose
// directory is gone, and a new path at its place spelled in the other
// normalization. On a volume that keeps the two apart this refuses more than
// it needs to, never less (decision 102).
func TestIssue441_TwoNormalizationsOfAGoneFoldersNameAreOnePlace(t *testing.T) {
	composed, decomposed := "Caf\xc3\xa9", "Cafe\xcc\x81"
	root := issue330Start(t)
	own := filepath.Join(root, composed)
	if errMsg := AddFolder("issue441-a", "Cafe", own); errMsg != "" {
		t.Fatalf("AddFolder a: %s", errMsg)
	}
	waitForFolderMarker(t, "issue441-a")
	issue330Rename(t, own, filepath.Join(root, "Elsewhere"))

	issue441WantAddRefused(t, "issue441-b", filepath.Join(root, decomposed), issue441Same)
	issue441WantAddRefused(t, "issue441-c", filepath.Join(root, decomposed, "Inner"), issue441Inside)
}

// A folder whose directory is gone takes no other path with it: a new path
// beside it, under the same parent, goes through. The file numbers compare
// only directories that exist, never a gone folder's nearest parent in its
// place. Green before #441; it stays so.
func TestIssue441_APathBesideAGoneFolderGoesThrough(t *testing.T) {
	root := issue330Start(t)
	own := filepath.Join(root, "Vault")
	if errMsg := AddFolder("issue441-a", "Vault", own); errMsg != "" {
		t.Fatalf("AddFolder a: %s", errMsg)
	}
	waitForFolderMarker(t, "issue441-a")
	issue330Rename(t, own, filepath.Join(root, "Elsewhere"))

	if errMsg := AddFolder("issue441-b", "Other", filepath.Join(root, "Other")); errMsg != "" {
		t.Errorf("AddFolder beside a gone folder = %q, want \"\"", errMsg)
	}
	if errMsg := AcceptPendingFolder("issue441-c", "Third", filepath.Join(root, "Third"), root, false); errMsg != "" {
		t.Errorf("AcceptPendingFolder beside a gone folder = %q, want \"\"", errMsg)
	}
}

// Only absolute paths are judged by where they lead: a path that is not
// absolute is compared as text, as before, and the working directory is
// never read for it (decision 102).
func TestIssue441_APathThatIsNotAbsoluteIsComparedAsText(t *testing.T) {
	dir := t.TempDir()
	t.Chdir(dir)
	issue441Mkdir(t, filepath.Join(dir, "Vault"))

	if errMsg := folderPathOverlapError("Vault", filepath.Join(dir, "Vault")); errMsg != "" {
		t.Errorf("folderPathOverlapError(relative, absolute) = %q, want \"\"", errMsg)
	}
	if errMsg := folderPathOverlapError("Vault", "Vault"); errMsg != issue441Same {
		t.Errorf("folderPathOverlapError(relative, the same relative) = %q, want %q", errMsg, issue441Same)
	}
}
