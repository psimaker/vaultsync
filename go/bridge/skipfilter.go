// "Always skip on this iPhone": the two filter lines it adds, the check they
// pass before they are written, and the bridge's lock for every write of a
// folder's .stignore (#617, decision 108).

package bridge

import (
	"encoding/json"
	"os"
	"path"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"unicode"
	"unicode/utf8"

	"github.com/syncthing/syncthing/lib/fs"
	"github.com/syncthing/syncthing/lib/ignore"
	"golang.org/x/text/unicode/norm"
)

// ignoresMu serialises every write of a folder's .stignore the bridge makes:
// SetFolderIgnores, EnsureDefaultIgnores and SkipFileAndRemoveConflictCopies
// each hold it from their read of the file to their write. The skip's check
// and its write are therefore one step to every other filter write of the
// bridge. It is taken before mu and never while mu is held.
var ignoresMu sync.Mutex

// The skip's refusals. Each is compared by the app as a whole text, and none
// carries a path or a name. The skip refused with one of them wrote nothing
// and removed nothing.
const (
	// No filter line names the note's path: it holds a line break or is not
	// valid UTF-8, or Syncthing's matcher does not match the two lines alone
	// to the note and its copies (the glob library this build links does
	// not match a class beside a character outside ASCII, which a name that
	// ends in whitespace needs).
	skipFilterNameRefusal = "the note's name cannot be written as a filter"
	// The filters with the two lines do not load: the engine would stop the
	// folder.
	skipFilterParseRefusal = "the filters do not load with the skip's lines"
	// An earlier line, which wins, keeps the note or a copy the skip would
	// remove syncing.
	skipFilterKeepsRefusal = "an earlier filter keeps the note or a copy syncing"
	// The two lines would also filter another entry the filters do not
	// filter now.
	skipFilterWiderRefusal = "the skip's lines would filter other files too"
)

// skipFilterSpecial are the characters Syncthing's filter parser reads as
// pattern syntax inside a line; each is written behind the escape character.
const skipFilterSpecial = "\\*?[]{}"

// skipFilterLines returns the two lines the skip adds for the note at notePath
// (slash-separated, relative to the folder's root): one for the note and one
// for its conflict copies, which Syncthing names <stem>.sync-conflict-<date>-
// <time>-<device><ext>, with the extension cut as filepath.Ext cuts it. Both
// are anchored at the folder's root ("/"), so they never match in another
// directory, and every character of the name is a literal (skipFilterEscape).
// ok is false for a path no line can name: one that is not a clean relative
// path, one with a line break, or one that is not valid UTF-8.
func skipFilterLines(notePath string) (note, copies string, ok bool) {
	if notePath == "" || notePath == "." || strings.HasPrefix(notePath, "/") || path.Clean(notePath) != notePath ||
		strings.HasPrefix(notePath, "../") || notePath == ".." ||
		!utf8.ValidString(notePath) || strings.ContainsAny(notePath, "\r\n") {
		return "", "", false
	}
	ext := filepath.Ext(notePath)
	stem := notePath[:len(notePath)-len(ext)]
	note = skipFilterProtectEnd("/" + skipFilterEscape(notePath))
	copies = skipFilterProtectEnd("/" + skipFilterEscape(stem) + ".sync-conflict-*" + skipFilterEscape(ext))
	return note, copies, true
}

// skipFilterEscape writes each pattern character of s behind the escape
// character, the backslash, which Syncthing reads unless the filters set
// another with #escape (then the check refuses).
func skipFilterEscape(s string) string {
	var b strings.Builder
	for _, r := range s {
		if strings.ContainsRune(skipFilterSpecial, r) {
			b.WriteByte('\\')
		}
		b.WriteRune(r)
	}
	return b.String()
}

// skipFilterProtectEnd writes whitespace at the end of a line as a class of
// that one character: the parser trims each line's whitespace, and a name
// that ends in a space would otherwise lose it.
func skipFilterProtectEnd(line string) string {
	kept := strings.TrimRightFunc(line, unicode.IsSpace)
	var b strings.Builder
	b.WriteString(kept)
	for _, r := range line[len(kept):] {
		b.WriteByte('[')
		b.WriteRune(r)
		b.WriteByte(']')
	}
	return b.String()
}

// skipFilterPathOf reads back the note's path from a line skipFilterLines
// built. It accepts more than the encoder writes; skipFilterPair keeps only a
// line that the encoder gives byte for byte.
func skipFilterPathOf(line string) (string, bool) {
	rest, ok := strings.CutPrefix(line, "/")
	if !ok {
		return "", false
	}
	runes := []rune(rest)
	var b strings.Builder
	for i := 0; i < len(runes); i++ {
		switch runes[i] {
		case '\\':
			if i+1 == len(runes) {
				return "", false
			}
			i++
		case '[':
			if i+2 >= len(runes) || runes[i+2] != ']' {
				return "", false
			}
			i++
			b.WriteRune(runes[i])
			i++
			continue
		}
		b.WriteRune(runes[i])
	}
	return b.String(), true
}

// skipFilterPair answers, for a filter line, the note's path and the second
// line when the line is exactly the first line skipFilterLines builds for
// that path; ok is false for every other line.
func skipFilterPair(line string) (notePath, copies string, ok bool) {
	notePath, ok = skipFilterPathOf(line)
	if !ok {
		return "", "", false
	}
	note, copies, ok := skipFilterLines(notePath)
	if !ok || note != line {
		return "", "", false
	}
	return notePath, copies, true
}

// SkipFilterPairForLine lets Sync Filters show the skip's two lines as one
// entry: for a line that is exactly the first line the skip writes, it
// answers {"path": the note's path, "copies": the second line the skip writes
// with it}; for any other line, "". It reads nothing and takes no lock.
func SkipFilterPairForLine(line string) string {
	notePath, copies, ok := skipFilterPair(line)
	if !ok {
		return ""
	}
	data, err := json.Marshal(struct {
		Path   string `json:"path"`
		Copies string `json:"copies"`
	}{notePath, copies})
	if err != nil {
		return ""
	}
	return string(data)
}

// ignoreFileContent is the content WriteIgnores gives .stignore for lines
// (each line and a line feed; the bridge does not run on Windows, where the
// engine would write a carriage return too).
func ignoreFileContent(lines []string) string {
	if len(lines) == 0 {
		return ""
	}
	return strings.Join(lines, "\n") + "\n"
}

// skipFilterEntry is one entry the skip's lines can reach.
type skipFilterEntry struct {
	// path is folder-relative and slash-separated.
	path string
	// own is true for an entry of the note's own directory.
	own bool
	// regular is the entry's type as the directory read gives it.
	regular bool
}

// skipFilterReach lists the entries whose filtering the skip's two lines can
// change: those of the note's directory, and those of every directory whose
// path differs from it only in case or Unicode normalization, which the
// filters of macOS and iOS do not tell apart. listDir lists one directory by
// its folder-relative path ("" is the folder's root).
func skipFilterReach(noteDir string, listDir func(rel string) ([]os.DirEntry, error)) ([]skipFilterEntry, error) {
	dirs := []string{""}
	if noteDir != "" {
		for _, part := range strings.Split(noteDir, "/") {
			var next []string
			for _, dir := range dirs {
				entries, err := listDir(dir)
				if err != nil {
					return nil, err
				}
				for _, e := range entries {
					if e.IsDir() && skipFilterSameUnderFold(e.Name(), part) {
						next = append(next, path.Join(dir, e.Name()))
					}
				}
			}
			dirs = next
		}
	}
	var reach []skipFilterEntry
	for _, dir := range dirs {
		entries, err := listDir(dir)
		if err != nil {
			return nil, err
		}
		for _, e := range entries {
			reach = append(reach, skipFilterEntry{
				path:    path.Join(dir, e.Name()),
				own:     dir == noteDir,
				regular: e.Type().IsRegular(),
			})
		}
	}
	return reach, nil
}

// skipFilterSameUnderFold reports whether the filters of a platform that
// folds case can take two names for one: the matcher's own rule on macOS and
// iOS (decomposed, then strings.ToLower), and Unicode's simple case folding
// beside it. A wider rule only adds entries to the check.
func skipFilterSameUnderFold(a, b string) bool {
	a, b = norm.NFD.String(a), norm.NFD.String(b)
	return strings.ToLower(a) == strings.ToLower(b) || strings.EqualFold(a, b)
}

// skipFilterMatcher parses content as the engine parses .stignore, with the
// folder's file system for #include. A nil answer is a parse error.
func skipFilterMatcher(fsys fs.Filesystem, content string) *ignore.Matcher {
	m := ignore.New(fsys)
	if err := m.Parse(strings.NewReader(content), ".stignore"); err != nil {
		return nil
	}
	return m
}

// skipFilterIgnores reports whether m ignores the folder-relative path, given
// in the form the engine's scan gives it to the matcher: decomposed on macOS
// and iOS, composed elsewhere (lib/scanner normalizePath).
func skipFilterIgnores(m *ignore.Matcher, rel string) bool {
	if runtime.GOOS == "darwin" || runtime.GOOS == "ios" {
		rel = norm.NFD.String(rel)
	} else {
		rel = norm.NFC.String(rel)
	}
	return m.Match(rel).IsIgnored()
}

// checkSkipFilter parses the skip's two lines alone (own), the filters as
// they are (current) and as the skip writes them (next, the very content the
// write gives the file). It answers "" when own and next ignore the note and
// each regular file in its directory that is by its name a conflict copy of
// the note, next loads, and next ignores no other entry in reach that current
// does not. Otherwise it answers the refusal. ignored reports what next
// ignores; it is nil with a refusal.
func checkSkipFilter(fsys fs.Filesystem, own, current, next []string, notePath string, reach []skipFilterEntry) (ignored func(rel string) bool, refusal string) {
	base := path.Base(notePath)
	var copies []string
	for _, e := range reach {
		if e.own && e.regular && isConflictCopyOf(path.Base(e.path), base) {
			copies = append(copies, e.path)
		}
	}
	takesAll := func(m *ignore.Matcher) bool {
		if !skipFilterIgnores(m, notePath) {
			return false
		}
		for _, c := range copies {
			if !skipFilterIgnores(m, c) {
				return false
			}
		}
		return true
	}

	if m := skipFilterMatcher(fsys, ignoreFileContent(own)); m == nil || !takesAll(m) {
		return nil, skipFilterNameRefusal
	}
	before := skipFilterMatcher(fsys, ignoreFileContent(current))
	after := skipFilterMatcher(fsys, ignoreFileContent(next))
	if before == nil || after == nil {
		return nil, skipFilterParseRefusal
	}
	if !takesAll(after) {
		return nil, skipFilterKeepsRefusal
	}
	for _, e := range reach {
		if skipFilterIgnores(before, e.path) || !skipFilterIgnores(after, e.path) {
			continue
		}
		intended := e.own && (path.Base(e.path) == base ||
			(e.regular && isConflictCopyOf(path.Base(e.path), base)))
		if !intended {
			return nil, skipFilterWiderRefusal
		}
	}
	return func(rel string) bool { return skipFilterIgnores(after, rel) }, ""
}

// listFolderDirectory lists the directory at the folder-relative rel inside
// root, through directories only (openDirectoryIn), never through a link.
func listFolderDirectory(root *os.Root, rel string) ([]os.DirEntry, error) {
	if rel == "" {
		return readDirectoryIn(root)
	}
	dir := root
	for _, part := range strings.Split(rel, "/") {
		sub, err := openDirectoryIn(dir, part)
		if dir != root {
			dir.Close()
		}
		if err != nil {
			return nil, err
		}
		dir = sub
	}
	defer dir.Close()
	return readDirectoryIn(dir)
}
