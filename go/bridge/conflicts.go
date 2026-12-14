// Conflict file detection, content reading, and resolution.
// Syncthing creates conflict copies with the pattern:
//
//	<name>.sync-conflict-<YYYYMMDD>-<HHMMSS>-<shortID>.<ext>
//
// Everything here works on regular files inside the folder's own directory
// (#151, decision 095). The folder is opened as a root, every directory on a
// path is opened one at a time and must be a directory, and the entry that is
// read or acted on must be a regular file. Each read, write, rename and
// removal is done by name in the directory that was checked. An entry that is
// refused is left as it is.
package bridge

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math/rand/v2"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"slices"
	"sort"
	"strconv"
	"strings"

	"github.com/syncthing/syncthing/lib/config"
	"github.com/syncthing/syncthing/lib/protocol"
)

var (
	// errPathTraversal is returned when a relative path attempts to escape the folder root.
	errPathTraversal = errors.New("path traversal outside folder root")

	errNoReplaceUnsupported = errors.New("atomic no-replace rename is not supported by this filesystem")

	// errNotRegularFile: the entry a path names is not a regular file, or is
	// not the one that was checked.
	errNotRegularFile = errors.New("not a regular file")

	// errNotDirectory: a directory on a path is not a directory, or is not
	// the one that was checked.
	errNotDirectory = errors.New("not a directory")
)

// The answers for a conflict entry that is not a regular file. They carry no
// path and no name.
const (
	conflictNotRegularError = "conflict file is not a regular file"
	originalNotRegularError = "original file is not a regular file"
)

// The refusals of an action that finds the note in another state than the one
// it acts on (#604, decision 106). They carry no path and no name.
const (
	// "Keep the note" and the skip need the note: the copies of a note that
	// is gone hold its text.
	originalMissingError = "original file not found"
	// Restoring the note and deleting the copy of a missing note need the
	// note's name free.
	originalExistsError = "original file exists"
)

// readNotFoundAnswer is ReadFileContent's answer for an entry that does not
// exist. The app shows a copy whose note answers it as a copy without its
// note; any other failed read keeps the error page.
const readNotFoundAnswer = "error:not found"

// ConflictFile describes a single conflict copy found in a folder.
type ConflictFile struct {
	OriginalPath  string `json:"originalPath"`
	ConflictPath  string `json:"conflictPath"`
	ConflictDate  string `json:"conflictDate"`
	DeviceShortID string `json:"deviceShortID"`
	// ThisDevice says that DeviceShortID is one of this device's names: its
	// own short ID, or the folder's local index ID, under which the engine
	// counts this device's changes in the folder since decision 087. The
	// engine names a conflict copy after the device whose change won, so
	// ThisDevice means that a change made on this device made the copy: the
	// copy holds the other text, and the note this device's. For any other
	// name the app shows a paired device's name only where exactly one paired
	// device with a name has that short ID, and otherwise the bare ID, without
	// calling it a device. The name of an index this device no longer holds —
	// a folder removed and accepted again — is such another name.
	ThisDevice bool `json:"thisDevice"`
}

// conflictPattern matches Syncthing conflict file names.
// Example: notes.sync-conflict-20260406-143022-ABC1234.md
var conflictPattern = regexp.MustCompile(`^(.+)\.sync-conflict-(\d{8}-\d{6})-([A-Z0-9]{7})(\..+)$`)

// maxConflictScan limits the number of files examined during conflict detection
// to prevent excessive I/O on very large vaults.
const maxConflictScan = 10000

const keepBothTargetExistsError = "keep both target already exists"

// Syncthing's fs.IsTemporary recognizes the .syncthing. prefix, so the scanner
// ignores these short-lived files instead of publishing them as vault content.
// Keep the pattern independent of the user filename to stay below conservative
// filesystem filename limits; createTempIn puts a random number in place of
// the "*" and creates the name exclusively.
const conflictResolveTempPattern = ".syncthing.vaultsync-resolve-*"

type conflictTempFile interface {
	Name() string
	Write([]byte) (int, error)
	Chmod(os.FileMode) error
	Sync() error
	Close() error
}

// conflictFileOperations are the file operations of "keep the other
// version", each on a name in one directory of the folder.
type conflictFileOperations struct {
	readFile   func(name string) ([]byte, error)
	lstat      func(name string) (os.FileInfo, error)
	createTemp func(pattern string) (conflictTempFile, error)
	rename     func(oldName, newName string) error
	remove     func(name string) error
}

func systemConflictFileOperations(dir *os.Root) conflictFileOperations {
	return conflictFileOperations{
		readFile: func(name string) ([]byte, error) {
			return readRegularFile(dir, name)
		},
		lstat: func(name string) (os.FileInfo, error) {
			return lstatInFolder(dir, name)
		},
		createTemp: func(pattern string) (conflictTempFile, error) {
			return createTempIn(dir, pattern)
		},
		rename: dir.Rename,
		remove: func(name string) error {
			return removeFileIn(dir, name)
		},
	}
}

// keepBothFileOperations are the file operations of "keep both", each on a
// name in one directory of the folder.
type keepBothFileOperations struct {
	lstat           func(name string) (os.FileInfo, error)
	renameNoReplace func(oldName, newName string) error
}

func systemKeepBothFileOperations(dir *os.Root) keepBothFileOperations {
	return keepBothFileOperations{
		lstat: func(name string) (os.FileInfo, error) {
			return lstatInFolder(dir, name)
		},
		renameNoReplace: func(oldName, newName string) error {
			return renameNoReplaceIn(dir, oldName, newName)
		},
	}
}

// lstatInFolder is dir.Lstat. A variable, so a test can change an entry after
// it was checked.
var lstatInFolder = func(dir *os.Root, name string) (os.FileInfo, error) {
	return dir.Lstat(name)
}

// openFolderEntry opens the directory that the entry at cleanedPath lies in,
// inside the folder at folderPath, and returns it with the entry's name, a
// single path element. cleanedPath is what safePath returned for it. The
// folder is opened as a root and each directory on the way is opened one at a
// time: it must be a directory, and the directory opened must be the one
// checked. A path that names the folder itself has no entry and is refused
// as errNotRegularFile. The caller closes the directory.
func openFolderEntry(folderPath, cleanedPath string) (*os.Root, string, error) {
	rel, err := filepath.Rel(folderPath, cleanedPath)
	if err != nil || rel == "." || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
		return nil, "", errNotRegularFile
	}
	dir, err := os.OpenRoot(folderPath)
	if err != nil {
		return nil, "", err
	}
	parts := strings.Split(rel, string(filepath.Separator))
	for _, part := range parts[:len(parts)-1] {
		sub, err := openDirectoryIn(dir, part)
		dir.Close()
		if err != nil {
			return nil, "", err
		}
		dir = sub
	}
	return dir, parts[len(parts)-1], nil
}

// openDirectoryIn opens the directory name inside dir. It must be a
// directory, and the directory opened must be the one checked.
func openDirectoryIn(dir *os.Root, name string) (*os.Root, error) {
	looked, err := lstatInFolder(dir, name)
	if err != nil {
		return nil, err
	}
	if !looked.IsDir() {
		return nil, errNotDirectory
	}
	sub, err := dir.OpenRoot(name)
	if err != nil {
		return nil, err
	}
	opened, err := sub.Stat(".")
	if err != nil {
		sub.Close()
		return nil, err
	}
	if !opened.IsDir() || !os.SameFile(looked, opened) {
		sub.Close()
		return nil, errNotDirectory
	}
	return sub, nil
}

// lstatRegularFile returns what name is in dir if it is a regular file.
func lstatRegularFile(dir *os.Root, name string) (os.FileInfo, error) {
	info, err := lstatInFolder(dir, name)
	if err != nil {
		return nil, err
	}
	if !info.Mode().IsRegular() {
		return nil, errNotRegularFile
	}
	return info, nil
}

// openRegularFile opens name in dir for reading if it is a regular file. It
// must be a regular file, and the file opened must be the one checked. The
// open does not wait (O_NONBLOCK), and the type is checked on the opened file
// before anything is read from it; reads then block as usual.
func openRegularFile(dir *os.Root, name string) (*os.File, os.FileInfo, error) {
	looked, err := lstatRegularFile(dir, name)
	if err != nil {
		return nil, nil, err
	}
	file, err := dir.OpenFile(name, os.O_RDONLY|openNoBlock, 0)
	if err != nil {
		return nil, nil, err
	}
	opened, err := file.Stat()
	if err != nil {
		file.Close()
		return nil, nil, err
	}
	if !opened.Mode().IsRegular() || !os.SameFile(looked, opened) {
		file.Close()
		return nil, nil, errNotRegularFile
	}
	if err := clearNoBlock(file); err != nil {
		file.Close()
		return nil, nil, err
	}
	return file, opened, nil
}

func readRegularFile(dir *os.Root, name string) ([]byte, error) {
	file, _, err := openRegularFile(dir, name)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	return io.ReadAll(file)
}

// createTempIn creates a new file in dir the way os.CreateTemp does: the
// pattern's last "*" becomes a random number, and a name that is taken is
// never opened (O_EXCL).
func createTempIn(dir *os.Root, pattern string) (*os.File, error) {
	prefix, suffix := pattern, ""
	if i := strings.LastIndexByte(pattern, '*'); i >= 0 {
		prefix, suffix = pattern[:i], pattern[i+1:]
	}
	for try := 0; try < 10000; try++ {
		name := prefix + strconv.FormatUint(uint64(rand.Uint32()), 10) + suffix
		file, err := dir.OpenFile(name, os.O_RDWR|os.O_CREATE|os.O_EXCL, 0o600)
		if errors.Is(err, os.ErrExist) {
			continue
		}
		return file, err
	}
	return nil, os.ErrExist
}

// renameNoReplaceIn renames oldName to newName inside dir and fails when
// newName is taken. Both are single path elements, looked up in dir.
func renameNoReplaceIn(dir *os.Root, oldName, newName string) error {
	return withDirectoryHandle(dir, func(fd int) error {
		return renameNoReplaceAt(fd, oldName, newName)
	})
}

// withDirectoryHandle calls act with a descriptor of dir, open for the call.
func withDirectoryHandle(dir *os.Root, act func(fd int) error) error {
	handle, err := dir.Open(".")
	if err != nil {
		return err
	}
	defer handle.Close()
	conn, err := handle.SyscallConn()
	if err != nil {
		return err
	}
	var actErr error
	if err := conn.Control(func(fd uintptr) {
		actErr = act(int(fd))
	}); err != nil {
		return err
	}
	return actErr
}

// originalEntryError is the answer of an action that needs the note, for a
// note that is not there as a regular file.
func originalEntryError(err error) string {
	switch {
	case errors.Is(err, os.ErrNotExist):
		return originalMissingError
	case errors.Is(err, errNotRegularFile):
		return originalNotRegularError
	default:
		return fmt.Sprintf("inspect original file: %v", withoutPath(err))
	}
}

// conflictEntryError is the answer of an action for a conflict entry it could
// not reach. It carries no path and no name.
func conflictEntryError(err error) string {
	switch {
	case errors.Is(err, os.ErrNotExist):
		return "conflict file not found"
	case errors.Is(err, errNotRegularFile), errors.Is(err, errNotDirectory):
		return conflictNotRegularError
	default:
		return fmt.Sprintf("inspect conflict file: %v", withoutPath(err))
	}
}

// GetConflictFilesJSON scans the folder's directory for .sync-conflict-* files.
// Returns a JSON array of ConflictFile objects. Stops after scanning maxConflictScan files.
// Only regular files are listed, and only directories are entered (#151).
func GetConflictFilesJSON(folderID string) string {
	folders := getFolderConfigs()
	if folders == nil {
		return "[]"
	}

	folder, exists := folders[folderID]
	if !exists {
		return "[]"
	}

	root, err := os.OpenRoot(folder.Path)
	if err != nil {
		return "[]"
	}
	defer root.Close()

	scan := conflictScan{conflicts: []ConflictFile{}, mine: thisDevicesNames(folderID)}
	scan.walk(root, "")

	data, err := json.Marshal(scan.conflicts)
	if err != nil {
		return "[]"
	}
	return string(data)
}

// conflictScan collects the conflict copies of one folder.
type conflictScan struct {
	conflicts []ConflictFile
	scanned   int
	// mine is this device's names in the folder (thisDevicesNames).
	mine map[string]bool
}

// walk lists dir, whose path inside the folder is rel ("" for the folder
// itself), in name order, and returns false once maxConflictScan files have
// been scanned. An entry's type is the one the directory read gives; only a
// name that matches the conflict pattern is checked again. A subdirectory is
// entered through openDirectoryIn: it is a directory when it is opened, and
// the directory read is the one that was checked. A directory that cannot be
// read is skipped.
func (s *conflictScan) walk(dir *os.Root, rel string) bool {
	entries, err := readDirectoryIn(dir)
	if err != nil {
		return true
	}
	sort.Slice(entries, func(i, j int) bool { return entries[i].Name() < entries[j].Name() })

	for _, entry := range entries {
		name := entry.Name()
		if entry.IsDir() {
			sub, err := openDirectoryIn(dir, name)
			if err != nil {
				continue
			}
			goOn := s.walk(sub, filepath.Join(rel, name))
			sub.Close()
			if !goOn {
				return false
			}
			continue
		}

		s.scanned++
		if s.scanned > maxConflictScan {
			return false
		}

		if !strings.Contains(name, ".sync-conflict-") {
			continue
		}
		matches := conflictPattern.FindStringSubmatch(name)
		if matches == nil {
			continue
		}
		// A conflict copy the app shows and acts on is a regular file.
		if !entry.Type().IsRegular() {
			continue
		}
		if _, err := lstatRegularFile(dir, name); err != nil {
			continue
		}

		baseName := matches[1]
		date := matches[2]
		shortID := matches[3]
		ext := matches[4]

		s.conflicts = append(s.conflicts, ConflictFile{
			OriginalPath:  filepath.Join(rel, baseName+ext),
			ConflictPath:  filepath.Join(rel, name),
			ConflictDate:  date,
			DeviceShortID: shortID,
			ThisDevice:    s.mine[shortID],
		})
	}
	return true
}

// thisDevicesNames returns the names under which this device's changes in a
// folder appear in a conflict copy's name: the device's own short ID, which
// versions written before decision 087 carry, and the folder's local index
// ID. A read that fails leaves the index's name out, and the app then shows
// such a copy's bare ID, which matches no paired device; nothing is decided
// by it.
//
// The index ID is asked for only while the folder is in the engine's
// configuration: the database's GetIndexID makes a folder database and an ID
// where there is none, and a folder that is gone must not get one. The look
// and the read run under the bridge's lock, so no removal of the bridge's
// own comes between them. What is left: a removal that outlasted the
// bridge's wait (#343) lands on the engine's own time, and if it lands
// between the look and the read, the read makes an index for a folder that
// is gone, as the record's write can (#542).
func thisDevicesNames(folderID string) map[string]bool {
	mu.Lock()
	defer mu.Unlock()
	names := map[string]bool{}
	if !engineUpLocked() || stDB == nil || stCfg == nil {
		return names
	}
	names[stMyID.Short().String()] = true
	if _, configured := stCfg.Folder(folderID); !configured {
		return names
	}
	if index, err := stDB.GetIndexID(folderID, protocol.LocalDeviceID); err == nil && index != 0 {
		names[protocol.ShortID(index).String()] = true
	}
	return names
}

// safePath validates that relPath stays within folderRoot after cleaning.
// Returns the absolute cleaned path or an error if it escapes the root.
func safePath(folderRoot, relPath string) (string, error) {
	cleaned := filepath.Join(folderRoot, filepath.Clean(filepath.FromSlash(relPath)))
	// Ensure the result is still under folderRoot.
	if !strings.HasPrefix(cleaned, folderRoot+string(filepath.Separator)) && cleaned != folderRoot {
		return "", errPathTraversal
	}
	return cleaned, nil
}

// KeepBothConflict renames a conflict file so Syncthing no longer treats it as a conflict,
// preserving both the original and the conflict version as regular files.
// The conflict file is renamed from "name.sync-conflict-DATE-SHORTID.ext" to "name.conflict-SHORTID.ext".
// Returns empty string on success, error message on failure.
func KeepBothConflict(folderID, conflictFileName string) string {
	folders := getFolderConfigs()
	if folders == nil {
		return "syncthing not running"
	}

	folder, exists := folders[folderID]
	if !exists {
		return "folder not found"
	}

	conflictPath, err := safePath(folder.Path, conflictFileName)
	if err != nil {
		return "invalid path: outside folder root"
	}
	dir, name, err := openFolderEntry(folder.Path, conflictPath)
	if err != nil {
		return conflictEntryError(err)
	}
	defer dir.Close()
	return keepBothConflictFile(name, systemKeepBothFileOperations(dir))
}

// keepBothConflictFile renames the regular file conflictName to its keep-both
// name in the same directory, without replacing anything there.
func keepBothConflictFile(conflictName string, ops keepBothFileOperations) string {
	info, err := ops.lstat(conflictName)
	if errors.Is(err, os.ErrNotExist) {
		return "conflict file not found"
	}
	if err != nil {
		return fmt.Sprintf("inspect conflict file: %v", withoutPath(err))
	}
	if !info.Mode().IsRegular() {
		return conflictNotRegularError
	}
	matches := conflictPattern.FindStringSubmatch(conflictName)
	if matches == nil {
		return "invalid conflict filename"
	}

	// Build new name: baseName.conflict-shortID.ext
	newName := matches[1] + ".conflict-" + matches[3] + matches[4]

	// At the check the copy is a regular file. The rename moves the name
	// within the directory and never replaces what newName holds.
	if err := ops.renameNoReplace(conflictName, newName); err != nil {
		if errors.Is(err, os.ErrExist) {
			return keepBothTargetExistsError
		}
		if errors.Is(err, errNoReplaceUnsupported) {
			return errNoReplaceUnsupported.Error()
		}
		if errors.Is(err, os.ErrNotExist) {
			return "conflict file not found"
		}
		return fmt.Sprintf("rename conflict file without replacing target: %v", withoutPath(err))
	}

	return ""
}

// maxReadFileBytes bounds ReadFileContent (#184). A conflict note above it is
// not loaded at all: the app shows a "too large to compare" state and the
// user compares the versions in Obsidian. The app renders the same bound,
// read through MaxReadFileBytes, so the two layers never disagree.
const maxReadFileBytes int64 = 1 << 20

// MaxReadFileBytes returns the ReadFileContent bound in bytes (#184).
func MaxReadFileBytes() int64 {
	return maxReadFileBytes
}

// ReadFileContent reads a text file within a folder and returns its content.
// folderID identifies the Syncthing folder; relPath is relative to the folder root.
// Returns the file content on success (may be empty for an empty file).
// Returns a string prefixed with "error:" if the file cannot be read or the path is invalid,
// allowing callers to distinguish read errors from legitimately empty files.
// Only a regular file inside the folder is read (#151); the error carries no
// path and no name.
func ReadFileContent(folderID, relPath string) string {
	folders := getFolderConfigs()
	if folders == nil {
		return "error:syncthing not running"
	}
	folder, exists := folders[folderID]
	if !exists {
		return "error:folder not found"
	}
	absPath, err := safePath(folder.Path, relPath)
	if err != nil {
		return "error:invalid path"
	}
	dir, name, err := openFolderEntry(folder.Path, absPath)
	if err != nil {
		return readEntryError(err)
	}
	defer dir.Close()
	f, info, err := openRegularFile(dir, name)
	if err != nil {
		return readEntryError(err)
	}
	defer f.Close()
	// Refuse before reading: a note above the bound is never loaded into
	// memory, let alone handed across the bridge (#184).
	if info.Size() > maxReadFileBytes {
		return fmt.Sprintf("error:too large:%d", info.Size())
	}
	// Read at most one byte past the bound, so a file that grew since the
	// stat is still refused instead of loaded in full.
	data, err := io.ReadAll(io.LimitReader(f, maxReadFileBytes+1))
	if err != nil {
		return fmt.Sprintf("error:%v", withoutPath(err))
	}
	if int64(len(data)) > maxReadFileBytes {
		// The observed length is the lower bound: a file that grew and then
		// shrank again must not report a size at or below the limit.
		size := int64(len(data))
		if grown, statErr := f.Stat(); statErr == nil && grown.Size() > size {
			size = grown.Size()
		}
		return fmt.Sprintf("error:too large:%d", size)
	}
	return string(data)
}

// readEntryError is ReadFileContent's answer for an entry it could not open.
func readEntryError(err error) string {
	switch {
	case errors.Is(err, os.ErrNotExist):
		return readNotFoundAnswer
	case errors.Is(err, errNotRegularFile), errors.Is(err, errNotDirectory):
		return "error:not a regular file"
	default:
		return fmt.Sprintf("error:%v", withoutPath(err))
	}
}

// ResolveConflict resolves a sync conflict for a folder.
// conflictFileName is the relative path of the conflict file within the folder.
// If keepConflict is true, the conflict version replaces the original.
// If keepConflict is false, the conflict file is deleted, and only while the
// original is there as a regular file (#604).
// Either way the name must be a conflict copy's, and the entry a regular file.
// Returns empty string on success, error message on failure.
func ResolveConflict(folderID, conflictFileName string, keepConflict bool) string {
	folders := getFolderConfigs()
	if folders == nil {
		return "syncthing not running"
	}

	folder, exists := folders[folderID]
	if !exists {
		return "folder not found"
	}

	conflictPath, err := safePath(folder.Path, conflictFileName)
	if err != nil {
		return "invalid path: outside folder root"
	}
	dir, name, err := openFolderEntry(folder.Path, conflictPath)
	if err != nil {
		return conflictEntryError(err)
	}
	defer dir.Close()

	if _, err := lstatRegularFile(dir, name); err != nil {
		return conflictEntryError(err)
	}

	matches := conflictPattern.FindStringSubmatch(name)
	if matches == nil {
		return "invalid conflict filename"
	}
	originalName := matches[1] + matches[4]

	if keepConflict {
		if err := replaceConflictAndRemoveSource(name, originalName, systemConflictFileOperations(dir)); err != nil {
			if errors.Is(err, errNotRegularFile) {
				return conflictNotRegularError
			}
			if errors.Is(err, errOriginalNotRegular) {
				return originalNotRegularError
			}
			return err.Error()
		}
		return ""
	}

	// The copy of a note that is gone holds its text: "keep the note" needs
	// the note (#604).
	if _, err := lstatRegularFile(dir, originalName); err != nil {
		return originalEntryError(err)
	}

	// At the check the entry was a regular file. The removal removes the name
	// and never a directory.
	if err := removeFileIn(dir, name); err != nil {
		return fmt.Sprintf("delete conflict file: %v", withoutPath(err))
	}

	return ""
}

// openConflictCopy opens the directory of a conflict copy that is a regular
// file with a conflict copy's name, and returns it with the copy's and the
// note's names in it, or an answer. The caller closes the directory.
func openConflictCopy(folderID, conflictFileName string) (*os.Root, string, string, string) {
	folders := getFolderConfigs()
	if folders == nil {
		return nil, "", "", "syncthing not running"
	}
	folder, exists := folders[folderID]
	if !exists {
		return nil, "", "", "folder not found"
	}
	conflictPath, err := safePath(folder.Path, conflictFileName)
	if err != nil {
		return nil, "", "", "invalid path: outside folder root"
	}
	dir, name, err := openFolderEntry(folder.Path, conflictPath)
	if err != nil {
		return nil, "", "", conflictEntryError(err)
	}
	if _, err := lstatRegularFile(dir, name); err != nil {
		dir.Close()
		return nil, "", "", conflictEntryError(err)
	}
	matches := conflictPattern.FindStringSubmatch(name)
	if matches == nil {
		dir.Close()
		return nil, "", "", "invalid conflict filename"
	}
	return dir, name, matches[1] + matches[4], ""
}

// RestoreNoteFromConflictCopy gives a copy whose note is gone the note's name
// (#604, decision 106), never replacing what is there: anything at the name is
// refused with originalExistsError. Returns "" on success.
func RestoreNoteFromConflictCopy(folderID, conflictFileName string) string {
	dir, name, originalName, answer := openConflictCopy(folderID, conflictFileName)
	if answer != "" {
		return answer
	}
	defer dir.Close()
	return restoreNoteFromCopy(name, originalName, systemKeepBothFileOperations(dir))
}

// restoreNoteFromCopy renames the copy to the note's name in one directory,
// without replacing anything there.
func restoreNoteFromCopy(conflictName, originalName string, ops keepBothFileOperations) string {
	// At the check the copy is a regular file. The rename moves the name
	// within the directory and never replaces what originalName holds.
	if err := ops.renameNoReplace(conflictName, originalName); err != nil {
		switch {
		case errors.Is(err, os.ErrExist):
			return originalExistsError
		case errors.Is(err, errNoReplaceUnsupported):
			return errNoReplaceUnsupported.Error()
		case errors.Is(err, os.ErrNotExist):
			return "conflict file not found"
		default:
			return fmt.Sprintf("restore the note: %v", withoutPath(err))
		}
	}
	return ""
}

// DeleteConflictCopyOfMissingNote deletes a copy whose note is gone (#604,
// decision 106). Anything at the note's name is refused with
// originalExistsError, and the copy stays. Returns "" on success.
func DeleteConflictCopyOfMissingNote(folderID, conflictFileName string) string {
	dir, name, originalName, answer := openConflictCopy(folderID, conflictFileName)
	if answer != "" {
		return answer
	}
	defer dir.Close()

	if _, err := lstatInFolder(dir, originalName); err == nil {
		return originalExistsError
	} else if !errors.Is(err, os.ErrNotExist) {
		return fmt.Sprintf("inspect original file: %v", withoutPath(err))
	}

	// At the check the copy was a regular file. The removal removes the name
	// and never a directory.
	if err := removeFileIn(dir, name); err != nil {
		return fmt.Sprintf("delete conflict file: %v", withoutPath(err))
	}
	return ""
}

// errOriginalNotRegular: the original a conflict copy would replace is there
// and is not a regular file.
var errOriginalNotRegular = errors.New(originalNotRegularError)

// replaceConflictAndRemoveSource writes the conflict copy's bytes over the
// original and then removes the copy, both names in one directory.
func replaceConflictAndRemoveSource(conflictName, originalName string, ops conflictFileOperations) error {
	if err := replaceConflictOriginal(conflictName, originalName, ops); err != nil {
		return err
	}
	// At the read the copy was a regular file. The removal removes the name
	// and never a directory.
	if err := ops.remove(conflictName); err != nil {
		return fmt.Errorf("delete conflict file: %w", withoutPath(err))
	}
	return nil
}

func replaceConflictOriginal(conflictName, originalName string, ops conflictFileOperations) error {
	data, err := ops.readFile(conflictName)
	if err != nil {
		return fmt.Errorf("read conflict file: %w", withoutPath(err))
	}

	// Preserve the current original's mode. A missing original is a supported
	// promotion case and keeps the historical 0644 default; every other stat
	// error is ambiguous and must fail before creating or changing anything,
	// and an original that is not a regular file is left as it is (#151).
	perm := os.FileMode(0o644)
	if info, statErr := ops.lstat(originalName); statErr == nil {
		if !info.Mode().IsRegular() {
			return errOriginalNotRegular
		}
		perm = info.Mode()
	} else if !os.IsNotExist(statErr) {
		return fmt.Errorf("stat original file: %w", withoutPath(statErr))
	}

	tempFile, err := ops.createTemp(conflictResolveTempPattern)
	if err != nil {
		return fmt.Errorf("create temp file: %w", withoutPath(err))
	}
	tempName := filepath.Base(tempFile.Name())

	if n, writeErr := tempFile.Write(data); writeErr != nil || n != len(data) {
		if writeErr == nil {
			writeErr = io.ErrShortWrite
		}
		return closeConflictTempAfterError(tempFile, "write temp file", writeErr)
	}
	if err := tempFile.Chmod(perm); err != nil {
		return closeConflictTempAfterError(tempFile, "set temp permissions", err)
	}
	if err := tempFile.Sync(); err != nil {
		return closeConflictTempAfterError(tempFile, "sync temp file", err)
	}
	if err := tempFile.Close(); err != nil {
		return fmt.Errorf("close temp file: %w", withoutPath(err))
	}

	// The successful same-directory rename is the commit point. Do not defer a
	// name-based Remove: after this rename the old temp name is free and may be
	// reused by another process, so that name no longer proves ownership.
	if err := ops.rename(tempName, originalName); err != nil {
		// Leave our reserved temp entry in place on failure. Syncthing ignores the
		// prefix and its normal stale-temp policy can remove abandoned entries.
		return fmt.Errorf("replace original file: %w", withoutPath(err))
	}

	return nil
}

func closeConflictTempAfterError(tempFile conflictTempFile, operation string, operationErr error) error {
	operationErr = withoutPath(operationErr)
	if closeErr := tempFile.Close(); closeErr != nil {
		return fmt.Errorf("%s: %v; close temp file: %v", operation, operationErr, withoutPath(closeErr))
	}
	return fmt.Errorf("%s: %w", operation, operationErr)
}

// RemoveConflictFilesForOriginal removes every sync-conflict copy of the file
// at originalPath inside the given folder. The original file is NOT touched,
// only copies that are regular files are removed (#151), and each only while
// the original is there as a regular file (#604).
//
// Returns a JSON string of the form:
//
//	{"removed": <int>, "error": "<msg or empty>"}
//
// Possible error envelopes: "syncthing not running", "folder not found",
// "invalid path: outside folder root", "the original's directory is not a
// directory", "open the original's directory: <err>", "read dir: <err>", or,
// with the count removed so far, "inspect conflict copy: <err>",
// "remove conflict copy: <err>", or an answer of originalEntryError if the
// original is not there before a copy's removal. None carries a path or a name.
//
// Symmetric with GetConflictFilesJSON's JSON-return style — keeps the gomobile
// surface uniform (no tuple returns across the bridge).
func RemoveConflictFilesForOriginal(folderID, originalPath string) string {
	type result struct {
		Removed int    `json:"removed"`
		Error   string `json:"error"`
	}
	emit := func(r result) string {
		data, err := json.Marshal(r)
		if err != nil {
			return `{"removed":0,"error":"marshal failed"}`
		}
		return string(data)
	}

	folders := getFolderConfigs()
	if folders == nil {
		return emit(result{Error: "syncthing not running"})
	}

	folder, exists := folders[folderID]
	if !exists {
		return emit(result{Error: "folder not found"})
	}

	// Validate the original path is inside the folder root.
	absOriginal, err := safePath(folder.Path, originalPath)
	if err != nil {
		return emit(result{Error: "invalid path: outside folder root"})
	}
	// Reject paths that resolve to the folder root itself — there is no
	// "original file" at the root, and walking its parent would scan
	// outside the folder.
	if absOriginal == folder.Path {
		return emit(result{Error: "invalid path: outside folder root"})
	}

	dir, baseName, err := openFolderEntry(folder.Path, absOriginal)
	if err != nil {
		switch {
		case errors.Is(err, os.ErrNotExist):
			// If the directory does not exist there are simply no conflicts to remove.
			return emit(result{Removed: 0})
		case errors.Is(err, errNotDirectory):
			return emit(result{Error: "the original's directory is not a directory"})
		case errors.Is(err, errNotRegularFile):
			return emit(result{Error: "invalid path: outside folder root"})
		default:
			return emit(result{Error: fmt.Sprintf("open the original's directory: %v", withoutPath(err))})
		}
	}
	defer dir.Close()

	removed, errMsg := removeConflictCopies(baseName, systemConflictCopyOperations(dir))
	return emit(result{Removed: removed, Error: errMsg})
}

// conflictCopyOperations are the file operations of the removal of an
// original's conflict copies, in the original's directory.
type conflictCopyOperations struct {
	readDir func() ([]os.DirEntry, error)
	lstat   func(name string) (os.FileInfo, error)
	remove  func(name string) error
	// listed, when set, keeps every copy the skip did not list: one its
	// filters do not ignore, or one that came after its first look (#617).
	listed func(name string) bool
}

func systemConflictCopyOperations(dir *os.Root) conflictCopyOperations {
	return conflictCopyOperations{
		readDir: func() ([]os.DirEntry, error) {
			return readDirectoryIn(dir)
		},
		lstat: func(name string) (os.FileInfo, error) {
			return lstatInFolder(dir, name)
		},
		remove: func(name string) error {
			return removeFileIn(dir, name)
		},
	}
}

// isConflictCopyOf reports whether name is, by its name, a conflict copy
// Syncthing made of the file named baseName in the same directory.
func isConflictCopyOf(name, baseName string) bool {
	ext := filepath.Ext(baseName)
	stem := strings.TrimSuffix(baseName, ext)
	// Common prefix of every conflict copy of this file.
	if !strings.HasPrefix(name, stem+".sync-conflict-") {
		return false
	}
	// Must also match the canonical conflict regex so we only delete real
	// Syncthing-generated copies, not user files that happen to share the prefix.
	matches := conflictPattern.FindStringSubmatch(name)
	// The matched stem must equal the original's, and the copy's extension
	// the original's (handles files where the stem itself contains dots).
	return matches != nil && matches[1] == stem && matches[4] == ext
}

// removeConflictCopies removes the conflict copies of the original named
// baseName that are regular files, each only while the original is there as a
// regular file and, where ops.listed is set, only a listed one, and answers
// how many it removed and the error, if any.
func removeConflictCopies(baseName string, ops conflictCopyOperations) (int, string) {
	entries, err := ops.readDir()
	if err != nil {
		return 0, fmt.Sprintf("read dir: %v", withoutPath(err))
	}
	sort.Slice(entries, func(i, j int) bool { return entries[i].Name() < entries[j].Name() })

	removed := 0
	for _, e := range entries {
		name := e.Name()
		if !isConflictCopyOf(name, baseName) {
			continue
		}
		// The removal of a copy the filters do not ignore would reach every
		// other device as a deletion (#617, decision 108).
		if ops.listed != nil && !ops.listed(name) {
			continue
		}
		// At the check the copy is a regular file; anything else under a
		// conflict copy's name is left as it is. The removal removes the name
		// and never a directory.
		info, err := ops.lstat(name)
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil {
			return removed, fmt.Sprintf("inspect conflict copy: %v", withoutPath(err))
		}
		if !info.Mode().IsRegular() {
			continue
		}
		// The copies of a note that is gone hold its text (#604).
		if answer := ops.originalRefusal(baseName); answer != "" {
			return removed, answer
		}
		if err := ops.remove(name); err != nil {
			return removed, fmt.Sprintf("remove conflict copy: %v", withoutPath(err))
		}
		removed++
	}

	return removed, ""
}

// originalRefusal answers "" while the original named baseName is there as a
// regular file, and otherwise the refusal of originalEntryError.
func (ops conflictCopyOperations) originalRefusal(baseName string) string {
	info, err := ops.lstat(baseName)
	if err != nil {
		return originalEntryError(err)
	}
	if !info.Mode().IsRegular() {
		return originalNotRegularError
	}
	return ""
}

// isOriginalRefusal reports whether a removal stopped at the check of the
// note, not at a copy.
func isOriginalRefusal(answer string) bool {
	return answer == originalMissingError || answer == originalNotRegularError ||
		strings.HasPrefix(answer, "inspect original file: ")
}

// skipNote is the note a step of the skip acts on: its folder, its path
// (slash-separated, folder-relative; noteDir is "" at the root) and, once
// opened, its own directory.
type skipNote struct {
	folder            config.FolderConfiguration
	notePath, noteDir string
	dir               *os.Root
	baseName          string
}

// openSkipNote checks the folder and opens the note's directory. With an
// answer nothing is open; folder and notePath are set once the path is known.
func openSkipNote(folderID, originalPath string) (skipNote, string) {
	var note skipNote
	folder, running, exists := getFolderConfig(folderID)
	if !running {
		return note, "syncthing not running"
	}
	if !exists {
		return note, "folder not found"
	}
	// A folder Syncthing refuses, or one that is gone, gets nothing written
	// or removed.
	if refusal := folderDirectoryRefusal(folder); refusal != "" {
		return note, refusal
	}
	absOriginal, err := safePath(folder.Path, originalPath)
	if err != nil || absOriginal == folder.Path {
		return note, "invalid path: outside folder root"
	}
	rel, err := filepath.Rel(folder.Path, absOriginal)
	if err != nil {
		return note, "invalid path: outside folder root"
	}
	note.folder, note.notePath = folder, filepath.ToSlash(rel)
	if note.noteDir = path.Dir(note.notePath); note.noteDir == "." {
		note.noteDir = ""
	}
	dir, baseName, err := openFolderEntry(folder.Path, absOriginal)
	if err != nil {
		switch {
		case errors.Is(err, os.ErrNotExist):
			return note, originalMissingError
		case errors.Is(err, errNotDirectory):
			return note, "the original's directory is not a directory"
		case errors.Is(err, errNotRegularFile):
			return note, "invalid path: outside folder root"
		default:
			return note, fmt.Sprintf("open the original's directory: %v", withoutPath(err))
		}
	}
	note.dir, note.baseName = dir, baseName
	return note, ""
}

// SkipFileWriteFilters is the first step of "Always skip on this iPhone": it
// checks the two lines skipFilterLines builds for the note and writes them,
// answering {"added": the lines it added, "error"} (#617, decision 108).
func SkipFileWriteFilters(folderID, originalPath string) string {
	type result struct {
		Added []string `json:"added"`
		Error string   `json:"error"`
	}
	emit := func(r result) string {
		if r.Added == nil {
			r.Added = []string{}
		}
		data, err := json.Marshal(r)
		if err != nil {
			return `{"added":[],"error":"marshal failed"}`
		}
		return string(data)
	}

	ignoresMu.Lock()
	defer ignoresMu.Unlock()

	note, answer := openSkipNote(folderID, originalPath)
	if answer != "" {
		return emit(result{Error: answer})
	}
	defer note.dir.Close()
	// A paused vault scans nothing, so the second step could not confirm the
	// lines in force.
	if note.folder.Paused {
		return emit(result{Error: skipFilterNotInForceRefusal})
	}
	// Nothing is written for a note that is not there (#604).
	if answer := systemConflictCopyOperations(note.dir).originalRefusal(note.baseName); answer != "" {
		return emit(result{Error: answer})
	}
	noteLine, copiesLine, ok := skipFilterLines(note.notePath)
	if !ok {
		return emit(result{Error: skipFilterNameRefusal})
	}
	current, err := readFolderIgnoreLines(note.folder)
	if err != nil {
		return emit(result{Error: fmt.Sprintf("read .stignore: %v", withoutPath(err))})
	}
	// The lines go after the user's own, which keep their order and win.
	added := linesNotIn([]string{noteLine, copiesLine}, current)
	next := append(append([]string{}, current...), added...)

	root, err := os.OpenRoot(note.folder.Path)
	if err != nil {
		return emit(result{Error: fmt.Sprintf("open the folder: %v", withoutPath(err))})
	}
	defer root.Close()
	reach, err := skipFilterReach(note.noteDir, func(rel string) ([]os.DirEntry, error) {
		return listFolderDirectory(root, rel)
	})
	if err != nil {
		return emit(result{Error: fmt.Sprintf("read the note's directory: %v", withoutPath(err))})
	}
	if refusal := checkSkipFilter(note.folder.Filesystem(), []string{noteLine, copiesLine}, current, next, note.notePath, reach); refusal != "" {
		return emit(result{Error: refusal})
	}
	if len(added) > 0 {
		if answer := setFolderIgnoreLines(folderID, next); answer != "" {
			return emit(result{Error: answer})
		}
	}
	return emit(result{Added: added})
}

// SkipFileRemoveConflictCopies is the second step: it removes the note's
// conflict copies the written lines ignore (runSkipRemoval), answering
// {"removed", "error"}; addedJSON is the first step's "added".
func SkipFileRemoveConflictCopies(folderID, originalPath, addedJSON string) string {
	type result struct {
		Removed int    `json:"removed"`
		Error   string `json:"error"`
	}
	emit := func(r result) string {
		data, err := json.Marshal(r)
		if err != nil {
			return `{"removed":0,"error":"marshal failed"}`
		}
		return string(data)
	}
	var added []string
	if err := json.Unmarshal([]byte(addedJSON), &added); err != nil {
		return emit(result{Error: fmt.Sprintf("invalid JSON: %v", err)})
	}
	r, done := skipRemovalFor(folderID, originalPath, added)
	defer done()
	removed, answer := runSkipRemoval(r)
	return emit(result{Removed: removed, Error: answer})
}

// skipRemoval is what the skip's second step reads and does; skipRemovalFor
// builds the live one, and a test replaces any part. Every part but scan runs
// under lock.
type skipRemoval struct {
	lock, unlock func()
	// list checks the folder and the note and lists the copies to remove;
	// answer is a refusal, and located that the note's path was known.
	list func() (listing skipListing, answer string, located bool)
	// generation is the folder's count of the bridge's filter writes.
	generation func() uint64
	// place reports whether the note's path still leads to the directory the
	// first look opened.
	place func() bool
	// scan scans the folder-relative paths through the folder's own queue.
	scan func(subs []string) error
	// lines are the folder's filter lines on disk; patterns are the patterns
	// the engine's matcher holds.
	lines, patterns func() ([]string, error)
	// remove removes the listed copies that are still regular files, the
	// note checked before each.
	remove func(copies []string) (int, string)
	// takeOut takes the lines this skip added out again, or answers why not.
	takeOut func() string
}

// skipListing is what the second step's first look found: the filter lines,
// their parse, and the copies to remove, by name and as the engine's scan
// names their paths.
type skipListing struct {
	lines, patterns []string
	copies, subs    []string
}

// runSkipRemoval removes a copy only after a scan that loaded the written
// lines has run over it, while neither the filters nor the note's directory
// changed since; otherwise it removes nothing and takes the skip's lines out.
func runSkipRemoval(r skipRemoval) (int, string) {
	r.lock()
	listing, answer, located := r.list()
	if answer != "" {
		// A folder-level answer leaves the lines: the take-out would meet the
		// same refusal.
		if located {
			answer = r.undo(answer)
		}
		r.unlock()
		return 0, answer
	}
	if len(listing.copies) == 0 {
		r.unlock()
		return 0, ""
	}
	generation := r.generation()
	r.unlock()

	scanned := r.scan(listing.subs)

	r.lock()
	defer r.unlock()
	if scanned != nil || r.generation() != generation || !r.place() || !r.inForce(listing) {
		return 0, r.undo(skipFilterNotInForceRefusal)
	}
	removed, answer := r.remove(listing.copies)
	// A note that goes between two copies leaves no line (decision 106).
	if isOriginalRefusal(answer) {
		answer = r.undo(answer)
	}
	return removed, answer
}

// inForce reports whether the filter lines on disk and the patterns the
// engine's matcher holds are still those the first look parsed.
func (r skipRemoval) inForce(listing skipListing) bool {
	lines, err := r.lines()
	if err != nil || !slices.Equal(lines, listing.lines) {
		return false
	}
	patterns, err := r.patterns()
	return err == nil && slices.Equal(patterns, listing.patterns)
}

// undo takes the skip's lines out again and answers answer, or, when it
// cannot, why: then the lines stay.
func (r skipRemoval) undo(answer string) string {
	if failed := r.takeOut(); failed != "" {
		return "take out the filter lines: " + failed
	}
	return answer
}

// skipRemovalFor is the live second step for the note at originalPath; added
// is what the first step added. done closes what list opened.
func skipRemovalFor(folderID, originalPath string, added []string) (r skipRemoval, done func()) {
	var note skipNote
	r = skipRemoval{
		lock:       ignoresMu.Lock,
		unlock:     ignoresMu.Unlock,
		generation: func() uint64 { return ignoresGeneration[folderID] },
		scan: func(subs []string) error {
			internals := getInternals()
			if internals == nil {
				return errors.New("syncthing not running")
			}
			return internals.ScanFolderSubdirs(folderID, subs)
		},
		lines: func() ([]string, error) { return readFolderIgnoreLines(note.folder) },
		patterns: func() ([]string, error) {
			internals := getInternals()
			if internals == nil {
				return nil, errors.New("syncthing not running")
			}
			_, patterns, err := internals.Ignores(folderID)
			return patterns, err
		},
	}
	r.list = func() (skipListing, string, bool) {
		var answer string
		if note, answer = openSkipNote(folderID, originalPath); answer != "" {
			return skipListing{}, answer, note.notePath != ""
		}
		listing, answer := listSkippedCopies(note)
		return listing, answer, true
	}
	r.place = func() bool {
		absOriginal, err := safePath(note.folder.Path, originalPath)
		if err != nil {
			return false
		}
		dir, _, err := openFolderEntry(note.folder.Path, absOriginal)
		if err != nil {
			return false
		}
		defer dir.Close()
		first, err := note.dir.Stat(".")
		if err != nil {
			return false
		}
		now, err := dir.Stat(".")
		return err == nil && os.SameFile(first, now)
	}
	r.remove = func(copies []string) (int, string) {
		listed := make(map[string]bool, len(copies))
		for _, name := range copies {
			listed[name] = true
		}
		ops := systemConflictCopyOperations(note.dir)
		ops.listed = func(name string) bool { return listed[name] }
		return removeConflictCopies(note.baseName, ops)
	}
	r.takeOut = func() string {
		// Only the two lines the first step can add for this note.
		noteLine, copiesLine, ok := skipFilterLines(note.notePath)
		var own []string
		for _, line := range added {
			if ok && (line == noteLine || line == copiesLine) {
				own = append(own, line)
			}
		}
		return takeOutIgnoreLines(folderID, note.folder, own)
	}
	return r, func() {
		if note.dir != nil {
			note.dir.Close()
		}
	}
}

// listSkippedCopies needs the note, and filters that load and hold both of
// the skip's lines; it lists the regular files of the note's directory that
// are by name its conflict copies and that those filters ignore.
func listSkippedCopies(note skipNote) (skipListing, string) {
	ops := systemConflictCopyOperations(note.dir)
	if answer := ops.originalRefusal(note.baseName); answer != "" {
		return skipListing{}, answer
	}
	noteLine, copiesLine, ok := skipFilterLines(note.notePath)
	if !ok {
		return skipListing{}, skipFilterNameRefusal
	}
	lines, err := readFolderIgnoreLines(note.folder)
	if err != nil {
		return skipListing{}, fmt.Sprintf("read .stignore: %v", withoutPath(err))
	}
	m := skipFilterMatcher(note.folder.Filesystem(), ignoreFileContent(lines))
	if m == nil || !slices.Contains(lines, noteLine) || !slices.Contains(lines, copiesLine) {
		return skipListing{}, skipFilterNotInForceRefusal
	}
	entries, err := ops.readDir()
	if err != nil {
		return skipListing{}, fmt.Sprintf("read dir: %v", withoutPath(err))
	}
	sort.Slice(entries, func(i, j int) bool { return entries[i].Name() < entries[j].Name() })
	listing := skipListing{lines: lines, patterns: m.Patterns()}
	for _, e := range entries {
		name := e.Name()
		if !isConflictCopyOf(name, note.baseName) {
			continue
		}
		info, err := ops.lstat(name)
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil {
			return skipListing{}, fmt.Sprintf("inspect conflict copy: %v", withoutPath(err))
		}
		rel := path.Join(note.noteDir, name)
		if info.Mode().IsRegular() && skipFilterIgnores(m, rel) {
			listing.copies = append(listing.copies, name)
			listing.subs = append(listing.subs, skipFilterEngineName(rel))
		}
	}
	return listing, ""
}

// linesNotIn returns the lines, each once, that current does not hold.
func linesNotIn(lines, current []string) []string {
	seen := make(map[string]bool, len(current)+len(lines))
	for _, line := range current {
		seen[line] = true
	}
	var missing []string
	for _, line := range lines {
		if !seen[line] {
			seen[line] = true
			missing = append(missing, line)
		}
	}
	return missing
}

// takeOutIgnoreLines removes the added lines from the folder's .stignore
// again, and answers "" or why it could not. The caller holds ignoresMu.
func takeOutIgnoreLines(folderID string, folder config.FolderConfiguration, added []string) string {
	if len(added) == 0 {
		return ""
	}
	current, err := readFolderIgnoreLines(folder)
	if err != nil {
		return fmt.Sprintf("read .stignore: %v", withoutPath(err))
	}
	drop := make(map[string]bool, len(added))
	for _, line := range added {
		drop[line] = true
	}
	kept := make([]string, 0, len(current))
	for _, line := range current {
		if !drop[line] {
			kept = append(kept, line)
		}
	}
	if len(kept) == len(current) {
		return ""
	}
	return setFolderIgnoreLines(folderID, kept)
}

// AutoResolveStateConflicts is retained for gomobile ABI compatibility but no
// longer mutates conflict files. Conflict copies that are still present remain
// visible through the manual conflict APIs.
//
// Returns a JSON string of the form:
//
//	{"resolved": <int>, "error": "<msg or empty>"}
func AutoResolveStateConflicts(folderID string) string {
	type result struct {
		Resolved int    `json:"resolved"`
		Error    string `json:"error"`
	}
	emit := func(r result) string {
		data, err := json.Marshal(r)
		if err != nil {
			return `{"resolved":0,"error":"marshal failed"}`
		}
		return string(data)
	}

	folders := getFolderConfigs()
	if folders == nil {
		return emit(result{Error: "syncthing not running"})
	}
	_, exists := folders[folderID]
	if !exists {
		return emit(result{Error: "folder not found"})
	}

	return emit(result{})
}
