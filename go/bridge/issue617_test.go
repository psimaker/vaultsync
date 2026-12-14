package bridge

import (
	"encoding/json"
	"fmt"
	iofs "io/fs"
	"math/rand/v2"
	"os"
	"path"
	"path/filepath"
	"reflect"
	"runtime"
	"strings"
	"sync"
	"testing"
	"unicode"
	"unicode/utf8"

	"github.com/syncthing/syncthing/lib/fs"
	"github.com/syncthing/syncthing/lib/ignore"
	"golang.org/x/text/unicode/norm"
)

// "Always skip on this iPhone" wrote the note's path and
// <stem>.sync-conflict-* as filter lines, unanchored and unescaped: a name
// with pattern syntax filtered other notes or none, a root note's line
// filtered the same name in every subfolder, a name starting with #include
// stopped the folder, and the copies were removed by their names whether the
// filters ignored them or not, so the removal reached the other devices
// (#617, decision 108).

// issue617Folds is the platform's rule, which the assertions below follow:
// the filters of macOS, iOS and Windows fold case
// (lib/ignore/ignoreresult), those of Linux do not.
var issue617Folds = runtime.GOOS == "darwin" || runtime.GOOS == "ios" || runtime.GOOS == "windows"

// issue617Defaults are the app's silent defaults, which a vault's filters
// start with (SyncthingManager.defaultIgnorePatterns).
var issue617Defaults = []string{".Trash", ".obsidian/workspace.json", ".obsidian/workspace-mobile.json"}

// issue617Names are the names the report of #617 measured.
func issue617Names() []string {
	acute := string(rune(0xE9))
	combining := "e" + string(rune(0x301))
	return []string{
		"Plan.md", "Projects/Plan.md", "Plan [1].md", "Plan {a,b}.md", "Plan*.md", "Plan?.md",
		"Plan\\1.md", "!Plan.md", "(?d)Plan.md", "(?i)Plan.md", "#include Plan.md", "#escape Plan.md",
		"#include notes.md", " Plan.md", "Plan.md ", "Plan .md", "Makefile", "Plan.v2.final.md",
		"archive.tar.gz", "Caf" + acute + ".md", "Caf" + combining + ".md",
		"Plan.sync-conflict-20261201-101010-AAAAAAA.md", "Projects [2026]/Plan.md", ".obsidian/app.json",
	}
}

// issue617Copy names a conflict copy as Syncthing does (lib/model
// conflictName), at a fixed time.
func issue617Copy(name, id string) string {
	ext := filepath.Ext(name)
	return name[:len(name)-len(ext)] + ".sync-conflict-20261213-101500-" + id + ext
}

// issue617Matcher parses content as the engine parses .stignore.
func issue617Matcher(t *testing.T, content string) *ignore.Matcher {
	t.Helper()
	m := ignore.New(fs.NewFilesystem(fs.FilesystemTypeBasic, t.TempDir()))
	if err := m.Parse(strings.NewReader(content), ".stignore"); err != nil {
		t.Fatalf("the filters do not load: %v\n%q", err, content)
	}
	return m
}

// issue617Fold is how the platform's filters compare two names.
func issue617Fold(p string) string {
	if issue617Folds {
		return strings.ToLower(norm.NFD.String(p))
	}
	return norm.NFC.String(p)
}

// issue617Intended reports whether the skip of note is meant to filter p:
// the note, or a name in its directory made of the note's stem,
// ".sync-conflict-", anything, and the note's extension.
func issue617Intended(p, note string) bool {
	p, note = issue617Fold(p), issue617Fold(note)
	if p == note {
		return true
	}
	if path.Dir(p) != path.Dir(note) {
		return false
	}
	base, noteBase := path.Base(p), path.Base(note)
	ext := filepath.Ext(noteBase)
	prefix := noteBase[:len(noteBase)-len(ext)] + ".sync-conflict-"
	return len(base) >= len(prefix)+len(ext) && strings.HasPrefix(base, prefix) && strings.HasSuffix(base, ext)
}

// issue617SkipRaw runs the skip's two steps as the app does, the second with
// the first one's "added", and answers in the second one's form.
func issue617SkipRaw(folderID, note string) string {
	var write issue617WriteResult
	raw := SkipFileWriteFilters(folderID, note)
	if err := json.Unmarshal([]byte(raw), &write); err != nil {
		return raw
	}
	if write.Error != "" {
		data, _ := json.Marshal(issue151RemoveResult{Error: write.Error})
		return string(data)
	}
	added, _ := json.Marshal(write.Added)
	return SkipFileRemoveConflictCopies(folderID, note, string(added))
}

// issue617WriteResult is the answer of the skip's first step.
type issue617WriteResult struct {
	Added []string `json:"added"`
	Error string   `json:"error"`
}

// issue617Skip runs the skip for note and decodes its answer.
func issue617Skip(t *testing.T, folderID, note string) issue151RemoveResult {
	t.Helper()
	var result issue151RemoveResult
	raw := issue617SkipRaw(folderID, note)
	if err := json.Unmarshal([]byte(raw), &result); err != nil {
		t.Fatalf("the skip's answer does not decode: %v (raw %q)", err, raw)
	}
	return result
}

// The canary for a change of Syncthing's filter parser: the two lines of each
// measured name, after the app's defaults, load and filter the note and the
// names Syncthing gives its copies, and nothing else of a tree of names that
// share their characters. A bump of the engine re-runs it.
func TestIssue617_TheLinesFilterTheNoteAndItsCopiesOnly(t *testing.T) {
	names := issue617Names()
	tree := map[string]bool{}
	for _, n := range names {
		first := issue617Copy(n, "ABCDEFG")
		tree[n], tree[first], tree[issue617Copy(first, "HIJKLMN")] = true, true, true
	}
	for _, d := range []string{
		"Plan 1.md", "Plan a.md", "Plan b.md", "Plan1.md", "PlanX.md", "plan.md", "PLAN.md", "Plan 2.md",
		"Projects/Plan 1.md", "Archive/Plan.md", "Archive/Projects/Plan.md", "Projects 2/Plan.md", "projects/Plan.md",
		"Projects/Plan.sync-conflict-20261213-101500-ABCDEFG.md", "Plan.sync-conflict-notes.md",
		"Plan 1.sync-conflict-20261213-101500-ABCDEFG.md", "notes.md", "Notes/Makefile", "Cafe.md",
		"Sub/.obsidian/app.json",
	} {
		tree[d] = true
	}
	for _, note := range names {
		noteLine, copiesLine, ok := skipFilterLines(note)
		if !ok {
			t.Fatalf("skipFilterLines(%+q) refused", note)
		}
		lines := append(append([]string{}, issue617Defaults...), noteLine, copiesLine)
		m := issue617Matcher(t, ignoreFileContent(lines))
		for p := range tree {
			want := issue617Intended(p, note)
			if got := skipFilterIgnores(m, p); got != want {
				t.Errorf("the lines %+q, %+q for %+q filter %+q: %v, want %v", noteLine, copiesLine, note, p, got, want)
			}
		}
	}
}

// A path goes into two lines and comes back out of the first, for the measured
// names and three thousand drawn from a fixed seed, and no other line reads as
// a skip's. The lines filter the path and its copy, or, for a name that ends
// in whitespace, the check refuses the name: the glob library this build
// links does not match a class beside a character outside ASCII.
func TestIssue617_TheRecognizerReadsBackEveryLineTheSkipWrites(t *testing.T) {
	rng := rand.New(rand.NewPCG(617, 108))
	alphabet := []rune("aZ09 .-_!#()*?[]{}\\,^$|~@%&+=;'")
	// A tab, a no-break space, an e with acute, a combining acute, sharp s,
	// A with diaeresis, a CJK character, en quad (which decomposes), em
	// space, ideographic space, Kelvin sign.
	alphabet = append(alphabet, '\t', 0xA0, 0xE9, 0x301, 0xDF, 0xC4, 0x6587, 0x2000, 0x2003, 0x3000, 0x212A)
	names := issue617Names()
	for len(names) < 3000 {
		parts := make([]string, 1+rng.IntN(3))
		for i := range parts {
			for parts[i] == "" || parts[i] == "." || parts[i] == ".." {
				r := make([]rune, 1+rng.IntN(8))
				for j := range r {
					r[j] = alphabet[rng.IntN(len(alphabet))]
				}
				parts[i] = string(r)
			}
		}
		names = append(names, strings.Join(parts, "/"))
	}
	refusedNames := 0
	for _, p := range names {
		noteLine, copiesLine, ok := skipFilterLines(p)
		if !ok {
			t.Fatalf("skipFilterLines(%+q) refused", p)
		}
		var pair struct {
			Path   string `json:"path"`
			Copies string `json:"copies"`
		}
		raw := SkipFilterPairForLine(noteLine)
		if err := json.Unmarshal([]byte(raw), &pair); err != nil || pair.Path != p || pair.Copies != copiesLine {
			t.Fatalf("SkipFilterPairForLine(%+q) = %q, want the path %+q and %+q", noteLine, raw, p, copiesLine)
		}
		if got := SkipFilterPairForLine(copiesLine); got != "" {
			t.Errorf("SkipFilterPairForLine(the second line %+q) = %q, want none", copiesLine, got)
		}
		m := issue617Matcher(t, ignoreFileContent([]string{noteLine, copiesLine}))
		copyName := issue617Copy(p, "ABCDEFG")
		if skipFilterIgnores(m, p) && skipFilterIgnores(m, copyName) {
			continue
		}
		last, _ := utf8.DecodeLastRuneInString(p)
		if !unicode.IsSpace(last) {
			t.Errorf("the lines %+q, %+q do not filter %+q and its copy", noteLine, copiesLine, p)
			continue
		}
		// The check asks for the note and the copies the removal takes; a
		// name with no stem has none it takes.
		reach := []skipFilterEntry{{path: p, own: true, regular: true}, {path: copyName, own: true, regular: true}}
		lines := []string{noteLine, copiesLine}
		takes := isConflictCopyOf(path.Base(copyName), path.Base(p))
		want := ""
		if !skipFilterIgnores(m, p) || (takes && !skipFilterIgnores(m, copyName)) {
			want = skipFilterNameRefusal
			refusedNames++
		}
		if refusal := checkSkipFilter(fs.NewFilesystem(fs.FilesystemTypeBasic, t.TempDir()), lines, nil, lines, p, reach); refusal != want {
			t.Errorf("the lines %+q, %+q for %+q: the check answers %q, want %q", noteLine, copiesLine, p, refusal, want)
		}
	}
	t.Logf("%d of %d names refused: each ends in whitespace", refusedNames, len(names))

	for _, line := range []string{
		"", "/", "Plan.md", "Plan.sync-conflict-*", "/Plan [1].md", "/Plan.md ", "/Plan\\.md",
		"/Plan.md\\", "/Plan.md[", "!/Plan.md", "//Plan.md", "/Plan.sync-conflict-*.md", "/\xff.md",
	} {
		if got := SkipFilterPairForLine(line); got != "" {
			t.Errorf("SkipFilterPairForLine(%+q) = %q, want none", line, got)
		}
	}
	for _, p := range []string{"", ".", "..", "/Plan.md", "../Plan.md", "a/../Plan.md", "a//Plan.md", "a/", "./Plan.md", "Line\nBreak.md", "Return\r.md", "Bad\xff.md"} {
		if _, _, ok := skipFilterLines(p); ok {
			t.Errorf("skipFilterLines(%+q) wrote lines, want a refusal", p)
		}
	}
}

// issue617Entry is a directory entry for a listing the test makes up.
type issue617Entry struct {
	name string
	dir  bool
}

func (e issue617Entry) Name() string { return e.name }
func (e issue617Entry) IsDir() bool  { return e.dir }
func (e issue617Entry) Type() iofs.FileMode {
	if e.dir {
		return iofs.ModeDir
	}
	return 0
}
func (e issue617Entry) Info() (iofs.FileInfo, error) { return nil, iofs.ErrInvalid }

// issue617Check runs the skip's check for note over a made-up folder.
func issue617Check(t *testing.T, note string, listing map[string][]issue617Entry) string {
	t.Helper()
	noteDir := path.Dir(note)
	if noteDir == "." {
		noteDir = ""
	}
	reach, err := skipFilterReach(noteDir, func(rel string) ([]os.DirEntry, error) {
		var entries []os.DirEntry
		for _, e := range listing[rel] {
			entries = append(entries, e)
		}
		return entries, nil
	})
	if err != nil {
		t.Fatalf("skipFilterReach: %v", err)
	}
	noteLine, copiesLine, _ := skipFilterLines(note)
	current := []string{"kept-rule"}
	next := []string{"kept-rule", noteLine, copiesLine}
	refusal := checkSkipFilter(fs.NewFilesystem(fs.FilesystemTypeBasic, t.TempDir()), []string{noteLine, copiesLine}, current, next, note, reach)
	return refusal
}

// Where the platform's filters fold case, a name that differs from the note's
// only in case is filtered too: on a file system that keeps both, as iOS's
// does, the skip is refused, for a name beside the note and for a directory
// on the way to it. Where the filters do not fold case, nothing is refused.
func TestIssue617_TheCheckRefusesWhatTheFiltersFoldIntoTheNote(t *testing.T) {
	const copyName = "Note.sync-conflict-20261213-101500-ABCDEFG.md"
	want := ""
	if issue617Folds {
		want = skipFilterWiderRefusal
	}

	beside := map[string][]issue617Entry{"": {{name: "Note.md"}, {name: "note.md"}, {name: copyName}}}
	if got := issue617Check(t, "Note.md", beside); got != want {
		t.Errorf("a name beside the note that differs in case: refusal %q, want %q", got, want)
	}

	onTheWay := map[string][]issue617Entry{
		"":         {{name: "Projects", dir: true}, {name: "projects", dir: true}},
		"Projects": {{name: "Plan.md"}, {name: "Plan.sync-conflict-20261213-101500-ABCDEFG.md"}},
		"projects": {{name: "Plan.md"}},
	}
	if got := issue617Check(t, "Projects/Plan.md", onTheWay); got != want {
		t.Errorf("a directory on the way that differs in case: refusal %q, want %q", got, want)
	}

	for what, listing := range map[string]map[string][]issue617Entry{
		"the note and its copy":     {"": {{name: "Note.md"}, {name: copyName}}},
		"a sibling of another name": {"": {{name: "Note.md"}, {name: "Notes.md"}, {name: "Note 1.md"}}},
	} {
		if got := issue617Check(t, "Note.md", listing); got != "" {
			t.Errorf("%s: refusal %q, want none", what, got)
		}
	}
	notOwn := map[string][]issue617Entry{
		"":         {{name: "Projects", dir: true}},
		"Projects": {{name: "Plan.md"}},
	}
	if got := issue617Check(t, "Projects/Plan.md", notOwn); got != "" {
		t.Errorf("a note in a subfolder: refusal %q, want none", got)
	}
}

// The removal takes only the copies the skip listed: those its filters
// ignore, at its first look.
func TestIssue617_TheRemovalTakesOnlyTheListedCopies(t *testing.T) {
	dir := t.TempDir()
	const note = "Note.md"
	first, second := issue617Copy(note, "ABCDEFG"), issue617Copy(note, "HIJKLMN")
	for _, name := range []string{note, first, second} {
		issue151Write(t, filepath.Join(dir, name), name)
	}
	root, err := os.OpenRoot(dir)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	ops := systemConflictCopyOperations(root)
	ops.listed = func(name string) bool { return name == first }
	if removed, answer := removeConflictCopies(note, ops); removed != 1 || answer != "" {
		t.Errorf("removeConflictCopies = %d, %q; want 1 removed", removed, answer)
	}
	issue144AssertPathMissing(t, filepath.Join(dir, first))
	issue144AssertFileBytes(t, filepath.Join(dir, second), []byte(second))
	issue144AssertFileBytes(t, filepath.Join(dir, note), []byte(note))
}

// issue617FilterBytes returns the folder's .stignore as it lies on disk.
func issue617FilterBytes(t *testing.T, folder string) string {
	t.Helper()
	data, err := os.ReadFile(filepath.Join(folder, ".stignore"))
	if err != nil {
		t.Fatalf("read the filters: %v", err)
	}
	return string(data)
}

func TestIssue617_TheSkipFiltersAndRemovesOnlyTheNotesOwn(t *testing.T) {
	base := issue151Engine(t)

	t.Run("a name with pattern characters", func(t *testing.T) {
		const folderID = "issue617brackets"
		folder := issue151Folder(t, base, folderID)
		const note = "Plan [1].md"
		kept := []string{issue617Copy("Plan 1.md", "ABCDEFG"), "Plan 1.md", "Projects/" + note, "Projects/" + issue617Copy(note, "ABCDEFG")}
		for _, name := range append([]string{note, issue617Copy(note, "ABCDEFG")}, kept...) {
			issue151Write(t, filepath.Join(folder, filepath.FromSlash(name)), name)
		}
		issue604SetFilters(t, folderID, "kept-rule")
		if got := issue617Skip(t, folderID, note); got.Error != "" || got.Removed != 1 {
			t.Fatalf("skip = %+v, want its one copy removed", got)
		}
		want := []string{"kept-rule", "/Plan \\[1\\].md", "/Plan \\[1\\].sync-conflict-*.md"}
		if got := issue604Filters(t, folderID); !reflect.DeepEqual(got, want) {
			t.Errorf("filters = %q, want %q", got, want)
		}
		// The check parsed this very content.
		if got := issue617FilterBytes(t, folder); got != ignoreFileContent(want) {
			t.Errorf("the filters on disk = %q, want %q", got, ignoreFileContent(want))
		}
		issue144AssertPathMissing(t, filepath.Join(folder, issue617Copy(note, "ABCDEFG")))
		issue144AssertFileBytes(t, filepath.Join(folder, note), []byte(note))
		for _, name := range kept {
			issue144AssertFileBytes(t, filepath.Join(folder, filepath.FromSlash(name)), []byte(name))
		}
		if msg := RescanFolder(folderID); msg != "" {
			t.Errorf("RescanFolder = %q, want the folder scanned", msg)
		}
	})

	t.Run("a root note named like a directive", func(t *testing.T) {
		const folderID = "issue617directive"
		folder := issue151Folder(t, base, folderID)
		const note = "#include notes.md"
		for _, name := range []string{note, issue617Copy(note, "ABCDEFG")} {
			issue151Write(t, filepath.Join(folder, name), name)
		}
		issue604SetFilters(t, folderID, "kept-rule")
		if got := issue617Skip(t, folderID, note); got.Error != "" || got.Removed != 1 {
			t.Fatalf("skip = %+v, want its one copy removed", got)
		}
		// The engine still loads the filters: a scan of a folder whose
		// filters do not load fails.
		if msg := RescanFolder(folderID); msg != "" {
			t.Errorf("RescanFolder = %q, want the folder scanned", msg)
		}
	})

	t.Run("a name that ends in a space", func(t *testing.T) {
		const folderID = "issue617space"
		folder := issue151Folder(t, base, folderID)
		const note, other = "Plan.md ", "Plan.md"
		for _, name := range []string{note, issue617Copy(note, "ABCDEFG"), other, issue617Copy(other, "ABCDEFG")} {
			issue151Write(t, filepath.Join(folder, name), name)
		}
		issue604SetFilters(t, folderID, "kept-rule")
		if got := issue617Skip(t, folderID, note); got.Error != "" || got.Removed != 1 {
			t.Fatalf("skip = %+v, want its one copy removed", got)
		}
		want := []string{"kept-rule", "/Plan.md[ ]", "/Plan.sync-conflict-*.md[ ]"}
		if got := issue604Filters(t, folderID); !reflect.DeepEqual(got, want) {
			t.Errorf("filters = %q, want %q", got, want)
		}
		issue144AssertPathMissing(t, filepath.Join(folder, issue617Copy(note, "ABCDEFG")))
		issue144AssertFileBytes(t, filepath.Join(folder, issue617Copy(other, "ABCDEFG")), []byte(issue617Copy(other, "ABCDEFG")))
	})
}

func TestIssue617_TheSkipRefusesWhatItCannotFilterExactly(t *testing.T) {
	base := issue151Engine(t)

	// refused sets the filters, makes the files, runs the skip and checks
	// that it answers want and changes nothing.
	refused := func(t *testing.T, folderID, note string, filters, files []string, want string) {
		t.Helper()
		folder := issue151Folder(t, base, folderID)
		for _, name := range files {
			if strings.HasSuffix(name, "/") {
				if err := os.MkdirAll(filepath.Join(folder, name), 0o700); err != nil {
					t.Fatal(err)
				}
				continue
			}
			issue151Write(t, filepath.Join(folder, name), name)
		}
		issue604SetFilters(t, folderID, filters...)
		before := issue604FilterFile(t, folder)
		if got := issue617Skip(t, folderID, note); got.Error != want || got.Removed != 0 {
			t.Errorf("skip = %+v, want the refusal %q with nothing removed", got, want)
		}
		if !os.SameFile(before, issue604FilterFile(t, folder)) {
			t.Errorf("the filters were written")
		}
		if got := issue604Filters(t, folderID); !reflect.DeepEqual(got, filters) {
			t.Errorf("filters = %q, want them as they were", got)
		}
		for _, name := range files {
			if !strings.HasSuffix(name, "/") {
				issue144AssertFileBytes(t, filepath.Join(folder, name), []byte(name))
			}
		}
	}

	t.Run("a line break in the name", func(t *testing.T) {
		const note = "Line\nBreak.md"
		refused(t, "issue617linebreak", note, []string{"kept-rule"}, []string{note, issue617Copy(note, "ABCDEFG")}, skipFilterNameRefusal)
	})
	t.Run("a name the filters cannot match", func(t *testing.T) {
		// A non-breaking space at the end of the name needs a class, which
		// the glob library this build links does not match outside ASCII.
		note := "Note.md" + string(rune(0xA0))
		refused(t, "issue617nbsp", note, []string{"kept-rule"}, []string{note, issue617Copy(note, "ABCDEFG")}, skipFilterNameRefusal)
	})
	t.Run("an earlier line that keeps the note", func(t *testing.T) {
		refused(t, "issue617keepsnote", "Note.md", []string{"!Note.md"}, []string{"Note.md", issue617Copy("Note.md", "ABCDEFG")}, skipFilterKeepsRefusal)
	})
	t.Run("an earlier line that keeps the copies", func(t *testing.T) {
		refused(t, "issue617keepscopy", "Note.md", []string{"!*.sync-conflict-*"}, []string{"Note.md", issue617Copy("Note.md", "ABCDEFG")}, skipFilterKeepsRefusal)
	})
	t.Run("another escape character", func(t *testing.T) {
		const note = "a|b.md"
		refused(t, "issue617escape", note, []string{"#escape=|"}, []string{note, issue617Copy(note, "ABCDEFG")}, skipFilterKeepsRefusal)
	})
	t.Run("another escape character that frees a wildcard", func(t *testing.T) {
		// Under #escape=| the line /x|\*y.md reads /x\|*y.md: the star is a
		// wildcard again, and nothing else in the directory shows it.
		const note = "x|*y.md"
		refused(t, "issue617escapestar", note, []string{"#escape=|"}, []string{note}, skipFilterKeepsRefusal)
	})
	t.Run("filters that do not load", func(t *testing.T) {
		refused(t, "issue617include", "Note.md", []string{"#include missing.txt"}, []string{"Note.md", issue617Copy("Note.md", "ABCDEFG")}, skipFilterParseRefusal)
	})
	t.Run("a file that only shares the copies' start", func(t *testing.T) {
		refused(t, "issue617prefix", "Note.md", []string{"kept-rule"}, []string{"Note.md", issue617Copy("Note.md", "ABCDEFG"), "Note.sync-conflict-notes.md"}, skipFilterWiderRefusal)
	})
	t.Run("a directory under a copy's name", func(t *testing.T) {
		refused(t, "issue617copydir", "Note.md", []string{"kept-rule"}, []string{"Note.md", issue617Copy("Note.md", "HIJKLMN") + "/"}, skipFilterWiderRefusal)
	})

	t.Run("a name that differs only in case on a file system that keeps both", func(t *testing.T) {
		const folderID = "issue617case"
		folder := issue151Folder(t, base, folderID)
		issue151Write(t, filepath.Join(folder, "Note.md"), "Note.md")
		if _, err := os.Lstat(filepath.Join(folder, "note.md")); err == nil {
			t.Skip("this file system folds case: the check is held by TestIssue617_TheCheckRefusesWhatTheFiltersFoldIntoTheNote")
		}
		issue151Write(t, filepath.Join(folder, "note.md"), "note.md")
		issue604SetFilters(t, folderID, "kept-rule")
		got := issue617Skip(t, folderID, "Note.md")
		if issue617Folds {
			if got.Error != skipFilterWiderRefusal {
				t.Errorf("skip = %+v, want the refusal %q", got, skipFilterWiderRefusal)
			}
			return
		}
		if got.Error != "" {
			t.Fatalf("skip = %+v, want it done", got)
		}
		m := issue617Matcher(t, issue617FilterBytes(t, folder))
		if !skipFilterIgnores(m, "Note.md") || skipFilterIgnores(m, "note.md") {
			t.Errorf("the filters do not take the note alone")
		}
	})
}

// The skip's check and write are one step to the bridge's other filter
// writes: a merge of defaults that runs at the same time loses no line and
// leaves no line of the skip out.
func TestIssue617_NoFilterWriteOfTheBridgeComesBetweenTheCheckAndTheWrite(t *testing.T) {
	base := issue151Engine(t)
	const folderID = "issue617race"
	folder := issue151Folder(t, base, folderID)
	issue604SetFilters(t, folderID, "kept-rule")
	for round := 0; round < 20; round++ {
		note := fmt.Sprintf("note-%d.md", round)
		custom := fmt.Sprintf("custom-%d", round)
		issue151Write(t, filepath.Join(folder, note), note)
		var wg sync.WaitGroup
		var raw, merged string
		wg.Add(2)
		go func() {
			defer wg.Done()
			raw = SkipFileWriteFilters(folderID, note)
		}()
		go func() {
			defer wg.Done()
			merged = EnsureDefaultIgnores(folderID, "[\""+custom+"\"]")
		}()
		wg.Wait()
		var skip issue617WriteResult
		if err := json.Unmarshal([]byte(raw), &skip); err != nil || skip.Error != "" {
			t.Fatalf("round %d: skip = %q", round, raw)
		}
		if merged != "" {
			t.Fatalf("round %d: EnsureDefaultIgnores = %q", round, merged)
		}
		noteLine, _, _ := skipFilterLines(note)
		lines := issue604Filters(t, folderID)
		if !strings.Contains(strings.Join(lines, "\n")+"\n", "\n"+noteLine+"\n") || !strings.Contains(strings.Join(lines, "\n")+"\n", "\n"+custom+"\n") {
			t.Fatalf("round %d: filters = %q, want the skip's line %q and %q", round, lines, noteLine, custom)
		}
	}
}
