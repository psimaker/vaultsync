package main

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"
)

// fakeSyncthing is an in-memory stand-in for the REST subset the Hub uses.
// It enforces the API key, keeps devices/folders/options like the real thing
// (as far as the Hub can observe) and records every mutation for assertions.
type fakeSyncthing struct {
	t      *testing.T
	apiKey string
	myID   string

	mu             sync.Mutex
	devices        []deviceConfig
	folders        []folderConfig
	options        map[string]any
	folderDefaults map[string]any
	dbFiles        map[string]int64
	dbGlobal       map[string]int64  // folder → globalFiles; absent: the local count
	dbDirs         map[string]int64  // folder → globalDirectories
	dbLocalDirs    map[string]int64  // folder → localDirectories
	dbSymlinks     map[string]int64  // folder → globalSymlinks
	dbLocalLinks   map[string]int64  // folder → localSymlinks
	dbDeleted      map[string]int64  // folder → globalDeleted and localDeleted (tombstones)
	dbState        map[string]string // folder → db/status state; absent: defaultState, then idle
	dbStatusFail   map[string]bool   // folder → db/status answers 500
	defaultState   string            // the state of folders without an entry — also those a test creates
	connected      map[string]bool
	pending        map[string][]string // folder → offered by
	devicePatches  []map[string]any
	optionPatches  []map[string]any
	failDeviceAdd  bool                 // POST /rest/config/devices answers 500
	deviceAddError string               // with failDeviceAdd: the answer's text ("config locked" when empty)
	lastSeen       map[string]time.Time // device → /rest/stats/device lastSeen; absent: not listed
	statsFail      bool                 // /rest/stats/device answers 500
	statsDelay     time.Duration        // /rest/stats/device answers this late (or when the request ends)
	deviceDeletes  []string             // IDs of every DELETE /rest/config/devices/ID
	failDeviceDel  bool                 // DELETE /rest/config/devices/ID answers 500 and changes nothing
	folderWrites   int                  // POST, PUT and PATCH of folders
	// What a DELETE of a device can meet besides a plain removal:
	delUnsaved     bool            // the change is applied, then the save fails and the answer is 500, as Syncthing does
	delIgnored     bool            // the answer is 200 with an empty body and nothing changes (no real engine does)
	delMigrating   bool            // a database migration's temporary server answers the removal: 200, text, nothing changes
	delTextAnswer  bool            // the answer is 200 with a line of text and nothing changes
	delKeepsShares bool            // the device leaves the list but stays on its folders (no real engine does)
	readBackFails  map[string]bool // once a device was deleted, a GET of this path answers 500
	emptyAnswer    map[string]bool // a GET of this path answers 200 without a body (no real engine does)
	readBackEmpty  map[string]bool // once a device was deleted, a GET of this path answers 200 without a body
	delNoAnswer    bool            // the change is applied, then the connection closes without an answer
	delInterrupt   func()          // called once the change is applied; no answer follows until the request ends
	connReads      int             // reads of /rest/system/connections
	connFail       bool            // /rest/system/connections answers 500
}

const (
	fakeHubID    = "AAAAAAA-AAAAAAA-AAAAAAA-AAAAAAA-AAAAAAA-AAAAAAA-AAAAAAA-AAAAAAA"
	fakeDeviceID = "BBBBBBB-BBBBBBB-BBBBBBB-BBBBBBB-BBBBBBB-BBBBBBB-BBBBBBB-BBBBBBB"
)

func newFakeSyncthing(t *testing.T, myID string) (*fakeSyncthing, *httptest.Server) {
	t.Helper()
	f := &fakeSyncthing{
		t:              t,
		apiKey:         "test-key",
		myID:           myID,
		devices:        []deviceConfig{{DeviceID: myID, Name: "host"}},
		options:        map[string]any{"urAccepted": float64(0), "startBrowser": true},
		folderDefaults: map[string]any{},
		dbFiles:        map[string]int64{},
		dbGlobal:       map[string]int64{},
		dbDirs:         map[string]int64{},
		dbLocalDirs:    map[string]int64{},
		dbSymlinks:     map[string]int64{},
		dbLocalLinks:   map[string]int64{},
		dbDeleted:      map[string]int64{},
		dbState:        map[string]string{},
		dbStatusFail:   map[string]bool{},
		connected:      map[string]bool{},
		pending:        map[string][]string{},
		lastSeen:       map[string]time.Time{},
	}
	srv := httptest.NewServer(http.HandlerFunc(f.serve))
	t.Cleanup(srv.Close)
	return f, srv
}

func (f *fakeSyncthing) client(srv *httptest.Server) *SyncthingClient {
	return NewSyncthingClient(srv.URL, f.apiKey)
}

func (f *fakeSyncthing) serve(w http.ResponseWriter, r *http.Request) {
	if r.Header.Get("X-API-Key") != f.apiKey {
		http.Error(w, "Not Authorized", http.StatusForbidden)
		return
	}
	f.mu.Lock()
	delay := f.statsDelay
	f.mu.Unlock()
	if r.URL.Path == "/rest/stats/device" && delay > 0 {
		select {
		case <-time.After(delay):
		case <-r.Context().Done():
			return
		}
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	write := func(v any) {
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(v)
	}
	decode := func(v any) bool {
		if err := json.NewDecoder(r.Body).Decode(v); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return false
		}
		return true
	}
	path := r.URL.Path
	if len(f.deviceDeletes) > 0 && r.Method == http.MethodGet && f.readBackFails[path] {
		http.Error(w, "busy", http.StatusInternalServerError)
		return
	}
	if r.Method == http.MethodGet && (f.emptyAnswer[path] || (len(f.deviceDeletes) > 0 && f.readBackEmpty[path])) {
		return
	}
	switch {
	case path == "/rest/system/ping":
		write(map[string]string{"ping": "pong"})
	case path == "/rest/system/status":
		write(map[string]string{"myID": f.myID})
	case path == "/rest/system/connections":
		f.connReads++
		if f.connFail {
			http.Error(w, "busy", http.StatusInternalServerError)
			return
		}
		conns := map[string]any{}
		for id, c := range f.connected {
			conns[id] = map[string]any{"connected": c}
		}
		write(map[string]any{"connections": conns})
	case path == "/rest/config/devices" && r.Method == http.MethodGet:
		write(f.devices)
	case path == "/rest/config/devices" && r.Method == http.MethodPost:
		if f.failDeviceAdd {
			msg := "config locked"
			if f.deviceAddError != "" {
				msg = f.deviceAddError
			}
			http.Error(w, msg, http.StatusInternalServerError)
			return
		}
		var d deviceConfig
		if !decode(&d) {
			return
		}
		for _, e := range f.devices {
			if e.DeviceID == d.DeviceID {
				http.Error(w, "device already exists", http.StatusBadRequest)
				return
			}
		}
		f.devices = append(f.devices, d)
	case strings.HasPrefix(path, "/rest/config/devices/") && r.Method == http.MethodPatch:
		id := strings.TrimPrefix(path, "/rest/config/devices/")
		var patch map[string]any
		if !decode(&patch) {
			return
		}
		for i := range f.devices {
			if f.devices[i].DeviceID == id {
				if n, ok := patch["name"].(string); ok {
					f.devices[i].Name = n
				}
				f.devicePatches = append(f.devicePatches, patch)
				return
			}
		}
		http.NotFound(w, r)
	case strings.HasPrefix(path, "/rest/config/devices/") && r.Method == http.MethodDelete:
		id := strings.TrimPrefix(path, "/rest/config/devices/")
		f.deviceDeletes = append(f.deviceDeletes, id)
		if f.failDeviceDel {
			http.Error(w, "config locked", http.StatusInternalServerError)
			return
		}
		if f.delIgnored {
			return
		}
		if f.delMigrating || f.delTextAnswer {
			w.Header().Set("Content-Type", "text/plain; charset=utf-8")
			if f.delMigrating {
				_, _ = io.WriteString(w, "*** Database migration in progress ***\n[ABCDE] INFO: Migrating folder /srv/vaults/notes\n")
			} else {
				_, _ = io.WriteString(w, "OK\n")
			}
			return
		}
		// Like Syncthing: an unknown ID changes nothing and answers 200, the
		// instance's own device comes back (ensureMyDevice), and only
		// configured devices stay on a folder (ensureExistingDevices).
		if id != f.myID {
			var devices []deviceConfig
			for _, d := range f.devices {
				if d.DeviceID != id {
					devices = append(devices, d)
				}
			}
			f.devices = devices
			for i := range f.folders {
				if f.delKeepsShares {
					break
				}
				var kept []folderDevice
				for _, fd := range f.folders[i].Devices {
					if fd.DeviceID != id {
						kept = append(kept, fd)
					}
				}
				f.folders[i].Devices = kept
			}
		}
		// Syncthing applies a change in memory, then saves it, and answers
		// 500 when the save fails (lib/api/confighandler.go, finish).
		if f.delUnsaved {
			http.Error(w, "saving the configuration: read-only file system", http.StatusInternalServerError)
			return
		}
		if f.delNoAnswer {
			conn, _, err := w.(http.Hijacker).Hijack()
			if err != nil {
				f.t.Errorf("hijack: %v", err)
				return
			}
			conn.Close()
			return
		}
		if f.delInterrupt != nil {
			f.delInterrupt()
			select {
			case <-r.Context().Done():
			case <-time.After(5 * time.Second):
				f.t.Errorf("the removal's request did not end after the interrupt")
			}
			return
		}
	case path == "/rest/config/folders" && r.Method == http.MethodGet:
		// Syncthing answers [] when it has no folder, never null (read on
		// 1.30.0 and 2.1.7); device remove reads null as no answer.
		folders := f.folders
		if folders == nil {
			folders = []folderConfig{}
		}
		write(folders)
	case path == "/rest/config/folders" && r.Method == http.MethodPost:
		f.folderWrites++
		var fc folderConfig
		if !decode(&fc) {
			return
		}
		for _, e := range f.folders {
			if e.ID == fc.ID {
				http.Error(w, "folder already exists", http.StatusBadRequest)
				return
			}
		}
		f.folders = append(f.folders, fc)
	case strings.HasPrefix(path, "/rest/config/folders/") && r.Method == http.MethodGet:
		id := strings.TrimPrefix(path, "/rest/config/folders/")
		for _, fc := range f.folders {
			if fc.ID == id {
				write(fc)
				return
			}
		}
		http.NotFound(w, r)
	case strings.HasPrefix(path, "/rest/config/folders/") && r.Method == http.MethodPut:
		f.folderWrites++
		id := strings.TrimPrefix(path, "/rest/config/folders/")
		var fc folderConfig
		if !decode(&fc) {
			return
		}
		for i := range f.folders {
			if f.folders[i].ID == id {
				if f.folders[i].Path != fc.Path {
					f.t.Errorf("hub attempted to change the path of folder %s", id)
				}
				f.folders[i] = fc
				return
			}
		}
		http.NotFound(w, r)
	case strings.HasPrefix(path, "/rest/config/folders/") && r.Method == http.MethodPatch:
		// Real Syncthing resets every default-tagged field before applying a
		// PATCH (FolderConfiguration.UnmarshalJSON → structutil.SetDefaults),
		// so maxConflicts silently becomes 10 again. Emulate that so a test
		// catches any future use of PATCH on folders.
		f.folderWrites++
		id := strings.TrimPrefix(path, "/rest/config/folders/")
		for i := range f.folders {
			if f.folders[i].ID == id {
				base := f.folders[i]
				base.MaxConflicts = 10
				base.RescanIntervalS = 3600
				base.FSWatcherDelayS = 10
				if !decode(&base) {
					return
				}
				f.folders[i] = base
				return
			}
		}
		http.NotFound(w, r)
	case path == "/rest/config/options" && r.Method == http.MethodGet:
		write(f.options)
	case path == "/rest/config/options" && r.Method == http.MethodPatch:
		var patch map[string]any
		if !decode(&patch) {
			return
		}
		for k, v := range patch {
			f.options[k] = v
		}
		f.optionPatches = append(f.optionPatches, patch)
	case path == "/rest/config/defaults/folder" && r.Method == http.MethodPatch:
		var patch map[string]any
		if !decode(&patch) {
			return
		}
		for k, v := range patch {
			f.folderDefaults[k] = v
		}
	case path == "/rest/db/status":
		id := r.URL.Query().Get("folder")
		if f.dbStatusFail[id] {
			http.Error(w, "database unavailable", http.StatusInternalServerError)
			return
		}
		state, ok := f.dbState[id]
		if !ok {
			state = f.defaultState
			if state == "" {
				state = "idle"
			}
		}
		global, ok := f.dbGlobal[id]
		if !ok {
			global = f.dbFiles[id]
		}
		write(map[string]any{
			"localFiles": f.dbFiles[id], "globalFiles": global, "state": state,
			"localDirectories": f.dbLocalDirs[id], "globalDirectories": f.dbDirs[id],
			"localSymlinks": f.dbLocalLinks[id], "globalSymlinks": f.dbSymlinks[id],
			"localDeleted": f.dbDeleted[id], "globalDeleted": f.dbDeleted[id],
		})
	case path == "/rest/stats/device":
		if f.statsFail {
			http.Error(w, "database unavailable", http.StatusInternalServerError)
			return
		}
		out := map[string]any{}
		for id, seen := range f.lastSeen {
			out[id] = map[string]any{"lastSeen": seen.Format(time.RFC3339), "lastConnectionDurationS": 0}
		}
		write(out)
	case path == "/rest/cluster/pending/folders":
		out := map[string]any{}
		for id, devs := range f.pending {
			offered := map[string]any{}
			for _, d := range devs {
				offered[d] = map[string]any{"label": id}
			}
			out[id] = map[string]any{"offeredBy": offered}
		}
		write(out)
	default:
		http.NotFound(w, r)
	}
}

func (f *fakeSyncthing) folder(id string) *folderConfig {
	f.mu.Lock()
	defer f.mu.Unlock()
	for i := range f.folders {
		if f.folders[i].ID == id {
			c := f.folders[i]
			return &c
		}
	}
	return nil
}

func (f *fakeSyncthing) folderByLabel(label string) *folderConfig {
	f.mu.Lock()
	defer f.mu.Unlock()
	for i := range f.folders {
		if f.folders[i].Label == label {
			c := f.folders[i]
			return &c
		}
	}
	return nil
}

func (f *fakeSyncthing) hasDevice(id string) bool {
	f.mu.Lock()
	defer f.mu.Unlock()
	for _, d := range f.devices {
		if d.DeviceID == id {
			return true
		}
	}
	return false
}
