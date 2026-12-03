package main

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
)

// A new vault's name in any script gets a directory of its own under the
// vaults root, and two names never compete for one directory (#438,
// decision 099). The directory is the name's slug, as before, where the name
// has one and no configured folder's path overlaps it; a taken slug gets a
// hyphen and the first six characters of the folder ID's random part; a
// name with no slug, or a slug whose suffixed form is taken too, gets the
// folder ID, which is random and never user text. The label keeps the name.

const issue438Root = "/var/syncthing/vaults"

func TestIssue438_ANameInAnyScriptGetsAVaultOfItsOwn(t *testing.T) {
	for _, name := range []string{"笔记", "Заметки", "Σημειώσεις", "ノート"} {
		t.Run(name, func(t *testing.T) {
			f, srv := newFakeSyncthing(t, fakeHubID)
			p := newTestProvisioner(t, f, f.client(srv))
			folder, err := p.createVault(context.Background(), name, false)
			if err != nil {
				t.Fatalf("createVault(%q): %v", name, err)
			}
			if folder.Label != name {
				t.Fatalf("label %q, want %q", folder.Label, name)
			}
			if want := filepath.Join(issue438Root, folder.ID); folder.Path != want {
				t.Fatalf("path %q, want %q (the folder's ID)", folder.Path, want)
			}
			if !strings.HasPrefix(folder.ID, folderIDPrefix) {
				t.Fatalf("folder ID %q", folder.ID)
			}
			if stored := f.folder(folder.ID); stored == nil || stored.Path != folder.Path {
				t.Fatalf("Syncthing holds %+v", stored)
			}
			if _, ok := testDirs[p][folder.Path]; !ok {
				t.Fatal("the vault's directory was not created")
			}
		})
	}
}

func TestIssue438_TwoNamesWithOneSlugGetTwoDirectories(t *testing.T) {
	for _, names := range [][]string{
		{"笔记 2026", "日记 2026"},
		{"Work (2024)", "Work 2024", "work_2024"},
	} {
		t.Run(strings.Join(names, " / "), func(t *testing.T) {
			f, srv := newFakeSyncthing(t, fakeHubID)
			p := newTestProvisioner(t, f, f.client(srv))
			ctx := context.Background()
			slug := slugify(names[0])
			var made []folderConfig
			for i, name := range names {
				folder, err := p.createVault(ctx, name, false)
				if err != nil {
					t.Fatalf("%q refused: %v", name, err)
				}
				if folder.Label != name {
					t.Fatalf("label %q, want %q", folder.Label, name)
				}
				want := filepath.Join(issue438Root, slug)
				if i > 0 {
					// The slug, a hyphen, six characters of this vault's ID.
					want += "-" + strings.TrimPrefix(folder.ID, folderIDPrefix)[:6]
				}
				if folder.Path != want {
					t.Fatalf("%q at %q, want %q", name, folder.Path, want)
				}
				for _, other := range made {
					if pathsOverlap(other.Path, folder.Path) {
						t.Fatalf("%q and %q overlap", other.Path, folder.Path)
					}
				}
				made = append(made, folder)
			}
			// Every earlier vault keeps its directory.
			for _, m := range made {
				if stored := f.folder(m.ID); stored == nil || stored.Path != m.Path {
					t.Fatalf("%q's folder changed: %+v", m.Label, stored)
				}
			}
		})
	}
}

func TestIssue438_VaultDirNamesTheDirectory(t *testing.T) {
	const id = "vs-3fa91c27d0be"
	takenOnly := func(dirs ...string) func(string) bool {
		return func(d string) bool {
			for _, x := range dirs {
				if d == x {
					return true
				}
			}
			return false
		}
	}
	for _, c := range []struct {
		slug  string
		taken func(string) bool
		want  string
	}{
		{"work-2024", takenOnly(), "work-2024"},
		{"work-2024", takenOnly("work-2024"), "work-2024-3fa91c"},
		{"work-2024", takenOnly("work-2024", "work-2024-3fa91c"), id},
		{"", takenOnly(), id},
	} {
		if got := vaultDir(c.slug, id, c.taken); got != c.want {
			t.Errorf("vaultDir(%q) = %q, want %q", c.slug, got, c.want)
		}
	}
}

// The directory that comes out is checked like every other: a folder at the
// vaults root itself overlaps the slug, its suffixed form and the ID, and
// the vault is refused.
func TestIssue438_TheOverlapCheckHoldsForEveryDirectory(t *testing.T) {
	f, srv := newFakeSyncthing(t, fakeHubID)
	p := newTestProvisioner(t, f, f.client(srv))
	f.folders = append(f.folders, folderConfig{ID: "manual", Label: "Everything", Path: issue438Root})
	for _, name := range []string{"笔记", "Everything 2"} {
		if _, err := p.createVault(context.Background(), name, false); !errors.Is(err, errPathOverlap) {
			t.Errorf("createVault(%q) under a folder at the vaults root: %v", name, err)
		}
	}
	if len(f.folders) != 1 || len(testDirs[p]) != 0 {
		t.Fatalf("a folder or a directory was made: %+v %v", f.folders, testDirs[p])
	}
}

// vault adopt takes the directory named after the vault, which the operator
// put there: it never falls back to another directory. A name with no slug
// has no such directory, and a slug another vault's path takes stays
// refused.
func TestIssue438_AdoptTakesOnlyTheDirectoryNamedAfterTheVault(t *testing.T) {
	f, srv := newFakeSyncthing(t, fakeHubID)
	p := newTestProvisioner(t, f, f.client(srv))
	ctx := context.Background()
	if _, err := p.createVault(ctx, "笔记", true); !errors.Is(err, errAdoptNoDirectory) {
		t.Fatalf("adopt of a name with no slug: %v", err)
	}
	if len(f.folders) != 0 {
		t.Fatalf("a folder was added: %+v", f.folders)
	}
	if _, err := p.createVault(ctx, "笔记 2026", false); err != nil {
		t.Fatal(err)
	}
	testDirs[p][filepath.Join(issue438Root, "2026")] = true // it now holds files
	if _, err := p.createVault(ctx, "日记 2026", true); !errors.Is(err, errPathOverlap) {
		t.Fatalf("adopt of a slug another vault has: %v", err)
	}
	if len(f.folders) != 1 {
		t.Fatalf("a folder was added: %+v", f.folders)
	}
}

// A slug directory that holds files but is no vault is still refused for a
// new vault, with the way to adopt it: it is not taken by a vault's path,
// and only its operator knows whose files they are.
func TestIssue438_ADirectoryThatHoldsFilesButIsNoVaultIsStillRefused(t *testing.T) {
	f, srv := newFakeSyncthing(t, fakeHubID)
	p := newTestProvisioner(t, f, f.client(srv))
	testDirs[p][filepath.Join(issue438Root, "2026")] = true
	if _, err := p.createVault(context.Background(), "日记 2026", false); !errors.Is(err, errPathNotEmpty) {
		t.Fatalf("createVault over a directory that holds files: %v", err)
	}
	if len(f.folders) != 0 {
		t.Fatalf("a folder was added: %+v", f.folders)
	}
}

// What stays refused: a name with no letter or digit in any script, an
// empty one, and one longer than 64 characters.
func TestIssue438_ANameWithNoLetterOrDigitInAnyScriptIsStillRefused(t *testing.T) {
	for name, want := range map[string]error{
		"":                         errVaultNameEmpty,
		"   ":                      errVaultNameEmpty,
		"..":                       errVaultNameInvalid,
		"-----":                    errVaultNameInvalid,
		"!!! ???":                  errVaultNameInvalid,
		"📚":                        errVaultNameInvalid,
		strings.Repeat("笔", 65):    errVaultNameTooLong,
		strings.Repeat("a", 65):    errVaultNameTooLong,
		strings.Repeat("笔", 64):    nil,
		"Notizen für Ärzte":        nil,
		"Σημειώσεις 2026":          nil,
		"नोट्स":                    nil,
		"١٢٣":                      nil,
		"📚 Notes":                  nil,
		"Work (2024).Backup":       nil,
		"  leading and trailing  ": nil,
		"a/b\\c":                   nil,
		"../../etc":                nil,
		"日本語":                      nil,
		"Заметки":                  nil,
		"ノート":                      nil,
		"笔记 2026":                  nil,
		"x":                        nil,
		"9":                        nil,
	} {
		if err := checkVaultName(name); !errors.Is(err, want) {
			t.Errorf("checkVaultName(%q) = %v, want %v", name, err, want)
		}
	}
	// The refusal says what a name needs, in words true for every script.
	if msg := errVaultNameInvalid.Error(); !strings.Contains(msg, "at least one letter or digit") || strings.Contains(strings.ToLower(msg), "latin") {
		t.Errorf("refusal %q", msg)
	}
}

func TestIssue438_APairedDeviceStartsAVaultNamedInAnyScript(t *testing.T) {
	fx := newPairingFixture(t)
	c := fx.client()
	ctx := context.Background()
	if _, err := c.Handshake(ctx, fx.code); err != nil {
		t.Fatal(err)
	}
	reply, err := c.Provision(ctx, 1, fakeDeviceID, "Laptop", "笔记", true)
	if err != nil {
		t.Fatal(err)
	}
	if reply.Error != "" || reply.Provisioned == nil {
		t.Fatalf("provision: %+v", reply)
	}
	if reply.Provisioned.Label != "笔记" {
		t.Fatalf("label %q", reply.Provisioned.Label)
	}
	stored := fx.fake.folder(reply.Provisioned.ID)
	if stored == nil || stored.Path != filepath.Join(issue438Root, stored.ID) {
		t.Fatalf("folder %+v", stored)
	}
}

// vaultsync-hub pair checks a typed name before it sends it, by the Hub's
// rule for a name.
func TestIssue438_PairTakesANameInAnyScript(t *testing.T) {
	for _, name := range []string{"笔记", "Заметки", "Σημειώσεις", "ノート", "笔记 2026"} {
		if err := checkVaultName(name); err != nil {
			t.Errorf("checkVaultName(%q): %v", name, err)
		}
	}
}

// --- a vault Syncthing refuses, on a real file system -----------------------

// issue438Refusing is a Hub's Syncthing that answers every request as the
// fake does, except the one that adds a folder: that one goes to answer.
func issue438Refusing(t *testing.T, answer func(w http.ResponseWriter, f folderConfig)) *SyncthingClient {
	t.Helper()
	f, _ := newFakeSyncthing(t, fakeHubID)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodPost && r.URL.Path == "/rest/config/folders" {
			var fc folderConfig
			if err := json.NewDecoder(r.Body).Decode(&fc); err != nil {
				t.Errorf("decode the added folder: %v", err)
			}
			answer(w, fc)
			return
		}
		f.serve(w, r)
	}))
	t.Cleanup(srv.Close)
	return NewSyncthingClient(srv.URL, f.apiKey)
}

func issue438Entries(t *testing.T, dir string) []string {
	t.Helper()
	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, e := range entries {
		names = append(names, e.Name())
	}
	return names
}

// A directory the call made goes when Syncthing refuses the vault, so
// refusals do not pile up directories named after IDs that were never used.
func TestIssue438_ARefusedVaultLeavesNoDirectoryItMade(t *testing.T) {
	root := t.TempDir()
	var mu sync.Mutex
	var asked []string
	client := issue438Refusing(t, func(w http.ResponseWriter, f folderConfig) {
		mu.Lock()
		asked = append(asked, f.Path)
		mu.Unlock()
		http.Error(w, "config locked", http.StatusInternalServerError)
	})
	p := newProvisioner(client, root, root)
	for _, name := range []string{"笔记", "笔记", "Notes"} {
		if _, err := p.createVault(context.Background(), name, false); err == nil {
			t.Fatalf("createVault(%q) took a refused vault", name)
		}
	}
	mu.Lock()
	defer mu.Unlock()
	if len(asked) != 3 {
		t.Fatalf("Syncthing was asked %d times: %v", len(asked), asked)
	}
	if left := issue438Entries(t, root); len(left) != 0 {
		t.Fatalf("left in the vaults root: %v", left)
	}
}

// What the call removes is an empty directory it made itself, and nothing
// else: a file put into it before the refusal keeps it.
func TestIssue438_ADirectoryThatHoldsAFileWhenTheVaultIsRefusedStays(t *testing.T) {
	root := t.TempDir()
	client := issue438Refusing(t, func(w http.ResponseWriter, f folderConfig) {
		if err := os.WriteFile(filepath.Join(f.Path, "arrived.md"), []byte("# kept\n"), 0o644); err != nil {
			t.Error(err)
		}
		http.Error(w, "config locked", http.StatusInternalServerError)
	})
	p := newProvisioner(client, root, root)
	if _, err := p.createVault(context.Background(), "笔记", false); err == nil {
		t.Fatal("a refused vault was taken")
	}
	left := issue438Entries(t, root)
	if len(left) != 1 {
		t.Fatalf("left in the vaults root: %v", left)
	}
	data, err := os.ReadFile(filepath.Join(root, left[0], "arrived.md"))
	if err != nil || string(data) != "# kept\n" {
		t.Fatalf("the file in the directory: %q, %v", data, err)
	}
}

// A directory that was there before the call stays, as before #438: the
// call did not make it.
func TestIssue438_ADirectoryThatWasThereBeforeStaysWhenTheVaultIsRefused(t *testing.T) {
	root := t.TempDir()
	if err := os.Mkdir(filepath.Join(root, "notes"), 0o755); err != nil {
		t.Fatal(err)
	}
	client := issue438Refusing(t, func(w http.ResponseWriter, _ folderConfig) {
		http.Error(w, "config locked", http.StatusInternalServerError)
	})
	p := newProvisioner(client, root, root)
	if _, err := p.createVault(context.Background(), "Notes", false); err == nil {
		t.Fatal("a refused vault was taken")
	}
	if st, err := os.Stat(filepath.Join(root, "notes")); err != nil || !st.IsDir() {
		t.Fatalf("the directory that was there: %v", err)
	}
}

// When Syncthing's answer is lost, the folder may have been added and
// expect its directory: the directory stays.
func TestIssue438_ADirectoryStaysWhenSyncthingsAnswerIsLost(t *testing.T) {
	root := t.TempDir()
	client := issue438Refusing(t, func(w http.ResponseWriter, _ folderConfig) {
		conn, _, err := w.(http.Hijacker).Hijack()
		if err != nil {
			t.Error(err)
			return
		}
		conn.Close()
	})
	p := newProvisioner(client, root, root)
	_, err := p.createVault(context.Background(), "笔记", false)
	var apiErr *apiError
	if err == nil || errors.As(err, &apiErr) {
		t.Fatalf("createVault with the answer lost: %v", err)
	}
	if left := issue438Entries(t, root); len(left) != 1 || !strings.HasPrefix(left[0], folderIDPrefix) {
		t.Fatalf("left in the vaults root: %v", left)
	}
}
