package bridge

import (
	"bufio"
	"encoding/json"
	"io/fs"
	"maps"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/syncthing/syncthing/lib/model"
	"github.com/syncthing/syncthing/lib/protocol"
)

// The engine counts this device's changes in a folder under the folder's
// local index ID (fork patch 008, decision 087). These tests hold what that
// rests on, without a peer.

// issue331NameVersions sets how the engine names a folder's changes, for the
// engine started next, and puts the patch's own rule back when the test ends.
// Only while no engine runs: the engine reads it in each folder's goroutine.
func issue331NameVersions(t *testing.T, name func(folder string, readIndexID func() (protocol.IndexID, error)) (protocol.ShortID, error)) {
	t.Helper()
	original := model.FolderVersionName
	model.FolderVersionName = name
	t.Cleanup(func() {
		StopSyncthing()
		model.FolderVersionName = original
	})
}

// issue331IndexName returns the name the folder's changes carry under the
// patch: its local index ID, as the engine's database holds it now.
func issue331IndexName(t *testing.T, folderID string) protocol.ShortID {
	t.Helper()
	index, err := issue315Store(t).GetIndexID(folderID, protocol.LocalDeviceID)
	if err != nil || index == 0 {
		t.Fatalf("GetIndexID(%s) = %v, %v", folderID, index, err)
	}
	return protocol.ShortID(index)
}

// issue331ChangedBy returns who changed a file last, as this engine's global
// view has it, and the names in its version.
func issue331ChangedBy(t *testing.T, folderID, name string) (protocol.ShortID, []protocol.ShortID) {
	t.Helper()
	internals := getInternals()
	if internals == nil {
		t.Fatal("the engine is not running")
	}
	fi, ok, err := internals.GlobalFileInfo(folderID, name)
	if err != nil || !ok {
		t.Fatalf("GlobalFileInfo(%s) = ok %v, %v", name, ok, err)
	}
	var names []protocol.ShortID
	for _, c := range fi.Version.Counters {
		names = append(names, c.ID)
	}
	return fi.ModifiedBy, names
}

// issue331Indexed writes a note into dir and waits until the folder's index
// holds that many files.
func issue331Indexed(t *testing.T, folderID, dir, name, text string, files int) {
	t.Helper()
	issue331Write(t, dir, name, text)
	waitFor(t, "the note in the folder's index", 60*time.Second, func() bool {
		RescanFolder(folderID)
		var st FolderStatus
		if err := json.Unmarshal([]byte(GetFolderStatusJSON(folderID)), &st); err != nil {
			return false
		}
		return st.LocalFiles == files && st.NeedFiles == 0 && st.State == "idle"
	})
}

// One name for one index, from the folder's first scan on, whichever asks
// for the index ID first: the database creates it once, in GetIndexID, under
// its lock, and the patch only asks. The engine announces the same row to
// every device (generateClusterConfig).
func TestIssue331_AFoldersFirstScanUsesTheIndexIDItAnnounces(t *testing.T) {
	t.Run("the folder asks first", func(t *testing.T) {
		// No file numbers, so the bridge writes no record and does not ask;
		// no device, so no cluster configuration asks either. The folder's
		// first health check is the first to ask.
		original := readStorageAnchor
		readStorageAnchor = func(string) (uint64, error) { return 0, nil }
		t.Cleanup(func() { readStorageAnchor = original })
		var asked atomic.Int32
		issue331NameVersions(t, func(folder string, readIndexID func() (protocol.IndexID, error)) (protocol.ShortID, error) {
			asked.Add(1)
			id, err := readIndexID()
			return protocol.ShortID(id), err
		})
		issue331FirstScanCarriesTheIndexName(t, "issue331-first-folder", nil)
		if asked.Load() == 0 {
			t.Fatal("the folder never asked for its name")
		}
	})
	t.Run("the database is asked first", func(t *testing.T) {
		issue331FirstScanCarriesTheIndexName(t, "issue331-first-db", func(folderID string) protocol.IndexID {
			index, err := issue315Store(t).GetIndexID(folderID, protocol.LocalDeviceID)
			if err != nil || index == 0 {
				t.Fatalf("GetIndexID before the folder exists = %v, %v", index, err)
			}
			return index
		})
	})
	t.Run("many ask at once", func(t *testing.T) {
		base := testConfigDir(t)
		if errMsg := StartSyncthing(base); errMsg != "" {
			t.Fatalf("StartSyncthing() = %q", errMsg)
		}
		store := issue315Store(t)
		ids := make([]protocol.IndexID, 16)
		var wg sync.WaitGroup
		for i := range ids {
			wg.Add(1)
			go func() {
				defer wg.Done()
				ids[i], _ = store.GetIndexID("issue331-many", protocol.LocalDeviceID)
			}()
		}
		wg.Wait()
		for i, id := range ids {
			if id == 0 || id != ids[0] {
				t.Fatalf("the index ID asked for at once: answer %d is %v, answer 0 is %v", i, id, ids[0])
			}
		}
	})
}

// issue331FirstScanCarriesTheIndexName starts an engine, lets before run
// before the folder exists, adds the folder, and checks that its first
// change, and one after a restart, carry the index ID's name alone.
func issue331FirstScanCarriesTheIndexName(t *testing.T, folderID string, before func(folderID string) protocol.IndexID) {
	t.Helper()
	base := testConfigDir(t)
	config := filepath.Join(base, "config")
	if errMsg := StartSyncthing(config); errMsg != "" {
		t.Fatalf("StartSyncthing() = %q", errMsg)
	}
	var early protocol.IndexID
	if before != nil {
		early = before(folderID)
	}
	own := filepath.Join(base, "selected", "Vault")
	if errMsg := AddFolder(folderID, "Vault", own); errMsg != "" {
		t.Fatalf("AddFolder() = %q", errMsg)
	}
	issue331Indexed(t, folderID, own, "first.md", "# First\n", 1)
	name := issue331IndexName(t, folderID)
	if early != 0 && protocol.ShortID(early) != name {
		t.Fatalf("the index ID changed after the folder started: %v before, %v after", early, name)
	}
	mu.Lock()
	device := stMyID.Short()
	mu.Unlock()
	by, names := issue331ChangedBy(t, folderID, "first.md")
	if by != name || len(names) != 1 || names[0] != name {
		t.Fatalf("the first scan named its change %v with names %v; want the index ID's name %v alone (the device's is %v)", by, names, name, device)
	}

	// After a restart the folder goes on under the same name.
	issue315StopWithConfigOnDisk(t, config, folderID)
	if errMsg := StartSyncthing(config); errMsg != "" {
		t.Fatalf("StartSyncthing() again = %q", errMsg)
	}
	issue331Indexed(t, folderID, own, "first.md", "# First\n\nchanged after a restart\n", 1)
	if again := issue331IndexName(t, folderID); again != name {
		t.Fatalf("the index ID changed across a restart: %v, was %v", again, name)
	}
	if by, names := issue331ChangedBy(t, folderID, "first.md"); by != name || len(names) != 1 || names[0] != name {
		t.Fatalf("after a restart the change is named %v with names %v; want %v alone", by, names, name)
	}
}

// A folder whose index ID cannot be read stops (decision 039): it is not
// scanned, its error has a reason of its own, and it never counts a change
// under the device's name instead. The engine logs the failure once, not at
// every scan that asks again. Once the ID reads again it goes on.
func TestIssue331_AFolderWhoseIndexCannotBeReadStops(t *testing.T) {
	const folderID = "issue331-unreadable"
	var failing atomic.Bool
	failing.Store(true)
	issue331NameVersions(t, func(folder string, readIndexID func() (protocol.IndexID, error)) (protocol.ShortID, error) {
		if failing.Load() {
			return 0, os.ErrPermission
		}
		id, err := readIndexID()
		return protocol.ShortID(id), err
	})
	base := testConfigDir(t)
	if errMsg := StartSyncthing(base); errMsg != "" {
		t.Fatalf("StartSyncthing() = %q", errMsg)
	}
	// The folder's logger is taken from the default when the folder is made.
	logPath := filepath.Join(base, "bridge-engine.log")
	captureBridgeLog(t, logPath)
	own := filepath.Join(base, "selected", "Vault")
	if errMsg := AddFolder(folderID, "Vault", own); errMsg != "" {
		t.Fatalf("AddFolder() = %q", errMsg)
	}
	issue331Write(t, own, "note.md", "# Note\n")
	var st FolderStatus
	waitFor(t, "the folder's error", 60*time.Second, func() bool {
		RescanFolder(folderID)
		st = FolderStatus{}
		if err := json.Unmarshal([]byte(GetFolderStatusJSON(folderID)), &st); err != nil {
			return false
		}
		return st.State == "error"
	})
	if st.ErrorReason != "folder_index_unreadable" || st.ErrorMessage != model.ErrNoVersionName.Error() {
		t.Fatalf("the folder's error is %q (%q); want reason folder_index_unreadable with the engine's own text", st.ErrorReason, st.ErrorMessage)
	}
	if st.LocalFiles != 0 {
		t.Fatalf("the folder scanned %d files without a name for its changes", st.LocalFiles)
	}
	if strings.Contains(st.ErrorMessage, own) {
		t.Fatalf("the folder's error names its path: %q", st.ErrorMessage)
	}
	// Each rescan runs in the folder and asks for the name again.
	for range 3 {
		if errMsg := RescanFolder(folderID); errMsg == "" {
			t.Fatalf("a rescan of a folder whose index cannot be read succeeded")
		}
	}
	data, err := os.ReadFile(logPath)
	if err != nil {
		t.Fatal(err)
	}
	if n := strings.Count(string(data), "Failed to read the folder's index ID"); n != 1 {
		t.Errorf("the failure to read the index ID was logged %d times, want once", n)
	}

	failing.Store(false)
	issue331Indexed(t, folderID, own, "note.md", "# Note\n", 1)
	if by, names := issue331ChangedBy(t, folderID, "note.md"); by != issue331IndexName(t, folderID) || len(names) != 1 {
		t.Fatalf("once its index reads, the folder's change is named %v with names %v; want the index ID's name alone", by, names)
	}
}

// The app shows who changed a note in one place: the conflict list, from the
// short ID in a conflict copy's name. A name that is this device's — its own
// short ID, or since decision 087 the folder's index ID — is reported as this
// device's; any other is reported as a device, as before.
func TestIssue331_AConflictCopyNamedAfterThisDeviceIsThisDevices(t *testing.T) {
	const folderID = "issue331-conflicts"
	base := testConfigDir(t)
	if errMsg := StartSyncthing(base); errMsg != "" {
		t.Fatalf("StartSyncthing() = %q", errMsg)
	}
	own := filepath.Join(base, "selected", "Vault")
	if errMsg := AddFolder(folderID, "Vault", own); errMsg != "" {
		t.Fatalf("AddFolder() = %q", errMsg)
	}
	issue331Indexed(t, folderID, own, "note.md", "# Note\n", 1)
	mu.Lock()
	device := stMyID.Short().String()
	mu.Unlock()
	index := issue331IndexName(t, folderID).String()
	const other = "ABCDEFG"
	for _, id := range []string{device, index, other} {
		issue331Write(t, own, "note.sync-conflict-20261127-120000-"+id+".md", "# Note\n\nanother text\n")
	}
	var conflicts []ConflictFile
	if err := json.Unmarshal([]byte(GetConflictFilesJSON(folderID)), &conflicts); err != nil {
		t.Fatal(err)
	}
	want := map[string]bool{device: true, index: true, other: false}
	if len(conflicts) != len(want) {
		t.Fatalf("GetConflictFilesJSON listed %d conflict copies, want %d: %+v", len(conflicts), len(want), conflicts)
	}
	for _, c := range conflicts {
		if mine, ok := want[c.DeviceShortID]; !ok || c.ThisDevice != mine {
			t.Errorf("the conflict copy named %s is this device's: %v, want %v", c.DeviceShortID, c.ThisDevice, mine)
		}
	}
}

// The conflict list asks for a folder's index ID only while the folder is
// in the configuration: the database makes a folder database and an index ID
// for any folder it is asked about, and a folder that is gone must not get
// one (#542 is the same for the record's write).
func TestIssue331_TheConflictListMakesNoIndexForAFolderThatIsGone(t *testing.T) {
	const folderID = "issue331-gone"
	base := testConfigDir(t)
	if errMsg := StartSyncthing(base); errMsg != "" {
		t.Fatalf("StartSyncthing() = %q", errMsg)
	}
	names := thisDevicesNames(folderID)
	mu.Lock()
	device := stMyID.Short().String()
	mu.Unlock()
	// The engine's database lists the folders it holds a database for.
	lister, ok := issue315Store(t).(interface{ ListFolders() ([]string, error) })
	if !ok {
		t.Fatal("the engine's database does not list its folders")
	}
	folders, err := lister.ListFolders()
	if err != nil {
		t.Fatal(err)
	}
	if want := map[string]bool{device: true}; !maps.Equal(names, want) {
		t.Errorf("thisDevicesNames for a folder that is not configured = %v, want only the device's name %v", names, want)
	}
	if slices.Contains(folders, folderID) {
		t.Errorf("the engine has a folder database for %s, which is not configured: %v", folderID, folders)
	}
}

// Every place in the engine that uses the name a folder's changes are
// counted under, or that writes a name into a version, was read for decision
// 087 and is listed here with what it does. A Syncthing bump that adds one,
// changes its text or moves it to another file fails this test until someone
// has read it: whether it now takes the folder's name, or still the
// device's, decides whether a new index can again order its first scan after
// what this device wrote before.
//
// It is a search of the source's text, line by line, and sees what such a
// search can: the names a version is written under (shortID, ShortID,
// ModifiedBy), the calls that write one (SetDeleted, DropOthers, Update with
// a name, updateWithNow, Counter, a Counter literal) and every .Short() of a
// device ID outside a log line. It cannot see a name that reaches a version
// under a word none of these patterns has — a variable of another name
// passed to a call they do not list, an interface or a function value —, a
// call written across lines, or a use only in test files. A use that moves
// within its file keeps its text and passes.
func TestIssue331_EveryUseOfTheVersionNameWasRead(t *testing.T) {
	// Each use, by file and line text, how often, and what it does.
	read := []struct {
		file, line string
		times      int
	}{
		// The folder's name, set by the patch before its first scan or change.
		{"lib/model/folder.go", "shortID       protocol.ShortID", 1},
		{"lib/model/folder.go", "if f.shortID != 0 {", 1},
		{"lib/model/folder.go", "f.shortID = name", 1},
		// Scans: the scanner counts every change it finds under it.
		{"lib/model/folder.go", "ShortID:               f.shortID,", 1},
		// A file gone since the last scan, and the old side of a rename.
		{"lib/model/folder.go", "nf.SetDeleted(f.shortID)", 2},
		// Receive-only and receive-encrypted reverts, a send-only override:
		// run through the folder's requests, after the name is read.
		{"lib/model/folder_recvenc.go", "fi.SetDeleted(f.shortID)", 1},
		{"lib/model/folder_recvonly.go", "fi.SetDeleted(f.shortID)", 1},
		{"lib/model/folder_recvonly.go", "ModifiedBy: f.shortID,", 1},
		{"lib/model/folder_sendonly.go", "need.SetDeleted(f.shortID)", 1},
		{"lib/model/folder_sendonly.go", "have.Version = have.Version.Merge(need.Version).Update(f.shortID)", 1},
		// The device's name, kept by the model and used for no version
		// since the patch.
		{"lib/model/model.go", "shortID         protocol.ShortID", 1},
		{"lib/model/model.go", "shortID:              id.Short(),", 1},
		// The scanner: a change adds the folder's name to the version it
		// had; an item that was invalid keeps only that name.
		{"lib/scanner/walk.go", "dst.Version = src.Version.Update(w.ShortID)", 1},
		{"lib/scanner/walk.go", "dst.ModifiedBy = w.ShortID", 1},
		{"lib/scanner/walk.go", "f.Version = f.Version.DropOthers(w.ShortID)", 3},
		// The protocol's own: what a deletion and the wire carry.
		{"lib/protocol/bep_fileinfo.go", "func (f *FileInfo) SetDeleted(by ShortID) {", 1},
		{"lib/protocol/bep_fileinfo.go", "f.ModifiedBy = by", 1},
		{"lib/protocol/bep_fileinfo.go", "f.Version = f.Version.Update(by)", 1},
		{"lib/protocol/bep_fileinfo.go", "ModifiedBy:         uint64(f.ModifiedBy),", 1},
		{"lib/protocol/bep_fileinfo.go", "ModifiedBy:         ShortID(w.GetModifiedBy()),", 1},
		{"lib/protocol/vector.go", "func (v Vector) DropOthers(id ShortID) Vector {", 1},
		// Not a version's name: the GUI's cookie and login realm, and the
		// check that no two configured devices share a short ID.
		{"lib/api/api_auth.go", "func unauthorized(w http.ResponseWriter, shortID string) {", 1},
		{"lib/api/api_auth.go", "unauthorized(w, m.tokenCookieManager.shortID)", 1},
		{"lib/api/api_auth.go", "w.Header().Set(\"WWW-Authenticate\", fmt.Sprintf(`Basic realm=\"Authorization Required (%s)\"`, shortID))", 1},
		{"lib/api/tokenmanager.go", "cookieName: \"sessionid-\" + shortID,", 1},
		{"lib/api/tokenmanager.go", "func newTokenCookieManager(shortID string, guiCfg config.GUIConfiguration, evLogger events.Logger, miscDB *db.Typed) *tokenCookieManager {", 1},
		{"lib/api/tokenmanager.go", "shortID    string", 1},
		{"lib/api/tokenmanager.go", "shortID:    shortID,", 1},
		{"lib/syncthing/syncthing.go", "exists[shortID] = deviceID", 1},
		{"lib/syncthing/syncthing.go", "if otherID, ok := exists[shortID]; ok {", 1},
		{"lib/syncthing/syncthing.go", "shortID := deviceID.Short()", 1},
		// A device's short ID, used for no version: the GUI's support
		// bundle, token cookie, CSRF manager and its view of this device,
		// a device's description, the index handlers' names, an error's
		// text, the NAT mapping's random seed, and a device ID's log value.
		{"lib/api/api.go", "\"deviceIDShort\": s.id.Short().String(),", 1},
		{"lib/api/api.go", "tokenCookieManager := newTokenCookieManager(s.id.Short().String(), guiCfg, s.evLogger, s.miscDB)", 1},
		{"lib/api/api.go", "var handler http.Handler = newCsrfManager(s.id.Short().String(), \"/rest\", guiCfg, mux, s.miscDB)", 1},
		{"lib/api/api.go", "zipFileName := fmt.Sprintf(\"support-bundle-%s-%s.zip\", s.id.Short().String(), time.Now().Format(\"2006-01-02T150405\"))", 1},
		{"lib/config/deviceconfiguration.go", "return cfg.DeviceID.Short().String()", 1},
		{"lib/config/deviceconfiguration.go", "return fmt.Sprintf(\"%s (%s)\", cfg.Name, cfg.DeviceID.Short())", 1},
		{"lib/model/indexhandler.go", "return fmt.Sprintf(\"indexHandler@%p for %s to %s at %s\", s, s.folder, s.conn.DeviceID().Short(), s.conn)", 1},
		{"lib/model/indexhandler.go", "return fmt.Sprintf(\"indexHandlerRegistry/%v\", r.conn.DeviceID().Short())", 1},
		{"lib/model/model.go", "return nil, fmt.Errorf(\"requestGlobal: no connection to device: %s\", deviceID.Short())", 1},
		{"lib/nat/service.go", "predictableRand := rand.New(rand.NewSource(int64(s.id.Short()) + int64(intAddr.Port) + hash(natd.ID())))", 1},
		{"lib/protocol/deviceid.go", "return slog.StringValue(n.Short().String())", 1},
		// The version itself: its counters, made and read only inside the
		// vector's own methods, the wire's form of a counter, and the one
		// version made outside them, the single counter an untrusted device
		// gets (encryption, which VaultSync does not set up).
		{"lib/protocol/vector.go", "func (v Vector) updateWithNow(id ShortID, now uint64) Vector {", 1},
		{"lib/protocol/vector.go", "return v.updateWithNow(id, now)", 1},
		{"lib/protocol/vector.go", "v.Counters[i] = Counter{ID: ShortID(id), Value: val}", 1},
		{"lib/protocol/vector.go", "return Vector{Counters: append(v.Counters, Counter{", 1},
		{"lib/protocol/vector.go", "return &bep.Counter{", 1},
		{"lib/protocol/vector.go", "return Counter{", 1},
		{"lib/protocol/vector.go", "av = Counter{}", 1},
		{"lib/protocol/vector.go", "bv = Counter{}", 1},
		{"internal/gen/bep/bep.pb.go", "*x = Counter{}", 1},
		{"lib/protocol/encryption.go", "Counters: []Counter{", 1},
	}
	use := regexp.MustCompile(`\bshortID\b|\bShortID\s*:|\bw\.ShortID\b|SetDeleted\(|DropOthers\(|\bModifiedBy\s*[:=]|Version\.Update\(|\.Update\(\s*(\w+\.)*(\w*[Ss]hort[Ii][Dd]|by|id)\s*\)|\.Counter\(|updateWithNow\(|\bCounter\{`)
	// A device's short ID in a log line names a device for a person to read.
	short := regexp.MustCompile(`\.Short\(\)`)
	logLine := regexp.MustCompile(`^(l\.(Debug|Info|Warn)\w*\(|slog\.(Debug|Info|Warn|Error)\w*\(|\w+\.sl\.\w+\()`)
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
				if strings.HasPrefix(line, "//") {
					continue
				}
				if !use.MatchString(line) && (!short.MatchString(line) || logLine.MatchString(line)) {
					continue
				}
				found[filepath.ToSlash(rel)+"\t"+line]++
			}
			return lines.Err()
		})
		if err != nil {
			t.Fatalf("read the engine's source (run `make patch` first): %v", err)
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
		t.Errorf("a use of a version's name that was not read for decision 087 (%d times): %s", found[key], key)
	}
	for _, key := range gone {
		t.Errorf("a use read for decision 087 is gone or moved: %s", key)
	}
}
