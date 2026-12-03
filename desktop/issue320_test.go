package main

import (
	"bytes"
	"context"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"unicode/utf8"

	"github.com/psimaker/vaultsync/hub/pairing"
	"github.com/psimaker/vaultsync/hub/syncthing"
)

// #320 (f): the name typed for a new vault went through SanitizeName, which
// cuts at 64 bytes, and the length check behind it counted the characters of
// what was left — so it could never refuse. A name longer than 64
// characters, or one whose letters take more than one byte each, became a
// shorter vault name on the Hub that nobody was shown. The Hub counts 64
// characters, and the agent's own message says "1 to 64 characters".

// whole is 38 characters and 68 bytes: within the Hub's 64 characters, past
// the 64 bytes SanitizeName keeps.
var issue320Whole = "Notizen " + strings.Repeat("ü", 30)

// tooLong is one character more than the Hub takes.
var issue320TooLong = strings.Repeat("n", 65)

// createsAsked lists the names the Hub was asked to start a vault under.
func createsAsked(h *fakeHub) []string {
	h.mu.Lock()
	defer h.mu.Unlock()
	var names []string
	for _, p := range h.provisions {
		if p.Create {
			names = append(names, p.Vault)
		}
	}
	return names
}

func TestIssue320_ANewVaultsNameWithinTheHubsLimitIsSentWhole(t *testing.T) {
	if utf8.RuneCountInString(issue320Whole) != 38 || len(issue320Whole) != 68 {
		t.Fatalf("the test's name: %d characters, %d bytes", utf8.RuneCountInString(issue320Whole), len(issue320Whole))
	}
	eng := newFakeEngine(t)
	hub := newFakeHub(t, eng)
	s, out := testSession(t, eng, hub, pairOptions{vault: issue320Whole, create: true, path: "~/Vaults/New"})
	s.opts.code = hub.code
	if err := os.MkdirAll(filepath.Join(s.env.home, "Vaults"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := s.run(context.Background()); err != nil {
		t.Fatalf("%v\n%s", err, out)
	}
	if got := createsAsked(hub); len(got) != 1 || got[0] != issue320Whole {
		t.Errorf("the Hub was asked to start %q, want %q", got, issue320Whole)
	}
	eng.mu.Lock()
	var labels []string
	for _, f := range eng.folders {
		labels = append(labels, f.Label)
	}
	eng.mu.Unlock()
	if len(labels) != 1 || labels[0] != issue320Whole {
		t.Errorf("the sync engine's folder: %q, want %q", labels, issue320Whole)
	}
}

// The menu-bar app starts a vault from this computer with the name the agent
// proposed for it, through the same flags and without a terminal: the name
// it showed is the name the Hub is asked for.
func TestIssue320_TheMenuBarAppsRequestSendsTheNameWhole(t *testing.T) {
	eng := newFakeEngine(t)
	hub := newFakeHub(t, eng)
	a := agentApp(t, eng)
	fresh := filepath.Join(a.home, "Vaults", "New")
	if err := os.MkdirAll(filepath.Dir(fresh), 0o755); err != nil {
		t.Fatal(err)
	}
	opts := pairOptions{code: hub.code, hub: hub.addr, vault: issue320Whole, create: true, path: fresh}
	if _, err := a.pairWith(context.Background(), &term{out: io.Discard}, opts, eng.client, pairOrigin{background: true, service: true}); err != nil {
		t.Fatal(err)
	}
	if got := createsAsked(hub); len(got) != 1 || got[0] != issue320Whole {
		t.Errorf("the Hub was asked to start %q, want %q", got, issue320Whole)
	}
}

func TestIssue320_ANewVaultsNamePastTheHubsLimitIsRefusedNotCut(t *testing.T) {
	eng := newFakeEngine(t)
	hub := newFakeHub(t, eng)
	s, out := testSession(t, eng, hub, pairOptions{vault: issue320TooLong, create: true, path: "~/Vaults/New"})
	s.opts.code = hub.code
	if err := os.MkdirAll(filepath.Join(s.env.home, "Vaults"), 0o755); err != nil {
		t.Fatal(err)
	}
	err := s.run(context.Background())
	if refusalText(err) != "Use a vault name of 1 to 64 characters." {
		t.Errorf("--vault <65 characters> --create: %v\n%s", err, out)
	}
	if got := createsAsked(hub); len(got) != 0 || eng.folderCount() != 0 {
		t.Errorf("the Hub was asked to start %q, and %d folders were added", got, eng.folderCount())
	}
}

// The terminal offers the folder's own name as the default; Enter takes it.
// For a folder name without a character that hides, the name sent is the one
// shown in the brackets. One with such a character is shown with it and sent
// without it until the default is made from the cleaned name (decision 089
// point 8).
func TestIssue320_TheDefaultNameShownIsTheNameUsed(t *testing.T) {
	eng := newFakeEngine(t)
	s, out := testSession(t, eng, nil, pairOptions{}, "")
	name, err := s.askHubName(context.Background(), issue320Whole, false)
	if err != nil {
		t.Fatalf("%v\n%s", err, out)
	}
	if !strings.Contains(out.String(), "["+issue320Whole+"]") {
		t.Fatalf("the default shown:\n%q", out)
	}
	if name != issue320Whole {
		t.Errorf("Enter on the default %q gave the name %q", issue320Whole, name)
	}
}

// A typed name past 64 characters is asked again, never cut.
func TestIssue320_ATypedNamePastTheHubsLimitIsAskedAgain(t *testing.T) {
	eng := newFakeEngine(t)
	s, out := testSession(t, eng, nil, pairOptions{}, issue320TooLong, "Short")
	name, err := s.askHubName(context.Background(), "Notes", false)
	if err != nil {
		t.Fatalf("%v\n%s", err, out)
	}
	if !strings.Contains(out.String(), "  Use a name of 1 to 64 characters.\n") || name != "Short" {
		t.Errorf("a name of 65 characters gave %q\n%s", name, out)
	}
	if pairing.SanitizeName(issue320TooLong) == issue320TooLong {
		t.Fatal("the test's name is not past what SanitizeName keeps")
	}
}

// issue320Earlier is what desktop-v0.3.0 and earlier sent the Hub for
// issue320Whole: the name cut to 64 bytes.
var issue320Earlier = "Notizen " + strings.Repeat("ü", 28)

// A vault an earlier VaultSync started from a long name has it on the Hub cut
// to 64 bytes. The same command, run again by this build, must find that
// vault — not end in a refusal for the folder it already syncs, and not
// start a second vault beside it.
func TestIssue320_ARunAgainFindsTheVaultAnEarlierVaultSyncMadeUnderTheCutName(t *testing.T) {
	ctx := context.Background()
	const id = "vs-aaaaaaaaaaaa"
	if pairing.SanitizeName(issue320Whole) != issue320Earlier {
		t.Fatalf("the cut form: %q", pairing.SanitizeName(issue320Whole))
	}
	has := "Your Hub already has a vault named “" + issue320Earlier + "”, which is how an earlier VaultSync would have shortened this name"
	session := func(t *testing.T, path string) (*fakeEngine, *fakeHub, *pairSession, *bytes.Buffer) {
		eng := newFakeEngine(t)
		hub := newFakeHub(t, eng, pairing.VaultInfo{ID: id, Label: issue320Earlier, Files: 3, SharedWith: []string{testMyID}})
		s, out := testSession(t, eng, hub, pairOptions{vault: issue320Whole, create: true, path: path})
		s.opts.code = hub.code
		if err := os.MkdirAll(filepath.Join(s.env.home, "Vaults"), 0o755); err != nil {
			t.Fatal(err)
		}
		return eng, hub, s, out
	}
	configure := func(t *testing.T, eng *fakeEngine, local string) {
		mkVault(t, local)
		eng.mu.Lock()
		eng.folders = append(eng.folders, syncthing.FolderConfig{ID: id, Label: issue320Earlier, Path: local})
		eng.mu.Unlock()
	}
	t.Run("set up at this folder: the run succeeds and names the Hub's name", func(t *testing.T) {
		eng, hub, s, out := session(t, "~/Vaults/N")
		configure(t, eng, filepath.Join(s.env.home, "Vaults", "N"))
		if err := s.run(ctx); err != nil {
			t.Fatalf("%v\n%s", err, out)
		}
		if !strings.Contains(out.String(), has+".\n") || !strings.Contains(out.String(), "✓ “"+issue320Earlier+"” is already set up to sync at ~/Vaults/N.") {
			t.Fatalf("output:\n%s", out)
		}
		if got := createsAsked(hub); len(got) != 0 || hub.provisionCount(id) != 0 || eng.folderCount() != 1 {
			t.Fatalf("the Hub was asked to start %q, or a folder was added", got)
		}
	})
	t.Run("not set up here: refused, with the Hub's name", func(t *testing.T) {
		eng, hub, s, out := session(t, "~/Vaults/New")
		err := s.run(ctx)
		if !strings.Contains(refusalText(err), has+". Download it as the vault on your Hub under that name (in a terminal: --vault “"+issue320Earlier+"”, without --create)") {
			t.Fatalf("%v\n%s", err, out)
		}
		if got := createsAsked(hub); len(got) != 0 || eng.folderCount() != 0 {
			t.Fatalf("the Hub was asked to start %q, or a folder was added", got)
		}
	})
	t.Run("set up at another folder, run with an empty one: refused, with where", func(t *testing.T) {
		eng, hub, s, out := session(t, "~/Vaults/New")
		configure(t, eng, filepath.Join(s.env.home, "Vaults", "Other"))
		fresh := filepath.Join(s.env.home, "Vaults", "New")
		if err := os.Mkdir(fresh, 0o755); err != nil {
			t.Fatal(err)
		}
		err := s.run(ctx)
		if !strings.Contains(refusalText(err), has+", and it is set up to sync at ~/Vaults/Other on this computer.") {
			t.Fatalf("%v\n%s", err, out)
		}
		if got := createsAsked(hub); len(got) != 0 || hub.provisionCount(id) != 0 || eng.folderCount() != 1 {
			t.Fatalf("the Hub was asked to start %q, or a folder was added", got)
		}
		if entries, err := os.ReadDir(fresh); err != nil || len(entries) != 0 {
			t.Fatalf("the empty folder now holds %v (%v)", entries, err)
		}
	})
	t.Run("without --create the name selects only a vault of that name", func(t *testing.T) {
		eng, hub, s, out := session(t, "~/Vaults/New")
		s.opts.create = false
		err := s.run(ctx)
		if !strings.Contains(refusalText(err), "Your Hub has no vault named “"+issue320Whole+"”.") {
			t.Fatalf("%v\n%s", err, out)
		}
		if hub.provisionCount(id) != 0 || eng.folderCount() != 0 {
			t.Fatal("the vault under the cut name was set up")
		}
		// Its name on the Hub is the way to it.
		eng, hub, s, out = session(t, "~/Vaults/New")
		s.opts.create, s.opts.vault = false, issue320Earlier
		if err := s.run(ctx); err != nil || hub.provisionCount(id) != 1 || eng.folderCount() != 1 {
			t.Fatalf("--vault with the Hub's name: %v\n%s", err, out)
		}
	})
	t.Run("the terminal's question", func(t *testing.T) {
		eng := newFakeEngine(t)
		s, out := testSession(t, eng, nil, pairOptions{}, "", "Short")
		s.hello.Vaults = []pairing.VaultInfo{{ID: id, Label: issue320Earlier, Files: 3}}
		name, err := s.askHubName(ctx, issue320Whole, false)
		if err != nil || name != "Short" {
			t.Fatalf("got %q, %v\n%s", name, err, out)
		}
		if !strings.Contains(out.String(), "  "+has+". To download it, choose it under On your Hub") {
			t.Fatalf("output:\n%s", out)
		}
	})
	t.Run("the terminal's question, the name typed", func(t *testing.T) {
		eng := newFakeEngine(t)
		s, out := testSession(t, eng, nil, pairOptions{}, issue320Whole, "Short")
		s.hello.Vaults = []pairing.VaultInfo{{ID: id, Label: issue320Earlier, Files: 3}}
		name, err := s.askHubName(ctx, "Notes", false)
		if err != nil || name != "Short" {
			t.Fatalf("got %q, %v\n%s", name, err, out)
		}
		if !strings.Contains(out.String(), "  "+has+". To download it, choose it under On your Hub") {
			t.Fatalf("output:\n%s", out)
		}
	})
	t.Run("the terminal's question, for a folder with files", func(t *testing.T) {
		eng := newFakeEngine(t)
		s, out := testSession(t, eng, nil, pairOptions{}, "", "Short")
		s.hello.Vaults = []pairing.VaultInfo{{ID: id, Label: issue320Earlier, Files: 3}}
		name, err := s.askHubName(ctx, issue320Whole, true)
		if err != nil || name != "Short" {
			t.Fatalf("got %q, %v\n%s", name, err, out)
		}
		if !strings.Contains(out.String(), "  "+has+". Both folders may contain files, so VaultSync cannot connect them. Choose a different name on your Hub — or, to download your Hub’s “"+issue320Earlier+"”, choose it under On your Hub with a new, empty folder.") {
			t.Fatalf("output:\n%s", out)
		}
	})
}

// The vault under the cut form may also be one started under that shorter
// name on purpose: nothing tells the two apart. Whichever it is, a run with
// --create for a new vault never downloads it into the folder named, nor
// syncs a folder that holds files with it: the new name is refused as taken,
// as desktop-v0.3.0 refused it, and where that vault already syncs at the
// very folder named, nothing changes (#228; decision 007).
func TestIssue320_AVaultUnderTheShorterNameIsNeverSetUpForANewOne(t *testing.T) {
	ctx := context.Background()
	const id = "vs-aaaaaaaaaaaa"
	short := strings.Repeat("я", 32) // 32 characters, 64 bytes: a name of its own
	typed := short + " 2027"         // a new vault's name; its first 64 bytes are short
	if earlierName(typed) != short {
		t.Fatalf("the cut form of the new name: %q", earlierName(typed))
	}
	session := func(t *testing.T, path string, yes bool) (*fakeEngine, *fakeHub, *pairSession, *bytes.Buffer) {
		eng := newFakeEngine(t)
		hub := newFakeHub(t, eng, pairing.VaultInfo{ID: id, Label: short, Files: 3})
		s, out := testSession(t, eng, hub, pairOptions{vault: typed, create: true, yes: yes, path: path})
		s.opts.code = hub.code
		if err := os.MkdirAll(filepath.Join(s.env.home, "Vaults"), 0o755); err != nil {
			t.Fatal(err)
		}
		return eng, hub, s, out
	}
	// Not asked for anything: neither the new vault nor the one it has.
	askedNothing := func(t *testing.T, hub *fakeHub, eng *fakeEngine, folders int) {
		t.Helper()
		hub.mu.Lock()
		asked := len(hub.provisions)
		hub.mu.Unlock()
		if asked != 0 || eng.folderCount() != folders {
			t.Fatalf("the Hub was asked %d times, and the engine has %d folders (want %d)", asked, eng.folderCount(), folders)
		}
	}
	refused := func(t *testing.T, err error, out *bytes.Buffer) {
		t.Helper()
		if msg := refusalText(err); !strings.Contains(msg, "“"+short+"”") || !strings.Contains(msg, "another name for a new vault.") {
			t.Fatalf("%v\n%s", err, out)
		}
	}
	t.Run("a folder with files, with --yes", func(t *testing.T) {
		eng, hub, s, out := session(t, "~/Vaults/Mine", true)
		mine := filepath.Join(s.env.home, "Vaults", "Mine")
		mkVault(t, mine)
		refused(t, s.run(ctx), out)
		askedNothing(t, hub, eng, 0)
		var names []string
		if err := filepath.WalkDir(mine, func(p string, d os.DirEntry, err error) error {
			if err == nil && p != mine {
				names = append(names, strings.TrimPrefix(p, mine))
			}
			return err
		}); err != nil {
			t.Fatal(err)
		}
		want := []string{"/.obsidian", "/.obsidian/app.json", "/Welcome.md"}
		if strings.Join(names, " ") != strings.Join(want, " ") {
			t.Fatalf("the folder now holds %q, want %q", names, want)
		}
		if b, err := os.ReadFile(filepath.Join(mine, "Welcome.md")); err != nil || string(b) != "# hello\n" {
			t.Fatalf("a note changed: %q, %v", b, err)
		}
	})
	t.Run("an empty folder", func(t *testing.T) {
		eng, hub, s, out := session(t, "~/Vaults/New", false)
		fresh := filepath.Join(s.env.home, "Vaults", "New")
		if err := os.Mkdir(fresh, 0o755); err != nil {
			t.Fatal(err)
		}
		refused(t, s.run(ctx), out)
		askedNothing(t, hub, eng, 0)
		if entries, err := os.ReadDir(fresh); err != nil || len(entries) != 0 {
			t.Fatalf("the empty folder now holds %v (%v)", entries, err)
		}
	})
	t.Run("set up at another folder", func(t *testing.T) {
		eng, hub, s, out := session(t, "~/Vaults/New", false)
		eng.mu.Lock()
		eng.folders = append(eng.folders, syncthing.FolderConfig{ID: id, Label: short, Path: filepath.Join(s.env.home, "Vaults", "Other")})
		eng.mu.Unlock()
		refused(t, s.run(ctx), out)
		askedNothing(t, hub, eng, 1)
	})
	t.Run("it syncs at the very folder named: nothing changes", func(t *testing.T) {
		eng, hub, s, out := session(t, "~/Vaults/N", false)
		local := filepath.Join(s.env.home, "Vaults", "N")
		mkVault(t, local)
		eng.mu.Lock()
		eng.folders = append(eng.folders, syncthing.FolderConfig{ID: id, Label: short, Path: local})
		eng.mu.Unlock()
		if err := s.run(ctx); err != nil {
			t.Fatalf("%v\n%s", err, out)
		}
		if !strings.Contains(out.String(), "✓ “"+short+"” is already set up to sync at ~/Vaults/N.") {
			t.Fatalf("output:\n%s", out)
		}
		askedNothing(t, hub, eng, 1)
	})
}

// The reverse: where the Hub has the whole name — a vault this build
// started — that is the vault, also beside one under the cut name. (A
// released VaultSync finds the whole-name vault too: it searches the name
// as typed as well.)
func TestIssue320_AVaultUnderTheWholeNameComesBeforeTheCutOne(t *testing.T) {
	eng := newFakeEngine(t)
	hub := newFakeHub(t, eng,
		pairing.VaultInfo{ID: "vs-aaaaaaaaaaaa", Label: issue320Earlier, Files: 3},
		pairing.VaultInfo{ID: "vs-bbbbbbbbbbbb", Label: issue320Whole, Files: 2})
	s, out := testSession(t, eng, hub, pairOptions{vault: issue320Whole, create: true, path: "~/Vaults/New"})
	s.opts.code = hub.code
	if err := os.MkdirAll(filepath.Join(s.env.home, "Vaults"), 0o755); err != nil {
		t.Fatal(err)
	}
	err := s.run(context.Background())
	if !strings.Contains(refusalText(err), "Your Hub already has a vault named “"+issue320Whole+"”. Download it") {
		t.Fatalf("%v\n%s", err, out)
	}
	if got := createsAsked(hub); len(got) != 0 || eng.folderCount() != 0 {
		t.Fatalf("the Hub was asked to start %q, or a folder was added", got)
	}
}

// A share the Hub already sends is finished without a code, and its label
// becomes the label of the folder added here — which is kept, not cut.
func TestIssue320_AShareFinishedLaterKeepsTheVaultsWholeName(t *testing.T) {
	const id = "vs-aaaaaaaaaaaa"
	eng := newFakeEngine(t)
	s, out := testSession(t, eng, nil, pairOptions{}, "y", "~/Vaults/Long")
	eng.mu.Lock()
	eng.devices = append(eng.devices, syncthing.DeviceConfig{DeviceID: testHubID, Name: "Test Hub"})
	eng.pending[id] = map[string]string{testHubID: issue320Whole}
	eng.mu.Unlock()
	if err := s.run(context.Background()); err != nil {
		t.Fatalf("%v\n%s", err, out)
	}
	eng.mu.Lock()
	var labels []string
	for _, f := range eng.folders {
		labels = append(labels, f.Label)
	}
	eng.mu.Unlock()
	if len(labels) != 1 || labels[0] != issue320Whole {
		t.Fatalf("the sync engine's folder: %q, want %q\n%s", labels, issue320Whole, out)
	}
	if !strings.Contains(out.String(), "✓ “"+issue320Whole+"” is set up to sync at ~/Vaults/Long.") {
		t.Fatalf("output:\n%s", out)
	}
}
