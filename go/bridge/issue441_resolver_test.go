package bridge

import (
	"errors"
	"path/filepath"
	"testing"
)

// issue441Refuse makes one of the bridge's ways of resolving a directory
// refuse every path for the rest of the test, as a sandbox might.
func issue441Refuse(t *testing.T, resolver *func(string) (string, error)) {
	t.Helper()
	saved := *resolver
	t.Cleanup(func() { *resolver = saved })
	*resolver = func(string) (string, error) { return "", errors.New("operation not permitted") }
}

// A folder whose directory is gone, configured through a link, and a new
// path at that directory's place: neither exists, so no file number can tell
// them apart, and only a resolved path shows that they are one. Each way of
// resolving holds the floor alone: the handle (Darwin) with the walk refused,
// the walk with the handle refused.
func TestIssue441_EitherResolutionAloneHoldsTheFloor(t *testing.T) {
	cases := []struct {
		name    string
		refused *func(string) (string, error)
	}{
		{"the walk refused", &resolveByWalk},
		{"the handle refused", &resolveByHandle},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if tc.refused == &resolveByWalk && !handleResolution {
				t.Skip("this system resolves by the walk only")
			}
			root := issue330Start(t)
			alias := filepath.Join(filepath.Dir(root), "Alias")
			issue441Link(t, root, alias)
			if errMsg := AddFolder("issue441-a", "Vault", filepath.Join(alias, "Vault")); errMsg != "" {
				t.Fatalf("AddFolder a: %s", errMsg)
			}
			waitForFolderMarker(t, "issue441-a")
			issue330Rename(t, filepath.Join(root, "Vault"), filepath.Join(root, "Elsewhere"))
			issue441Refuse(t, tc.refused)

			issue441WantAddRefused(t, "issue441-b", filepath.Join(root, "Vault"), issue441Same)
			issue441WantAddRefused(t, "issue441-c", filepath.Join(root, "Vault", "Inner"), issue441Inside)

			deeper := filepath.Join(root, "Notes", "Inner")
			issue441Mkdir(t, deeper)
			place := filepath.Join(root, "Place")
			issue441Link(t, deeper, place)
			const refused = "the folder must be a direct subfolder of the selected folder"
			if errMsg := AcceptPendingFolder("issue441-d", "Place", place, root, true); errMsg != refused {
				t.Errorf("AcceptPendingFolder into a link in a direct subfolder's place = %q, want %q", errMsg, refused)
			}
		})
	}
}

// Where no path resolves, the file numbers still hold the overlaps of
// directories that exist where the deeper path's own spelling passes through
// the other folder's directory: the same directory under two spellings, and
// one inside or around another through a link at or above it.
func TestIssue441_TheFileNumberHoldsWhereNoPathResolves(t *testing.T) {
	refuseBoth := func(t *testing.T) {
		issue441Refuse(t, &resolveByWalk)
		issue441Refuse(t, &resolveByHandle)
	}
	t.Run("a link in its place", func(t *testing.T) {
		root := issue330Start(t)
		own := filepath.Join(root, "Vault")
		if errMsg := AddFolder("issue441-a", "Vault", own); errMsg != "" {
			t.Fatalf("AddFolder a: %s", errMsg)
		}
		alias := filepath.Join(root, "Alias")
		issue441Link(t, own, alias)
		refuseBoth(t)

		issue441WantAddRefused(t, "issue441-b", alias, issue441Same)
	})
	t.Run("a link above it", func(t *testing.T) {
		root := issue330Start(t)
		realDir := filepath.Join(root, "Real")
		if errMsg := AddFolder("issue441-a", "Vault", filepath.Join(realDir, "Vault")); errMsg != "" {
			t.Fatalf("AddFolder a: %s", errMsg)
		}
		alias := filepath.Join(root, "Alias")
		issue441Link(t, realDir, alias)
		refuseBoth(t)

		issue441WantAddRefused(t, "issue441-b", filepath.Join(alias, "Vault", "Inner"), issue441Inside)
		issue441WantAddRefused(t, "issue441-c", filepath.Join(alias, "Vault"), issue441Same)
	})
	t.Run("around a folder configured through a link", func(t *testing.T) {
		root := issue330Start(t)
		realDir := filepath.Join(root, "Real")
		issue441Mkdir(t, realDir)
		alias := filepath.Join(filepath.Dir(root), "Alias")
		issue441Link(t, realDir, alias)
		if errMsg := AddFolder("issue441-a", "Vault", filepath.Join(alias, "Vault")); errMsg != "" {
			t.Fatalf("AddFolder a: %s", errMsg)
		}
		refuseBoth(t)

		issue441WantAcceptRefused(t, "issue441-b", realDir, root, true, issue441Around)
	})
	t.Run("the repair onto a spelling of another folder's directory", func(t *testing.T) {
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
		if errMsg := AddFolder("issue441-b", "Notes", filepath.Join(alias, "Notes")); errMsg != "" {
			t.Fatalf("AddFolder b: %s", errMsg)
		}
		refuseBoth(t)

		issue330WantRefused(t, "issue441-a", filepath.Join(root, "Notes"), own)
	})
	t.Run("a link in a direct subfolder's place", func(t *testing.T) {
		const refused = "the folder must be a direct subfolder of the selected folder"
		shapes := []struct {
			name   string
			target func(t *testing.T, root string) string
		}{
			{"to the selected folder", func(t *testing.T, root string) string { return root }},
			{"two levels down", func(t *testing.T, root string) string {
				deeper := filepath.Join(root, "Notes", "Inner")
				issue441Mkdir(t, deeper)
				return deeper
			}},
			{"outside the selected folder", func(t *testing.T, root string) string {
				outside := filepath.Join(filepath.Dir(root), "Elsewhere")
				issue441Mkdir(t, outside)
				return outside
			}},
		}
		for _, shape := range shapes {
			t.Run(shape.name, func(t *testing.T) {
				root := issue330Start(t)
				alias := filepath.Join(root, "Alias")
				issue441Link(t, shape.target(t, root), alias)
				refuseBoth(t)

				if errMsg := AcceptPendingFolder("issue441-b", "Alias", alias, root, true); errMsg != refused {
					t.Errorf("AcceptPendingFolder into a link in a direct subfolder's place = %q, want %q", errMsg, refused)
				}
			})
		}
	})
	t.Run("a path beside a gone folder", func(t *testing.T) {
		root := issue330Start(t)
		own := filepath.Join(root, "Vault")
		if errMsg := AddFolder("issue441-a", "Vault", own); errMsg != "" {
			t.Fatalf("AddFolder a: %s", errMsg)
		}
		waitForFolderMarker(t, "issue441-a")
		issue330Rename(t, own, filepath.Join(root, "Elsewhere"))
		refuseBoth(t)

		if errMsg := AddFolder("issue441-b", "Other", filepath.Join(root, "Other")); errMsg != "" {
			t.Errorf("AddFolder beside a gone folder = %q, want \"\"", errMsg)
		}
		if errMsg := AcceptPendingFolder("issue441-c", "Third", filepath.Join(root, "Third"), root, false); errMsg != "" {
			t.Errorf("AcceptPendingFolder beside a gone folder = %q, want \"\"", errMsg)
		}
	})
	t.Run("two normalizations of one name", func(t *testing.T) {
		composed, decomposed := "Caf\xc3\xa9", "Cafe\xcc\x81"
		root := issue330Start(t)
		if errMsg := AddFolder("issue441-a", "Cafe", filepath.Join(root, composed)); errMsg != "" {
			t.Fatalf("AddFolder a: %s", errMsg)
		}
		if !issue441SameDirectory(filepath.Join(root, composed), filepath.Join(root, decomposed)) {
			t.Skip("this volume keeps the two normalizations apart")
		}
		refuseBoth(t)

		issue441WantAddRefused(t, "issue441-b", filepath.Join(root, decomposed), issue441Same)
	})
}

// The two paths of one comparison are resolved the same way. Here the handle
// answers in a form of its own and refuses one of the two spellings: a
// comparison of its form with the walk's would miss that the gone folder and
// the new path are one place, so both must fall back to the walk.
func TestIssue441_BothPathsOfAComparisonAreResolvedTheSameWay(t *testing.T) {
	if !handleResolution {
		t.Skip("this system resolves by the walk only")
	}
	root := issue330Start(t)
	alias := filepath.Join(filepath.Dir(root), "Alias")
	issue441Link(t, root, alias)
	if errMsg := AddFolder("issue441-a", "Vault", filepath.Join(alias, "Vault")); errMsg != "" {
		t.Fatalf("AddFolder a: %s", errMsg)
	}
	waitForFolderMarker(t, "issue441-a")
	issue330Rename(t, filepath.Join(root, "Vault"), filepath.Join(root, "Elsewhere"))

	saved := resolveByHandle
	t.Cleanup(func() { resolveByHandle = saved })
	resolveByHandle = func(dir string) (string, error) {
		if filepath.Clean(dir) == filepath.Clean(root) {
			return "", errors.New("operation not permitted")
		}
		resolved, err := saved(dir)
		return "/by-the-handle" + resolved, err
	}

	issue441WantAddRefused(t, "issue441-b", filepath.Join(root, "Vault"), issue441Same)
}
