package bridge

import (
	"encoding/json"
	"maps"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"github.com/syncthing/syncthing/lib/model"
	"github.com/syncthing/syncthing/lib/protocol"
)

// Naming a folder's changes after its index changes how every folder on
// every install counts them (decision 087), so ordinary sync must stay as it
// was: a change is the next version of the one it was made over, on every
// device, and nothing is a conflict. Two stock peers: near shares the vault
// with this device and with far; far knows only near. The folder starts
// with versions named after this device, as every folder written before the
// patch has, and goes on under the patch.
func TestIssue331_OrdinarySyncMakesNoConflictCopy(t *testing.T) {
	if testing.Short() {
		t.Skip("real peer processes; skipped in -short")
	}
	const folderID = "issue331-ordinary"
	bin := peerBinary(t)
	near := startPeer(t, bin, "issue331-near")
	far := startPeer(t, bin, "issue331-far")
	nearVault, farVault := filepath.Join(near.home, "vault"), filepath.Join(far.home, "vault")
	for _, p := range []struct {
		peer  *peerInstance
		vault string
		other *peerInstance
	}{{near, nearVault, far}, {far, farVault, near}} {
		if err := os.MkdirAll(p.vault, 0o700); err != nil {
			t.Fatal(err)
		}
		p.peer.mustDo(t, http.MethodPost, "/rest/config/devices", map[string]any{
			"deviceID": p.other.id, "name": "other", "addresses": []string{p.other.listen},
		}, nil)
		p.peer.mustDo(t, http.MethodPost, "/rest/config/folders", map[string]any{
			"id": folderID, "label": "Vault", "path": p.vault, "type": "sendreceive",
			"rescanIntervalS": 3600, "fsWatcherEnabled": false,
			"devices": []map[string]any{{"deviceID": p.peer.id}, {"deviceID": p.other.id}},
		}, nil)
	}

	// This device, first as the version before this one: its changes are
	// named after the device.
	base := testConfigDir(t)
	configDir := filepath.Join(base, "config")
	if errMsg := StartSyncthing(configDir); errMsg != "" {
		t.Fatalf("StartSyncthing() = %q", errMsg)
	}
	device, err := protocol.DeviceIDFromString(DeviceID())
	if err != nil {
		t.Fatal(err)
	}
	if errMsg := StopSyncthing(); errMsg != "" {
		t.Fatalf("StopSyncthing() = %q", errMsg)
	}
	patched := model.FolderVersionName
	issue331NameVersions(t, func(string, func() (protocol.IndexID, error)) (protocol.ShortID, error) { return device.Short(), nil })
	if errMsg := StartSyncthing(configDir); errMsg != "" {
		t.Fatalf("StartSyncthing() before the patch = %q", errMsg)
	}
	captureBridgeLog(t, filepath.Join(configDir, "bridge-engine.log"))
	issue331Join(t, near, folderID)
	issue331WaitOffered(t, folderID)
	own := filepath.Join(base, "selected", "Vault")
	if errMsg := acceptAsDirectChild(folderID, "Vault", own, false); errMsg != "" {
		t.Fatalf("accept = %q", errMsg)
	}

	devices := []issue331Device{
		{name: "this device", dir: own, scan: func() { RescanFolder(folderID) }},
		{name: "near", dir: nearVault, scan: func() { near.scanAndSettle(t, folderID) }, peer: near},
		{name: "far", dir: farVault, scan: func() { far.scanAndSettle(t, folderID) }, peer: far},
	}
	here, nearby, remote := devices[0], devices[1], devices[2]
	want := map[string]string{}
	write := func(d issue331Device, name, text string) {
		t.Helper()
		issue331Write(t, d.dir, name, text)
		want[name] = text
		d.scan()
		issue331Converge(t, folderID, devices, want)
	}
	remove := func(d issue331Device, name string) {
		t.Helper()
		if err := os.Remove(filepath.Join(d.dir, name)); err != nil {
			t.Fatal(err)
		}
		delete(want, name)
		d.scan()
		issue331Converge(t, folderID, devices, want)
	}
	rename := func(d issue331Device, from, to string) {
		t.Helper()
		if err := os.Rename(filepath.Join(d.dir, from), filepath.Join(d.dir, to)); err != nil {
			t.Fatal(err)
		}
		want[to] = want[from]
		delete(want, from)
		d.scan()
		issue331Converge(t, folderID, devices, want)
	}

	// Before the patch.
	write(here, "a.md", "# A\n\none\n")
	write(remote, "a.md", "# A\n\ntwo, on far\n")
	write(here, "a.md", "# A\n\nthree\n")
	write(here, "b.md", "# B\n\none\n")
	write(here, "gone.md", "# Gone\n")
	write(here, "moving.md", "# Moving\n")
	write(remote, "far.md", "# Far\n\none\n")
	write(remote, "far-gone.md", "# Far gone\n")
	if by := issue331PeerChangedBy(t, far, folderID, "a.md"); by != device.Short().String() {
		t.Fatalf("before the patch far sees a.md changed by %q, want this device's name %q", by, device.Short())
	}

	// The version that ships the patch starts on the same folder.
	issue315StopWithConfigOnDisk(t, configDir, folderID)
	model.FolderVersionName = patched
	if errMsg := StartSyncthing(configDir); errMsg != "" {
		t.Fatalf("StartSyncthing() with the patch = %q", errMsg)
	}
	waitFor(t, "this engine connected to near again", 60*time.Second, func() bool { return bridgeConnected(near.id) })
	name := issue331IndexName(t, folderID)
	if name == device.Short() {
		t.Fatalf("the folder's index name equals the device's: %v", name)
	}

	write(here, "a.md", "# A\n\nfour, the first change under the patch\n")
	if by := issue331PeerChangedBy(t, far, folderID, "a.md"); by != name.String() {
		t.Fatalf("far, through near, sees a.md changed by %q, want the folder's index name %q", by, name)
	}
	write(nearby, "a.md", "# A\n\nfive, on near\n")
	write(here, "b.md", "# B\n\ntwo, over a version named after the device\n")
	write(remote, "b.md", "# B\n\nthree, on far\n")
	write(here, "b.md", "# B\n\nfour\n")
	write(here, "c.md", "# C\n\none\n")
	write(remote, "c.md", "# C\n\ntwo, on far\n")
	write(here, "c.md", "# C\n\nthree\n")
	write(nearby, "c.md", "# C\n\nfour, on near\n")
	write(here, "far.md", "# Far\n\ntwo, here\n")
	remove(here, "gone.md")
	remove(remote, "far-gone.md")
	rename(here, "moving.md", "moved.md")
	rename(remote, "c.md", "c-renamed.md")

	// Changes made while this engine is stopped, here and on far.
	issue315StopWithConfigOnDisk(t, configDir, folderID)
	issue331Write(t, own, "a.md", "# A\n\nsix, while the engine was stopped\n")
	want["a.md"] = "# A\n\nsix, while the engine was stopped\n"
	issue331Write(t, farVault, "b.md", "# B\n\nfive, on far while this engine was stopped\n")
	want["b.md"] = "# B\n\nfive, on far while this engine was stopped\n"
	far.scanAndSettle(t, folderID)
	if errMsg := StartSyncthing(configDir); errMsg != "" {
		t.Fatalf("StartSyncthing() again = %q", errMsg)
	}
	RescanFolder(folderID)
	issue331Converge(t, folderID, devices, want)
	if again := issue331IndexName(t, folderID); again != name {
		t.Fatalf("the folder's index name changed across a restart: %v, was %v", again, name)
	}
	write(here, "a.md", "# A\n\nseven, after the restart\n")
	write(remote, "a.md", "# A\n\neight, on far\n")
	write(here, "a.md", "# A\n\nnine\n")

	if bridgeConnected(far.id) {
		t.Fatal("this device is connected to far; far must be reached only through near")
	}
	t.Logf("every device holds %v", slices.Sorted(maps.Keys(want)))
}

// issue331Device is one device of the ordinary-sync test.
type issue331Device struct {
	name string
	dir  string
	scan func()
	peer *peerInstance
}

// issue331Converge waits until every device holds exactly want — no other
// note, no conflict copy — and every folder is idle with nothing needed, and
// that has held for two seconds. A device that holds anything else at the
// deadline fails the test with what it holds.
func issue331Converge(t *testing.T, folderID string, devices []issue331Device, want map[string]string) {
	t.Helper()
	settled := func() bool {
		var st FolderStatus
		if err := json.Unmarshal([]byte(GetFolderStatusJSON(folderID)), &st); err != nil || st.State != "idle" || st.NeedFiles != 0 {
			return false
		}
		for _, d := range devices {
			if d.peer != nil {
				if s := d.peer.dbStatus(t, folderID); s.State != "idle" || s.NeedFiles != 0 {
					return false
				}
			}
			if !maps.Equal(issue331Notes(t, d.dir), want) {
				return false
			}
		}
		return true
	}
	since := time.Time{}
	ok := waitForCondition(120*time.Second, func() bool {
		if !settled() {
			since = time.Time{}
			return false
		}
		if since.IsZero() {
			since = time.Now()
		}
		return time.Since(since) >= 2*time.Second
	})
	if !ok {
		for _, d := range devices {
			t.Logf("%s holds %q", d.name, issue331Notes(t, d.dir))
		}
		t.Fatalf("the devices did not settle on %q", want)
	}
}

// issue331PeerChangedBy returns who changed a file last, as peer's global
// view shows it.
func issue331PeerChangedBy(t *testing.T, peer *peerInstance, folderID, name string) string {
	t.Helper()
	var file struct {
		Global struct {
			ModifiedBy string `json:"modifiedBy"`
		} `json:"global"`
	}
	peer.mustDo(t, http.MethodGet, "/rest/db/file?folder="+folderID+"&file="+name, nil, &file)
	return file.Global.ModifiedBy
}
