package syncthing

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"unicode"
	"unicode/utf8"
)

// While Syncthing migrates its database at a start — 2.x converting a 1.x
// database, or a 2.x opening one an update changed — a temporary server on
// its GUI port answers every request — any path, any method — with HTTP 200,
// text/plain, the line below and the engine's log so far (cmd/syncthing,
// migratingAPI) (#448).
// The client tells that answer apart from every other one: as
// ErrDatabaseMigration, never as a decode error, never as a success, and
// without the log, which names folders and paths.
const issue448Answer = "*** Database migration in progress ***\n\n" +
	"2026-12-03 09:54:01 INF Migrating old-style database to SQLite; this may take a while... (log.pkg=syncthing)\n" +
	"2026-12-03 09:54:06 INF Migrated folder (folder=vs-1 path=/var/syncthing/vaults/private-notes log.pkg=syncthing)\n"

// issue448Server answers every request with status, contentType and body.
func issue448Server(t *testing.T, status int, contentType, body string) *Client {
	t.Helper()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		if contentType != "" {
			w.Header().Set("Content-Type", contentType)
		}
		w.WriteHeader(status)
		_, _ = w.Write([]byte(body))
	}))
	t.Cleanup(srv.Close)
	return NewClient(srv.URL, "k")
}

// issue448Calls is every kind of request the Hub and the desktop agent send:
// reads that decode an answer, and writes that expect none.
func issue448Calls(c *Client) map[string]func() error {
	ctx := context.Background()
	return map[string]func() error{
		"Ping":                func() error { return c.Ping(ctx) },
		"MyID":                func() error { _, err := c.MyID(ctx); return err },
		"Devices":             func() error { _, err := c.Devices(ctx); return err },
		"Folders":             func() error { _, err := c.Folders(ctx); return err },
		"FolderRaw":           func() error { _, err := c.FolderRaw(ctx, "vs-1"); return err },
		"Options":             func() error { _, err := c.Options(ctx); return err },
		"DBStatus":            func() error { _, err := c.DBStatus(ctx, "vs-1"); return err },
		"ConnectedDevices":    func() error { _, err := c.ConnectedDevices(ctx); return err },
		"PendingFolders":      func() error { _, err := c.PendingFolders(ctx); return err },
		"PendingOffers":       func() error { _, err := c.PendingOffers(ctx); return err },
		"Get":                 func() error { var v map[string]any; return c.Get(ctx, "/rest/system/version", &v) },
		"AddDevice":           func() error { return c.AddDevice(ctx, DeviceConfig{DeviceID: "X", Name: "Laptop"}) },
		"PatchDevice":         func() error { return c.PatchDevice(ctx, "X", map[string]any{"paused": true}) },
		"AddFolder":           func() error { return c.AddFolder(ctx, FolderConfig{ID: "vs-1", Path: "/tmp/x"}) },
		"PutFolderRaw":        func() error { return c.PutFolderRaw(ctx, "vs-1", map[string]any{"id": "vs-1", "path": "/tmp/x"}) },
		"PatchOptions":        func() error { return c.PatchOptions(ctx, map[string]any{"natEnabled": true}) },
		"PatchFolderDefaults": func() error { return c.PatchFolderDefaults(ctx, map[string]any{"fsWatcherEnabled": true}) },
	}
}

var issue448Writes = map[string]bool{
	"AddDevice": true, "PatchDevice": true, "AddFolder": true,
	"PutFolderRaw": true, "PatchOptions": true, "PatchFolderDefaults": true,
}

// carriesTheAnswer reports whether an error message holds any of the
// answer's own text past its first line, or any of a migration's answer.
func carriesTheAnswer(msg string) bool {
	for _, s := range []string{"private-notes", "/var/syncthing", "INF", "***", "Migrat", "ok-from-elsewhere"} {
		if strings.Contains(msg, s) {
			return true
		}
	}
	return false
}

func TestIssue448_EveryRequestDuringTheConversionIsToldApart(t *testing.T) {
	c := issue448Server(t, http.StatusOK, "text/plain", issue448Answer)
	for name, call := range issue448Calls(c) {
		err := call()
		if !errors.Is(err, ErrDatabaseMigration) {
			t.Errorf("%s during the conversion: %v", name, err)
			continue
		}
		if carriesTheAnswer(err.Error()) || strings.Contains(err.Error(), "\n") {
			t.Errorf("%s's error carries the answer's text or spans lines: %q", name, err.Error())
		}
	}
}

// The marker is Syncthing's own first line; whatever status or content type
// comes with it, the request was not served.
func TestIssue448_TheConversionsLineIsTheConversionWithAnyStatusOrType(t *testing.T) {
	for _, tc := range []struct {
		status      int
		contentType string
	}{
		{http.StatusOK, ""},
		{http.StatusOK, "text/plain; charset=utf-8"},
		{http.StatusServiceUnavailable, "text/plain"},
	} {
		c := issue448Server(t, tc.status, tc.contentType, "\n"+issue448Answer)
		if err := c.AddFolder(context.Background(), FolderConfig{ID: "vs-1"}); !errors.Is(err, ErrDatabaseMigration) {
			t.Errorf("%d %q: %v", tc.status, tc.contentType, err)
		}
	}
}

// A JSON answer never starts with the line, so a folder whose label holds it
// is read as data.
func TestIssue448_ALabelHoldingTheLineIsNoConversion(t *testing.T) {
	c := issue448Server(t, http.StatusOK, "application/json",
		`[{"id":"vs-1","label":"*** Database migration in progress ***","path":"/var/syncthing/vaults/notes","type":"sendreceive"}]`)
	folders, err := c.Folders(context.Background())
	if err != nil || len(folders) != 1 || folders[0].Label != "*** Database migration in progress ***" {
		t.Fatalf("%+v %v", folders, err)
	}
}

// Safeguard (b): a write Syncthing made answers 200 with an empty body and no
// content type (pinned by TestE2EIssue448_* on real engines). A non-empty
// text/plain answer to a write comes from something that did not make it —
// the conversion's server under other words, another program on the port —
// and the write does not count as done.
func TestIssue448_AWriteAnsweredWithTextIsNotDone(t *testing.T) {
	for _, contentType := range []string{"text/plain", "text/plain; charset=utf-8", "TEXT/PLAIN"} {
		c := issue448Server(t, http.StatusOK, contentType, "Database upgrade in progress\n2026-12-03 INF folder path=/var/syncthing/vaults/private-notes ok-from-elsewhere\n")
		for name, call := range issue448Calls(c) {
			err := call()
			if !issue448Writes[name] {
				// A read never counted a text answer as data: it fails to
				// decode, as before.
				if err == nil || errors.Is(err, ErrNotAWriteAnswer) || errors.Is(err, ErrDatabaseMigration) {
					t.Errorf("%s (%s): %v", name, contentType, err)
				}
				continue
			}
			if !errors.Is(err, ErrNotAWriteAnswer) {
				t.Errorf("%s answered with text (%s): %v", name, contentType, err)
				continue
			}
			// The first line says what answered, so that a refused write is
			// readable in the log at once.
			if !strings.Contains(err.Error(), `HTTP 200 with the text "Database upgrade in progress…"`) {
				t.Errorf("%s's error does not carry the answer's first line: %q", name, err.Error())
			}
			if carriesTheAnswer(err.Error()) || strings.Contains(err.Error(), "\n") {
				t.Errorf("%s's error carries the answer's text or spans lines: %q", name, err.Error())
			}
		}
	}
}

// What a write Syncthing made answers stays a success: the empty answer of
// 1.30.0 and 2.1.7, and a JSON answer, which no engine sends today but which
// is no sign that the write failed.
func TestIssue448_AWriteSyncthingMadeIsDone(t *testing.T) {
	for _, tc := range []struct {
		contentType, body string
	}{
		{"", ""},
		{"text/plain; charset=utf-8", ""},
		{"application/json", `{"ok":true}`},
	} {
		c := issue448Server(t, http.StatusOK, tc.contentType, tc.body)
		for name, call := range issue448Calls(c) {
			if !issue448Writes[name] {
				continue
			}
			if err := call(); err != nil {
				t.Errorf("%s answered %q %q: %v", name, tc.contentType, tc.body, err)
			}
		}
	}
}

// An error status keeps its APIError, as before: callers tell 404 from the
// rest by it.
func TestIssue448_AnErrorStatusStaysAnAPIError(t *testing.T) {
	c := issue448Server(t, http.StatusNotFound, "text/plain; charset=utf-8", "no such folder\n")
	var apiErr *APIError
	if err := c.PutFolderRaw(context.Background(), "vs-1", map[string]any{"id": "vs-1"}); !errors.As(err, &apiErr) || apiErr.Status != http.StatusNotFound {
		t.Fatalf("%v", err)
	}
}

// The errors name the request by its route: without a query, and without
// the device or folder ID a path ends in. The Hub logs them, and a paired
// device shows them; the pairing log names a device only as "a paired
// device", and a folder ID of any length would push the advice past the
// 300 bytes a device shows.
func TestIssue448_AnErrorNamesTheRouteWithoutAnID(t *testing.T) {
	const device = "MFZWI3D-BONSGYC-YLTMRWG-C43ENR5-QXGZDMM-FZWI3DP-BONSGYY-LTMRWAD"
	for _, tc := range []struct {
		name, body, want string
	}{
		{"migration", issue448Answer, "PATCH /rest/config/devices/…: syncthing is migrating"},
		{"text", "Busy\n", "PATCH /rest/config/devices/…: HTTP 200 with the text"},
	} {
		c := issue448Server(t, http.StatusOK, "text/plain", tc.body)
		err := c.PatchDevice(context.Background(), device, map[string]any{"name": "Laptop"})
		if err == nil || !strings.HasPrefix(err.Error(), tc.want) || strings.Contains(err.Error(), device) {
			t.Errorf("%s: %v", tc.name, err)
		}
	}
	folder := strings.Repeat("long-folder-id-", 20)
	for _, tc := range []struct {
		name, body, want string
	}{
		{"migration", issue448Answer, "PUT /rest/config/folders/…: syncthing is migrating"},
		{"text", "Busy\n", "PUT /rest/config/folders/…: HTTP 200 with the text"},
	} {
		c := issue448Server(t, http.StatusOK, "text/plain", tc.body)
		err := c.PutFolderRaw(context.Background(), folder, map[string]any{"id": folder, "path": "/x"})
		if err == nil || !strings.HasPrefix(err.Error(), tc.want) || strings.Contains(err.Error(), "long-folder-id") {
			t.Errorf("folder %s: %v", tc.name, err)
		}
	}
	c := issue448Server(t, http.StatusOK, "text/plain", issue448Answer)
	var v map[string]any
	err := c.Get(context.Background(), "/rest/db/completion?device="+device+"&folder=vs-1", &v)
	if !errors.Is(err, ErrDatabaseMigration) || !strings.HasPrefix(err.Error(), "GET /rest/db/completion: ") || strings.Contains(err.Error(), device) {
		t.Errorf("completion: %v", err)
	}
}

// The first line a refused write carries keeps only what prints: no
// control, format, bidirectional or separator character reaches a terminal
// or a device's screen, and it is cut on a character boundary.
func TestIssue448_TheFirstLineIsCleanedAndCutShort(t *testing.T) {
	for _, tc := range []struct {
		body, want string
	}{
		{"\u202eBusy\u200b\x1b[2J now\u2028 here\r\n", "Busy[2J now here"},
		{"\xc2\x9b\u2066ok\u2069\t\n\n", "ok"},
		{strings.Repeat("я", 30) + "\n", strings.Repeat("я", 24) + "…"},
		{"one line\nand a second", "one line…"},
		{"\xff\xfe", "\ufffd"},
	} {
		got := firstLine([]byte(tc.body))
		if got != tc.want || !utf8.ValidString(got) || len(strings.TrimSuffix(got, "…")) > firstLineMax {
			t.Errorf("firstLine(%q) = %q, want %q", tc.body, got, tc.want)
		}
		for _, r := range strings.TrimSuffix(got, "…") {
			if !unicode.IsPrint(r) {
				t.Errorf("firstLine(%q) keeps %U", tc.body, r)
			}
		}
	}
}
