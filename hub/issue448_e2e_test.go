package main

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"mime"
	"net/http"
	"os"
	"testing"
	"time"
)

// TestE2EIssue448_ASuccessfulWriteAnswersWithAnEmptyBody pins, on the real
// engine of VAULTSYNC_HUB_SYNCTHING_BIN, what the client's write check rests
// on (decision 100): every config write the Hub and the desktop agent make
// answers 200 with an empty body, never text. If a Syncthing release answers
// a write otherwise, the client refuses its writes; this test, run on that
// release, shows it first (decision 100 says where it runs).
func TestE2EIssue448_ASuccessfulWriteAnswersWithAnEmptyBody(t *testing.T) {
	bin := os.Getenv("VAULTSYNC_HUB_SYNCTHING_BIN")
	if bin == "" {
		t.Skip("set VAULTSYNC_HUB_SYNCTHING_BIN to a syncthing binary to run the real-Syncthing E2E")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()
	st := startSyncthing(t, bin, "hub")

	const device = "MFZWI3D-BONSGYC-YLTMRWG-C43ENR5-QXGZDMM-FZWI3DP-BONSGYY-LTMRWAD"
	const device2 = "P56IOI7-MZJNU2Y-IQGDREY-DM2MGTI-MGL3BXN-PQ6W5BM-TBBZ4TJ-XZWICQ2"
	const folder = "vs-448e2e0001"
	write := func(method, path string, body any) {
		t.Helper()
		var in io.Reader
		if body != nil {
			data, err := json.Marshal(body)
			if err != nil {
				t.Fatal(err)
			}
			in = bytes.NewReader(data)
		}
		req, err := http.NewRequestWithContext(ctx, method, "http://"+st.gui+path, in)
		if err != nil {
			t.Fatal(err)
		}
		req.Header.Set("X-API-Key", st.apiKey)
		if body != nil {
			req.Header.Set("Content-Type", "application/json")
		}
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		answer, _ := io.ReadAll(resp.Body)
		resp.Body.Close()
		mediaType, _, _ := mime.ParseMediaType(resp.Header.Get("Content-Type"))
		if resp.StatusCode != http.StatusOK || len(answer) != 0 || mediaType == "text/plain" {
			t.Errorf("%s %s answered %d, Content-Type %q, %d bytes: %.200q", method, path, resp.StatusCode, resp.Header.Get("Content-Type"), len(answer), answer)
		}
	}

	write(http.MethodPost, "/rest/config/devices", map[string]any{"deviceID": device, "name": "e2e"})
	write(http.MethodPatch, "/rest/config/devices/"+device, map[string]any{"name": "e2e-2"})
	write(http.MethodPost, "/rest/config/folders", map[string]any{"id": folder, "label": "E2E", "path": t.TempDir(), "type": "sendreceive"})
	raw, err := st.client.FolderRaw(ctx, folder)
	if err != nil {
		t.Fatal(err)
	}
	raw["label"] = "E2E 2"
	write(http.MethodPut, "/rest/config/folders/"+folder, raw)
	write(http.MethodPatch, "/rest/config/options", map[string]any{"natEnabled": false})
	write(http.MethodPatch, "/rest/config/defaults/folder", map[string]any{"fsWatcherEnabled": true})

	// The client takes each of those answers as done.
	if err := st.client.AddDevice(ctx, deviceConfig{DeviceID: device2, Name: "e2e"}); err != nil {
		t.Errorf("AddDevice: %v", err)
	}
	if err := st.client.PatchDevice(ctx, device2, map[string]any{"name": "e2e-3"}); err != nil {
		t.Errorf("PatchDevice: %v", err)
	}
	if err := st.client.AddFolder(ctx, folderConfig{ID: folder + "b", Label: "E2E b", Path: t.TempDir(), Type: "sendreceive"}); err != nil {
		t.Errorf("AddFolder: %v", err)
	}
	if err := st.client.PutFolderRaw(ctx, folder, raw); err != nil {
		t.Errorf("PutFolderRaw: %v", err)
	}
	if err := st.client.PatchOptions(ctx, map[string]any{"natEnabled": false}); err != nil {
		t.Errorf("PatchOptions: %v", err)
	}
	if err := st.client.PatchFolderDefaults(ctx, map[string]any{"fsWatcherEnabled": true}); err != nil {
		t.Errorf("PatchFolderDefaults: %v", err)
	}
	if f, err := st.client.FolderRaw(ctx, folder+"b"); err != nil || f["label"] != "E2E b" {
		t.Errorf("the folder the client added: %v %v", f, err)
	}
}
