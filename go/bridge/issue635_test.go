package bridge

import (
	"bufio"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"testing"
	"time"

	"github.com/syncthing/syncthing/lib/config"
)

// On iOS Syncthing runs no filesystem watcher (fork patch 012, decision 110):
// its kqueue backend holds a descriptor per file and directory, and vaults of
// about 10,000 entries in total used them all up. A change waits for a rescan.

// The three ways a folder starts: with Syncthing, after a pause, and after a
// change of its configuration that restarts it.
const (
	issue635Started   = "issue635-started"
	issue635Resumed   = "issue635-resumed"
	issue635Restarted = "issue635-restarted"
)

var issue635Folders = []string{issue635Started, issue635Resumed, issue635Restarted}

// issue635Indexed reports whether this device's index holds the note.
func issue635Indexed(t *testing.T, folderID, name string) bool {
	t.Helper()
	fi, found := issue617LocalEntry(t, folderID, name)
	return found && !fi.IsDeleted()
}

func issue635Write(t *testing.T, configDir, folderID, name string) {
	t.Helper()
	if err := os.WriteFile(filepath.Join(configDir, folderID, name), []byte("# "+name+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
}

// issue635Settled returns once a scan has indexed the note and the folder is idle.
func issue635Settled(t *testing.T, folderID, name, what string) {
	t.Helper()
	waitFor(t, what+" to index "+name+" in "+folderID, 60*time.Second, func() bool {
		return issue635Indexed(t, folderID, name) && issue465FolderState(t, folderID) == "idle"
	})
}

func issue635Modify(t *testing.T, folderID, what string, change func(*config.FolderConfiguration)) {
	t.Helper()
	waiter, err := stCfg.Modify(func(cfg *config.Configuration) {
		for i := range cfg.Folders {
			if cfg.Folders[i].ID == folderID {
				change(&cfg.Folders[i])
			}
		}
	})
	if err != nil {
		t.Fatalf("%s: %v", what, err)
	}
	waiter.Wait()
}

// issue635Start starts Syncthing and returns once each folder's first scan has
// indexed the note written before the start.
func issue635Start(t *testing.T, configDir, before string) {
	t.Helper()
	for _, id := range issue635Folders {
		issue635Write(t, configDir, id, before)
	}
	if errMsg := StartSyncthing(configDir); errMsg != "" {
		t.Fatalf("StartSyncthing() = %q", errMsg)
	}
	for _, id := range issue635Folders {
		issue635Settled(t, id, before, "the first scan")
	}
}

func TestIssue635_AChangeWaitsForTheRescanAndTheConfigurationStays(t *testing.T) {
	saved := filesystemWatchersDisabled
	t.Cleanup(func() { filesystemWatchersDisabled = saved })

	configDir := testConfigDir(t)
	if errMsg := StartSyncthing(configDir); errMsg != "" {
		t.Fatalf("StartSyncthing() = %q", errMsg)
	}
	for _, id := range issue635Folders {
		if errMsg := AddFolder(id, id, filepath.Join(configDir, id)); errMsg != "" {
			t.Fatalf("AddFolder(%s) = %q", id, errMsg)
		}
		// A watcher would scan a change after one second; the timed rescan
		// is two hours away (a start lowers only 3600 s).
		issue635Modify(t, id, "configure "+id, func(f *config.FolderConfiguration) {
			f.FSWatcherDelayS = 1
			f.RescanIntervalS = 7200
		})
	}
	if errMsg := StopSyncthing(); errMsg != "" {
		t.Fatalf("StopSyncthing() = %q", errMsg)
	}

	// Where the bridge lets Syncthing watch, as on macOS and Linux, a watcher
	// indexes a note within seconds: the test can see one.
	filesystemWatchersDisabled = false
	issue635Start(t, configDir, "before-watched.md")
	issue635Write(t, configDir, issue635Started, "watched.md")
	written := time.Now()
	waitFor(t, "a watcher to index watched.md", 30*time.Second, func() bool {
		return issue635Indexed(t, issue635Started, "watched.md")
	})
	t.Logf("the watcher indexed the note after %v", time.Since(written).Round(100*time.Millisecond))
	if errMsg := StopSyncthing(); errMsg != "" {
		t.Fatalf("StopSyncthing() = %q", errMsg)
	}

	// As on iOS: the same configuration, and no watcher after any start.
	filesystemWatchersDisabled = true
	issue635Start(t, configDir, "before-unwatched.md")
	issue635Write(t, configDir, issue635Resumed, "paused.md")
	issue635Modify(t, issue635Resumed, "pause", func(f *config.FolderConfiguration) { f.Paused = true })
	issue635Modify(t, issue635Resumed, "resume", func(f *config.FolderConfiguration) { f.Paused = false })
	issue635Settled(t, issue635Resumed, "paused.md", "the scan after the resume")
	issue635Write(t, configDir, issue635Restarted, "restarted.md")
	issue635Modify(t, issue635Restarted, "restart", func(f *config.FolderConfiguration) { f.MaxConflicts++ })
	issue635Settled(t, issue635Restarted, "restarted.md", "the scan after the restart")

	for _, id := range issue635Folders {
		issue635Write(t, configDir, id, "unwatched.md")
	}
	for deadline := time.Now().Add(8 * time.Second); time.Now().Before(deadline); time.Sleep(250 * time.Millisecond) {
		for _, id := range issue635Folders {
			if issue635Indexed(t, id, "unwatched.md") {
				t.Fatalf("a watcher indexed unwatched.md in %s (is fork patch 012 applied?)", id)
			}
		}
	}

	// The configuration is not migrated: it still asks for a watcher.
	onDisk, err := os.ReadFile(filepath.Join(configDir, "config.xml"))
	if err != nil {
		t.Fatal(err)
	}
	for _, id := range issue635Folders {
		if folder, _, _ := getFolderConfig(id); !folder.FSWatcherEnabled {
			t.Errorf("the configuration of %s no longer enables the watcher", id)
		}
		if !regexp.MustCompile(`<folder id="` + id + `"[^>]* fsWatcherEnabled="true"`).Match(onDisk) {
			t.Errorf("config.xml no longer enables the watcher of %s", id)
		}
	}

	// The rescan finds the note.
	for _, id := range issue635Folders {
		if errMsg := RescanFolder(id); errMsg != "" {
			t.Fatalf("RescanFolder(%s) = %q", id, errMsg)
		}
		if !issue635Indexed(t, id, "unwatched.md") {
			t.Errorf("the rescan did not index unwatched.md in %s", id)
		}
	}
}

// Every place in Syncthing that reads or sets a folder's watcher setting was
// read for decision 110 and is listed here with what it does. Fork patch 012
// turns the setting off where a folder starts, in the copy the model and the
// folder keep: a Syncthing bump that adds a use, changes its text or moves it
// to another file fails this test until someone has read whether the use sees
// that copy or could start a watcher on iOS again.
//
// It is a search of the source's text, line by line: it cannot see the
// setting reached through reflection or a variable of another name, or a use
// only in test files. A use that moves within its file keeps its text and passes.
func TestIssue635_EveryUseOfTheWatcherSettingWasRead(t *testing.T) {
	read := []struct {
		file, line string
		times      int
	}{
		// The setting, and the configuration's own rule: a folder without a
		// watcher delay gets no watcher.
		{"lib/config/folderconfiguration.go", "FSWatcherEnabled        bool                        `json:\"fsWatcherEnabled\" xml:\"fsWatcherEnabled,attr\" default:\"true\"`", 1},
		{"lib/config/folderconfiguration.go", "f.FSWatcherEnabled = false", 1},
		// Fork patch 012: while the bridge asks for it, a folder starts with
		// the setting off, in the copy the model keeps and the folder gets.
		{"lib/model/model.go", "cfg.FSWatcherEnabled = false", 1},
		// The folder reads its copy at its start, when its filters change and
		// when its error changes; with the copy off, none of them watches.
		{"lib/model/folder.go", "if f.FSWatcherEnabled && f.getHealthErrorAndLoadIgnores() == nil {", 1},
		{"lib/model/folder.go", "if f.FSWatcherEnabled {", 2},
		// A restore of versions scans the folder when the model's copy has
		// no watcher.
		{"lib/model/model.go", "if !fcfg.FSWatcherEnabled {", 1},
		// A folder Syncthing accepts by itself for an untrusted device, which
		// the bridge never lets it do.
		{"lib/model/model.go", "fcfg.FSWatcherEnabled = false", 1},
		// The usage report, which the bridge turns off.
		{"lib/ur/usage_report.go", "if cfg.FSWatcherEnabled {", 1},
		{"lib/ur/usage_report.go", "report.FolderUsesV3.FsWatcherEnabled++", 1},
		{"lib/ur/contract/contract.go", "FsWatcherEnabled        int            `json:\"fsWatcherEnabled,omitempty\" metric:\"folder_feature{feature=FSWatcherEnabled},summary\" since:\"3\"`", 1},
	}
	use := regexp.MustCompile(`(?i)\bfswatcherenabled\b`)
	root := filepath.Join("..", "_syncthing_patched")
	found := map[string]int{}
	for _, dir := range []string{"lib", "internal", "cmd"} {
		err := filepath.WalkDir(filepath.Join(root, dir), func(path string, d fs.DirEntry, err error) error {
			if err != nil {
				return err
			}
			if d.IsDir() || !strings.HasSuffix(path, ".go") || strings.HasSuffix(path, "_test.go") {
				return nil
			}
			file, err := os.Open(path)
			if err != nil {
				return err
			}
			defer file.Close()
			rel, _ := filepath.Rel(root, path)
			lines := bufio.NewScanner(file)
			lines.Buffer(make([]byte, 0, 1<<20), 1<<20)
			for lines.Scan() {
				line := strings.TrimSpace(lines.Text())
				if strings.HasPrefix(line, "//") || !use.MatchString(line) {
					continue
				}
				found[filepath.ToSlash(rel)+"\t"+line]++
			}
			return lines.Err()
		})
		if err != nil {
			t.Fatalf("read Syncthing's source (run `make patch` first): %v", err)
		}
	}
	listed := map[string]int{}
	for _, r := range read {
		listed[r.file+"\t"+r.line] += r.times
	}
	var unread, gone []string
	for key, n := range found {
		if listed[key] != n {
			unread = append(unread, key)
		}
	}
	for key := range listed {
		if found[key] == 0 {
			gone = append(gone, key)
		}
	}
	sort.Strings(unread)
	sort.Strings(gone)
	for _, key := range unread {
		t.Errorf("a use of the watcher setting that was not read for decision 110 (%d times): %s", found[key], key)
	}
	for _, key := range gone {
		t.Errorf("a use read for decision 110 is gone or moved: %s", key)
	}
}
