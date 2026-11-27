// Conflict file detection, content reading, and resolution.
// Syncthing creates conflict copies with the pattern:
//
//	<name>.sync-conflict-<YYYYMMDD>-<HHMMSS>-<shortID>.<ext>
package bridge

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strings"

	"github.com/syncthing/syncthing/lib/protocol"
)

var (
	// errPathTraversal is returned when a relative path attempts to escape the folder root.
	errPathTraversal = errors.New("path traversal outside folder root")

	errNoReplaceUnsupported = errors.New("atomic no-replace rename is not supported by this filesystem")
)

// ConflictFile describes a single conflict copy found in a folder.
type ConflictFile struct {
	OriginalPath  string `json:"originalPath"`
	ConflictPath  string `json:"conflictPath"`
	ConflictDate  string `json:"conflictDate"`
	DeviceShortID string `json:"deviceShortID"`
	// ThisDevice says that DeviceShortID is one of this device's names: its
	// own short ID, or the folder's local index ID, under which the engine
	// counts this device's changes in the folder since decision 087. Any
	// other name is a device the app shows by DeviceShortID, as before. The
	// name of an index this device no longer holds — a folder removed and
	// accepted again — is such another name.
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
// filesystem filename limits; os.CreateTemp appends the exclusive random suffix.
const conflictResolveTempPattern = ".syncthing.vaultsync-resolve-*"

type conflictTempFile interface {
	Name() string
	Write([]byte) (int, error)
	Chmod(os.FileMode) error
	Sync() error
	Close() error
}

type conflictFileOperations struct {
	readFile   func(string) ([]byte, error)
	stat       func(string) (os.FileInfo, error)
	createTemp func(string, string) (conflictTempFile, error)
	rename     func(string, string) error
	remove     func(string) error
}

func systemConflictFileOperations() conflictFileOperations {
	return conflictFileOperations{
		readFile: os.ReadFile,
		stat:     os.Stat,
		createTemp: func(dir, pattern string) (conflictTempFile, error) {
			return os.CreateTemp(dir, pattern)
		},
		rename: os.Rename,
		remove: os.Remove,
	}
}

type keepBothFileOperations struct {
	stat            func(string) (os.FileInfo, error)
	renameNoReplace func(string, string) error
}

func systemKeepBothFileOperations() keepBothFileOperations {
	return keepBothFileOperations{
		stat:            os.Stat,
		renameNoReplace: renameNoReplace,
	}
}

// GetConflictFilesJSON scans the folder's directory for .sync-conflict-* files.
// Returns a JSON array of ConflictFile objects. Stops after scanning maxConflictScan files.
func GetConflictFilesJSON(folderID string) string {
	folders := getFolderConfigs()
	if folders == nil {
		return "[]"
	}

	folder, exists := folders[folderID]
	if !exists {
		return "[]"
	}

	mine := thisDevicesNames(folderID)
	var conflicts []ConflictFile
	scanned := 0

	filepath.WalkDir(folder.Path, func(path string, d os.DirEntry, err error) error {
		if err != nil || d.IsDir() {
			return nil
		}

		scanned++
		if scanned > maxConflictScan {
			return filepath.SkipAll
		}

		name := d.Name()
		if !strings.Contains(name, ".sync-conflict-") {
			return nil
		}

		matches := conflictPattern.FindStringSubmatch(name)
		if matches == nil {
			return nil
		}

		baseName := matches[1]
		date := matches[2]
		shortID := matches[3]
		ext := matches[4]

		relPath, _ := filepath.Rel(folder.Path, path)
		dir := filepath.Dir(relPath)

		originalRel := baseName + ext
		if dir != "." {
			originalRel = filepath.Join(dir, originalRel)
		}

		conflicts = append(conflicts, ConflictFile{
			OriginalPath:  originalRel,
			ConflictPath:  relPath,
			ConflictDate:  date,
			DeviceShortID: shortID,
			ThisDevice:    mine[shortID],
		})

		return nil
	})

	if conflicts == nil {
		conflicts = []ConflictFile{}
	}

	data, err := json.Marshal(conflicts)
	if err != nil {
		return "[]"
	}
	return string(data)
}

// thisDevicesNames returns the names under which this device's changes in a
// folder appear in a conflict copy's name: the device's own short ID, which
// versions written before decision 087 carry, and the folder's local index
// ID. A read that fails leaves the index's name out, and such a copy is shown
// as a device the app does not know; nothing is decided by it.
func thisDevicesNames(folderID string) map[string]bool {
	mu.Lock()
	defer mu.Unlock()
	names := map[string]bool{}
	if !engineUpLocked() || stDB == nil {
		return names
	}
	names[stMyID.Short().String()] = true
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
	return keepBothConflictFile(conflictPath, conflictFileName, systemKeepBothFileOperations())
}

func keepBothConflictFile(conflictPath, conflictFileName string, ops keepBothFileOperations) string {
	_, err := ops.stat(conflictPath)
	if errors.Is(err, os.ErrNotExist) {
		return "conflict file not found"
	}
	if err != nil {
		var pathError *os.PathError
		if errors.As(err, &pathError) {
			err = pathError.Err
		}
		return fmt.Sprintf("inspect conflict file: %v", err)
	}
	name := filepath.Base(conflictFileName)
	matches := conflictPattern.FindStringSubmatch(name)
	if matches == nil {
		return "invalid conflict filename"
	}

	// Build new name: baseName.conflict-shortID.ext
	newName := matches[1] + ".conflict-" + matches[3] + matches[4]
	newPath := filepath.Join(filepath.Dir(conflictPath), newName)

	if err := ops.renameNoReplace(conflictPath, newPath); err != nil {
		if errors.Is(err, os.ErrExist) {
			return keepBothTargetExistsError
		}
		if errors.Is(err, errNoReplaceUnsupported) {
			return errNoReplaceUnsupported.Error()
		}
		if errors.Is(err, os.ErrNotExist) {
			return "conflict file not found"
		}
		return fmt.Sprintf("rename conflict file without replacing target: %v", err)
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
	info, err := os.Stat(absPath)
	if err != nil {
		return fmt.Sprintf("error:%v", err)
	}
	if !info.Mode().IsRegular() {
		return "error:not a regular file"
	}
	// Refuse before reading: a note above the bound is never loaded into
	// memory, let alone handed across the bridge (#184).
	if info.Size() > maxReadFileBytes {
		return fmt.Sprintf("error:too large:%d", info.Size())
	}
	f, err := os.Open(absPath)
	if err != nil {
		return fmt.Sprintf("error:%v", err)
	}
	defer f.Close()
	// Read at most one byte past the bound, so a file that grew since the
	// stat is still refused instead of loaded in full.
	data, err := io.ReadAll(io.LimitReader(f, maxReadFileBytes+1))
	if err != nil {
		return fmt.Sprintf("error:%v", err)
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

// ResolveConflict resolves a sync conflict for a folder.
// conflictFileName is the relative path of the conflict file within the folder.
// If keepConflict is true, the conflict version replaces the original.
// If keepConflict is false, the conflict file is simply deleted.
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

	if _, err := os.Stat(conflictPath); os.IsNotExist(err) {
		return "conflict file not found"
	}

	if keepConflict {
		name := filepath.Base(conflictFileName)
		matches := conflictPattern.FindStringSubmatch(name)
		if matches == nil {
			return "invalid conflict filename"
		}

		originalName := matches[1] + matches[4]
		originalPath := filepath.Join(filepath.Dir(conflictPath), originalName)

		if err := replaceConflictAndRemoveSource(conflictPath, originalPath, systemConflictFileOperations()); err != nil {
			return err.Error()
		}
		return ""
	}

	if err := os.Remove(conflictPath); err != nil {
		return fmt.Sprintf("delete conflict file: %v", err)
	}

	return ""
}

func replaceConflictAndRemoveSource(conflictPath, originalPath string, ops conflictFileOperations) error {
	if err := replaceConflictOriginal(conflictPath, originalPath, ops); err != nil {
		return err
	}
	if err := ops.remove(conflictPath); err != nil {
		return fmt.Errorf("delete conflict file: %w", err)
	}
	return nil
}

func replaceConflictOriginal(conflictPath, originalPath string, ops conflictFileOperations) error {
	data, err := ops.readFile(conflictPath)
	if err != nil {
		return fmt.Errorf("read conflict file: %w", err)
	}

	// Preserve the current original's mode. A missing original is a supported
	// promotion case and keeps the historical 0644 default; every other stat
	// error is ambiguous and must fail before creating or changing anything.
	perm := os.FileMode(0o644)
	if info, statErr := ops.stat(originalPath); statErr == nil {
		perm = info.Mode()
	} else if !os.IsNotExist(statErr) {
		return fmt.Errorf("stat original file: %w", statErr)
	}

	tempFile, err := ops.createTemp(filepath.Dir(originalPath), conflictResolveTempPattern)
	if err != nil {
		return fmt.Errorf("create temp file: %w", err)
	}
	tempPath := tempFile.Name()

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
		return fmt.Errorf("close temp file: %w", err)
	}

	// The successful same-directory rename is the commit point. Do not defer a
	// path-based Remove: after this rename the old temp path is free and may be
	// reused by another process, so that pathname no longer proves ownership.
	if err := ops.rename(tempPath, originalPath); err != nil {
		// Leave our reserved temp entry in place on failure. Syncthing ignores the
		// prefix and its normal stale-temp policy can remove abandoned entries.
		return fmt.Errorf("replace original file: %w", err)
	}

	return nil
}

func closeConflictTempAfterError(tempFile conflictTempFile, operation string, operationErr error) error {
	if closeErr := tempFile.Close(); closeErr != nil {
		return fmt.Errorf("%s: %v; close temp file: %v", operation, operationErr, closeErr)
	}
	return fmt.Errorf("%s: %w", operation, operationErr)
}

// RemoveConflictFilesForOriginal removes every sync-conflict copy of the file
// at originalPath inside the given folder. The original file is NOT touched.
//
// Returns a JSON string of the form:
//
//	{"removed": <int>, "error": "<msg or empty>"}
//
// Possible error envelopes: "syncthing not running", "folder not found",
// "invalid path: outside folder root", or "remove <name>: <err>" if an
// individual deletion failed mid-loop.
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

	dir := filepath.Dir(absOriginal)
	baseName := filepath.Base(originalPath)
	ext := filepath.Ext(baseName)
	stem := strings.TrimSuffix(baseName, ext)
	// Common prefix of every conflict copy of this file.
	conflictPrefix := stem + ".sync-conflict-"

	entries, err := os.ReadDir(dir)
	if err != nil {
		// If the directory does not exist there are simply no conflicts to remove.
		if os.IsNotExist(err) {
			return emit(result{Removed: 0})
		}
		return emit(result{Error: fmt.Sprintf("read dir: %v", err)})
	}

	removed := 0
	for _, e := range entries {
		if e.IsDir() {
			continue
		}
		name := e.Name()
		if !strings.HasPrefix(name, conflictPrefix) {
			continue
		}
		// Must also match the canonical conflict regex so we only delete real
		// Syncthing-generated copies, not user files that happen to share the prefix.
		matches := conflictPattern.FindStringSubmatch(name)
		if matches == nil {
			continue
		}
		// Defensive: matched stem must equal what we expected.
		if matches[1] != stem {
			continue
		}
		// Extension on the conflict copy must equal the original's extension
		// (handles files where stem itself contains dots).
		if matches[4] != ext {
			continue
		}
		fullPath := filepath.Join(dir, name)
		if err := os.Remove(fullPath); err != nil {
			return emit(result{Removed: removed, Error: fmt.Sprintf("remove %s: %v", name, err)})
		}
		removed++
	}

	return emit(result{Removed: removed})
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
