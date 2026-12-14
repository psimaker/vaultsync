package bridge

import (
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

// A deletion that wins against an edit made here leaves the edit as a
// conflict copy without its note (#604, decision 106): the read says the note
// does not exist, and each action checks the note when it acts.

const (
	issue604NoteName = "Note.md"
	issue604CopyName = "Note.sync-conflict-20261211-072541-GZOZEW2.md"
	issue604CopyText = "issue-604-the-edit-made-here"
	issue604NoteText = "issue-604-the-note"
	issue604Glob     = "Note.sync-conflict-*"
	// The two lines the skip writes for the note (#617).
	issue604NoteLine   = "/Note.md"
	issue604CopiesLine = "/Note.sync-conflict-*.md"
)

// issue604CopyWithoutNote adds a folder that holds a conflict copy and no note.
func issue604CopyWithoutNote(t *testing.T, base, folderID string) string {
	t.Helper()
	folder := issue151Folder(t, base, folderID)
	issue151Write(t, filepath.Join(folder, issue604CopyName), issue604CopyText)
	issue144AssertPathMissing(t, filepath.Join(folder, issue604NoteName))
	return folder
}

// issue604CopyAndNote adds a folder that holds a conflict copy and its note.
func issue604CopyAndNote(t *testing.T, base, folderID string) string {
	t.Helper()
	folder := issue604CopyWithoutNote(t, base, folderID)
	issue151Write(t, filepath.Join(folder, issue604NoteName), issue604NoteText)
	return folder
}

// issue604ChangeAtCheck calls change before the conflict functions' nth look
// at name.
func issue604ChangeAtCheck(t *testing.T, name string, nth int, change func(path string)) {
	t.Helper()
	check := lstatInFolder
	t.Cleanup(func() { lstatInFolder = check })
	seen := 0
	lstatInFolder = func(dir *os.Root, entry string) (os.FileInfo, error) {
		if entry == name {
			seen++
			if seen == nth {
				change(filepath.Join(dir.Name(), entry))
			}
		}
		return check(dir, entry)
	}
}

func issue604Remove(t *testing.T) func(path string) {
	return func(path string) {
		if err := os.Remove(path); err != nil {
			t.Errorf("remove %q: %v", filepath.Base(path), err)
		}
	}
}

func issue604MakeDirectory(t *testing.T) func(path string) {
	return func(path string) {
		if err := os.Remove(path); err != nil {
			t.Errorf("remove %q: %v", filepath.Base(path), err)
		}
		if err := os.Mkdir(path, 0o700); err != nil {
			t.Errorf("make the directory %q: %v", filepath.Base(path), err)
		}
	}
}

func issue604WriteNote(t *testing.T) func(path string) {
	return func(path string) {
		if err := os.WriteFile(path, []byte(issue604NoteText), 0o600); err != nil {
			t.Errorf("write %q: %v", filepath.Base(path), err)
		}
	}
}

// issue604Filters returns the folder's filter lines as the app reads them.
func issue604Filters(t *testing.T, folderID string) []string {
	t.Helper()
	var lines []string
	if err := json.Unmarshal([]byte(GetFolderIgnores(folderID)), &lines); err != nil {
		t.Fatalf("GetFolderIgnores: %v", err)
	}
	return lines
}

// issue604SetFilters writes the folder's filters once its marker is there.
func issue604SetFilters(t *testing.T, folderID string, lines ...string) {
	t.Helper()
	waitForFolderMarker(t, folderID)
	data, _ := json.Marshal(lines)
	if errMsg := SetFolderIgnores(folderID, string(data)); errMsg != "" {
		t.Fatalf("SetFolderIgnores = %q", errMsg)
	}
}

func issue604Skip(t *testing.T, folderID string) issue151RemoveResult {
	t.Helper()
	var result issue151RemoveResult
	raw := SkipFileAndRemoveConflictCopies(folderID, issue604NoteName)
	if err := json.Unmarshal([]byte(raw), &result); err != nil {
		t.Fatalf("SkipFileAndRemoveConflictCopies unmarshal: %v (raw %q)", err, raw)
	}
	return result
}

func TestIssue604_TheReadOfAMissingNoteAnswersNotFound(t *testing.T) {
	base := issue151Engine(t)
	const folderID = "issue604read"
	issue604CopyWithoutNote(t, base, folderID)

	if got := ReadFileContent(folderID, issue604NoteName); got != "error:not found" {
		t.Errorf("ReadFileContent(the missing note) = %q, want %q", got, "error:not found")
	}
	if got := ReadFileContent(folderID, filepath.Join("Gone", issue604NoteName)); got != "error:not found" {
		t.Errorf("ReadFileContent(a note in a missing directory) = %q, want %q", got, "error:not found")
	}
	if got := ReadFileContent(folderID, issue604CopyName); got != issue604CopyText {
		t.Errorf("ReadFileContent(the copy) = %q, want its text", got)
	}
}

func TestIssue604_KeepingTheNoteRefusesWithoutANote(t *testing.T) {
	base := issue151Engine(t)
	const folderID = "issue604keepnote"
	folder := issue604CopyWithoutNote(t, base, folderID)

	if got := ResolveConflict(folderID, issue604CopyName, false); got != "original file not found" {
		t.Errorf("ResolveConflict(keepConflict: false) without the note = %q, want %q", got, "original file not found")
	}
	issue144AssertFileBytes(t, filepath.Join(folder, issue604CopyName), []byte(issue604CopyText))
	issue144AssertPathMissing(t, filepath.Join(folder, issue604NoteName))
}

func TestIssue604_KeepingTheNoteNeedsARegularFile(t *testing.T) {
	base := issue151Engine(t)

	t.Run("a directory", func(t *testing.T) {
		const folderID = "issue604keepnotedir"
		folder := issue604CopyWithoutNote(t, base, folderID)
		if err := os.Mkdir(filepath.Join(folder, issue604NoteName), 0o700); err != nil {
			t.Fatal(err)
		}
		if got := ResolveConflict(folderID, issue604CopyName, false); got != originalNotRegularError {
			t.Errorf("ResolveConflict(keepConflict: false) = %q, want %q", got, originalNotRegularError)
		}
		issue144AssertFileBytes(t, filepath.Join(folder, issue604CopyName), []byte(issue604CopyText))
	})

	t.Run("a note that goes after the copy's check", func(t *testing.T) {
		const folderID = "issue604keepnotegone"
		folder := issue604CopyAndNote(t, base, folderID)
		issue604ChangeAtCheck(t, issue604CopyName, 1, func(string) { issue604Remove(t)(filepath.Join(folder, issue604NoteName)) })
		if got := ResolveConflict(folderID, issue604CopyName, false); got != originalMissingError {
			t.Errorf("ResolveConflict(keepConflict: false) = %q, want %q", got, originalMissingError)
		}
		issue144AssertFileBytes(t, filepath.Join(folder, issue604CopyName), []byte(issue604CopyText))
	})

	t.Run("a note that is there", func(t *testing.T) {
		const folderID = "issue604keepnotethere"
		folder := issue604CopyAndNote(t, base, folderID)
		if got := ResolveConflict(folderID, issue604CopyName, false); got != "" {
			t.Errorf("ResolveConflict(keepConflict: false) = %q, want success", got)
		}
		issue144AssertPathMissing(t, filepath.Join(folder, issue604CopyName))
		issue144AssertFileBytes(t, filepath.Join(folder, issue604NoteName), []byte(issue604NoteText))
	})
}

func TestIssue604_RestoreGivesTheCopyTheNotesName(t *testing.T) {
	base := issue151Engine(t)
	const folderID = "issue604restore"
	folder := issue604CopyWithoutNote(t, base, folderID)
	issue151Write(t, filepath.Join(folder, "Daily", issue604CopyName), issue604CopyText+"-daily")

	for _, dir := range []string{"", "Daily"} {
		if got := RestoreNoteFromConflictCopy(folderID, filepath.Join(dir, issue604CopyName)); got != "" {
			t.Errorf("RestoreNoteFromConflictCopy(%q) = %q, want success", dir, got)
		}
	}
	issue144AssertFileBytes(t, filepath.Join(folder, issue604NoteName), []byte(issue604CopyText))
	issue144AssertFileBytes(t, filepath.Join(folder, "Daily", issue604NoteName), []byte(issue604CopyText+"-daily"))
	issue144AssertPathMissing(t, filepath.Join(folder, issue604CopyName))
	issue144AssertPathMissing(t, filepath.Join(folder, "Daily", issue604CopyName))

	if got := RestoreNoteFromConflictCopy(folderID, issue604CopyName); got != "conflict file not found" {
		t.Errorf("RestoreNoteFromConflictCopy(a copy that is gone) = %q, want %q", got, "conflict file not found")
	}
	if got := RestoreNoteFromConflictCopy(folderID, issue604NoteName); got != "invalid conflict filename" {
		t.Errorf("RestoreNoteFromConflictCopy(the note) = %q, want %q", got, "invalid conflict filename")
	}
}

func TestIssue604_RestoreReplacesNothing(t *testing.T) {
	base := issue151Engine(t)

	t.Run("a note that is there", func(t *testing.T) {
		const folderID = "issue604restorethere"
		folder := issue604CopyAndNote(t, base, folderID)
		if got := RestoreNoteFromConflictCopy(folderID, issue604CopyName); got != originalExistsError {
			t.Errorf("RestoreNoteFromConflictCopy = %q, want %q", got, originalExistsError)
		}
		issue144AssertFileBytes(t, filepath.Join(folder, issue604NoteName), []byte(issue604NoteText))
		issue144AssertFileBytes(t, filepath.Join(folder, issue604CopyName), []byte(issue604CopyText))
	})

	t.Run("a link at the note's name", func(t *testing.T) {
		const folderID = "issue604restorelink"
		folder := issue604CopyWithoutNote(t, base, folderID)
		issue151Link(t, "elsewhere.md", filepath.Join(folder, issue604NoteName))
		if got := RestoreNoteFromConflictCopy(folderID, issue604CopyName); got != originalExistsError {
			t.Errorf("RestoreNoteFromConflictCopy = %q, want %q", got, originalExistsError)
		}
		issue151AssertLink(t, filepath.Join(folder, issue604NoteName), "elsewhere.md")
		issue144AssertFileBytes(t, filepath.Join(folder, issue604CopyName), []byte(issue604CopyText))
	})

	t.Run("a note that comes back after the copy's check", func(t *testing.T) {
		const folderID = "issue604restorecameback"
		folder := issue604CopyWithoutNote(t, base, folderID)
		issue604ChangeAtCheck(t, issue604CopyName, 1, func(string) { issue604WriteNote(t)(filepath.Join(folder, issue604NoteName)) })
		if got := RestoreNoteFromConflictCopy(folderID, issue604CopyName); got != originalExistsError {
			t.Errorf("RestoreNoteFromConflictCopy = %q, want %q", got, originalExistsError)
		}
		issue144AssertFileBytes(t, filepath.Join(folder, issue604NoteName), []byte(issue604NoteText))
		issue144AssertFileBytes(t, filepath.Join(folder, issue604CopyName), []byte(issue604CopyText))
	})
}

func TestIssue604_DeletingTheCopyNeedsTheNoteGone(t *testing.T) {
	base := issue151Engine(t)

	t.Run("a note that is gone", func(t *testing.T) {
		const folderID = "issue604deletegone"
		folder := issue604CopyWithoutNote(t, base, folderID)
		if got := DeleteConflictCopyOfMissingNote(folderID, issue604CopyName); got != "" {
			t.Errorf("DeleteConflictCopyOfMissingNote = %q, want success", got)
		}
		issue144AssertPathMissing(t, filepath.Join(folder, issue604CopyName))
		issue144AssertPathMissing(t, filepath.Join(folder, issue604NoteName))
	})

	t.Run("a note that is there", func(t *testing.T) {
		const folderID = "issue604deletethere"
		folder := issue604CopyAndNote(t, base, folderID)
		if got := DeleteConflictCopyOfMissingNote(folderID, issue604CopyName); got != originalExistsError {
			t.Errorf("DeleteConflictCopyOfMissingNote = %q, want %q", got, originalExistsError)
		}
		issue144AssertFileBytes(t, filepath.Join(folder, issue604CopyName), []byte(issue604CopyText))
	})

	t.Run("a directory at the note's name", func(t *testing.T) {
		const folderID = "issue604deletedir"
		folder := issue604CopyWithoutNote(t, base, folderID)
		if err := os.Mkdir(filepath.Join(folder, issue604NoteName), 0o700); err != nil {
			t.Fatal(err)
		}
		if got := DeleteConflictCopyOfMissingNote(folderID, issue604CopyName); got != originalExistsError {
			t.Errorf("DeleteConflictCopyOfMissingNote = %q, want %q", got, originalExistsError)
		}
		issue144AssertFileBytes(t, filepath.Join(folder, issue604CopyName), []byte(issue604CopyText))
	})

	t.Run("a note that comes back after the copy's check", func(t *testing.T) {
		const folderID = "issue604deletecameback"
		folder := issue604CopyWithoutNote(t, base, folderID)
		issue604ChangeAtCheck(t, issue604CopyName, 1, func(string) { issue604WriteNote(t)(filepath.Join(folder, issue604NoteName)) })
		if got := DeleteConflictCopyOfMissingNote(folderID, issue604CopyName); got != originalExistsError {
			t.Errorf("DeleteConflictCopyOfMissingNote = %q, want %q", got, originalExistsError)
		}
		issue144AssertFileBytes(t, filepath.Join(folder, issue604CopyName), []byte(issue604CopyText))
	})
}

func TestIssue604_TheSkipNeedsTheNote(t *testing.T) {
	base := issue151Engine(t)

	t.Run("a note that is gone writes nothing", func(t *testing.T) {
		const folderID = "issue604skipgone"
		folder := issue604CopyWithoutNote(t, base, folderID)
		issue604SetFilters(t, folderID, "kept-rule")
		before := issue604FilterFile(t, folder)
		if got := issue604Skip(t, folderID); got.Error != originalMissingError || got.Removed != 0 {
			t.Errorf("skip = %+v, want the refusal %q with nothing removed", got, originalMissingError)
		}
		if got := issue604Filters(t, folderID); !reflect.DeepEqual(got, []string{"kept-rule"}) {
			t.Errorf("filters = %q, want them as they were", got)
		}
		// The engine writes the filters by a rename: one written and taken
		// out again would be another file.
		if !os.SameFile(before, issue604FilterFile(t, folder)) {
			t.Errorf("the filters were written for a note that is gone")
		}
		issue144AssertFileBytes(t, filepath.Join(folder, issue604CopyName), []byte(issue604CopyText))
	})

	t.Run("a note that goes after the write takes the lines out", func(t *testing.T) {
		const folderID = "issue604skipwindow"
		folder := issue604CopyAndNote(t, base, folderID)
		issue604SetFilters(t, folderID, "kept-rule")
		// The first look is before the write, the second after it.
		issue604ChangeAtCheck(t, issue604NoteName, 2, issue604Remove(t))
		if got := issue604Skip(t, folderID); got.Error != originalMissingError || got.Removed != 0 {
			t.Errorf("skip = %+v, want the refusal %q with nothing removed", got, originalMissingError)
		}
		if got := issue604Filters(t, folderID); !reflect.DeepEqual(got, []string{"kept-rule"}) {
			t.Errorf("filters = %q, want them as they were", got)
		}
		issue144AssertFileBytes(t, filepath.Join(folder, issue604CopyName), []byte(issue604CopyText))
	})

	t.Run("a note that goes between two copies keeps the second", func(t *testing.T) {
		const folderID = "issue604skipbetween"
		folder := issue604CopyAndNote(t, base, folderID)
		const second = "Note.sync-conflict-20261212-080000-GZOZEW2.md"
		issue151Write(t, filepath.Join(folder, second), "issue-604-a-second-copy")
		issue604SetFilters(t, folderID, "kept-rule")
		// Before the write, after it, before the first copy, before the second.
		issue604ChangeAtCheck(t, issue604NoteName, 4, issue604Remove(t))
		if got := issue604Skip(t, folderID); got.Error != originalMissingError || got.Removed != 1 {
			t.Errorf("skip = %+v, want the refusal %q after one removal", got, originalMissingError)
		}
		if got := issue604Filters(t, folderID); !reflect.DeepEqual(got, []string{"kept-rule"}) {
			t.Errorf("filters = %q, want them as they were", got)
		}
		issue144AssertPathMissing(t, filepath.Join(folder, issue604CopyName))
		issue144AssertFileBytes(t, filepath.Join(folder, second), []byte("issue-604-a-second-copy"))
	})

	t.Run("a line the filters held before stays", func(t *testing.T) {
		const folderID = "issue604skipownline"
		folder := issue604CopyAndNote(t, base, folderID)
		issue604SetFilters(t, folderID, "kept-rule", issue604NoteName)
		issue604ChangeAtCheck(t, issue604NoteName, 2, issue604Remove(t))
		if got := issue604Skip(t, folderID); got.Error != originalMissingError || got.Removed != 0 {
			t.Errorf("skip = %+v, want the refusal %q with nothing removed", got, originalMissingError)
		}
		want := []string{"kept-rule", issue604NoteName}
		if got := issue604Filters(t, folderID); !reflect.DeepEqual(got, want) {
			t.Errorf("filters = %q, want %q", got, want)
		}
		issue144AssertFileBytes(t, filepath.Join(folder, issue604CopyName), []byte(issue604CopyText))
	})

	t.Run("a note that becomes a directory after the write takes the lines out", func(t *testing.T) {
		const folderID = "issue604skipdirectory"
		folder := issue604CopyAndNote(t, base, folderID)
		issue604SetFilters(t, folderID, "kept-rule")
		issue604ChangeAtCheck(t, issue604NoteName, 2, issue604MakeDirectory(t))
		if got := issue604Skip(t, folderID); got.Error != originalNotRegularError || got.Removed != 0 {
			t.Errorf("skip = %+v, want the refusal %q with nothing removed", got, originalNotRegularError)
		}
		if got := issue604Filters(t, folderID); !reflect.DeepEqual(got, []string{"kept-rule"}) {
			t.Errorf("filters = %q, want them as they were", got)
		}
		issue144AssertFileBytes(t, filepath.Join(folder, issue604CopyName), []byte(issue604CopyText))
	})

	t.Run("a note without copies that goes after the write takes the lines out", func(t *testing.T) {
		const folderID = "issue604skipnocopy"
		folder := issue151Folder(t, base, folderID)
		issue151Write(t, filepath.Join(folder, issue604NoteName), issue604NoteText)
		issue604SetFilters(t, folderID, "kept-rule")
		issue604ChangeAtCheck(t, issue604NoteName, 2, issue604Remove(t))
		if got := issue604Skip(t, folderID); got.Error != originalMissingError || got.Removed != 0 {
			t.Errorf("skip = %+v, want the refusal %q with nothing removed", got, originalMissingError)
		}
		if got := issue604Filters(t, folderID); !reflect.DeepEqual(got, []string{"kept-rule"}) {
			t.Errorf("filters = %q, want them as they were", got)
		}
	})

	t.Run("a note that is there is skipped as before", func(t *testing.T) {
		const folderID = "issue604skipthere"
		folder := issue604CopyAndNote(t, base, folderID)
		issue604SetFilters(t, folderID, "kept-rule", issue604NoteName)
		if got := issue604Skip(t, folderID); got.Error != "" || got.Removed != 1 {
			t.Errorf("skip = %+v, want the copy removed", got)
		}
		want := []string{"kept-rule", issue604NoteName, issue604NoteLine, issue604CopiesLine}
		if got := issue604Filters(t, folderID); !reflect.DeepEqual(got, want) {
			t.Errorf("filters = %q, want %q", got, want)
		}
		issue144AssertPathMissing(t, filepath.Join(folder, issue604CopyName))
		issue144AssertFileBytes(t, filepath.Join(folder, issue604NoteName), []byte(issue604NoteText))

		if got := issue604Skip(t, folderID); got.Error != "" || got.Removed != 0 {
			t.Errorf("second skip = %+v, want nothing to do", got)
		}
		if got := issue604Filters(t, folderID); !reflect.DeepEqual(got, want) {
			t.Errorf("filters after a second skip = %q, want %q", got, want)
		}
	})
}

func issue604FilterFile(t *testing.T, folder string) os.FileInfo {
	t.Helper()
	info, err := os.Stat(filepath.Join(folder, ".stignore"))
	if err != nil {
		t.Fatalf("stat the filters: %v", err)
	}
	return info
}

// A folder Syncthing refuses gets nothing removed by the skip, also when its
// filters already hold both lines; a folder that is gone answers as such.
func TestIssue604_TheSkipAsksTheFoldersCheckFirst(t *testing.T) {
	base := issue151Engine(t)

	t.Run("a folder without its marker keeps the copy", func(t *testing.T) {
		const folderID = "issue604skipnomarker"
		folder := issue604CopyAndNote(t, base, folderID)
		issue604SetFilters(t, folderID, issue604NoteName, issue604Glob)
		if err := os.RemoveAll(filepath.Join(folder, ".stfolder")); err != nil {
			t.Fatal(err)
		}
		got := issue604Skip(t, folderID)
		if !strings.HasPrefix(got.Error, "folder directory or marker missing") || got.Removed != 0 {
			t.Errorf("skip = %+v, want the folder's refusal with nothing removed", got)
		}
		issue144AssertFileBytes(t, filepath.Join(folder, issue604CopyName), []byte(issue604CopyText))
		issue144AssertFileBytes(t, filepath.Join(folder, issue604NoteName), []byte(issue604NoteText))
	})

	t.Run("a folder that is gone answers as such", func(t *testing.T) {
		const folderID = "issue604skipnofolder"
		folder := issue604CopyAndNote(t, base, folderID)
		waitForFolderMarker(t, folderID)
		if err := os.RemoveAll(folder); err != nil {
			t.Fatal(err)
		}
		got := issue604Skip(t, folderID)
		if !strings.HasPrefix(got.Error, "folder directory or marker missing") || got.Removed != 0 {
			t.Errorf("skip = %+v, want the folder's refusal", got)
		}
		issue144AssertPathMissing(t, folder)
	})
}

// The conflict list reads the folder, not its filters: a copy the filters
// ignore is still listed.
func TestIssue604_AnIgnoredCopyIsStillListed(t *testing.T) {
	base := issue151Engine(t)
	const folderID = "issue604listed"
	issue604CopyWithoutNote(t, base, folderID)
	issue604SetFilters(t, folderID, issue604NoteName, issue604Glob)
	if !issue151Listed(issue151Conflicts(t, folderID), issue604CopyName) {
		t.Errorf("the ignored copy is not listed")
	}
}

func TestIssue604_TheRemovalOfCopiesNeedsTheNote(t *testing.T) {
	base := issue151Engine(t)
	const folderID = "issue604removal"
	folder := issue604CopyWithoutNote(t, base, folderID)
	if got := issue151RemoveCopies(t, folderID, issue604NoteName); got.Error != originalMissingError || got.Removed != 0 {
		t.Errorf("RemoveConflictFilesForOriginal = %+v, want the refusal %q", got, originalMissingError)
	}
	issue144AssertFileBytes(t, filepath.Join(folder, issue604CopyName), []byte(issue604CopyText))
}
