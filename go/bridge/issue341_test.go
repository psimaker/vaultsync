package bridge

import (
	"encoding/json"
	"fmt"
	"go/ast"
	"go/format"
	"go/parser"
	"go/token"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/syncthing/syncthing/lib/config"
	"github.com/syncthing/syncthing/lib/events"
	"github.com/syncthing/syncthing/lib/model"
	"github.com/syncthing/syncthing/lib/protocol"
)

// A vault removed here while a device still shared it was offered again only
// once a new connection to that device was set up, in practice after the app
// was closed and opened again (#341, #316). The engine writes a pending entry
// when a device's cluster config arrives, and a device sends one when a
// connection is set up or when it starts or stops sharing a folder with us.
// A removal is neither. Fork patch 009 has the engine offer the folder again
// from the device's last cluster config on the connection that is up, with
// the index start info that cluster config gave, so that nothing has to be
// closed and an accept syncs on that same connection.
//
// The tests run the bridge against a real peer. VAULTSYNC_BRIDGE_PEER_BIN
// runs them against another Syncthing binary, such as a stock 1.x a Hub may
// still run.

const issue341Note = "# Note\n\nwritten on the peer before it shared the vault\n"

func issue341ID(vault string) string { return "issue341-" + vault }

// issue341Events keeps the events the bridge's engine logs about index
// exchange, pulls and cluster configs, for a test to read afterwards.
type issue341Events struct {
	logger events.Logger
	mu     sync.Mutex
	seen   []events.Event
	// gap is set when an event's subscription ID skips one: the logger
	// dropped an event it could not hand over in time.
	gap bool
}

// issue341EventMask holds the types the tests read, and Starting, which the
// engine logs once before anything subscribes: barrier logs it as a marker.
const issue341EventMask = events.RemoteIndexUpdated | events.RemoteDownloadProgress | events.ItemStarted | events.ClusterConfigReceived | events.Starting

func watchIssue341Events(t *testing.T) *issue341Events {
	t.Helper()
	mu.Lock()
	logger := stEvLogger
	mu.Unlock()
	w := &issue341Events{logger: logger}
	// The engine's logger takes a subscription only while it runs: bounded,
	// and one that is taken after the deadline is given back at once.
	subscribed := make(chan events.Subscription, 1)
	go func() { subscribed <- logger.Subscribe(issue341EventMask) }()
	var sub events.Subscription
	select {
	case sub = <-subscribed:
	case <-time.After(10 * time.Second):
		go func() { (<-subscribed).Unsubscribe() }()
		t.Fatal("the engine's event logger took no subscription within 10 s")
	}
	stop := make(chan struct{})
	go func() {
		for {
			select {
			case e, ok := <-sub.C():
				if !ok {
					return
				}
				w.mu.Lock()
				if n := len(w.seen); n > 0 && e.SubscriptionID != w.seen[n-1].SubscriptionID+1 {
					w.gap = true
				}
				w.seen = append(w.seen, e)
				w.mu.Unlock()
			case <-stop:
				return
			}
		}
	}()
	t.Cleanup(func() {
		close(stop)
		sub.Unsubscribe()
	})
	return w
}

// count returns how many events have been seen so far: a mark to read from.
func (w *issue341Events) count() int {
	w.mu.Lock()
	defer w.mu.Unlock()
	return len(w.seen)
}

// barrier returns once the collector has taken every event the engine
// logged before the call: it logs a marker and waits for it. The logger
// hands a subscription its events in the order they were logged, and drops
// one it cannot hand over in time; a gap in the subscription IDs up to the
// marker fails the test, since a check that nothing was logged would then
// prove nothing.
func (w *issue341Events) barrier(t *testing.T) {
	t.Helper()
	marker := fmt.Sprintf("issue341-barrier-%d", time.Now().UnixNano())
	w.logger.Log(events.Starting, map[string]string{"marker": marker})
	waitFor(t, "the event collector to reach the marker", 10*time.Second, func() bool {
		w.mu.Lock()
		defer w.mu.Unlock()
		for _, e := range w.seen {
			if d, ok := e.Data.(map[string]string); ok && e.Type == events.Starting && d["marker"] == marker {
				return true
			}
		}
		return false
	})
	w.mu.Lock()
	gap := w.gap
	w.mu.Unlock()
	if gap {
		t.Fatal("the engine dropped events for this test's subscription before the marker")
	}
}

// about returns the events since mark of the given type whose data names
// the folder (and the device, when one is given).
func (w *issue341Events) about(mark int, typ events.EventType, folder, device string) []events.Event {
	w.mu.Lock()
	defer w.mu.Unlock()
	var out []events.Event
	for _, e := range w.seen[mark:] {
		if e.Type != typ {
			continue
		}
		f, d := issue341EventFolderAndDevice(e.Data)
		if (folder == "" || f == folder) && (device == "" || d == device) {
			out = append(out, e)
		}
	}
	return out
}

func issue341EventFolderAndDevice(data any) (folder, device string) {
	switch d := data.(type) {
	case map[string]interface{}:
		folder, _ = d["folder"].(string)
		device, _ = d["device"].(string)
	case map[string]string:
		folder, device = d["folder"], d["device"]
	default:
		// ClusterConfigReceivedEventData and others: read through JSON.
		raw, _ := json.Marshal(data)
		var m map[string]any
		_ = json.Unmarshal(raw, &m)
		folder, _ = m["folder"].(string)
		device, _ = m["device"].(string)
	}
	return folder, device
}

// issue341Rig is a real peer that shares some vaults and the bridge that has
// accepted each of them under one selected folder.
type issue341Rig struct {
	peer      *peerInstance
	bridgeID  string
	configDir string
	selected  string
	ev        *issue341Events
}

func newIssue341Rig(t *testing.T, vaults ...string) *issue341Rig {
	t.Helper()
	r := newIssue341RigOffered(t, vaults...)
	for _, vault := range vaults {
		if errMsg := acceptAsDirectChild(issue341ID(vault), vault, r.bridgeDir(vault), false); errMsg != "" {
			t.Fatalf("accept %s: %q", vault, errMsg)
		}
	}
	for _, vault := range vaults {
		r.waitBridgeHolds(t, vault, r.bridgeDir(vault), "note.md", issue341Note)
	}
	return r
}

// newIssue341RigOffered is newIssue341Rig up to the offers: the peer offers
// every vault to the bridge, and none is accepted.
func newIssue341RigOffered(t *testing.T, vaults ...string) *issue341Rig {
	t.Helper()
	peer := startPeer(t, peerBinary(t), "issue341-peer")
	r := &issue341Rig{peer: peer}
	for _, vault := range vaults {
		dir := r.peerDir(vault)
		if err := os.MkdirAll(dir, 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(dir, "note.md"), []byte(issue341Note), 0o600); err != nil {
			t.Fatal(err)
		}
		peer.mustDo(t, http.MethodPost, "/rest/config/folders", map[string]any{
			"id":               issue341ID(vault),
			"label":            vault,
			"path":             dir,
			"type":             "sendreceive",
			"rescanIntervalS":  3600,
			"fsWatcherEnabled": false,
			"devices":          []map[string]any{},
		}, nil)
		peer.scanAndSettle(t, issue341ID(vault))
	}

	r.configDir = testConfigDir(t)
	r.selected = filepath.Join(r.configDir, "selected")
	if errMsg := StartSyncthing(r.configDir); errMsg != "" {
		t.Fatalf("StartSyncthing() failed: %s", errMsg)
	}
	captureBridgeLog(t, filepath.Join(r.configDir, "bridge-engine.log"))
	r.ev = watchIssue341Events(t)
	bridgeListen := "tcp://127.0.0.1:" + strconv.Itoa(freePort(t))
	mu.Lock()
	err := commitConfigLocked(func(cfg *config.Configuration) {
		cfg.Options.RawListenAddresses = []string{bridgeListen}
		issue341LoopbackOnly(cfg)
	})
	mu.Unlock()
	if err != nil {
		t.Fatalf("pin bridge to loopback: %v", err)
	}
	r.bridgeID = DeviceID()
	if errMsg := AddDevice(peer.id, "Peer"); errMsg != "" {
		t.Fatalf("AddDevice(peer) = %q", errMsg)
	}
	mu.Lock()
	err = commitConfigLocked(func(cfg *config.Configuration) {
		for i := range cfg.Devices {
			if cfg.Devices[i].DeviceID.String() == peer.id {
				cfg.Devices[i].Addresses = []string{peer.listen}
			}
		}
	})
	mu.Unlock()
	if err != nil {
		t.Fatalf("set peer address: %v", err)
	}
	peer.mustDo(t, http.MethodPost, "/rest/config/devices", map[string]any{
		"deviceID":  r.bridgeID,
		"name":      "Bridge",
		"addresses": []string{bridgeListen},
	}, nil)
	for _, vault := range vaults {
		r.setPeerSharing(t, vault, true)
	}
	waitFor(t, "bridge connected to peer", 60*time.Second, func() bool {
		return bridgeConnected(peer.id)
	})
	for _, vault := range vaults {
		waitFor(t, "the first offer of "+vault, 60*time.Second, func() bool {
			return r.offered(vault)
		})
	}
	return r
}

func (r *issue341Rig) peerDir(vault string) string   { return filepath.Join(r.peer.home, vault) }
func (r *issue341Rig) bridgeDir(vault string) string { return filepath.Join(r.selected, vault) }

// setPeerSharing shares the peer's vault with the bridge, or stops sharing
// it, as a person does on the peer.
func (r *issue341Rig) setPeerSharing(t *testing.T, vault string, shared bool) {
	t.Helper()
	var folderCfg map[string]any
	r.peer.mustDo(t, http.MethodGet, "/rest/config/folders/"+issue341ID(vault), nil, &folderCfg)
	devices := []map[string]any{{"deviceID": r.peer.id}}
	if shared {
		devices = append(devices, map[string]any{"deviceID": r.bridgeID})
	}
	folderCfg["devices"] = devices
	r.peer.mustDo(t, http.MethodPut, "/rest/config/folders/"+issue341ID(vault), folderCfg, nil)
}

// setPeerPaused pauses or resumes the peer's vault.
func (r *issue341Rig) setPeerPaused(t *testing.T, vault string, paused bool) {
	t.Helper()
	r.peer.mustDo(t, http.MethodPatch, "/rest/config/folders/"+issue341ID(vault), map[string]any{"paused": paused}, nil)
}

// offered reports whether the vault's share is among the pending offers, as
// one the peer made. For a wait that polls until it is: a list that cannot
// be read counts as not yet.
func (r *issue341Rig) offered(vault string) bool {
	offered, err := r.readOffered(vault)
	return err == nil && offered
}

// offeredNow is offered for a check made once: a list that cannot be read
// fails the test, so that it never passes for "not offered".
func (r *issue341Rig) offeredNow(t *testing.T, vault string) bool {
	t.Helper()
	offered, err := r.readOffered(vault)
	if err != nil {
		t.Fatalf("read the pending offers: %v", err)
	}
	return offered
}

func (r *issue341Rig) readOffered(vault string) (bool, error) {
	raw := GetPendingFoldersJSON()
	var pending []PendingFolderInfo
	if err := json.Unmarshal([]byte(raw), &pending); err != nil {
		return false, fmt.Errorf("%v: %s", err, raw)
	}
	for _, p := range pending {
		if p.ID != issue341ID(vault) {
			continue
		}
		for _, device := range p.OfferedBy {
			if device.DeviceID == r.peer.id {
				return true, nil
			}
		}
	}
	return false, nil
}

// pendingSnapshot is what is pending, without the times: folder, label and
// the devices that offer it, in a fixed order.
func issue341PendingSnapshot(t *testing.T) string {
	t.Helper()
	var pending []PendingFolderInfo
	if err := json.Unmarshal([]byte(GetPendingFoldersJSON()), &pending); err != nil {
		t.Fatalf("GetPendingFoldersJSON unmarshal: %v", err)
	}
	var rows []string
	for _, p := range pending {
		var devices []string
		for _, d := range p.OfferedBy {
			devices = append(devices, d.DeviceID)
		}
		slices.Sort(devices)
		rows = append(rows, fmt.Sprintf("%s %q by %s", p.ID, p.Label, strings.Join(devices, ",")))
	}
	slices.Sort(rows)
	return strings.Join(rows, "; ")
}

func (r *issue341Rig) configured(t *testing.T, vault string) bool {
	t.Helper()
	return configuredFolderIDs(t)[issue341ID(vault)]
}

// remoteState is the bridge's view of the peer for a vault it has
// configured: "valid" once the peer's cluster config on the current
// connection shares it, "notSharing" or "paused" when it says so.
func (r *issue341Rig) remoteState(vault string) string {
	mu.Lock()
	app := stApp
	mu.Unlock()
	if app == nil || app.Internals == nil {
		return ""
	}
	device, err := protocol.DeviceIDFromString(r.peer.id)
	if err != nil {
		return ""
	}
	comp, err := app.Internals.Completion(device, issue341ID(vault))
	if err != nil {
		return ""
	}
	return comp.RemoteState.String()
}

// waitClusterConfig waits for a cluster config from the peer after mark.
func (r *issue341Rig) waitClusterConfig(t *testing.T, mark int, what string) {
	t.Helper()
	waitFor(t, what, 30*time.Second, func() bool {
		return len(r.ev.about(mark, events.ClusterConfigReceived, "", r.peer.id)) > 0
	})
}

// pendingAfterAFreshConnection stops and starts the bridge's engine on the
// same home, waits until the peer's cluster config on the new connection has
// been handled, and returns what is pending then: what a fresh connection
// shows. kept is a vault the bridge has configured and the peer shares.
func (r *issue341Rig) pendingAfterAFreshConnection(t *testing.T, kept string) string {
	t.Helper()
	if errMsg := StopSyncthing(); errMsg != "" {
		t.Fatalf("StopSyncthing() = %q", errMsg)
	}
	if errMsg := StartSyncthing(r.configDir); errMsg != "" {
		t.Fatalf("StartSyncthing() again = %q", errMsg)
	}
	// The listen address is in the saved configuration; the rest is
	// switched on again by every start.
	mu.Lock()
	err := commitConfigLocked(issue341LoopbackOnly)
	mu.Unlock()
	if err != nil {
		t.Fatalf("keep the restarted bridge on loopback: %v", err)
	}
	r.ev = watchIssue341Events(t)
	waitFor(t, "the peer's cluster config on a new connection", 60*time.Second, func() bool {
		return r.remoteState(kept) == "valid"
	})
	return issue341PendingSnapshot(t)
}

// connStartedAt is when the peer's connection to the bridge was set up, as
// the peer reports it: a reconnect changes it.
func (r *issue341Rig) connStartedAt(t *testing.T) string {
	t.Helper()
	var out struct {
		Connections map[string]struct {
			Connected bool   `json:"connected"`
			StartedAt string `json:"startedAt"`
			Primary   *struct {
				StartedAt string `json:"startedAt"`
			} `json:"primary"`
		} `json:"connections"`
	}
	r.peer.mustDo(t, http.MethodGet, "/rest/system/connections", nil, &out)
	c := out.Connections[r.bridgeID]
	switch {
	case !c.Connected:
		return "not connected"
	case c.Primary != nil && c.Primary.StartedAt != "":
		return c.Primary.StartedAt
	default:
		return c.StartedAt
	}
}

func (r *issue341Rig) sameConnection(t *testing.T, since, when string) {
	t.Helper()
	if now := r.connStartedAt(t); now != since {
		t.Fatalf("%s: the peer's connection to the bridge changed (set up at %s, now %s)", when, since, now)
	}
	if !bridgeConnected(r.peer.id) {
		t.Fatalf("%s: the bridge is not connected to the peer", when)
	}
	if n := r.peer.connectionCount(t, r.bridgeID); n != 1 {
		t.Fatalf("%s: the peer holds %d connections to the bridge, want 1", when, n)
	}
}

// peerEventsSince returns the peer's events of the given types after since,
// from its REST event API (the same in 1.x and 2.x), and the last ID seen.
func (r *issue341Rig) peerEventsSince(t *testing.T, since int, types string) ([]issue341PeerEvent, int) {
	t.Helper()
	var out []issue341PeerEvent
	r.peer.mustDo(t, http.MethodGet, "/rest/events?since="+strconv.Itoa(since)+"&timeout=0&events="+url.QueryEscape(types), nil, &out)
	last := since
	for _, e := range out {
		if e.ID > last {
			last = e.ID
		}
	}
	return out, last
}

type issue341PeerEvent struct {
	ID   int            `json:"id"`
	Type string         `json:"type"`
	Data map[string]any `json:"data"`
}

const issue341PeerEventTypes = "RemoteIndexUpdated,RemoteDownloadProgress,ItemStarted"

func (r *issue341Rig) waitBridgeHolds(t *testing.T, vault, dir, name, content string) {
	t.Helper()
	waitFor(t, name+" in the bridge's "+vault, 60*time.Second, func() bool {
		if got, err := os.ReadFile(filepath.Join(dir, name)); err != nil || string(got) != content {
			return false
		}
		var st FolderStatus
		if err := json.Unmarshal([]byte(GetFolderStatusJSON(issue341ID(vault))), &st); err != nil {
			return false
		}
		return st.State == "idle" && st.NeedFiles == 0
	})
}

// syncsBothWays writes a note on the peer and one on the bridge and waits for
// each to arrive on the other side.
func (r *issue341Rig) syncsBothWays(t *testing.T, vault, bridgeDir, tag string) {
	t.Helper()
	fromPeer, fromBridge := "from-peer-"+tag+".md", "from-bridge-"+tag+".md"
	content := "# " + tag + "\n"
	if err := os.WriteFile(filepath.Join(r.peerDir(vault), fromPeer), []byte(content), 0o600); err != nil {
		t.Fatal(err)
	}
	r.peer.mustDo(t, http.MethodPost, "/rest/db/scan?folder="+issue341ID(vault), nil, nil)
	r.waitBridgeHolds(t, vault, bridgeDir, fromPeer, content)
	if err := os.WriteFile(filepath.Join(bridgeDir, fromBridge), []byte(content), 0o600); err != nil {
		t.Fatal(err)
	}
	if errMsg := RescanFolder(issue341ID(vault)); errMsg != "" {
		t.Fatalf("RescanFolder(%s) = %q", vault, errMsg)
	}
	waitFor(t, fromBridge+" in the peer's "+vault, 60*time.Second, func() bool {
		got, err := os.ReadFile(filepath.Join(r.peerDir(vault), fromBridge))
		return err == nil && string(got) == content
	})
}

// removeAndExpectTheOffer removes the vault and requires its share to be
// pending when RemoveFolder returns: the offer is written inside the commit
// the bridge waits for, so a later poll would only hide a stall.
func (r *issue341Rig) removeAndExpectTheOffer(t *testing.T, vault string) {
	t.Helper()
	start := time.Now()
	if errMsg := RemoveFolder(issue341ID(vault)); errMsg != "" {
		t.Fatalf("RemoveFolder(%s) = %q", vault, errMsg)
	}
	if !r.offeredNow(t, vault) {
		t.Fatalf("the share of %s is not pending when its removal returned (after %s)", vault, time.Since(start).Round(time.Millisecond))
	}
	if r.configured(t, vault) {
		t.Fatalf("%s is configured again without an accept", vault)
	}
	t.Logf("%s offered again when its removal returned, after %s", vault, time.Since(start).Round(time.Millisecond))
}

// The reported case: a vault is removed while its peer stays connected and
// goes on sharing it. Its share is pending when the removal returns, as the
// peer's offer, and waits there. The connection is the same throughout: the
// peer's other vault syncs both ways after the removal, and the vault
// accepted again syncs on that connection too.
func TestIssue341_ARemovedVaultsShareIsOfferedAgain(t *testing.T) {
	if testing.Short() {
		t.Skip("real peer process; skipped in -short")
	}
	r := newIssue341Rig(t, "removed", "kept")
	connected := r.connStartedAt(t)

	r.removeAndExpectTheOffer(t, "removed")
	var pending []PendingFolderInfo
	if err := json.Unmarshal([]byte(GetPendingFoldersJSON()), &pending); err != nil {
		t.Fatal(err)
	}
	for _, p := range pending {
		if p.ID == issue341ID("removed") && p.Label != "removed" {
			t.Fatalf("the offer carries the label %q, want the peer's %q", p.Label, "removed")
		}
	}
	// What the vault held stays on disk as it was.
	if got, err := os.ReadFile(filepath.Join(r.bridgeDir("removed"), "note.md")); err != nil || string(got) != issue341Note {
		t.Fatalf("the removed vault's note: %q, %v", got, err)
	}
	r.syncsBothWays(t, "kept", r.bridgeDir("kept"), "after-the-removal")
	r.sameConnection(t, connected, "after the removal")

	again := filepath.Join(r.selected, "removed again")
	if errMsg := acceptAsDirectChild(issue341ID("removed"), "removed", again, false); errMsg != "" {
		t.Fatalf("accept the removed vault again: %q", errMsg)
	}
	r.waitBridgeHolds(t, "removed", again, "note.md", issue341Note)
	r.syncsBothWays(t, "removed", again, "after-the-accept")
	r.syncsBothWays(t, "kept", r.bridgeDir("kept"), "after-the-accept")
	r.sameConnection(t, connected, "after the accept")
}

// A removal is the person's word that this iPhone stops syncing the vault.
// Until they accept it again, nothing of it may cross to or from any device:
// no index either way, no file pulled. The offer that is back only waits.
//
// Every such exchange is seen where it lands: an index received is a
// RemoteIndexUpdated on the side that received it, a pull starts with an
// ItemStarted on the side that pulls, download progress is a
// RemoteDownloadProgress. The bridge's engine logs its own, the peer's are
// read from its event API; and an index for a folder the receiving side has
// no handler for would close the connection, which the peer's record of the
// connection shows. The peer changes the vault in the meantime, so it has
// something to send. After the tap, the same events show the exchange, so
// their absence before it is not an accident of where the test looked.
func TestIssue341_NothingOfTheVaultIsExchangedUntilTheTap(t *testing.T) {
	if testing.Short() {
		t.Skip("real peer process; skipped in -short")
	}
	r := newIssue341Rig(t, "removed", "kept")
	removedID := issue341ID("removed")
	connected := r.connStartedAt(t)
	// The peer's event API keeps a subscription per set of types from its
	// first request on: open it before the window.
	_, peerMark := r.peerEventsSince(t, 0, issue341PeerEventTypes)
	// The window starts after every event the engine logged so far: one
	// of the first sync, taken late, would count as an exchange in it.
	r.ev.barrier(t)
	bridgeMark := r.ev.count()

	r.removeAndExpectTheOffer(t, "removed")

	// The peer changes the removed vault, and the kept one syncs both ways
	// over the same connection.
	changed := "changed-on-the-peer-after-the-removal.md"
	if err := os.WriteFile(filepath.Join(r.peerDir("removed"), changed), []byte("# changed\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	r.peer.scanAndSettle(t, removedID)
	r.syncsBothWays(t, "kept", r.bridgeDir("kept"), "in-the-window")
	// The peer scanned the change before the kept vault synced both ways
	// over the same connection; an index of the removed vault would have
	// been on its way by then. The collector has taken every event the
	// engine logged up to here.
	r.ev.barrier(t)

	for _, typ := range []events.EventType{events.RemoteIndexUpdated, events.RemoteDownloadProgress, events.ItemStarted} {
		if got := r.ev.about(bridgeMark, typ, removedID, ""); len(got) > 0 {
			t.Errorf("the bridge's engine logged %s for the removed vault before the tap: %+v", typ, got)
		}
	}
	peerEvents, _ := r.peerEventsSince(t, peerMark, issue341PeerEventTypes)
	for _, e := range peerEvents {
		if folder, _ := e.Data["folder"].(string); folder == removedID {
			t.Errorf("the peer logged %s for the removed vault before the tap: %+v", e.Type, e.Data)
		}
	}
	var completion struct {
		RemoteState string `json:"remoteState"`
	}
	r.peer.mustDo(t, http.MethodGet, "/rest/db/completion?folder="+removedID+"&device="+r.bridgeID, nil, &completion)
	if completion.RemoteState != "" && completion.RemoteState != "notSharing" {
		t.Errorf("the peer sees the bridge's state of the removed vault as %q before the tap, want notSharing", completion.RemoteState)
	}
	if !r.offeredNow(t, "removed") || r.configured(t, "removed") {
		t.Fatal("the offer did not wait for the tap")
	}
	r.sameConnection(t, connected, "before the tap")
	if t.Failed() {
		return
	}

	// The tap. The same events now show the exchange.
	bridgeMark = r.ev.count()
	again := filepath.Join(r.selected, "removed again")
	if errMsg := acceptAsDirectChild(removedID, "removed", again, false); errMsg != "" {
		t.Fatalf("accept the removed vault again: %q", errMsg)
	}
	r.waitBridgeHolds(t, "removed", again, changed, "# changed\n")
	r.syncsBothWays(t, "removed", again, "after-the-tap")
	if len(r.ev.about(bridgeMark, events.RemoteIndexUpdated, removedID, r.peer.id)) == 0 {
		t.Error("no index from the peer for the vault after the tap: the events this test reads do not show the exchange")
	}
	if len(r.ev.about(bridgeMark, events.ItemStarted, removedID, "")) == 0 {
		t.Error("no pull of the vault after the tap: the events this test reads do not show the exchange")
	}
	sawPeerIndex := false
	peerEvents, _ = r.peerEventsSince(t, peerMark, issue341PeerEventTypes)
	for _, e := range peerEvents {
		folder, _ := e.Data["folder"].(string)
		device, _ := e.Data["device"].(string)
		if e.Type == "RemoteIndexUpdated" && folder == removedID && device == r.bridgeID {
			sawPeerIndex = true
		}
	}
	if !sawPeerIndex {
		t.Error("the peer logged no index from the bridge for the vault after the tap: the events this test reads do not show the exchange")
	}
	r.sameConnection(t, connected, "after the tap")
}

// The offer that comes back is the device's own current one: a device that
// stopped sharing the vault with us, or paused it, sends a cluster config
// that says so, and what is pending afterwards is what a fresh connection
// to it shows — before the removal and after the offer is back alike.
func TestIssue341_WhatIsPendingIsWhatAFreshConnectionShows(t *testing.T) {
	if testing.Short() {
		t.Skip("real peer process; skipped in -short")
	}
	cases := []struct {
		name string
		// change is what the peer does; before tells whether it does it
		// before the removal or once the offer is back.
		change  func(t *testing.T, r *issue341Rig)
		before  bool
		offered bool
	}{
		{"the peer stops sharing before the removal", func(t *testing.T, r *issue341Rig) { r.setPeerSharing(t, "removed", false) }, true, false},
		{"the peer stops sharing after the offer is back", func(t *testing.T, r *issue341Rig) { r.setPeerSharing(t, "removed", false) }, false, false},
		{"the peer pauses before the removal", func(t *testing.T, r *issue341Rig) { r.setPeerPaused(t, "removed", true) }, true, true},
		{"the peer pauses after the offer is back", func(t *testing.T, r *issue341Rig) { r.setPeerPaused(t, "removed", true) }, false, true},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			r := newIssue341Rig(t, "removed", "kept")
			if c.before {
				mark := r.ev.count()
				c.change(t, r)
				r.waitClusterConfig(t, mark, "the peer's cluster config after its change")
				if errMsg := RemoveFolder(issue341ID("removed")); errMsg != "" {
					t.Fatalf("RemoveFolder() = %q", errMsg)
				}
			} else {
				r.removeAndExpectTheOffer(t, "removed")
				mark := r.ev.count()
				c.change(t, r)
				r.waitClusterConfig(t, mark, "the peer's cluster config after its change")
			}
			if got := r.offeredNow(t, "removed"); got != c.offered {
				t.Fatalf("offered = %v after the peer's change, want %v", got, c.offered)
			}
			now := issue341PendingSnapshot(t)
			fresh := r.pendingAfterAFreshConnection(t, "kept")
			if now != fresh {
				t.Fatalf("pending differs from what a fresh connection shows:\n  now:   %s\n  fresh: %s", now, fresh)
			}
			if !c.offered {
				return
			}
			// Resumed, the vault accepted again syncs on the connection that
			// is up.
			connected := r.connStartedAt(t)
			mark := r.ev.count()
			r.setPeerPaused(t, "removed", false)
			r.waitClusterConfig(t, mark, "the peer's cluster config after it resumed")
			again := filepath.Join(r.selected, "removed again")
			if errMsg := acceptAsDirectChild(issue341ID("removed"), "removed", again, false); errMsg != "" {
				t.Fatalf("accept the removed vault again: %q", errMsg)
			}
			r.waitBridgeHolds(t, "removed", again, "note.md", issue341Note)
			r.syncsBothWays(t, "removed", again, "after-the-resume")
			r.sameConnection(t, connected, "after the accept")
		})
	}
}

// Vaults removed one after another — what the notices for vaults Obsidian
// cannot show ask for (#270) — are each offered again when their removal
// returns: nothing is redialed, so no limit on redials is met.
func TestIssue341_VaultsRemovedOneAfterAnotherAreEachOfferedAgain(t *testing.T) {
	if testing.Short() {
		t.Skip("real peer process; skipped in -short")
	}
	removed := []string{"first", "second", "third", "fourth", "fifth"}
	r := newIssue341Rig(t, append([]string{"kept"}, removed...)...)
	connected := r.connStartedAt(t)
	for _, vault := range removed {
		r.removeAndExpectTheOffer(t, vault)
	}
	for _, vault := range removed {
		if !r.offeredNow(t, vault) {
			t.Fatalf("the share of %s is no longer pending after the later removals", vault)
		}
	}
	r.syncsBothWays(t, "kept", r.bridgeDir("kept"), "after-the-removals")
	r.sameConnection(t, connected, "after the removals")
}

// The offer is written inside the commit that removes the folder, however
// late that commit is (#343). A removal applied before the bridge's wait
// ends is offered again even while the rest of its commit is held; a
// removal still queued when the wait ends is not offered while the folder
// is configured, and is offered once it lands.
func TestIssue341_ARemovalThatOutlastsTheWaitIsOfferedOnceItLands(t *testing.T) {
	if testing.Short() {
		t.Skip("real peer process; skipped in -short")
	}
	t.Run("applied, its commit held", func(t *testing.T) {
		r := newIssue341Rig(t, "removed", "kept")
		held := newHeldCommitter(removesFolder(issue341ID("removed")))
		subscribeHeld(t, held)
		defer overrideLifecycleTimeouts(t)()
		lifecycleTimeouts.configCommit = 300 * time.Millisecond

		if answer := RemoveFolder(issue341ID("removed")); answer != "" {
			t.Fatalf("RemoveFolder() = %q, want success for a removal already applied", answer)
		}
		waitFor(t, "the offer while the removal's commit is held", 10*time.Second, func() bool {
			return r.offered("removed")
		})
		held.let()
	})
	t.Run("queued behind another change", func(t *testing.T) {
		r := newIssue341Rig(t, "removed", "kept")
		const marker = 34134
		held := newHeldCommitter(func(from, to config.Configuration) bool {
			return to.Options.MaxRecvKbps == marker && from.Options.MaxRecvKbps != marker
		})
		subscribeHeld(t, held)
		mu.Lock()
		cfg := stCfg
		mu.Unlock()
		blocker := make(chan error, 1)
		go func() {
			waiter, err := cfg.Modify(func(c *config.Configuration) { c.Options.MaxRecvKbps = marker })
			if err == nil {
				waiter.Wait()
			}
			blocker <- err
		}()
		select {
		case <-held.entered:
		case <-time.After(10 * time.Second):
			t.Fatal("the unrelated change never reached its commit")
		}
		defer overrideLifecycleTimeouts(t)()
		lifecycleTimeouts.configCommit = 300 * time.Millisecond

		if answer := RemoveFolder(issue341ID("removed")); answer != FolderRemovalNotConfirmedError() {
			t.Fatalf("RemoveFolder() = %q, want %q", answer, FolderRemovalNotConfirmedError())
		}
		if r.offeredNow(t, "removed") {
			t.Fatal("offered while the folder is still configured")
		}
		held.let()
		select {
		case err := <-blocker:
			if err != nil {
				t.Fatalf("the unrelated change failed: %v", err)
			}
		case <-time.After(30 * time.Second):
			t.Fatal("the unrelated change did not complete within 30 s of its commit being let go")
		}
		waitFor(t, "the offer once the queued removal landed", 10*time.Second, func() bool {
			return r.offered("removed")
		})
		if r.configured(t, "removed") {
			t.Fatal("the removal did not land")
		}
	})
}

// A device can stop sharing a vault while this side replays its offer: its
// new cluster config arrives between the replay's read of the old one and
// the replay's write. The handler of that cluster config lists the device's
// pending entries and expires those its new announcement does not hold; had
// it listed them before the replay wrote, the replayed offer would outlive
// the announcement that dropped it. The replay and the handler take one lock
// for that span (decision 088). Two hooks put the new announcement into
// exactly that gap: the replay goes on only once the handler of the new
// cluster config is seen waiting for the lock in a dump of every goroutine.
// Without the lock it never waits, handles the cluster config before the
// replay writes, and the test fails on every schedule.
func TestIssue341_AnAnnouncementInTheReplaysGapIsTheOneThatCounts(t *testing.T) {
	if testing.Short() {
		t.Skip("real peer process; skipped in -short")
	}
	r := newIssue341Rig(t, "removed", "kept")
	removedID := issue341ID("removed")
	peer, err := protocol.DeviceIDFromString(r.peer.id)
	if err != nil {
		t.Fatal(err)
	}

	atLock := make(chan struct{}, 8)
	lockHook := func(device protocol.DeviceID) {
		if device == peer {
			select {
			case atLock <- struct{}{}:
			default:
			}
		}
	}
	var replayed atomic.Bool
	var unshareErr error
	// How the replay's wait ended: only "waited" lets the replay write after
	// the handler's listing of the pending entries, which the lock is for.
	var replayWait string
	replayHook := func(folderID string, device protocol.DeviceID) {
		if folderID != removedID || device != peer || replayed.Swap(true) {
			return
		}
		mark := r.ev.count()
		// The peer stops sharing the vault with this side now.
		var folderCfg map[string]any
		if unshareErr = r.peer.do(http.MethodGet, "/rest/config/folders/"+removedID, nil, &folderCfg); unshareErr != nil {
			return
		}
		folderCfg["devices"] = []map[string]any{{"deviceID": r.peer.id}}
		// Only the cluster config this change sends counts: a signal left
		// from an earlier one would let the replay write before the new one
		// has reached the lock, and a build without the lock would pass.
		for len(atLock) > 0 {
			<-atLock
		}
		if unshareErr = r.peer.do(http.MethodPut, "/rest/config/folders/"+removedID, folderCfg, nil); unshareErr != nil {
			return
		}
		reached := false
		deadline := time.Now().Add(20 * time.Second)
		for time.Now().Before(deadline) {
			select {
			case <-atLock:
				reached = true
			default:
			}
			if reached && issue341HandlerWaitsForTheAnnouncements() {
				replayWait = "waited"
				return
			}
			if len(r.ev.about(mark, events.ClusterConfigReceived, "", r.peer.id)) > 0 {
				replayWait = "the handler did not wait"
				return
			}
			time.Sleep(10 * time.Millisecond)
		}
		replayWait = "no handler reached the lock within 20 s"
	}
	model.TestHookAnnouncementsLocking.Store(&lockHook)
	model.TestHookReplayRead.Store(&replayHook)
	t.Cleanup(func() {
		model.TestHookAnnouncementsLocking.Store(nil)
		model.TestHookReplayRead.Store(nil)
	})

	mark := r.ev.count()
	if errMsg := RemoveFolder(removedID); errMsg != "" {
		t.Fatalf("RemoveFolder() = %q", errMsg)
	}
	if !replayed.Load() {
		t.Fatal("the replay never read the peer's announcement")
	}
	if unshareErr != nil {
		t.Fatalf("the peer did not stop sharing: %v", unshareErr)
	}
	if replayWait != "waited" {
		t.Fatalf("the peer's new cluster config was not held at the announcement lock while the replay wrote: %s", replayWait)
	}
	r.waitClusterConfig(t, mark, "the peer's cluster config without the vault")
	if r.offeredNow(t, "removed") {
		t.Fatal("the vault is offered again although the peer stopped sharing it in the replay's gap")
	}
	now := issue341PendingSnapshot(t)
	if fresh := r.pendingAfterAFreshConnection(t, "kept"); now != fresh {
		t.Fatalf("pending differs from what a fresh connection shows:\n  now:   %s\n  fresh: %s", now, fresh)
	}
}

// issue341HandlerWaitsForTheAnnouncements reports whether a cluster config
// handler waits for a connection's announcement lock, from a dump of every
// goroutine (as #152's and #465's tests read one).
func issue341HandlerWaitsForTheAnnouncements() bool {
	buf := make([]byte, 1<<16)
	n := runtime.Stack(buf, true)
	for n == len(buf) {
		buf = make([]byte, 2*len(buf))
		n = runtime.Stack(buf, true)
	}
	for _, g := range strings.Split(string(buf[:n]), "\n\n") {
		if strings.Contains(g, ".ccHandleFolders(") && strings.Contains(g, ".lockAnnouncements(") && strings.Contains(g, "sync.(*Mutex).") {
			return true
		}
	}
	return false
}

// The replay writes what an announcement writes for a folder this side does
// not have, and nothing more: no index handler starts for the removed
// folder, so its database, dropped with the removal, is not made again
// before an accept. Without the removal forgetting the folder's state in the
// connection's registry (patch 009), the replay's start info started a
// handler at once, and the handler made the database again.
func TestIssue341_TheRemovedFoldersDatabaseIsNotMadeAgain(t *testing.T) {
	if testing.Short() {
		t.Skip("real peer process; skipped in -short")
	}
	r := newIssue341Rig(t, "removed", "kept")
	r.removeAndExpectTheOffer(t, "removed")
	mu.Lock()
	lister, ok := stDB.(interface{ ListFolders() ([]string, error) })
	mu.Unlock()
	if !ok {
		t.Fatal("the engine's database no longer lists its folders: adjust the test")
	}
	folders, err := lister.ListFolders()
	if err != nil {
		t.Fatal(err)
	}
	if slices.Contains(folders, issue341ID("removed")) {
		t.Fatalf("the engine made the removed folder's database again (%v): an index handler runs for a folder that is not configured", folders)
	}
	if !slices.Contains(folders, issue341ID("kept")) {
		t.Fatalf("the database lists %v, without the kept vault: the check reads the wrong thing", folders)
	}
}

// The removal stops the folder's index handler and forgets its start info
// and its state in one hold of the registry's lock (patch 009, decision 088
// point 2): a cluster config handled between the stop and the removal of the
// state would find the state and start a handler that nothing stops. No test
// can put a cluster config into that instant without a hook inside the hold,
// so this reads the engine the bridge is built from, and fails when a bump
// splits the hold or the model's removal no longer calls it.
func TestIssue341_TheRemovalForgetsTheFoldersStateInOneHold(t *testing.T) {
	dir := filepath.Join("..", "_syncthing_patched", "lib", "model")
	forget := issue341FuncStatements(t, filepath.Join(dir, "indexhandler.go"), "indexHandlerRegistry", "forgetFolder")
	want := []string{
		"r.mut.Lock()",
		"defer r.mut.Unlock()",
		"r.indexHandlers.RemoveAndWait(folder, 0)",
		"delete(r.startInfos, folder)",
		"delete(r.folderStates, folder)",
	}
	if !slices.Equal(forget, want) {
		t.Fatalf("forgetFolder is no longer one hold of the registry's lock around the handler's stop and both deletes:\n  got:  %q\n  want: %q", forget, want)
	}
	removal := strings.Join(issue341FuncStatements(t, filepath.Join(dir, "model.go"), "model", "removeFolder"), "\n")
	if !strings.Contains(removal, "r.forgetFolder(cfg.ID)") || strings.Contains(removal, "r.Remove(cfg.ID)") {
		t.Fatalf("the model's removal no longer forgets the folder in every registry with forgetFolder:\n%s", removal)
	}
}

// issue341FuncStatements returns the statements of the method name of type
// recv in file, each as gofmt prints it, without comments.
func issue341FuncStatements(t *testing.T, file, recv, name string) []string {
	t.Helper()
	fset := token.NewFileSet()
	parsed, err := parser.ParseFile(fset, file, nil, 0)
	if err != nil {
		t.Fatalf("parse %s: %v", file, err)
	}
	for _, decl := range parsed.Decls {
		fn, ok := decl.(*ast.FuncDecl)
		if !ok || fn.Name.Name != name || fn.Recv == nil || len(fn.Recv.List) != 1 || fn.Body == nil {
			continue
		}
		star, ok := fn.Recv.List[0].Type.(*ast.StarExpr)
		if !ok {
			continue
		}
		if ident, ok := star.X.(*ast.Ident); !ok || ident.Name != recv {
			continue
		}
		var statements []string
		for _, stmt := range fn.Body.List {
			var b strings.Builder
			if err := format.Node(&b, fset, stmt); err != nil {
				t.Fatal(err)
			}
			statements = append(statements, b.String())
		}
		return statements
	}
	t.Fatalf("%s has no method %s on *%s: the engine changed, read it again", file, name, recv)
	return nil
}

// commitRemovingTheVault removes the vault and applies change in the same
// configuration change.
func (r *issue341Rig) commitRemovingTheVault(t *testing.T, vault string, change func(cfg *config.Configuration, peer protocol.DeviceID)) {
	t.Helper()
	peer, err := protocol.DeviceIDFromString(r.peer.id)
	if err != nil {
		t.Fatal(err)
	}
	mu.Lock()
	err = commitConfigLocked(func(cfg *config.Configuration) {
		change(cfg, peer)
		kept := cfg.Folders[:0]
		for _, f := range cfg.Folders {
			if f.ID != issue341ID(vault) {
				kept = append(kept, f)
			}
		}
		cfg.Folders = kept
	})
	mu.Unlock()
	if err != nil {
		t.Fatalf("commit: %v", err)
	}
}

// A device paused here in the change that removes the vault has no
// connection anymore — the pause closes it — so upstream would write nothing
// from it; the replay must not either.
func TestIssue341_ADevicePausedInTheSameChangeIsNotReplayed(t *testing.T) {
	if testing.Short() {
		t.Skip("real peer process; skipped in -short")
	}
	r := newIssue341Rig(t, "removed", "kept")
	r.commitRemovingTheVault(t, "removed", func(cfg *config.Configuration, peer protocol.DeviceID) {
		for i := range cfg.Devices {
			if cfg.Devices[i].DeviceID == peer {
				cfg.Devices[i].Paused = true
			}
		}
	})
	if r.offeredNow(t, "removed") {
		t.Fatal("the vault is offered again by a device paused in the same change")
	}
}

// A device removed in the change that removes the vault offers nothing.
func TestIssue341_ADeviceRemovedInTheSameChangeIsNotReplayed(t *testing.T) {
	if testing.Short() {
		t.Skip("real peer process; skipped in -short")
	}
	r := newIssue341Rig(t, "removed", "kept")
	r.commitRemovingTheVault(t, "removed", func(cfg *config.Configuration, peer protocol.DeviceID) {
		kept := cfg.Devices[:0]
		for _, d := range cfg.Devices {
			if d.DeviceID != peer {
				kept = append(kept, d)
			}
		}
		cfg.Devices = kept
	})
	if r.offeredNow(t, "removed") {
		t.Fatal("the vault is offered again by a device removed in the same change")
	}
}

// A folder this side ignores for the device is not offered by it: the
// replay skips it as the arrival of a cluster config does, and a fresh
// connection shows the same.
func TestIssue341_AFolderIgnoredForTheDeviceIsNotReplayed(t *testing.T) {
	if testing.Short() {
		t.Skip("real peer process; skipped in -short")
	}
	r := newIssue341Rig(t, "removed", "kept")
	r.commitRemovingTheVault(t, "removed", func(cfg *config.Configuration, peer protocol.DeviceID) {
		for i := range cfg.Devices {
			if cfg.Devices[i].DeviceID == peer {
				cfg.Devices[i].IgnoredFolders = append(cfg.Devices[i].IgnoredFolders, config.ObservedFolder{
					Time:  time.Now().Truncate(time.Second),
					ID:    issue341ID("removed"),
					Label: "removed",
				})
			}
		}
	})
	if r.offeredNow(t, "removed") {
		t.Fatal("the vault is offered again although it is ignored for the device")
	}
	now := issue341PendingSnapshot(t)
	if fresh := r.pendingAfterAFreshConnection(t, "kept"); now != fresh {
		t.Fatalf("pending differs from what a fresh connection shows:\n  now:   %s\n  fresh: %s", now, fresh)
	}
}

// issue341LoopbackOnly keeps the bridge's engine off discovery, relays and
// NAT, which StartSyncthing switches on at every start: the tests run on
// loopback only.
func issue341LoopbackOnly(cfg *config.Configuration) {
	cfg.Options.GlobalAnnEnabled = false
	cfg.Options.LocalAnnEnabled = false
	cfg.Options.RelaysEnabled = false
	cfg.Options.NATEnabled = false
}
