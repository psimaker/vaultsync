package syncthing

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

// While Syncthing 2.x converts a 1.x database at its first start, a
// temporary server on its GUI port answers every request — any path, any
// method, with or without the key — with HTTP 200, text/plain, the line
// below and the engine's log so far (cmd/syncthing, migratingAPI) (#448).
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
// answer's own text.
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
