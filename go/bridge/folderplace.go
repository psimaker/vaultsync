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

// maxClimb bounds the climb from a directory to the ones above it, which runs
// under the bridge's lock. No path the app gives is that deep.
const maxClimb = 64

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
	nearest, missing, ok := nearestExisting(path)
	if !ok {
		return "", false
	}
	if _, ok := existingDirectory(nearest); !ok {
		return "", false
	}
	resolved, err := resolve(nearest)
	if err != nil || resolved == "" {
		return "", false
	}
	for i := len(missing) - 1; i >= 0; i-- {
		resolved = filepath.Join(resolved, missing[i])
	}
	return resolved, true
}

// nearestExisting climbs path's spelling to the nearest element that is
// there, a link that leads nowhere included, and lists the names below it
// that are not, last first. Any answer but "not there" ends the climb with
// no answer.
func nearestExisting(path string) (string, []string, bool) {
	p := filepath.Clean(path)
	var missing []string
	for {
		_, err := os.Lstat(p)
		if err == nil {
			return p, missing, true
		}
		if !errors.Is(err, fs.ErrNotExist) {
			return "", nil, false
		}
		parent := filepath.Dir(p)
		if parent == p {
			return "", nil, false
		}
		missing = append(missing, filepath.Base(p))
		p = parent
	}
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

// lookup is one answer of a place, asked for once.
type lookup struct {
	asked bool
	path  string
	ok    bool
}

// place is what the floor reads of one path, each part once and only when a
// verdict asks for it. The new path of an add, an accept or a repair is one
// place for the whole call, so it is looked up once, not once for each
// configured folder it is compared with, and every comparison sees it the
// same way.
type place struct {
	path   string // cleaned
	text   string // folded
	abs    bool
	handle lookup
	walk   lookup

	dirAsked   bool
	dir        os.FileInfo
	aboveAsked bool
	above      []os.FileInfo
}

func newPlace(path string) *place {
	p := filepath.Clean(path)
	return &place{path: p, text: foldPath(p), abs: filepath.IsAbs(p)}
}

// resolved is where the place leads by the handle or by the walk.
func (p *place) resolved(byHandle bool) (string, bool) {
	l, resolve := &p.walk, resolveByWalk
	if byHandle {
		l, resolve = &p.handle, resolveByHandle
	}
	if !l.asked {
		l.path, l.ok = resolvedThrough(p.path, resolve)
		l.asked = true
	}
	return l.path, l.ok
}

// directory is the directory the place names, where there is one.
func (p *place) directory() (os.FileInfo, bool) {
	if !p.dirAsked {
		p.dir, _ = existingDirectory(p.path)
		p.dirAsked = true
	}
	return p.dir, p.dir != nil
}

// directoriesAbove lists the directories that hold where the place leads:
// each one its spelling passes through, links followed at each step, and
// each one the kernel climbs to from where it leads — from its directory, or
// for a path whose last part is not there yet from its nearest existing
// directory. The climb asks for ".." (built by hand: filepath.Join would
// clean it away), so a link in the path's place is followed first. A
// directory that cannot be read gives no answer and ends the climb.
func (p *place) directoriesAbove() []os.FileInfo {
	if p.aboveAsked {
		return p.above
	}
	p.aboveAsked = true
	for q := p.path; ; {
		parent := filepath.Dir(q)
		if parent == q {
			break
		}
		q = parent
		if info, ok := existingDirectory(q); ok {
			p.above = append(p.above, info)
		}
	}
	from, missing, ok := nearestExisting(p.path)
	if !ok {
		return p.above
	}
	prev, ok := existingDirectory(from)
	if !ok {
		return p.above
	}
	if len(missing) > 0 {
		p.above = append(p.above, prev)
	}
	sep := string(filepath.Separator)
	up := strings.TrimSuffix(from, sep)
	for i := 0; i < maxClimb; i++ {
		up += sep + ".."
		info, ok := existingDirectory(up)
		if !ok || os.SameFile(info, prev) {
			break
		}
		p.above = append(p.above, info)
		prev = info
	}
	return p.above
}

// holds reports whether dir is one of the directories in above.
func holds(above []os.FileInfo, dir os.FileInfo) bool {
	for _, info := range above {
		if os.SameFile(info, dir) {
			return true
		}
	}
	return false
}

// resolvedPair resolves both places of one comparison the same way: by the
// handle where it answers for both, otherwise by the walk where that answers
// for both. Two forms are never mixed, and a path is never compared resolved
// against one as given (decision 102).
func resolvedPair(a, b *place) (string, string, bool) {
	if handleResolution {
		if ra, ok := a.resolved(true); ok {
			if rb, ok := b.resolved(true); ok {
				return ra, rb, true
			}
		}
	}
	ra, ok := a.resolved(false)
	if !ok {
		return "", "", false
	}
	rb, ok := b.resolved(false)
	if !ok {
		return "", "", false
	}
	return ra, rb, true
}

// overlapByFileNumber compares the directories the two places name where
// they exist, each with the other and with the directories that hold the
// other. A volume that takes two names for one directory answers with one
// file number for both, and the kernel follows every link on the way. A
// folder whose directory is gone has no file number: its nearest parent is
// never taken in its place.
func overlapByFileNumber(existing, candidate *place) string {
	e, eExists := existing.directory()
	c, cExists := candidate.directory()
	switch {
	case eExists && cExists && os.SameFile(e, c):
		return overlapSame
	case eExists && holds(candidate.directoriesAbove(), e):
		return overlapInside
	case cExists && holds(existing.directoriesAbove(), c):
		return overlapAround
	}
	return ""
}

// overlapWith returns a non-empty error message when the place, a new path,
// overlaps existing, a configured folder's path (folderPathOverlapError).
func (p *place) overlapWith(existing string) string {
	e := newPlace(existing)
	if msg := overlapByText(e.text, p.text); msg != "" {
		return msg
	}
	if !e.abs || !p.abs {
		return ""
	}
	if re, rp, ok := resolvedPair(e, p); ok {
		if msg := overlapByText(foldPath(re), foldPath(rp)); msg != "" {
			return msg
		}
	}
	return overlapByFileNumber(e, p)
}
