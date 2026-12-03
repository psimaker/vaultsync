// Where a folder's path leads: the overlap floor and the selected folder's
// direct subfolder judge a path by its text, by where it leads and by the
// file number of its directory (#441, decision 102).
package bridge

import (
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"strings"

	"golang.org/x/text/unicode/norm"
)

// resolveByWalk names an existing directory as the system does, asking each
// element of its path in turn. It is the way on every system, and on Darwin
// the way where the handle gives no answer. A variable, so that a test can
// refuse it the way a sandbox might.
var resolveByWalk = filepath.EvalSymlinks

// The overlap floor's three texts (decision 001); the Swift layers and the
// tests match them.
const (
	overlapSame   = "another folder already syncs to this path"
	overlapInside = "this path is inside a directory another folder already syncs"
	overlapAround = "another folder already syncs a directory inside this path"
)

// foldPath is the form two paths are compared in: cleaned, in lower case and
// in Unicode NFC. Lowercasing and NFC refuse more on a volume that tells
// case or normalization apart, never less: two spellings that were equal
// stay equal, and a prefix up to a separator stays one.
func foldPath(path string) string {
	return norm.NFC.String(strings.ToLower(filepath.Clean(path)))
}

// overlapByText compares two folded paths: the same, the candidate inside
// the existing one, or around it. The prefix checks are boundary-aware, so
// "/VaultA" never matches "/VaultAx".
func overlapByText(existing, candidate string) string {
	sep := string(filepath.Separator)
	switch {
	case existing == candidate:
		return overlapSame
	case strings.HasPrefix(candidate, existing+sep):
		return overlapInside
	case strings.HasPrefix(existing, candidate+sep):
		return overlapAround
	}
	return ""
}

// resolvedThrough resolves path through its nearest existing directory: the
// part that exists is named as resolve names it, the part that does not
// (a new share's folder, a folder whose directory is gone) is appended as
// spelled. A path that cannot be read gives no answer — permission refused,
// a loop of links, a link that leads nowhere, a file in a directory's
// place — and the text decides for it (decision 102).
func resolvedThrough(path string, resolve func(string) (string, error)) (string, bool) {
	p := filepath.Clean(path)
	var missing []string
	for {
		_, err := os.Lstat(p)
		if err == nil {
			break
		}
		if !errors.Is(err, fs.ErrNotExist) {
			return "", false
		}
		parent := filepath.Dir(p)
		if parent == p {
			return "", false
		}
		missing = append(missing, filepath.Base(p))
		p = parent
	}
	if info, err := os.Stat(p); err != nil || !info.IsDir() {
		return "", false
	}
	resolved, err := resolve(p)
	if err != nil || resolved == "" {
		return "", false
	}
	for i := len(missing) - 1; i >= 0; i-- {
		resolved = filepath.Join(resolved, missing[i])
	}
	return resolved, true
}

// resolvedPair resolves both paths of one comparison the same way: by the
// handle where it answers for both, otherwise by the walk where that answers
// for both. Two forms are never mixed, and a path is never compared resolved
// against one as given (decision 102).
func resolvedPair(a, b string) (string, string, bool) {
	if handleResolution {
		if ra, ok := resolvedThrough(a, resolveByHandle); ok {
			if rb, ok := resolvedThrough(b, resolveByHandle); ok {
				return ra, rb, true
			}
		}
	}
	ra, ok := resolvedThrough(a, resolveByWalk)
	if !ok {
		return "", "", false
	}
	rb, ok := resolvedThrough(b, resolveByWalk)
	if !ok {
		return "", "", false
	}
	return ra, rb, true
}

// existingDirectory reports the directory at path, following every link on
// the way, or false where there is none or it cannot be read.
func existingDirectory(path string) (os.FileInfo, bool) {
	info, err := os.Stat(path)
	if err != nil || !info.IsDir() {
		return nil, false
	}
	return info, true
}

// passesThrough reports whether a directory that path's spelling passes
// through above it is dir, by device and file number. A directory that
// cannot be read gives no answer, and the walk goes on above it.
func passesThrough(path string, dir os.FileInfo) bool {
	p := filepath.Clean(path)
	for {
		parent := filepath.Dir(p)
		if parent == p {
			return false
		}
		p = parent
		if info, ok := existingDirectory(p); ok && os.SameFile(info, dir) {
			return true
		}
	}
}

// overlapByFileNumber compares the directories the two paths name where they
// exist. A volume that takes two names for one directory answers with one
// file number for both, and the kernel follows every link on the way. A
// folder whose directory is gone has no file number: its nearest parent is
// never taken in its place.
func overlapByFileNumber(existing, candidate string) string {
	e, eExists := existingDirectory(existing)
	c, cExists := existingDirectory(candidate)
	switch {
	case eExists && cExists && os.SameFile(e, c):
		return overlapSame
	case eExists && passesThrough(candidate, e):
		return overlapInside
	case cExists && passesThrough(existing, c):
		return overlapAround
	}
	return ""
}
